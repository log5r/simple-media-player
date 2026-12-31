import Foundation
import Synchronization
import Testing
@testable import SimpleMediaPlayer

struct PreloadedGainTests {
    @Test(arguments: ["wav", "wv"])
    func repeatOneAndForegroundMeasurementStoreOneGain(fileExtension: String) async throws {
        let fixture = try ExtendedAudioSignalFixture()
        defer { fixture.remove() }
        let url: URL
        if fileExtension == "wav" {
            url = fixture.directory.appendingPathComponent("tone.wav")
            let input = ExtendedAudioSignalFixture.bundled("known-stereo-wma-reference", extension: "wav")
            try FileManager.default.copyItem(at: input, to: url)
        } else {
            url = try fixture.source(extension: fileExtension)
        }
        let entry = try #require(AudioLoudnessCache.entryURL(for: url))
        defer {
            ExtendedAudioSource.removeCache(for: url)
            try? FileManager.default.removeItem(at: entry)
        }
        let probe = GainStoreProbe()
        defer { probe.release.signal() }
        let first = probe.measure(url: url, preloading: true)
        try #require(await probe.storing.waitAsync(timeout: .now() + 5) == .success)
        let second = probe.measure(url: url, preloading: false)
        try #require(await probe.foreground.waitAsync(timeout: .now() + 5) == .success)
        #expect(await probe.storing.waitAsync(timeout: .now() + 0.1) == .timedOut)
        probe.release.signal()
        let gain = try await first.value
        #expect(try await second.value == gain)
        #expect(probe.count.load(ordering: .relaxed) == 1)
        #expect(AudioLoudnessCache.read(at: entry) == gain)
    }

    @Test func preloadingAndPlaybackShareAnUnfinishedGainWithoutBlockingControl() async throws {
        let source = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0.01, count: 48_000)
        )
        defer { source.remove() }
        let url = source.url
        let measurement = ControlledLoudnessMeasurement(gain: -4)
        defer { measurement.release() }
        let preload = AudioPreload(url: url, normalize: true, gain: { _ in try measurement.measure() })
        let deadline = ContinuousClock.now + .seconds(5)
        while !measurement.hasStarted && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(measurement.hasStarted)
        let fixture = LoudnessNormalizationFixture(measurements: [])
        let task = try #require(await fixture.onQueue { normalization in
            normalization.setEnabled(true)
            normalization.load(url, version: preload.version, preload: preload)
            return normalization.pendingTask
        })
        #expect(await fixture.onQueue { $0.gainForPlayback } == 0)
        measurement.release()
        await task.value
        #expect(await fixture.onQueue { $0.gainForPlayback } == -4)
        #expect(fixture.requestedURLs.isEmpty)
    }

    @Test func resumingOldOpenFileDoesNotUseReplacementGain() async throws {
        let source = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0.01, count: 48_000)
        )
        defer { source.remove() }
        let url = source.url
        let version = try #require(AudioFileVersion(url))
        let fixture = LoudnessNormalizationFixture(measurements: [])
        await fixture.onQueue {
            $0.setEnabled(true)
            $0.load(url, version: version, startMeasurement: false)
        }
        try Data(contentsOf: url).write(to: url, options: .atomic)
        let task = try #require(await fixture.onQueue {
            $0.resume()
            return $0.pendingTask
        })
        await task.value
        #expect(fixture.requestedURLs.isEmpty)
        #expect(await fixture.onQueue { $0.gainForPlayback } == 0)
    }
}

private final class GainStoreProbe: Sendable {
    let storing = DispatchSemaphore(value: 0)
    let foreground = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let count = Atomic<Int>(0)

    func measure(url: URL, preloading: Bool) -> Task<Float, Error> {
        Task.detached(executorPreference: BlockingWorkExecutor.shared) { [self] in
            if !preloading { foreground.signal() }
            return try await FileAttributeCacheKey.$willStore.withValue({ [self] in
                let first = count.wrappingAdd(1, ordering: .relaxed).oldValue == 0
                storing.signal()
                if first { #expect(release.wait(timeout: .now() + 5) == .success) }
            }, operation: {
                try await AudioLoudnessNormalizer.playbackGain(for: url, preloading: preloading)
            })
        }
    }
}
