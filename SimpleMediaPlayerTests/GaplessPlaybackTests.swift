import AVFoundation
import Foundation
import os
import Testing
@testable import SimpleMediaPlayer

@MainActor
@Suite(.serialized)
struct GaplessPlaybackTests {
    @Test(arguments: [0, 713])
    func splitPCMMatchesUnsplitIncludingRecordedSilence(silence: Int) async throws {
        let cut = 24_137
        var samples = (0..<48_000).map { Float(($0 * 71) % 997 - 498) / 1024 }
        let start = cut - silence / 2
        for index in start..<(start + silence) { samples[index] = 0 }
        let whole = try source(samples)
        defer { whole.remove() }
        let first = try source(Array(samples[..<cut]))
        defer { first.remove() }
        let second = try source(Array(samples[cut...]))
        defer { second.remove() }
        let reference = try await render(whole.url)
        let joined = try await render(first.url, next: second.url)
        #expect(reference.count == 2)
        let exactSource = reference.first == samples
        let exactJoin = joined == reference
        #expect(exactSource)
        #expect(exactJoin)
    }

    @Test func aacPacketTableExcludesEncoderDelayAndPadding() async throws {
        // 17 AAC packets × 1024, with 1024 priming and 949 remainder frames.
        let url = try InPlaceFixture.resource("untagged-aac", "m4a")
        let file = try AVAudioFile(forReading: url)
        let valid = 15_435
        try #require(file.length == valid)
        let reference = try await render(url, frames: valid)[0]
        let joined = try await render(url, next: url, frames: 2 * valid)[0]
        // AAC decoding can vary slightly between decoder instances.
        let differences = zip(joined, reference + reference).map { abs($0 - $1) }
        let maximum = differences.max() ?? 0
        #expect(reference.map(abs).max() ?? 0 > 0.01)
        #expect(maximum < 0.001)
    }

    private func source(_ samples: [Float], rate: Double = 48_000) throws -> PitchProcessingSource {
        try PitchProcessingSource(sampleRate: rate, channelCount: 2, samples: samples)
    }

    // Use the production segment scheduler, with a direct output for sample-exact comparison
    // before pitch, gain, reverb and the safety limiter. Render on the owning control queue.
    private func render(_ url: URL, next: URL? = nil, frames: Int = 48_000) async throws -> [[Float]] {
        let service = AudioEngineService(analyzer: SpectrumAnalyzer())
        let preload = next.map { AudioPreload(url: $0, normalize: false) }
        await preload?.task.value
        return try service.controlQueue.sync {
            let file = try AVAudioFile(forReading: url)
            let engine = service.engine
            let format = file.processingFormat
            engine.disconnectNodeOutput(service.playerNode)
            try engine.connectNode(service.playerNode, to: engine.mainMixerNode, format: format)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            try engine.start()
            defer {
                service.invalidateScheduledSegment()
                service.playerNode.stop()
                engine.stop()
            }
            service.audioFile = file
            service.sampleRate = format.sampleRate
            try service.schedule(file: file, from: 0)
            if let preload {
                try #require(preload.validateVersion())
                service.appendNext(preload) { _, _, _ in true }
                try #require(service.gapless != nil)
            }
            service.playerNode.prepare(withFrameCount: AVAudioFrameCount(frames))
            try service.playerNode.playAudio()
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            var result = [[Float]](repeating: [], count: Int(format.channelCount))
            while result[0].count < frames {
                let count = AVAudioFrameCount(min(512, frames - result[0].count))
                let status = try engine.renderOffline(count, to: buffer)
                try #require(status == .success && buffer.frameLength == count)
                let data = try #require(buffer.floatChannelData)
                for index in result.indices {
                    result[index].append(contentsOf: UnsafeBufferPointer(start: data[index], count: Int(count)))
                }
            }
            return result
        }
    }

