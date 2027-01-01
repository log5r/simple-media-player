import Foundation
import MusicUnderstanding
import Testing
@testable import SimpleMediaPlayer

struct InstrumentActivityTests {
    @Test func detectedPartsUseSourceTimeAndClipAtBothEnds() throws {
        let result = try fixture()
        let vocals = try #require(result.tracks[.vocal])
        #expect(vocals.ranges == [.init(start: 1, end: 3), .init(start: 7, end: 8)])
        #expect(!vocals.isActive(at: 0.99))
        #expect(vocals.isActive(at: 1))
        #expect(!vocals.isActive(at: 3))
        #expect(vocals.isActive(at: 7.99))
        #expect(!vocals.isActive(at: 8))
        #expect(!vocals.isActive(at: .nan))
        #expect(vocals.strength(at: 7) == 100)
        #expect(vocals.strength(at: 1.999) == 75)
        #expect(vocals.strength(at: 2) == 25)
        #expect(vocals.strength(at: 0) == 0)
        #expect(result.fractions == [0.375, 0.25, 0, 0])
        #expect(result.tracks[.bass]?.isActive(at: 2) == false)
    }

    @Test func instrumentalAndShortClipsKeepAbsentPartsAndSubsecondRanges() throws {
        let short = try fixture(duration: 0.125)
        #expect(short.tracks[.vocal]?.ranges.isEmpty == true)
        #expect(short.tracks[.drum]?.ranges == [.init(start: 0, end: 0.125)])
        #expect(short.fractions == [0, 1, 0, 0])
        #expect(throws: MusicUnderstandingError.invalidAsset) { try fixture(duration: .nan) }
    }

    @Test @MainActor func changingPartsReusesOneAnalysisAndSeekingUpdatesTheReadout() async throws {
        let activity = try fixture()
        let controller = InstrumentActivityController { _ in activity }
        controller.load(url: URL(fileURLWithPath: "/song"))
        #expect(controller.task == nil)
        #expect(controller.status == .idle)
        var completions = 0
        controller.onResult = { _ in completions += 1 }
        controller.select(.vocal)
        await controller.task?.value
        #expect(controller.status == .ready)
        #expect(controller.readout(at: 1.5) == L10n.format("Active %d%%", 75))
        #expect(controller.readout(at: 6) == L10n.string("Inactive"))
        #expect(controller.readout(at: 2) == L10n.format("Active %d%%", 25))
        controller.select(.bass)
        #expect(controller.readout(at: 2) == L10n.string("No activity detected"))
        controller.select(.drum)
        #expect(controller.readout(at: 0) == L10n.string("Active"))
        #expect(completions == 1)
        controller.select(nil)
        #expect(controller.fractions == activity.fractions)
        #expect(controller.status == .idle)
        controller.reset()
        #expect(controller.fractions == nil)
        #expect(controller.result == nil)
    }

    @Test @MainActor func lateCompletionCannotReplaceASwitchedOrClearedTrack() async throws {
        let activity = try fixture()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let controller = InstrumentActivityController { url in
            if url.lastPathComponent == "first" {
                await Task.detached { for await _ in gate { break } }.value
                return activity
            }
            throw MusicUnderstandingError.invalidAsset
        }
        controller.select(.drum)
        controller.load(url: URL(fileURLWithPath: "/first"))
        let original = controller.task
        controller.load(url: URL(fileURLWithPath: "/second"))
        await controller.task?.value
        release.finish()
        await original?.value
        #expect(controller.status == .failed)
        #expect(controller.result == nil)
        #expect(controller.readout(at: 0) == L10n.string("Activity unavailable"))
        controller.load(url: URL(fileURLWithPath: "/first"))
        let cancelled = controller.task
        controller.reset()
        await cancelled?.value
        #expect(controller.result == nil)
        #expect(controller.status == .idle)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aPausedSeekUsesOriginalSecondsAtEverySpeed() async throws {
        let controller = InstrumentActivityController { _ in try fixture() }
        let analysis = MusicAnalysisController(
            instruments: controller, analyzeWithProgress: { _, _ in MusicAnalysis(duration: 8) }
        )
        let item = MediaItem(title: "Song", duration: 8, isVideo: false, bookmarkData: Data(), fileName: "song.wav")
        let url = URL(fileURLWithPath: "/song.wav")
        let player = makePlayerFixture(urlsByID: [item.id: url], musicAnalysis: analysis).player
        let (started, signal) = AsyncStream<Task<Void, Never>>.makeStream()
        controller.onStart = { task in signal.yield(task); signal.finish() }
        controller.select(.vocal)
        player.play(item: item, in: [item])
        await player.pendingPlaybackStart?.value
        player.pause()
        for await task in started { await task.value }
        for rate in [0.5, 1.0, 2.0] {
            player.setPlaybackRate(rate)
            player.seek(to: 2)
            #expect(controller.readout(at: player.currentTime) == L10n.format("Active %d%%", 25))
            player.seek(to: 4)
            #expect(controller.readout(at: player.currentTime) == L10n.string("Inactive"))
            #expect(player.isPaused)
        }
    }

