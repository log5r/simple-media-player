import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoPlaybackClockTests {
    enum Interruption: CaseIterable { case pause, resume, seek, stop, clear, audio, video, reload }

    @Test(arguments: [false, true])
    func failedVideoCanBeRetriedWithoutAdvancingTheQueue(duringPlayback: Bool) async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let movie = MediaItem(title: "Movie", duration: 5, isVideo: true, bookmarkData: Data(), fileName: "movie")
        let next = MediaItem(title: "Next", duration: 5, isVideo: false, bookmarkData: Data(), fileName: "next")
        let resolver = FakeMediaURLResolver(urlsByID: [
            movie.id: duringPlayback ? url : url.appendingPathExtension("missing"), next.id: url
        ])
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        let player = PlayerViewModel(
            libraryService: resolver, audioEngine: FakeAudioEngine(), videoService: service, startsClock: false
        )
        defer { player.clearCurrentItem() }
        player.setVolume(0)
        player.play(item: movie, in: [movie, next])
        let start = player.pendingPlaybackStart
        if duringPlayback {
            await start?.value
            try await waitUntil { service.currentTime > 0 }
            let item = try #require(service.player.currentItem)
            NotificationCenter.default.post(
                name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: CocoaError(.fileReadCorruptFile)]
            )
        }
        try await waitUntil { player.errorMessage != nil }
        await start?.value
        #expect(!player.isPlaying && !player.isPaused && player.canResume)
        #expect(player.currentItem?.id == movie.id)
        #expect(player.canSkipToNext)
        #expect(service.player.currentItem == nil)
        if duringPlayback {
            #expect(player.errorMessage == CocoaError(.fileReadCorruptFile).localizedDescription)
        }

        resolver.urlsByID[movie.id] = url
        player.errorMessage = nil
        player.seek(to: 1)
        player.synchronizePlaybackClock()
        player.togglePlayPause()
        await player.pendingPlaybackStart?.value
        #expect(player.currentTime == 1)
        try await waitUntil { service.currentTime > 1.05 }
        #expect(player.isPlaying)
        #expect(player.currentItem?.id == movie.id)
        #expect(player.errorMessage == nil)
    }

    @Test(arguments: Interruption.allCases, [false, true])
    func delayedEndCannotChangePlaybackAfterAnInterveningAction(_ action: Interruption, failed: Bool) async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let notifications = HeldFinishNotifications()
        let service = VideoPlayerService(
            analyzer: SpectrumAnalyzer(), deliverFinishNotification: { notifications.enqueue($0) }
        )
        defer { service.close() }
        let movie = MediaItem(title: "Movie", duration: 5, isVideo: true, bookmarkData: Data(), fileName: "movie")
        let next = MediaItem(
            title: "Next", duration: 5, isVideo: action == .video, bookmarkData: Data(), fileName: "next"
        )
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [movie.id: url, next.id: url]),
            audioEngine: FakeAudioEngine(), videoService: service, startsClock: false
        )
        player.setVolume(0)
        let queue = [movie, next]
        await player.playAndWait(item: movie, in: queue)
        try #require(player.isPlaying)
        let item = try #require(service.player.currentItem)
        let name = failed ? AVPlayerItem.failedToPlayToEndTimeNotification : AVPlayerItem.didPlayToEndTimeNotification
        NotificationCenter.default.post(name: name, object: item)
        try #require(notifications.pendingCount == 1)

        switch action {
        case .pause: player.pause()
        case .resume: player.pause(); player.resume()
        case .seek: player.seek(to: 1)
        case .stop: player.stop()
        case .clear: player.clearCurrentItem()
        case .audio, .video: player.play(item: next, in: queue)
        case .reload: player.play(item: movie, in: queue)
        }
        await player.pendingPlaybackStart?.value
        let generation = player.playbackGeneration
        let currentID = player.currentItem?.id
        let playing = player.isPlaying
        notifications.deliverNext()
        #expect(player.playbackGeneration == generation)
        #expect(player.currentItem?.id == currentID)
        #expect(player.isPlaying == playing)
        #expect(player.errorMessage == nil)
        #expect(player.isPaused == (action == .pause))
        if action == .resume || action == .seek {
            NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            try #require(notifications.pendingCount == 1)
            notifications.deliverNext()
            #expect(player.currentItem?.id == next.id)
            await player.pendingPlaybackStart?.value
            #expect(player.isPlaying)
        }
    }

    @Test func seekingBackBeforeDeliveryOfANaturalEndContinuesPlaying() async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let notifications = HeldFinishNotifications()
        let service = VideoPlayerService(
            analyzer: SpectrumAnalyzer(), deliverFinishNotification: { notifications.enqueue($0) }
        )
        defer { service.close() }
        var finishes = 0
        service.onFinished = { finishes += 1 }
        service.setVolume(0)
        await service.load(url: url)
        service.seek(to: service.duration - 0.3)
        service.play()
        try #require(await notifications.enqueued.waitAsync(timeout: .now() + 5) == .success)

        service.seek(to: service.duration - 0.5)
        notifications.deliverNext()
        #expect(finishes == 0)
        try #require(await notifications.enqueued.waitAsync(timeout: .now() + 5) == .success)
        notifications.deliverNext()
        #expect(finishes == 1)
    }

    @Test func repeatedEndForOnePlaybackIsDeliveredOnlyOnce() async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let notifications = HeldFinishNotifications()
        let service = VideoPlayerService(
            analyzer: SpectrumAnalyzer(), deliverFinishNotification: { notifications.enqueue($0) }
        )
        defer { service.close() }
        var finishes = 0
        service.onFinished = { finishes += 1 }
        service.setVolume(0)
        await service.load(url: url)
        service.play()
        let item = try #require(service.player.currentItem)
        for _ in 0..<2 {
            NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        }
        try #require(notifications.pendingCount == 2)
        notifications.deliverNext()
        notifications.deliverNext()
        #expect(finishes == 1)
    }

    @Test func unloadedPlayerHasZeroTime() {
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        #expect(service.currentTime == 0)
    }

    @Test func nativePlayerClockAdvancesBetweenHalfSecondBoundaries() async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        service.setVolume(0)
        await service.load(url: url)
        defer { service.close() }
        service.play()
        // Allow AVPlayer to prepare its timebase before measuring its clock.
        for _ in 0..<100 {
            if service.player.currentTime().seconds > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(service.player.currentTime().seconds > 0)
        var positions = Set<Int>()
        for _ in 0..<8 {
            let nativeTime = service.player.currentTime().seconds
            #expect(abs(service.currentTime - nativeTime) < 0.03)
            positions.insert(Int(service.currentTime * 100))
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(positions.count >= 3)
        service.pause()
        // AVPlayer's requested rate can reach zero before the item timebase stops.
        let timebase = try #require(service.player.currentItem?.timebase)
        try await waitUntil { CMTimebaseGetEffectiveRate(timebase) == 0 }
        let pausedTime = service.currentTime
        try await Task.sleep(for: .milliseconds(80))
        #expect(abs(service.currentTime - pausedTime) < 0.03)
    }

    @Test func nativeTapProducesMetersAndRejectsSamplesAfterTransportChanges() async throws {
        let url = try await makeSilentAudio(withTone: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let analyzer = SpectrumAnalyzer()
        var frames: [AudioFrameData] = []
        analyzer.onFrame = { frames.append($0) }
        let service = VideoPlayerService(analyzer: analyzer)
        service.setVolume(0)
        await service.load(url: url)
        defer { service.close() }
        analyzer.setPlaybackActive(true, currentTime: 0)
        service.play()
        try await waitUntil { frames.contains { $0.isPlaying && !$0.isSilent } }
        #expect(frames.last?.rmsL == frames.last?.rmsR) // Mono feeds both meter channels.

        service.pause()
        analyzer.setPlaybackActive(false, currentTime: service.currentTime)
        let pausedAt = frames.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(frames.dropFirst(pausedAt).allSatisfy { !$0.isPlaying })

        service.play()
        analyzer.setPlaybackActive(true, currentTime: service.currentTime)
        let resumedAt = frames.count
        try await waitUntil { frames.dropFirst(resumedAt).contains { $0.isPlaying } }
        service.seek(to: 1)
        service.pause()
        service.play() // Resume while the first seek completion is still pending.
        service.seek(to: 2) // The superseded completion must not reactivate stale samples.
        analyzer.setPlaybackActive(true, currentTime: 2)
        let soughtAt = frames.count
        try await waitUntil { frames.dropFirst(soughtAt).contains { $0.isPlaying && $0.currentTime >= 2 } }
        let soughtTimes = frames.dropFirst(soughtAt).map(\.currentTime)
        #expect(soughtTimes.allSatisfy { $0 >= 2 }, "Post-seek frames \(soughtTimes)")

        service.stop()
        analyzer.setPlaybackActive(false, currentTime: 0)
        let stoppedAt = frames.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(frames.dropFirst(stoppedAt).allSatisfy { !$0.isPlaying })
        service.close()
        analyzer.setPlaybackActive(true, currentTime: 100)
        let closedAt = frames.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(frames.count == closedAt)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    private func makeSilentAudio(withTone: Bool = false) async throws -> URL {
        try await Task.detached {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("video-clock-\(UUID().uuidString).wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
            buffer.frameLength = buffer.frameCapacity
            for frame in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][frame] = withTone
                    ? Float(sin(Double(frame) * 2 * .pi * 440 / 48_000)) * 0.4 : 0
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            for _ in 0..<5 { try file.write(from: buffer) }
            return url
        }.value
    }
}

extension VideoPlaybackClockTests {
    @Test func hiddenVisualizationAllowsPlaybackAndEqualizerChanges() async throws {
        let url = try await makeSilentAudio(withTone: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let analyzer = SpectrumAnalyzer()
        var frames: [AudioFrameData] = []
        analyzer.onFrame = { frames.append($0) }
        let service = VideoPlayerService(analyzer: analyzer)
        defer { service.close() }
        service.setVolume(0)
        await service.load(url: url)
        analyzer.setPlaybackActive(true, currentTime: 0)
        service.play()
        try await waitUntil { frames.contains { !$0.isSilent } && service.currentTime > 0 }

        analyzer.setAnalysisEnabled(false)
        frames.removeAll()
        let hiddenAt = service.currentTime
        service.setEqualizer(EqualizerSettings(
            isEnabled: true, preampDecibels: -12, bandGains: Array(repeating: 0, count: EqualizerSettings.bandCount)
        ))
        try await waitUntil { service.currentTime > hiddenAt + 0.15 }
        #expect(frames.isEmpty)

        // Check the post-EQ tap while keeping the device output muted.
        analyzer.setAnalysisEnabled(true)
        try await waitUntil { frames.contains { !$0.isSilent } }
        let attenuated = try #require(frames.last?.rmsL)
        service.setEqualizer(.flat)
        try await waitUntil { frames.contains { $0.rmsL > attenuated + 0.1 } }
    }

    enum EndCheckpoint: CaseIterable { case pause, stop, next, seek }

    @Test(arguments: EndCheckpoint.allCases, [false, true])
    func checkpointWhileEndDeliveryIsHeld(_ action: EndCheckpoint, failed: Bool) async throws {
        let url = try await makeSilentAudio()
        defer { try? FileManager.default.removeItem(at: url) }
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = MediaItem(title: "Movie", duration: 5, isVideo: true, bookmarkData: Data(), fileName: "movie")
        let next = MediaItem(title: "Next", duration: 5, isVideo: false, bookmarkData: Data(), fileName: "next")
        storage.context.insert(movie)
        defer { VideoResumePosition.remove(for: movie.id) }
        let notifications = HeldFinishNotifications()
        let service = VideoPlayerService(
            analyzer: SpectrumAnalyzer(), deliverFinishNotification: { notifications.enqueue($0) }
        )
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [movie.id: url, next.id: url]),
            audioEngine: FakeAudioEngine(), videoService: service, startsClock: false
        )
        defer { player.clearCurrentItem() }
        player.setVolume(0)
        await player.playAndWait(item: movie, in: [movie, next])
        player.currentTime = 4.98
        player.saveVideoPosition()
        try #require(VideoResumePosition.seconds(for: movie.id) == 4.98)
        let item = try #require(service.player.currentItem)
        let name = failed ? AVPlayerItem.failedToPlayToEndTimeNotification : AVPlayerItem.didPlayToEndTimeNotification
        NotificationCenter.default.post(name: name, object: item)
        try #require(notifications.pendingCount == 1)
        switch action {
        case .pause: player.pause()
        case .stop: player.stop()
        case .next: player.next()
        case .seek:
            player.seek(to: 1)
            player.pause()
        }
        notifications.deliverNext()
        await player.pendingPlaybackStart?.value
        let expected = action == .seek ? 1.0 : (failed ? 4.98 : 0)
        #expect(VideoResumePosition.seconds(for: movie.id) == expected)
        #expect(player.isPlaying == (action == .next))
    }
}
