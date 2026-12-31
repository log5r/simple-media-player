import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
@Suite(.serialized)
struct AudioLoopTests {
    @Test(arguments: [44_100, 48_000])
    func readerRepeatsToEndOfFileWithoutRoundingOrClicks(sampleRate: Int) throws {
        let offset = sampleRate / 4
        let length = sampleRate / 2 + 7
        let samples = [Float](repeating: 0, count: offset)
            + (0..<length).map { Float($0) / Float(length) - 0.5 }
        let source = try PitchProcessingSource(sampleRate: Double(sampleRate), channelCount: 1, samples: samples)
        defer { source.remove() }
        let file = try AVAudioFile(forReading: source.url)
        let output = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let start = AVAudioFramePosition(offset)
        let reader = try AudioLoopReader(file: file, frames: start..<file.length, startingAt: start, format: output)
        var recorded: [Float] = []
        for _ in 0..<22 {
            let buffer = try reader.nextBuffer()
            let data = try #require(buffer.floatChannelData)
            recorded.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
        let period = Double(length) * 48_000 / Double(sampleRate)
        for pass in 1...10 {
            let boundary = Int((period * Double(pass)).rounded())
            let peak = recorded[(boundary - 110)...(boundary + 110)].map(abs).max() ?? 0
            #expect(peak > 0.45)
            #expect(abs(recorded[boundary]) < 0.02)
        }
        let largestStep = zip(recorded, recorded.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        #expect(largestStep < 0.02)
    }
}

extension AudioLoopTests {
    @Test func realtimeRenderingKeepsMarkersAlignedWithSpeedPitchAndEQ() async throws {
        let source = try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: Self.markerSignal())
        defer { source.remove() }
        let probe = try LoopRenderProbe()
        let service = AudioEngineService(
            analyzer: SpectrumAnalyzer(), waitForFadeStep: { _ in }, engineFactory: { probe.engine }
        )
        defer { service.suspend() }
        var finishes = 0
        var failures = [AudioPlaybackFailure]()
        service.onFinished = { finishes += 1 }
        service.onError = { failures.append($0) }
        service.load(url: source.url)
        await service.pendingPreparationTask?.value
        service.setPlaybackRate(1.25)
        service.setPitchCents(300)
        var settings = EqualizerSettings.flat
        settings.isEnabled = true
        settings.bandGains[3] = 3
        service.setEqualizer(settings)
        service.seek(to: 0.25, autoPlay: true, loop: 0.25..<1.25)
        try #require(await service.isEngineRunning)
        let recorded = try await probe.record(seconds: 5)
        // Locate the centre of each loud window with 5 ms RMS bins. The time shifter smears
        // the marker edges, but the intervals between them should still be 1 s / 1.25 = 800 ms.
        let levels = stride(from: 0, to: recorded.count, by: 240).map { start in
            sqrt(recorded[start..<(start + 240)].reduce(Float.zero) { $0 + $1 * $1 } / 240)
        }
        let centers = try (0..<5).map { pass -> Int in
            let first = pass * 160 + 45
            let loud = (first..<(first + 120)).filter { levels[$0] > 0.16 }
            return try (#require(loud.first) + #require(loud.last)) / 2
        }
        let drift = centers.enumerated().map { abs($1 - $0 * 160 - centers[0]) * 5 }.max() ?? 0
        let minimum = try #require(levels.dropFirst(60).min())
        let step = try #require(zip(recorded, recorded.dropFirst()).map { abs($0 - $1) }.max())
        print("Practice render: markers (5 ms bins) \(centers), drift \(drift) ms, min RMS \(minimum), max Δ \(step)")
        #expect(drift <= 30)
        #expect(minimum > 0.001)
        #expect(step < 0.1)
        #expect(finishes == 0)
        #expect(failures.isEmpty)
        #expect((0.25..<1.25).contains(service.currentTime))
        service.pause()
        _ = await service.isEngineRunning
        service.play()
        try #require(await service.isEngineRunning)
        #expect(service.controlQueue.sync { service.loopReader != nil })
        service.seek(to: 0, autoPlay: true)
        _ = await service.isEngineRunning
        #expect(service.controlQueue.sync { service.loopReader == nil && service.loopFrames == nil })
    }

    private static func markerSignal() -> [Float] {
        var signal = [Float](repeating: 0, count: 12_000)
        for frame in 0..<48_000 {
            let time = Double(frame) / 48_000
            let marker = max(0, min(1, (time - 0.35) / 0.02, (0.55 - time) / 0.02))
            signal.append(Float(cos(time * 2 * .pi * 220.5) * (0.08 + marker * 0.35)))
        }
        return signal
    }
}

nonisolated private final class LoopRenderProbe: @unchecked Sendable {
    let engine = AVAudioEngine()
    let output: AVAudioPCMBuffer

    init() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        try engine.enableManualRenderingMode(.realtime, format: format, maximumFrameCount: 480)
    }

    @MainActor
    func record(seconds: Int) async throws -> [Float] {
        let render = engine.manualRenderingBlock
        var recorded: [Float] = []
        let samples = try #require(output.floatChannelData?[0])
        var attempts = 0
        while recorded.count < seconds * 48_000 {
            attempts += 1
            try #require(attempts < 2_000)
            output.frameLength = 480
            var error: OSStatus = noErr
            let status = render(480, output.mutableAudioBufferList, &error)
            if status == .cannotDoInCurrentContext { continue }
            try #require(status == .success && error == noErr)
            recorded.append(contentsOf: UnsafeBufferPointer(start: samples, count: 480))
            // Allow asynchronous buffer-consumed callbacks to enqueue their successors.
            if attempts.isMultiple(of: 5) { try await Task.sleep(for: .milliseconds(2)) }
        }
        return recorded
    }
}
