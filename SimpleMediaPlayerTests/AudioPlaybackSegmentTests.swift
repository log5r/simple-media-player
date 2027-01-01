import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
@Suite(.serialized)
struct AudioPlaybackSegmentTests {
    private let limit = AVAudioFramePosition(AVAudioFrameCount.max)

    @Test func noSegmentAtOrBeyondTheEnd() {
        for start: AVAudioFramePosition in [0, 1] {
            var segments = AudioPlaybackSegments(nextFrame: start, length: 0, maximumFrameCount: .max)
            #expect(segments.next() == nil)
        }
    }

    @Test(arguments: [PlaybackQueue.RepeatMode.one, .all])
    func emptyAudioFailsPreparationInsteadOfRepeating(_ mode: PlaybackQueue.RepeatMode) async throws {
        let source = try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: [0])
        defer { source.remove() }
        try extendSilentCAF(source.url, to: 0)
        // Hold any erroneous finish so a regression cannot spin through the same queue entry.
        let notifications = HeldFinishNotifications()
        let analyzer = SpectrumAnalyzer()
        let engine = AudioEngineService(
            analyzer: analyzer, deliverFinishNotification: { notifications.enqueue($0) }
        )
        let item = MediaItem(
            title: "Empty", duration: 30, isVideo: false, bookmarkData: Data(), fileName: source.url.lastPathComponent
        )
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [item.id: source.url]), analyzer: analyzer,
            audioEngine: engine, videoService: FakeVideoService(), startsClock: false
        )
        defer { player.clearCurrentItem() }
        player.playbackQueue.repeatMode = mode
        player.play(item: item, in: [item])
        try await waitUntil { player.errorMessage != nil || notifications.pendingCount > 0 }
        #expect(notifications.pendingCount == 0)
        #expect(player.errorMessage == CocoaError(.fileReadCorruptFile).localizedDescription)
        #expect(player.needsReload && player.canResume)
        #expect(player.currentItem === item)
    }

    @Test func exactLimitNeedsNoExtraSegment() {
        var segments = AudioPlaybackSegments(nextFrame: 42, length: 42 + limit, maximumFrameCount: .max)
        #expect(segments.next() == .init(startFrame: 42, frameCount: .max, isLast: true))
        #expect(segments.next() == nil)
    }

    @Test func oneFrameOverTheLimitPreservesTheTailEvenAtTheLargestPosition() {
        for end in [limit + 1, AVAudioFramePosition.max] {
            let start = end - limit - 1
            var segments = AudioPlaybackSegments(nextFrame: start, length: end, maximumFrameCount: .max)
            #expect(segments.next() == .init(startFrame: start, frameCount: .max, isLast: false))
            #expect(segments.next() == .init(startFrame: end - 1, frameCount: 1, isLast: true))
            #expect(segments.next() == nil)
        }
    }

    @Test func loopSpanningMoreThanUInt32FramesWrapsWithoutBufferingTheEntireRange() throws {
        let source = try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: [0])
        defer { source.remove() }
        let start = limit + 100
        let end = start + limit + 1
        try extendSilentCAF(source.url, to: end)
        let file = try AVAudioFile(forReading: source.url)
        let reader = try AudioLoopReader(file: file, frames: start..<end, startingAt: end - 100,
                                         format: file.processingFormat)
        let buffer = try reader.nextBuffer()
        #expect(buffer.frameLength == 12_000)
        #expect(file.framePosition >= start + 11_900)
        #expect(file.framePosition < start + 24_000)
    }

    @Test func playerRefillsTheQueueAndFinishesOnlyAfterTheLastSegment() async throws {
        // Exercise real callbacks for four half-second segments and a shorter tail.
        let source = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0, count: 108_000)
        )
        defer { source.remove() }
        let service = AudioEngineService(analyzer: SpectrumAnalyzer(), maximumSegmentFrameCount: 24_000)
        defer { service.suspend() }
        var finishes = 0
        service.onFinished = { finishes += 1 }
        service.load(url: source.url)
        try await waitUntil { service.duration > 0 }
        let start = ContinuousClock.now
        service.play()
        try await waitUntil { finishes > 0 }
        #expect(start.duration(to: .now) >= .seconds(2))
        #expect(service.currentTime == 2.25)
        #expect(finishes == 1)
    }

    @Test func longFileSchedulesAheadAndIgnoresOldCompletionsAfterSeekAndStop() async throws {
        let source = try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: [0])
        defer { source.remove() }
        let length = 3 * limit + 48_000
        try extendSilentCAF(source.url, to: length)
        let service = AudioEngineService(analyzer: SpectrumAnalyzer(), waitForFadeStep: { _ in })
        defer { service.suspend() }
        var finishes = 0
        service.onFinished = { finishes += 1 }
        service.load(url: source.url)
        try await waitUntil { service.duration > 0 }
        try #require(service.duration == Double(length) / 48_000)
        service.play()
        try #require(await service.isEngineRunning)
        let first = service.controlQueue.sync { service.scheduleGeneration }
        #expect(service.controlQueue.sync { service.playbackSegments?.nextFrame } == 2 * limit)

        service.seek(to: 1, autoPlay: true)
        try #require(await service.isEngineRunning)
        let second = service.controlQueue.sync { service.scheduleGeneration }
        replayCallbacks(on: service, generation: first, length: length)
        #expect(service.controlQueue.sync { service.playbackSegments?.nextFrame } == 48_000 + 2 * limit)
        #expect(service.currentTime >= 1 && service.currentTime < service.duration)

        service.stop(reset: true)
        _ = await service.isEngineRunning
        replayCallbacks(on: service, generation: second, length: length)
        #expect(service.controlQueue.sync { service.playbackSegments == nil })
        #expect(service.currentTime == 0)
        #expect(finishes == 0)

        service.seek(to: .greatestFiniteMagnitude, autoPlay: false)
        _ = await service.isEngineRunning
        #expect(service.currentTime == service.duration)

        // The seek target itself exceeds UInt32.max. Only the last half second remains.
        service.seek(to: service.duration - 0.5, autoPlay: true)
        try await waitUntil { finishes > 0 }
        #expect(service.currentTime == service.duration)
        #expect(finishes == 1)
    }

    private func replayCallbacks(on service: AudioEngineService, generation: Int, length: AVAudioFramePosition) {
        service.controlQueue.sync {
            service.segmentCompleted(.init(startFrame: 0, frameCount: .max, isLast: false), generation: generation)
            service.segmentCompleted(.init(startFrame: length - 1, frameCount: 1, isLast: true), generation: generation)
        }
    }

    /// Keep the generated mono Float32 CAF header and make its last chunk sparse.
    private func extendSilentCAF(_ url: URL, to frames: AVAudioFramePosition) throws {
        let data = try Data(contentsOf: url)
        let sizeOffset = try #require(data.range(of: Data("data".utf8), options: .backwards)).upperBound
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(sizeOffset))
        // The chunk includes a four-byte edit count before the PCM samples.
        try handle.write(contentsOf: bigEndian(4 + Int(frames) * 4, byteCount: 8))
        try handle.truncate(atOffset: UInt64(sizeOffset + 12) + UInt64(frames) * 4)
        #expect(try AVAudioFile(forReading: url).length == frames)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}
