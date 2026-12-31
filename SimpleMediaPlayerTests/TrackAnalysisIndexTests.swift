import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct TrackAnalysisIndexTests {
    @Test func representativeOriginalTempoAndEnharmonicKey() throws {
        var analysis = MusicAnalysis(duration: 12, keys: [
            .init(interval: .init(start: 0, end: 3), pitchClass: 1, name: "D♭", isMinor: true),
            .init(interval: .init(start: 3, end: 8), pitchClass: 1, name: "C♯", isMinor: false),
            .init(interval: .init(start: 8, end: 12), pitchClass: 1, name: "C♯", isMinor: true)
        ], beats: [0, 0.5, 1, 1.5, 5, 6, 7], bpm: 98, rhythmRegions: [
            .init(start: 0, end: 3), .init(start: 5, end: 12)
        ])
        let summary = analysis.summary()
        #expect(summary.bpm == 120)
        #expect(summary.tonic == 1 && summary.isMinor == true)
        #expect(analysis.displayedBPM(at: 7, tempoByBeat: analysis.tempoByBeat(), rate: 1.5) == 90)
        #expect(analysis.keyLabel(at: 4, transposition: 1) == "D")
        #expect(analysis.summary() == summary)
        analysis.beats = [0]
        #expect(analysis.summary().bpm == 98)
        analysis.bpm = .infinity
        #expect(analysis.summary().bpm == nil)
    }

    @Test func onlyCompletedAnalysisUpdatesStoredResults() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let item = try storage.insertItem(copying: storage.makeAudio(named: "tone.wav", frameCount: 256))
        let url = storage.mediaDirectory.appendingPathComponent(item.fileName)
        let target = MediaFileTarget(item)
        let key = try #require(TrackAnalysisIndex.key(for: url))
        item.analysisSummary = .init(bpm: 90, tonic: 3, isMinor: true)
        item.summarySourceKey = key
        try storage.context.save()
        let controller = MusicAnalysisController(analyzeWithProgress: { _, progress in
            await progress(MusicAnalysis(duration: 20, bpm: 101))
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        })
        let task = controller.load(url: url, target: target)
        for _ in 0..<500 where controller.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.result?.bpm == 101)
        #expect(item.analysisSummary?.bpm == 90)
        controller.reset()
        await task?.value
        #expect(item.analysisSummary?.bpm == 90)
        let failure = MusicAnalysisController { _ in throw CocoaError(.fileReadCorruptFile) }
        await failure.load(url: url, target: target)?.value
        #expect(item.analysisSummary?.failed == true)
        let success = MusicAnalysisController { _ in MusicAnalysis(duration: 20, bpm: 115) }
        await success.load(url: url, target: target)?.value
        try storage.context.save()
        let stored = try #require(ModelContext(storage.container).fetch(FetchDescriptor<MediaItem>()).first)
        #expect(stored.analysisSummary?.bpm == 115)
        item.summaryVersion = "older-analysis"
        #expect(item.analysisSummary == nil)
        item.analysisSummary = stored.analysisSummary
        item.bookmarkData = Data([1, 2])
        #expect(item.analysisSummary == nil)
    }

    @Test func sourceChangeDuringRefinementDropsPartialAndFinalResults() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let item = try storage.insertItem(copying: storage.makeAudio(named: "excerpt.wav", frameCount: 128))
        let url = storage.mediaDirectory.appendingPathComponent(item.fileName)
        item.analysisSummary = .init(bpm: 95, tonic: nil, isMinor: nil)
        item.summarySourceKey = TrackAnalysisIndex.key(for: url)
        let controller = MusicAnalysisController(analyzeWithProgress: { source, progress in
            await progress(MusicAnalysis(duration: 5, bpm: 105))
            try Data([0]).write(to: source, options: .atomic)
            return MusicAnalysis(duration: 5, bpm: 101)
        })
        await controller.load(url: url, target: MediaFileTarget(item))?.value
        #expect(controller.status == .idle)
        #expect(controller.result == nil)
        #expect(item.analysisSummary == nil)
    }

    @Test func legacyAnalysisIsAdoptedOnceEvenWhenReplacementHasMatchingAttributes() throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let url = try storage.makeAudio(named: "replacement.wav", frameCount: 256)
        let directory = url.deletingLastPathComponent()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let size = try Data(contentsOf: url).count
        let legacy = FileAttributeCacheKey.name(
            version: "v5", original: url, size: size, modificationDate: date.timeIntervalSince1970
        )
        let old = try #require(MusicAnalysisCache.entryURL(key: legacy, in: directory))
        MusicAnalysisCache.write(MusicAnalysis(duration: 1, bpm: 120), at: old)
        let original = try #require(MusicAnalysisCache.entryURL(for: url, in: directory))
        #expect(MusicAnalysisCache.read(at: original)?.bpm == 120)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        try Data(repeating: 0, count: size).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let replacement = try #require(MusicAnalysisCache.entryURL(for: url, in: directory))
        #expect(original != replacement)
        #expect(MusicAnalysisCache.read(at: replacement) == nil)
    }

    @Test func existingCacheCanBeIndexedAndReplacedSourceInvalidatesIt() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let item = try storage.insertItem(copying: storage.makeAudio(named: "old.wav", frameCount: 256))
        let url = storage.mediaDirectory.appendingPathComponent(item.fileName)
        let entry = try #require(MusicAnalysisCache.entryURL(for: url))
        defer { try? FileManager.default.removeItem(at: entry) }
        MusicAnalysisCache.write(MusicAnalysis(duration: 1, bpm: 110), at: entry)
        await storage.service.restoreAnalysisSummaries(in: storage.container)
        #expect(item.analysisSummary?.bpm == 110)
        try storage.context.save()
        let target = MediaFileTarget(item)
        let index = await TrackAnalysisIndex.begin(for: target, url: url)
        try Data([8, 9]).write(to: url, options: .atomic)
        #expect(await index?.isCurrent(url) == false)
        await storage.service.restoreAnalysisSummaries(in: storage.container)
        #expect(item.analysisSummary == nil)
    }
}
