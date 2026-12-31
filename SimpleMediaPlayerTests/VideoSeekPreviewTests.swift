import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoSeekPreviewTests {
    @Test func rapidReversalKeepsOnlyLatestImageAndSeeksOnceOnRelease() async throws {
        let gate = HeldFrames()
        defer { gate.cancelAll() }
        let (model, drag) = try await makeDrag(loader: gate.loader)
        let video = try #require(model.videoService as? FakeVideoService)
        drag.begin(model)
        drag.update(0, player: model)
        let first = try #require(drag.request)
        try await gate.wait(for: 0)
        drag.update(2, player: model)
        try await gate.wait(for: 2)
        for value in [0.5, 1.25, 1.5, 1.75, 1] { drag.update(value, player: model) }
        drag.update(1.01, player: model)
        gate.complete(2)
        try await gate.wait(for: 1)
        gate.complete(1)
        await drag.request?.value
        let latest = try #require(drag.image)
        gate.complete(0)
        await first.value
        #expect(drag.image === latest)
        #expect(gate.requests == [0, 2, 1])
        #expect(gate.peak == 2)
        #expect(video.seekTimes.isEmpty && model.currentTime == 0)
        drag.finish(model)
        drag.finish(model)
        #expect(video.seekTimes == [1.01])
        #expect(drag.image == nil && drag.value == nil)
    }

    enum Invalidation: CaseIterable { case replacement, reload, deletion, disappear }

    @Test(arguments: Invalidation.allCases)
    func outstandingFrameCannotAppearOrSeekAfterInvalidation(_ action: Invalidation) async throws {
        let gate = HeldFrames()
        defer { gate.cancelAll() }
        let (model, drag) = try await makeDrag(loader: gate.loader)
        let video = try #require(model.videoService as? FakeVideoService)
        let movie = try #require(model.currentItem)
        drag.begin(model)
        drag.update(1, player: model)
        let held = try #require(drag.request)
        try await gate.wait(for: 1)
        switch action {
        case .replacement:
            let next = MediaItem(title: "Next", duration: 1, isVideo: true, bookmarkData: Data(), fileName: "next")
            model.play(item: next, in: [next])
        case .reload: model.play(item: movie, in: [movie])
        case .deletion: model.removeDeletedItems([movie.id])
        case .disappear: drag.cancel()
        }
        if action != .disappear { drag.update(0.5, player: model) }
        gate.complete(1)
        await held.value
        #expect(drag.image == nil)
        drag.finish(model)
        #expect(video.seekTimes.isEmpty)
    }

    @Test func failureLeavesTimeAndKeyboardSeekingAvailable() async throws {
        let (model, drag) = try await makeDrag(loader: VideoSeekPreviewLoader { _, _ in nil })
        let video = try #require(model.videoService as? FakeVideoService)
        drag.begin(model)
        drag.update(2, player: model)
        await drag.request?.value
        #expect(drag.image == nil && drag.value == 2 && video.seekTimes.isEmpty)
        drag.finish(model)
        drag.update(1, player: model)
        #expect(video.seekTimes == [2, 1])
    }

    @Test func realFramesAtStartAndEndUseTheCacheWithinItsBudget() async throws {
        let loader = VideoSeekPreviewLoader(byteLimit: 8_192)
        let (model, drag) = try await makeDrag(loader: loader)
        let video = try #require(model.videoService as? FakeVideoService)
        for time in [0.0, 2.5] {
            drag.begin(model)
            let start = ContinuousClock.now
            drag.update(time, player: model)
            await drag.request?.value
            let cold = start.duration(to: .now)
            let frame = try #require(drag.image)
            drag.cancel()
            drag.begin(model)
            let repeatStart = ContinuousClock.now
            drag.update(time, player: model)
            await drag.request?.value
            let hit = repeatStart.duration(to: .now)
            #expect(drag.image === frame)
            #expect(frame.width == 32 && frame.height == 32)
            #expect(await loader.cachedByteCount <= 8_192)
            print("Seek \(time) s to observed image, cold \(cold), cached \(hit)")
            drag.cancel()
        }
        #expect(video.seekTimes.isEmpty)
        #expect(VideoSeekPreviewLoader.tick(for: 2.5, duration: 2.5) == 49)
        #expect(VideoSeekPreviewLoader.tick(for: .infinity, duration: 2.5) == nil)
        #expect(VideoSeekPreviewLoader.tick(for: 1, duration: .nan) == nil)
    }

    @Test func replacingTheFileDuringDecodeBypassesCache() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        let gate = HeldFrames()
        let loader = gate.loader
        defer { gate.cancelAll() }
        let held = Task { await loader.image(url: url, tick: 20) }
        try await gate.wait(for: 1)
        try Data([2, 3]).write(to: url, options: .atomic)
        gate.complete(1)
        #expect(await held.value == nil)
        #expect(await loader.cachedByteCount == 0)
    }

    private func makeDrag(loader: VideoSeekPreviewLoader) async throws
        -> (PlayerViewModel, PlaybackSeekDrag) {
        let url = try #require(Bundle.allBundles.compactMap {
            $0.url(forResource: "fragmented-video", withExtension: "mp4")
        }.first)
        let movie = MediaItem(title: "Test", duration: 2.5, isVideo: true, bookmarkData: Data(), fileName: "movie")
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        await fixture.player.playAndWait(item: movie, in: [movie])
        fixture.video.player.replaceCurrentItem(with: AVPlayerItem(url: url))
        return (fixture.player, PlaybackSeekDrag(loader: loader))
    }
}

@MainActor
private final class HeldFrames {
    private var waiters: [Double: CheckedContinuation<CGImage?, Never>] = [:]
    private(set) var requests: [Double] = []
    private(set) var peak = 0

    var loader: VideoSeekPreviewLoader {
        VideoSeekPreviewLoader { [self] _, time in await generate(time.seconds) }
    }

    private func generate(_ seconds: Double) async -> CGImage? {
        requests.append(seconds)
        return await withCheckedContinuation { continuation in
            waiters[seconds] = continuation
            peak = max(peak, waiters.count)
        }
    }

    func wait(for seconds: Double) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while waiters[seconds] == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(waiters[seconds] != nil)
    }

    func complete(_ seconds: Double) {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        waiters.removeValue(forKey: seconds)?.resume(returning: context?.makeImage())
    }

    func cancelAll() {
        for continuation in waiters.values { continuation.resume(returning: nil) }
        waiters.removeAll()
    }
}