    @Test func cancellationDuringTheStorePreventsCachePublication() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("song.caf")
        try Data("audio".utf8).write(to: url)
        let ordinary = try #require(MusicAnalysisCache.entryURL(for: url, in: directory))
        let service = makeService(directory: directory)
        await #expect(throws: CancellationError.self) {
            try await FileAttributeCacheKey.$willStore.withValue({
                withUnsafeCurrentTask { $0?.cancel() }
            }, operation: {
                try await service.instrumentActivity(url: url) { _ in try fixture() }
            })
        }
        #expect(InstrumentActivity.read(at: MusicAnalysisCache.activityEntry(for: ordinary)) == nil)
    }

    @Test func instrumentCacheIsIndependentAndMovesWithAudioPreservingTagSaves() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("song.caf")
        try Data("initial".utf8).write(to: url)
        let ordinary = try #require(MusicAnalysisCache.entryURL(for: url, in: directory))
        MusicAnalysisCache.write(MusicAnalysis(duration: 8, bpm: 133), at: ordinary)
        let service = makeService(directory: directory)
        let detected = try await service.instrumentActivity(url: url) { _ in try fixture() }
        let instruments = MusicAnalysisCache.activityEntry(for: ordinary)
        #expect(MusicAnalysisCache.read(at: ordinary)?.bpm == 133)
        #expect(InstrumentActivity.read(at: instruments)?.fractions == detected.fractions)
        try MediaFileRewriter.rewrite(at: url, analysisCacheDirectory: directory) { _, output, _ in
            try output.write(contentsOf: Data("new-tags".utf8))
        }
        #expect(InstrumentActivity.read(at: instruments) == nil)
        let cached = try await service.instrumentActivity(url: url) { _ in
            Issue.record("Tag edits retain instrument activity")
            throw CancellationError()
        }
        #expect(cached.fractions == detected.fractions)
        try Data("replacement".utf8).write(to: url)
        let replacement = try await service.instrumentActivity(url: url) { _ in try fixture(duration: 0.125) }
        #expect(replacement.duration == 0.125)
    }

    @Test(arguments: [false, true])
    func changedOrRemovedSourceIsDiscardedEvenDuringCacheWrite(removed: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("song.caf")
        try Data("audio".utf8).write(to: url)
        let ordinary = try #require(MusicAnalysisCache.entryURL(for: url, in: directory))
        let service = makeService(directory: directory)
        await #expect(throws: CancellationError.self) {
            try await FileAttributeCacheKey.$willStore.withValue({
                if removed {
                    try? FileManager.default.removeItem(at: url)
                } else {
                    try? Data("replacement".utf8).write(to: url)
                }
            }, operation: {
                try await service.instrumentActivity(url: url) { _ in try fixture() }
            })
        }
        #expect(InstrumentActivity.read(at: MusicAnalysisCache.activityEntry(for: ordinary)) == nil)
    }

    private func makeService(directory: URL) -> MusicAnalysisService {
        MusicAnalysisService(cacheDirectory: directory, readableFile: { .init(url: $0) }, waitBeforeAnalyzing: {})
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Exercise the framework's Codable representation, including omitted parts and a spurious bass estimate.
private nonisolated func fixture(duration: Double = 8) throws -> InstrumentActivity {
    func time(_ value: Int) -> [String: Int] {
        ["value": value, "timescale": 1, "flags": 1, "epoch": 0]
    }
    func range(_ start: Int, _ length: Int) -> [String: Any] {
        ["start": time(start), "duration": time(length)]
    }
    func sample(_ position: Int, _ value: Double) -> [String: Any] {
        ["time": time(position), "value": value]
    }
    let values: [String: Any] = [
        "ranges": ["vocal": [range(7, 4), range(2, 1), range(1, 2), range(8, 5)], "drum": [range(-1, 3)]],
        "activity": ["vocal": [sample(0, -2), sample(2, 0.25), sample(1, 0.75), sample(7, 2)],
                     "bass": [sample(2, 0.01)]]
    ]
    let data = try JSONSerialization.data(withJSONObject: values)
    let result = try JSONDecoder().decode(InstrumentActivityResult.self, from: data)
    return try InstrumentActivity(result, duration: duration)
}
