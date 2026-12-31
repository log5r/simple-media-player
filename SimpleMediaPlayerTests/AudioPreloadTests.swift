import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

struct AudioPreloadTests {
    @Test func disabledNormalizationSkipsMeasurementAndHandoffKeepsLeaseUntilRelease() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let release = DispatchSemaphore(value: 0)
        var preload: AudioPreload? = AudioPreload(url: source.url, normalize: false, open: {
            ExtendedAudioCache.ReadableFile(url: $0) { release.signal() }
        }, gain: { _ in
            Issue.record("Disabled normalization must never scan")
            return 0
        })
        await preload?.task.value
        #expect(preload?.readyGain == nil)
        let prepared = try #require(preload?.takeAudio(for: source.url))
        #expect(preload?.takeAudio(for: source.url) == nil)
        preload = nil
        #expect(await release.waitAsync(timeout: .now() + 0.02) == .timedOut)
        prepared.readable.release()
        #expect(await release.waitAsync(timeout: .now() + 1) == .success)
    }

    @Test func replacingTheFileDuringMeasurementInvalidatesAudioAndGain() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let url = source.url
        let release = DispatchSemaphore(value: 0)
        let preload = AudioPreload(url: url, normalize: true, open: {
            ExtendedAudioCache.ReadableFile(url: $0) { release.signal() }
        }, gain: { url in
            let contents = try Data(contentsOf: url)
            try contents.write(to: url, options: .atomic)
            return 7
        })
        await preload.task.value
        #expect(await release.waitAsync(timeout: .now() + 1) == .success)
        #expect(preload.version == nil)
        #expect(preload.readyGain == nil)
        #expect(preload.takeAudio(for: url) == nil)
    }

    @Test func replacementPreservingSizeAndTimestampMissesBothCaches() throws {
        let fixture = try ExtendedAudioSignalFixture()
        defer { fixture.remove() }
        let url = try fixture.source(extension: "wv")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let manager = FileManager.default
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let oldCAF = try #require(ExtendedAudioSource.cacheURL(for: url))
        let oldGain = try #require(AudioLoudnessCache.entryURL(for: url, in: fixture.directory))
        AudioLoudnessCache.write(7, at: oldGain)
        let original = try Data(contentsOf: url)
        try original.write(to: url, options: .atomic)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        #expect(ExtendedAudioSource.cacheURL(for: url) != oldCAF)
        #expect(AudioLoudnessNormalizer.cachedGain(for: url, cacheDirectory: fixture.directory) == nil)
    }

    @Test func gainFailureDoesNotDiscardAudioOrCacheUnity() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let url = source.url
        let preload = AudioPreload(url: url, normalize: true, gain: { url in
            try AudioLoudnessNormalizer.cachedOrMeasuredGain(
                for: url, cacheDirectory: AudioLoudnessCache.defaultDirectory, cacheFailure: false
            ) { _ in throw CocoaError(.fileReadUnknown) }
        })
        await preload.task.value
        #expect(preload.readyGain == nil)
        #expect(AudioLoudnessNormalizer.cachedGain(for: url) == nil)
        #expect(preload.takeAudio(for: url) != nil)
    }

    @Test func storedGainIsAvailableBeforePlayWithoutScanningAgain() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let entry = try #require(AudioLoudnessCache.entryURL(for: source.url))
        defer { try? FileManager.default.removeItem(at: entry) }
        AudioLoudnessCache.write(-7, at: entry)
        let preload = AudioPreload(url: source.url, normalize: true)
        await preload.task.value
        #expect(preload.readyGain == -7)
        let engine = AudioEngineService(analyzer: SpectrumAnalyzer(), openReadableFile: { _ in
            Issue.record("The prepared file should be transferred directly")
            throw CocoaError(.fileReadUnknown)
        })
        defer { engine.suspend() }
        engine.setVolumeNormalizationEnabled(true)
        engine.load(url: source.url, preload: preload)
        await engine.pendingPreparationTask?.value
        #expect(await gainInGraph(engine) == -7)
        #expect(engine.duration > 0)
    }

    @Test func lateGainDoesNotBlockPreparationAndCannotChangeAReplacement() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let preload = AudioPreload(url: source.url, normalize: true, gain: { _ in
            entered.signal()
            blockUntilReleased(gate)
            return 6
        })
        try #require(await entered.waitAsync(timeout: .now() + 5) == .success)
        let engine = AudioEngineService(analyzer: SpectrumAnalyzer())
        defer { engine.suspend() }
        engine.setVolumeNormalizationEnabled(true)
        engine.load(url: source.url, preload: preload)
        await engine.pendingPreparationTask?.value
        #expect(await gainInGraph(engine) == 0)
        #expect(engine.duration > 0)
        engine.setVolumeNormalizationEnabled(false)
        engine.load(url: source.url)
        await engine.pendingPreparationTask?.value
        gate.signal()
        await preload.task.value
        #expect(await gainInGraph(engine) == 0)
    }

    @Test func slowOrFailedSpeculativeOpenDoesNotDelayNormalPreparation() async throws {
        let source = try makeSource()
        defer { source.remove() }
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let preload = AudioPreload(url: source.url, normalize: false, open: { _ in
            entered.signal()
            blockUntilReleased(gate)
            throw CocoaError(.fileReadUnknown)
        })
        try #require(await entered.waitAsync(timeout: .now() + 5) == .success)
        let engine = AudioEngineService(analyzer: SpectrumAnalyzer())
        defer { engine.suspend() }
        engine.load(url: source.url, preload: preload)
        await engine.pendingPreparationTask?.value
        _ = await engine.isEngineRunning
        #expect(engine.duration > 0)
        gate.signal()
        await preload.task.value
        #expect(preload.version == nil)
    }

    @Test(arguments: ["wma", "wv", "ape", "mpc"])
    func concurrentOpenAndAnalysisUseOneCompletedDecode(fileExtension: String) async throws {
        let fixture = try ExtendedAudioSignalFixture()
        defer { fixture.remove() }
        let url = try fixture.source(extension: fileExtension)
        defer { ExtendedAudioSource.removeCache(for: url) }
        let probe = PreloadDecodeProbe()
        defer { probe.gate.signal() }
        let preload = AudioPreload(url: url, normalize: false, open: probe.open)
        try #require(await probe.entered.waitAsync(timeout: .now() + 5) == .success)
        let engine = AudioEngineService(analyzer: SpectrumAnalyzer(), openReadableFile: probe.open)
        defer { engine.suspend() }
        engine.load(url: url, preload: preload)
        let analysis = Task.detached(executorPreference: BlockingWorkExecutor.shared) { try probe.open(url) }
        try #require(await probe.readers.waitAsync(timeout: .now() + 5) == .success)
        probe.gate.signal()
        await engine.pendingPreparationTask?.value
        _ = await engine.isEngineRunning
        let readable = try await analysis.value
        defer { readable.release() }
        await preload.task.value
        let cached = AudioPreload(url: url, normalize: false, open: probe.open)
        await cached.task.value
        #expect(engine.duration > 0)
        #expect(cached.takeAudio(for: url)?.readable.url == readable.url)
        #expect(probe.decodeCount == 1)
    }

    @Test func cancelledPreloadDoesNotPublishPartialCAF() async throws {
        let fixture = try ExtendedAudioSignalFixture()
        defer { fixture.remove() }
        let url = try fixture.source(extension: "wv")
        let cache = try #require(ExtendedAudioSource.cacheURL(for: url))
        defer { ExtendedAudioSource.removeCache(for: url) }
        let probe = PreloadDecodeProbe()
        defer { probe.gate.signal() }
        var preload: AudioPreload? = AudioPreload(url: url, normalize: false, open: probe.open)
        let task = try #require(preload?.task)
        try #require(await probe.entered.waitAsync(timeout: .now() + 5) == .success)
        preload = nil
        probe.gate.signal()
        await task.value
        #expect(task.isCancelled)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
    }

    @Test func coldPredecodeLeavesDiskHeadroomAndSkipsLowPower() {
        let available = 512 * 1_024 * 1_024
        #expect(ExtendedAudioSource.canPredecode(estimatedBytes: 1024, availableBytes: available, lowPower: false))
        #expect(!ExtendedAudioSource.canPredecode(estimatedBytes: 1024, availableBytes: available, lowPower: true))
        #expect(!ExtendedAudioSource.canPredecode(estimatedBytes: 1024, availableBytes: 1024, lowPower: false))
        #expect(!ExtendedAudioSource.canPredecode(estimatedBytes: 1024, availableBytes: nil, lowPower: false))
    }

    private func makeSource() throws -> PitchProcessingSource {
        try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0.01, count: 48_000))
    }

    private func gainInGraph(_ engine: AudioEngineService) async -> Float {
        await withCheckedContinuation { continuation in
            engine.controlQueue.async {
                continuation.resume(returning: engine.loudnessGain.bypass ? 0 : engine.loudnessGain.globalGain)
            }
        }
    }
}

private func blockUntilReleased(_ gate: DispatchSemaphore) {
    #expect(gate.wait(timeout: .now() + 10) == .success)
}

nonisolated private final class PreloadDecodeProbe: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let readers = DispatchSemaphore(value: 0)
    let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var opens = 0
    private var decodes = 0
    var decodeCount: Int { lock.withLock { decodes } }

    func open(_ url: URL) throws -> ExtendedAudioCache.ReadableFile {
        let count = lock.withLock { opens += 1; return opens }
        if count == 3 { readers.signal() }
        return try ExtendedAudioSource.$decodeObserver.withValue({ [self] stage, _, _ in
            guard stage == .complete else { return }
            let first = lock.withLock { decodes += 1; return decodes == 1 }
            if first {
                entered.signal()
                blockUntilReleased(gate)
            }
        }, operation: {
            try ExtendedAudioSource.readableFile(for: url, preloading: count == 1)
        })
    }
}
