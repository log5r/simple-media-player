import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoSampleTimerTests {
    @Test func drainsOnlyDuringActiveVisibleForegroundPlayback() async throws {
        let queue = DispatchQueue(label: "VideoSampleTimerTests")
        let analyzer = SpectrumAnalyzer(queue: queue)
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [:]), analyzer: analyzer,
            audioEngine: FakeAudioEngine(), videoService: FakeVideoService(), startsClock: false
        )
        let tap = try TimerTap()
        tap.ring.start(analyzer: analyzer)
        defer { tap.ring.stop() }
        let id = UUID()
        player.addVisualizationConsumer(id)
        player.isPlaying = true
        try await tap.expectStopped(on: queue) // Prepared, but not yet playing.
        tap.state.setActive(true)
        try await tap.expectRunning()

        tap.state.setActive(false) // A pending seek keeps the analyzer active.
        try await tap.expectStopped(on: queue)
        tap.state.setActive(true)
        try await tap.expectRunning()
        player.isPlaying = false
        try await tap.expectStopped(on: queue)
        player.isPlaying = true
        try await tap.expectRunning()

        player.removeVisualizationConsumer(id)
        try await tap.expectStopped(on: queue)
        player.setInBackground(true)
        player.addVisualizationConsumer(id)
        try await tap.expectStopped(on: queue)
        player.setInBackground(false)
        try await tap.expectRunning()
        tap.ring.stop()
        try await tap.expectStopped(on: queue)
    }

    @Test func oldTapDoesNotRestartOrUnregisterNewTapAfterReplacement() async throws {
        let queue = DispatchQueue(label: "VideoSampleTimerTests")
        let analyzer = SpectrumAnalyzer(queue: queue)
        let first = try TimerTap()
        let second = try TimerTap()
        defer { first.ring.stop(); second.ring.stop() }
        analyzer.setPlaybackActive(true, currentTime: 0)
        first.state.setActive(true)
        first.ring.start(analyzer: analyzer)
        try await first.expectRunning()

        first.state.setActive(false)
        second.state.setActive(true)
        second.ring.start(analyzer: analyzer)
        for _ in 0..<20 {
            analyzer.setAnalysisEnabled(false)
            second.state.setActive(false)
            analyzer.setAnalysisEnabled(true)
            second.state.setActive(true)
        }
        try await first.expectStopped(on: queue)
        first.ring.stop() // AVPlayer can unprepare the previous tap late.
        try await second.expectRunning()
        second.state.setActive(false)
        try await second.expectStopped(on: queue)
    }

    @Test(arguments: VisualizerResponseMode.allCases)
    func timerDrainsOnlyNewGenerationAtSelectedRate(mode: VisualizerResponseMode) async throws {
        let analyzer = SpectrumAnalyzer()
        let tap = try TimerTap()
        let epoch = tap.state.setActive(true)
        analyzer.setResponseMode(mode)
        analyzer.setPlaybackActive(true, currentTime: 0)
        let stale = analyzer.realtimeAnalysisGeneration
        analyzer.setAnalysisEnabled(false)
        var frames: [AudioFrameData] = []
        analyzer.onFrame = { frames.append($0) }
        analyzer.setAnalysisEnabled(true)

        // A callback started before hiding the view can finish after it reappears.
        try tap.submit(epoch: epoch, generation: stale, time: 1, level: 0.5)
        let generation = analyzer.realtimeAnalysisGeneration
        let count = Int(mode.framesPerSecond / 10)
        try tap.submit(epoch: epoch, generation: generation, time: 20, level: 0)
        tap.ring.start(analyzer: analyzer)
        defer { tap.ring.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while frames.filter({ $0.currentTime >= 20 }).count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(frames.allSatisfy { $0.isSilent })
        let times = frames.map(\.currentTime).filter { $0 >= 20 }.sorted()
        #expect(times.count == count)
        for (index, time) in times.enumerated() {
            #expect(abs(time - 20 - Double(index) / mode.framesPerSecond) < 0.000_001)
        }
    }
}

private final class TimerTap: Sendable {
    let ring: VideoAudioSampleRing
    let state = VideoAudioTapState()
    private let drainCount: @Sendable () -> Int

    init() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let drains = Atomic<Int>(0)
        drainCount = { drains.load(ordering: .relaxed) }
        ring = VideoAudioSampleRing(maxFrames: 4_800, format: format, state: state) {
            drains.wrappingAdd(1, ordering: .relaxed)
        }
    }

    func expectStopped(on queue: DispatchQueue) async throws {
        // Let outstanding work finish before checking that periodic reads stay stopped.
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        let before = drainCount()
        try await Task.sleep(for: .milliseconds(100))
        #expect(drainCount() == before)
    }

    func expectRunning() async throws {
        let before = drainCount()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while drainCount() - before < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(drainCount() - before >= 2)
    }

    func submit(epoch: UInt64, generation: Int, time: TimeInterval, level: Float) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<2 { buffer.floatChannelData![channel].update(repeating: level, count: 4_800) }
        try #require(ring.enqueue(
            buffer.mutableAudioBufferList, frameCount: 4_800,
            stamp: .init(time: time, analysisGeneration: generation, sourceEpoch: epoch, startsStream: false)
        ))
    }
}
