import AVFoundation
import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoThumbnailLoaderTests {
    @Test func duplicateRowsShareWorkAndRedisplayUsesOnlyTheListCache() async throws {
        let fixture = try ThumbnailFixture()
        defer { fixture.directory.remove() }
        let gate = try ThumbnailGate()
        let loader = VideoThumbnailLoader(generate: gate.generate)
        let target = try fixture.insert()
        var firstReturned = false
        let first = Task {
            defer { firstReturned = true }
            return await loader.image(for: target, in: fixture.library)
        }
        let second = Task { await loader.image(for: target, in: fixture.library) }
        defer { gate.release() }
        try await waitUntil { loader.waiterCount == 2 && gate.calls == 1 }
        // Leaving one row does not cancel the other or hold up the main actor.
        first.cancel()
        try await waitUntil { loader.waiterCount == 1 && firstReturned }
        gate.release()
        #expect(await first.value == nil)
        #expect(await second.value != nil)
        #expect(await loader.image(for: target, in: fixture.library) != nil)
        #expect(gate.calls == 1)
        #expect(loader.cachedImageCount == 1)
        #expect(try await fixture.library.libraryArtwork(for: target.item) == nil)
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaArtwork>()) == 0)
        let url = fixture.directory.url.appendingPathComponent(target.reference.fileName)
        #expect(try Data(contentsOf: url) == ThumbnailFixture.bytes)

        // The same path, size and modification time can now identify a different file.
        try fixture.replaceFile(of: target)
        #expect(await loader.image(for: target, in: fixture.library) != nil)
        #expect(gate.calls == 2)
    }

    enum Invalidation: CaseIterable { case deleted, reference, file, edited, cancelled }

    @Test(arguments: Invalidation.allCases)
    func invalidatedAnalysisCannotDisplayOrCacheAFrame(_ reason: Invalidation) async throws {
        let fixture = try ThumbnailFixture()
        defer { fixture.directory.remove() }
        let gate = try ThumbnailGate()
        let loader = VideoThumbnailLoader(generate: gate.generate)
        let target = try fixture.insert()
        let loading = Task { await loader.image(for: target, in: fixture.library) }
        defer { gate.release() }
        try await waitUntil { gate.calls == 1 }
        switch reason {
        case .deleted:
            fixture.context.delete(target.item)
        case .reference:
            target.item.bookmarkData = Data([2])
        case .file:
            try fixture.replaceFile(of: target)
        case .edited:
            target.item.artworkData = Data([1])
        case .cancelled:
            loading.cancel()
        }
        try fixture.context.save()
        gate.release()
        #expect(await loading.value == nil)
        #expect(loader.cachedImageCount == 0)
    }

    @Test func cancelledWorkersKeepTheirSlotsAndCacheStaysWithinBudget() async throws {
        let fixture = try ThumbnailFixture()
        defer { fixture.directory.remove() }
        let gate = try ThumbnailGate()
        let loader = VideoThumbnailLoader(
            byteLimit: gate.image.bytesPerRow * gate.image.height, generate: gate.generate
        )
        func request() throws -> Task<CGImage?, Never> {
            let target = try fixture.insert()
            return Task { await loader.image(for: target, in: fixture.library) }
        }
        let first = try request()
        let second = try request()
        defer { gate.release() }
        try await waitUntil { gate.calls == 2 }
        first.cancel()
        second.cancel()
        try await waitUntil { loader.waiterCount == 0 }
        let third = try request()
        let fourth = try request()
        try await waitUntil { loader.waiterCount == 2 }
        #expect(gate.calls == 2)
        gate.release()
        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(await third.value != nil)
        #expect(await fourth.value != nil)
        #expect(gate.calls == 4)
        #expect(loader.cachedImageCount == 1)
    }

    @Test func failedAnalysisLeavesAnImportedVideoPlayableAndUnmodified() async throws {
        let fixture = try ThumbnailFixture()
        defer { fixture.directory.remove() }
        let source = try #require(Bundle.allBundles.compactMap {
            $0.url(forResource: "fragmented-video", withExtension: "mp4")
        }.first)
        await fixture.library.importFiles(from: [source], into: fixture.context, existingItems: [])
        let item = try #require(fixture.context.fetch(FetchDescriptor<MediaItem>()).first)
        try #require(item.needsVideoThumbnail)
        let target = MediaFileTarget(item)
        let loader = VideoThumbnailLoader { _ in nil }
        #expect(await loader.image(for: target, in: fixture.library) == nil)
        #expect(loader.cachedImageCount == 0)
        #expect(target.item.isInLibrary && !target.item.hasArtwork)
        let url = try await fixture.library.playbackURL(for: target)
        #expect(try Data(contentsOf: url) == Data(contentsOf: source))
        #expect(try await AVURLAsset(url: url).load(.isPlayable))
        let retried = VideoThumbnailLoader { url in
            await VideoFrameGenerator.image(asset: AVURLAsset(url: url), at: .zero, maxPixelSize: 32, tolerance: .zero)
        }
        let image = try #require(await retried.image(for: target, in: fixture.library))
        #expect(max(image.width, image.height) <= 32)
        #expect(try await fixture.library.editableMetadataDraft(for: item).artworkData == nil)
        #expect(try Data(contentsOf: url) == Data(contentsOf: source))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }
}

@MainActor
private struct ThumbnailFixture {
    static let bytes = Data("Test video".utf8)
    let directory: ArtworkStorageTestDirectory
    let library: LibraryService
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        directory = try ArtworkStorageTestDirectory()
        container = try directory.makeContainer()
        library = LibraryService(mediaDirectoryURL: directory.url)
    }

    func insert() throws -> MediaFileTarget {
        let item = MediaItem(
            title: "Video", duration: 10, isVideo: true, bookmarkData: Data(), fileName: "\(UUID()).mov"
        )
        try Self.bytes.write(to: directory.url.appendingPathComponent(item.fileName))
        context.insert(item)
        try context.save()
        return MediaFileTarget(item)
    }

    func replaceFile(of target: MediaFileTarget) throws {
        let url = directory.url.appendingPathComponent(target.reference.fileName)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let date = try #require(attributes[.modificationDate] as? Date)
        try Data(Self.bytes.reversed()).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}

@MainActor
private final class ThumbnailGate {
    let image: CGImage
    private var held = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    init() throws {
        image = try #require(CGContext(
            data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage())
    }

    var generate: @Sendable (URL) async -> CGImage? {
        { _ in
            #expect(!Self.onMainThread())
            return await self.read()
        }
    }

    private nonisolated static func onMainThread() -> Bool { Thread.isMainThread }

    private func read() async -> CGImage {
        calls += 1
        if held { await withCheckedContinuation { waiters.append($0) } }
        return image
    }

    func release() {
        held = false
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
