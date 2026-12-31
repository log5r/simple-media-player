import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoFormatLoadingTests {
    enum Action: CaseIterable { case pause, stop, clear, switchMovie, retry }

    @Test(arguments: Action.allCases)
    func heldDetailsDoNotBlockPlaybackAndStayWithTheirLoad(_ action: Action) async throws {
        let url = try videoURL()
        let gate = HeldVideoDetails()
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer(), formatLoader: gate.loader)
        let movie = MediaItem(title: "A", duration: 0, isVideo: true, bookmarkData: Data(), fileName: "a.mp4")
        let other = MediaItem(title: "B", duration: 0, isVideo: true, bookmarkData: Data(), fileName: "b.mp4")
        let queue = [movie, other]
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [movie.id: url, other.id: url]),
            audioEngine: FakeAudioEngine(), videoService: service, startsClock: false
        )
        defer {
            gate.release()
            player.clearCurrentItem()
        }

        player.play(item: movie, in: queue)
        try await waitUntil { gate.isHeld && player.isPlaying && service.currentTime > 0 }
        #expect(player.duration > 0)
        #expect(player.formatInfo == .empty)

        switch action {
        case .pause: player.pause()
        case .stop: player.stop()
        case .clear: player.clearCurrentItem()
        case .switchMovie: player.play(item: other, in: queue)
        case .retry:
            let item = try #require(service.player.currentItem)
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            try await waitUntil { player.errorMessage != nil }
            player.errorMessage = nil
            player.resume()
        }

        if action == .retry || action == .switchMovie {
            try await waitUntil { player.isPlaying && player.formatInfo == gate.newInfo }
        }
        gate.release()
        try await waitUntil { gate.firstDelivered }
        #expect(player.errorMessage == nil)
        #expect(player.isPaused == (action == .pause))
        #expect(player.isPlaying == (action == .retry || action == .switchMovie))
        switch action {
        case .pause: #expect(player.formatInfo == gate.oldInfo)
        case .stop, .clear: #expect(player.formatInfo == .empty)
        case .switchMovie, .retry: #expect(player.formatInfo == gate.newInfo)
        }
    }

    @Test func pausingDuringSeeksReportsTheLatestRequestedPosition() async throws {
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        defer { service.close() }
        await service.load(url: try videoURL())
        service.play()
        service.seek(to: 1)
        service.seek(to: 2)
        service.pause()
        #expect(service.currentTime == 2)
        try await waitUntil { abs(service.player.currentTime().seconds - 2) < 0.05 }
        #expect(abs(service.currentTime - 2) < 0.05)
        service.stop()
        #expect(service.currentTime == 0)
    }

    @Test func silentVideoPublishesCumulativeDetailsWithoutAudio() async throws {
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        defer { service.close() }
        var updates: [MediaFormatInfo] = []
        service.onFormatLoaded = { updates.append($0) }
        await service.load(url: try videoURL())
        try await waitUntil { updates.count == 2 }
        let first = try #require(updates.first)
        let last = try #require(updates.last)
        #expect(first.ledRows.count == 1)
        let row = try #require(first.ledRows.first)
        #expect(last.ledRows.contains(row))
        let fps = try #require(last.videoFrameRateFps)
        #expect(abs(fps - 30) < 0.001)
        #expect(last.totalBitrateKbps != nil)
        #expect(last.bitrateKbps == nil && last.sampleRateHz == nil)
    }

    @Test func unavailableDetailsDoNotFailTheCurrentMovie() async throws {
        let finished = DispatchSemaphore(value: 0)
        let loader = VideoFormatLoader { asset, duration, publish in
            #expect(!Self.onMainThread())
            let missing = AVURLAsset(url: asset.url.appendingPathExtension("missing"))
            await VideoFormatLoader.asset.read(missing, duration, publish)
            finished.signal()
        }
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer(), formatLoader: loader)
        defer { service.close() }
        service.onError = { Issue.record("Unexpected playback failure: \($0)") }
        service.onFormatLoaded = { _ in Issue.record("Unexpected details for missing file") }
        await service.load(url: try videoURL())
        service.play()
        try #require(await finished.waitAsync(timeout: .now() + 5) == .success)
        try await waitUntil { service.currentTime > 0 }
    }

    nonisolated private static func onMainThread() -> Bool { Thread.isMainThread }

    private func videoURL() throws -> URL {
        try #require(Bundle.allBundles.compactMap {
            $0.url(forResource: "fragmented-video", withExtension: "mp4")
        }.first)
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
private final class HeldVideoDetails {
    let oldInfo = MediaFormatInfo(videoFrameRateFps: 24)
    let newInfo = MediaFormatInfo(videoFrameRateFps: 30)
    private var waiter: CheckedContinuation<Void, Never>?
    var isHeld: Bool { waiter != nil }
    private(set) var firstDelivered = false

    var loader: VideoFormatLoader {
        VideoFormatLoader { [self] _, _, publish in
            await read(publish: publish)
        }
    }

    private func read(publish: VideoFormatLoader.Publish) async {
        if isHeld {
            publish(newInfo)
        } else {
            // The previous task deliberately ignores cancellation and reports after the new load.
            await withCheckedContinuation { waiter = $0 }
            publish(oldInfo)
            firstDelivered = true
        }
    }

    func release() {
        waiter?.resume()
        waiter = nil
    }
}