    @Test func advancesOnceOnOutputThenPlaysTheEntireLastTrack() async throws {
        let first = try source(Array(repeating: 0, count: 48_000))
        defer { first.remove() }
        let next = try source(Array(repeating: 0, count: 36_000))
        defer { next.remove() }
        let fixture = fixture([first.url, next.url])
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        let start = ContinuousClock.now
        await player.playAndWait(item: tracks[0], in: tracks)
        let generation = player.playbackGeneration
        try await waitForReservation(engine)
        #expect(player.currentItem === tracks[0])
        #expect(player.playbackGeneration == generation)
        try await waitUntil { player.currentItem === tracks[1] }
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(950))
        #expect(player.isPlaying && player.queuePosition == 2)
        #expect(player.playbackGeneration == generation + 1)
        #expect(player.currentItem?.lyricsRaw == "Lyrics 1")
        #expect(player.duration == 0.75)
        #expect(player.formatInfo.sampleRateHz == 48_000)
        #expect(player.currentTime < 0.25)
        try await waitUntil { !player.isPlaying }
        #expect(start.duration(to: .now) >= .milliseconds(1_700))
        // Measure played-back notifications on the control queue, independent of main-actor load.
        let output = fixture.finishes.withLock { $0 }
        try #require(output.count == 2)
        #expect(output[1] - output[0] >= .milliseconds(600))
        #expect(player.playbackGeneration == generation + 2)
        #expect(player.currentItem === tracks[1] && player.currentTime == 0)
        #expect(engine.controlQueue.sync { engine.loadGeneration } == 1)
    }

    @Test func pauseSeekQueueEditAndStopInvalidateReservations() async throws {
        let file = try source(Array(repeating: 0, count: 96_000))
        defer { file.remove() }
        let fixture = fixture([file.url, file.url, file.url])
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: tracks[0], in: tracks)
        try await waitForReservation(engine)
        player.pause()
        #expect(engine.controlQueue.sync { engine.gapless == nil })
        player.resume()
        try await waitForReservation(engine)
        let generation = engine.controlQueue.sync { engine.scheduleGeneration }
        player.seek(to: 0.25)
        try await waitForReservation(engine)
        #expect(engine.controlQueue.sync { engine.scheduleGeneration } > generation)
        player.removeDeletedItems([tracks[1].id])
        try await waitForReservation(engine)
        #expect(player.nextAudio?.target.item === tracks[2])
        player.playbackQueue.removeUpcoming(player.playbackQueue.entries[1].id)
        #expect(engine.controlQueue.sync { engine.gapless == nil })
        player.enqueue(tracks[2], at: .next)
        try await waitForReservation(engine)
        player.stop()
        #expect(engine.controlQueue.sync { engine.gapless == nil })
        #expect(!player.isPlaying && player.currentItem === tracks[0])
    }

    @Test func threeOccurrencesUseOneLoadAndAdvanceTwice() async throws {
        let file = try source(Array(repeating: 0, count: 36_000))
        defer { file.remove() }
        let fixture = fixture([file.url, file.url])
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: tracks[0], in: tracks + [tracks[0]])
        let generation = player.playbackGeneration
        try await waitForReservation(engine)
        try await waitUntil { player.queuePosition == 2 }
        #expect(player.playbackGeneration == generation + 1)
        #expect(player.currentItem === tracks[1])
        try await waitForReservation(engine)
        try await waitUntil { player.queuePosition == 3 }
        #expect(player.playbackGeneration == generation + 2)
        #expect(player.currentItem === tracks[0])
        #expect(engine.controlQueue.sync { engine.loadGeneration } == 1)
        try await waitUntil { !player.isPlaying }
    }

    @Test func missingPreloadFallsBackOnlyAfterCurrentAudioDrains() async throws {
        let file = try source(Array(repeating: 0, count: 36_000))
        defer { file.remove() }
        let fixture = fixture([file.url, file.url])
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        // Hold the only speculative I/O slot. Foreground opens must still proceed.
        try await player.audioPreloadLimiter.acquire()
        defer { player.audioPreloadLimiter.release() }
        let start = ContinuousClock.now
        await player.playAndWait(item: tracks[0], in: tracks)
        try await waitUntil { player.currentItem === tracks[1] }
        #expect(start.duration(to: .now) >= .milliseconds(700))
        try await waitUntil { player.isPlaying && engine.hasStartedOutput }
        #expect(engine.controlQueue.sync { engine.loadGeneration } == 2)
    }

    @Test func delayedBoundaryCannotAdvanceAfterSeek() async throws {
        let file = try source(Array(repeating: 0, count: 36_000))
        defer { file.remove() }
        let held = HeldFinishNotifications()
        let fixture = fixture([file.url, file.url], held: held)
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: tracks[0], in: tracks)
        try await waitForReservation(engine)
        try await waitUntil { held.pendingCount > 0 }
        player.seek(to: 0.1)
        held.deliverNext()
        #expect(player.currentItem === tracks[0])
        #expect(player.queuePosition == 1)
        try await waitForReservation(engine)
    }

    @Test func differentSampleRateUsesOrdinaryLoadAfterTheTail() async throws {
        let first = try source(Array(repeating: 0, count: 36_000))
        defer { first.remove() }
        let second = try source(Array(repeating: 0, count: 44_100), rate: 44_100)
        defer { second.remove() }
        let fixture = fixture([first.url, second.url])
        let player = fixture.player
        let engine = fixture.engine
        let tracks = fixture.tracks
        defer { player.clearCurrentItem() }
        let start = ContinuousClock.now
        await player.playAndWait(item: tracks[0], in: tracks)
        try await waitUntil { player.currentItem === tracks[1] }
        #expect(start.duration(to: .now) >= .milliseconds(700))
        try await waitUntil { player.formatInfo.sampleRateHz == 44_100 }
        #expect(engine.controlQueue.sync { engine.loadGeneration } == 2)
    }

    private struct Fixture {
        let player: PlayerViewModel
        let engine: AudioEngineService
        let tracks: [MediaItem]
        let finishes: OSAllocatedUnfairLock<[ContinuousClock.Instant]>
    }

    private func fixture(
        _ urls: [URL], held: HeldFinishNotifications? = nil
    ) -> Fixture {
        let tracks = urls.enumerated().map { index, url in
            let item = MediaItem(title: "Track \(index)", duration: 10, isVideo: false,
                                 bookmarkData: Data(), fileName: url.lastPathComponent)
            item.lyricsRaw = "Lyrics \(index)"
            return item
        }
        let analyzer = SpectrumAnalyzer()
        let finishes = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        let engine = AudioEngineService(
            analyzer: analyzer, waitForFadeStep: { _ in }, deliverFinishNotification: { callback in
                finishes.withLock { $0.append(.now) }
                if let held { held.enqueue(callback) } else { Task { @MainActor in callback() } }
            }
        )
        let resolver = FakeMediaURLResolver(urlsByID: Dictionary(uniqueKeysWithValues: zip(tracks.map(\.id), urls)))
        let player = PlayerViewModel(
            libraryService: resolver, analyzer: analyzer, audioEngine: engine, videoService: FakeVideoService(),
            startsClock: false, musicAnalysis: MusicAnalysisController(analyze: { _ in throw CancellationError() })
        )
        return Fixture(player: player, engine: engine, tracks: tracks, finishes: finishes)
    }

    private func waitForReservation(_ engine: AudioEngineService) async throws {
        try await waitUntil { engine.controlQueue.sync { engine.gapless != nil } }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

extension GaplessPlaybackTests {
    @Test(arguments: [-9_600, 0, 9_600])
    func boundaryRetainsSignedOutputClockOffset(offsetFrames: Int) async throws {
        let source = try source(Array(repeating: 0, count: 48_000))
        defer { source.remove() }
        let preload = AudioPreload(url: source.url, normalize: false)
        await preload.task.value
        let audio = try #require(preload.takeAudio(for: source.url))
        let held = HeldFinishNotifications()
        let service = AudioEngineService(analyzer: SpectrumAnalyzer(), deliverFinishNotification: held.enqueue)
        defer { service.suspend() }
        // Drive the real boundary callback without a device racing the simulated taps.
        var published = -1.0
        service.controlQueue.sync {
            service.appliedPlaybackRequestID = service.stateLock.withLock { service.activePlaybackRequestID }
            service.sampleRate = 48_000
            let reservation = GaplessReservation(
                previousGeneration: service.scheduleGeneration, audio: audio, preload: preload
            ) { _, _, position in
                published = position
                return true
            }
            service.gapless = reservation
            service.reachBoundary(reservation)
        }
        service.setCachedDuration(10)
        service.resetDisplayClock(to: 9.75, latency: 0.05)
        service.setDisplayClock(playing: true)
        func tap(_ frames: Int) -> Double {
            service.advanceDisplayClock(
                byFrames: AVAudioFrameCount(frames), sampleRate: 48_000,
                capturedAt: AVAudioTime(hostTime: mach_absolute_time())
            ).time
        }
        let offset = Double(offsetFrames) / 48_000
        _ = tap(4_800)
        _ = tap(9_600 + offsetFrames)
        #expect(abs(service.currentTime - min(10, 10 + offset)) < 1e-9)
        try #require(held.pendingCount == 1)
        held.deliverNext()
        #expect(abs(published - max(0, offset)) < 1e-9)
        #expect(abs(service.currentTime - published) < 1e-9)

        // At 9.8 s the first 100 ms still belong to the old track. After 400 ms
        // in total the new track must be at 200 ms, including when paused.
        #expect(abs(tap(4_800) - max(0, offset + 0.1)) < 1e-9)
        #expect(abs(tap(14_400) - (offset + 0.4)) < 1e-9)
        service.pause()
        let frame = service.controlQueue.sync { service.seekFrame }
        #expect(abs(frame - AVAudioFramePosition(19_200 + offsetFrames)) <= 1)
    }
}
