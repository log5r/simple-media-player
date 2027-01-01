import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct PracticeTests {
    @Test func manualLoopValidatesEndpointsAndAllowsEndOfFile() {
        for start in [-1.0, 9.501, 10, 11, .nan, .infinity] {
            #expect(PracticeLoop(start: start, end: 10).range(duration: 10) == nil)
        }
        #expect(PracticeLoop(start: 9.5, end: 10).range(duration: 10) == 9.5..<10)
        #expect(PracticeLoop(start: 0.2, end: 0.7).range(duration: 1) == 0.2..<0.7)
        #expect(PracticeLoop(start: 0, end: 10.1).range(duration: 10) == nil)
        #expect(PracticeLoop(start: 0, end: .nan).range(duration: 10) == nil)
        #expect(PracticeLoop(start: 0, end: 200_000).range(duration: 200_000) == 0..<200_000)
    }

    @Test func variableTempoAndMeterUseDetectedBoundariesWithoutExtrapolating() {
        // Three quarter notes, six eighths, five uneven beats, then varying bar lengths.
        var analysis = MusicAnalysis(
            duration: 18, sections: [.init(start: 2, end: 10), .init(start: 10, end: 18)],
            beats: [0, 0.5, 1, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3, 3.45, 3.9, 4.3, 4.7, 5.1],
            bars: [0, 1.5, 3, 5.1, 7.2, 9, 12, 14.5, 17], bpm: 120
        )
        #expect(analysis.practiceRange(.bars(1), at: 1.2) == 0..<1.5)
        #expect(analysis.practiceRange(.bars(2), at: 1.5) == 1.5..<5.1)
        #expect(analysis.practiceRange(.bars(4), at: 3.01) == 3..<12)
        #expect(analysis.practiceRange(.bars(8), at: 0) == 0..<17)
        #expect(analysis.practiceRange(.bars(8), at: 2) == nil)
        #expect(analysis.practiceRange(.bars(1), at: 17.9) == nil)
        #expect(analysis.practiceRange(.section, at: 17.9) == 10..<18)
        #expect(analysis.practiceRange(.section, at: 18) == nil)
        var manual = PracticeLoop()
        manual.set(.start, at: 1.6, analysis: analysis)
        #expect(manual.start == 1.6)
        manual.snapToBeat = true
        manual.set(.start, at: 1.6, analysis: analysis)
        #expect(manual.start == 1.5)
        analysis.uncertainRhythmRanges = [.init(start: 1.5, end: 3)]
        #expect(analysis.practiceRange(.bars(2), at: 0) == nil)
        manual.set(.start, at: 1.6, analysis: analysis)
        manual.set(.end, at: 6.5, analysis: analysis)
        #expect(manual.start == 1.6)
        #expect(manual.end == 6.5)
    }

    @Test func loopWinsOverRepeatAndFinishUntilExplicitSeekStopSkipOrRemoval() async throws {
        let first = item("One")
        let second = item("Two")
        let url = URL(fileURLWithPath: "/tmp/practice.caf")
        let analysis = MusicAnalysisController { _ in throw CocoaError(.fileReadUnknown) }
        let (player, audio, _, _) = makePlayerFixture(
            urlsByID: [first.id: url, second.id: url], musicAnalysis: analysis
        )
        player.playbackQueue.repeatMode = .one
        await player.playAndWait(item: first, in: [first, second])
        await analysis.load(url: url)?.value
        #expect(analysis.status == .failed)
        audio.onFormatLoaded?(10, MediaFormatInfo(sampleRateHz: 48_000))
        player.currentTime = 2
        player.markPracticePoint(.start)
        player.currentTime = 10
        player.markPracticePoint(.end)
        player.startPracticeLoop()
        #expect(audio.seekRequests.last?.loop == 2..<10)
        audio.currentTime = 10
        player.synchronizePlaybackClock()
        #expect(player.currentTime == 2)
        audio.onFinished?()
        #expect(audio.loadedURLs.count == 1)
        #expect(player.practice.active == 2..<10)
        player.pause()
        player.seek(to: 8)
        #expect(audio.seekRequests.last?.autoPlay == false)
        #expect(audio.seekRequests.last?.loop == 2..<10)
        player.resume()
        player.seek(to: 0)
        #expect(audio.seekRequests.last?.loop == nil)
        #expect(player.practice.active == nil)
        player.startPracticeLoop()
        player.stop()
        #expect(player.practice == PracticeLoop())
        player.practice = PracticeLoop(start: 1, end: 3, active: 1..<3)
        player.next()
        #expect(player.currentItem === second)
        #expect(player.practice == PracticeLoop())
        player.practice = PracticeLoop(start: 2, end: 5, active: 2..<5)
        player.removeDeletedItems([second.id])
        #expect(player.currentItem == nil)
        #expect(player.practice == PracticeLoop())
    }

    @Test func lateAnalysisDoesNotReviseTheSelectedLoop() async throws {
        let track = item("Refined")
        let url = URL(fileURLWithPath: "/tmp/refined.caf")
        let analysis = MusicAnalysisController { url in
            MusicAnalysis(duration: 10, bars: [0, url.lastPathComponent == "refined.caf" ? 2.5 : 2])
        }
        let (player, audio, _, _) = makePlayerFixture(urlsByID: [track.id: url], musicAnalysis: analysis)
        await player.playAndWait(item: track, in: [track])
        audio.onFormatLoaded?(10, MediaFormatInfo(sampleRateHz: 48_000))
        await analysis.load(url: url.deletingLastPathComponent())?.value
        player.startPracticeLoop(.bars(1))
        #expect(player.practice.active == 0..<2)
        player.currentTime = 1.8
        player.markPracticePoint(.end)
        player.startPracticeLoop()
        await analysis.load(url: url)?.value
        #expect(player.practice.active == 0..<1.8)
        #expect(audio.seekRequests.last?.loop == 0..<1.8)
    }

    @Test func cuePointsPersistInTimeOrderSurviveTagEditsAndDoNotCrossSources() async throws {
        let source = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0.1, count: 48_000)
        )
        defer { source.remove() }
        let before = try Data(contentsOf: source.url)
        let container = try ModelContainer(for: MediaItem.self, configurations: ModelConfiguration(
            isStoredInMemoryOnly: true
        ))
        let track = item("Test")
        container.mainContext.insert(track)
        try container.mainContext.save()
        let (player, audio, _, _) = makePlayerFixture(urlsByID: [track.id: source.url])
        player.currentItem = track
        audio.onFormatLoaded?(1, MediaFormatInfo(sampleRateHz: 48_000))
        let cues = try await CuePoints.load(for: player)
        let late = CuePoint(time: 0.7, name: "Later")
        let early = CuePoint(time: 0.2, name: "Earlier")
        try cues.save(late, in: player)
        try cues.save(early, in: player)
        var renamed = late
        renamed.name = "Renamed"
        try cues.save(renamed, in: player, replacing: late)
        track.title = "Changed"
        try container.mainContext.save()
        #expect(cues.points(for: player) == [early, renamed])
        #expect(throws: (any Error).self) { try cues.save(CuePoint(time: 1, name: "End"), in: player) }
        try cues.delete(early, in: player)
        #expect(try Data(contentsOf: source.url) == before)

        let reopened = ModelContext(container)
        let saved = try #require(reopened.fetch(FetchDescriptor<MediaItem>()).first)
        player.currentItem = saved
        let loaded = try await CuePoints.load(for: player)
        #expect(loaded.points(for: player) == [renamed])
        player.isPlaying = true
        player.pause()
        player.setPlaybackRate(1.5)
        loaded.jump(to: renamed, in: player)
        #expect(audio.seekRequests.last?.time == 0.7)
        #expect(audio.seekRequests.last?.autoPlay == false)
        let replacement = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0.3, count: 48_000)
        )
        defer { replacement.remove() }
        try Data(contentsOf: replacement.url).write(to: source.url, options: .atomic)
        let changed = try await CuePoints.load(for: player)
        #expect(changed.points(for: player).isEmpty)
        saved.bookmarkData = Data([1])
        #expect(!changed.isCurrent(for: player))
        player.currentItem = item("Temporary")
        await #expect(throws: CancellationError.self) { try await CuePoints.load(for: player) }
    }

    private func item(_ title: String) -> MediaItem {
        MediaItem(title: title, duration: 10, isVideo: false, bookmarkData: Data(), fileName: title + ".caf")
    }
}

extension PracticeTests {
    @Test(arguments: [44_100.0, 48_000.0])
    func cueSheetsRejectSameSizeReplacementsAndStaleChanges(_ rate: Double) async throws {
        var samples = [Float](repeating: 0.1, count: 96_000)
        let source = try PitchProcessingSource(sampleRate: 48_000, channelCount: 1, samples: samples)
        defer { source.remove() }
        let container = try ModelContainer(for: MediaItem.self, configurations: ModelConfiguration(
            isStoredInMemoryOnly: true
        ))
        let track = item("Original")
        container.mainContext.insert(track)
        try container.mainContext.save()
        let (player, audio, _, _) = makePlayerFixture(urlsByID: [track.id: source.url])
        player.currentItem = track
        audio.onFormatLoaded?(2, MediaFormatInfo(sampleRateHz: 48_000))
        let oldSheet = try await CuePoints.load(for: player)
        let original = CuePoint(time: 0.4, name: "Old")
        try oldSheet.save(original, in: player)

        // Change only the sample rate or one sample between the former digest windows.
        if rate == 48_000 { samples[86_400] = 0.3 }
        let replacement = try PitchProcessingSource(sampleRate: rate, channelCount: 1, samples: samples)
        defer { replacement.remove() }
        try Data(contentsOf: replacement.url).write(to: source.url, options: .atomic)
        let newSheet = try await CuePoints.load(for: player)
        #expect(newSheet.points(for: player).isEmpty)
        let current = CuePoint(time: 0.5, name: "New")
        try newSheet.save(current, in: player)
        #expect(throws: CancellationError.self) { try oldSheet.delete(original, in: player) }
        #expect(throws: CancellationError.self) { try oldSheet.save(original, in: player) }
        #expect(newSheet.points(for: player) == [current])
    }

    @Test(arguments: ["m4a", "mp3"])
    func embeddedTagRewritesKeepCuePositionsAndLoopsCanReachEOF(_ type: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL
        if type == "mp3" {
            url = directory.appendingPathComponent("song.mp3")
            let input = try #require(Bundle(for: MusicLibraryTestBundleToken.self).url(
                forResource: "music-library-source", withExtension: "mp3"
            ))
            try FileManager.default.copyItem(at: input, to: url)
        } else {
            url = try writeAudio(named: "song.m4a", in: directory, formatID: kAudioFormatMPEG4AAC)
        }
        let container = try ModelContainer(for: MediaItem.self, configurations: ModelConfiguration(
            isStoredInMemoryOnly: true
        ))
        let track = item("Tagged")
        container.mainContext.insert(track)
        try container.mainContext.save()
        let (player, audio, _, _) = makePlayerFixture(urlsByID: [track.id: url])
        player.currentItem = track
        audio.onFormatLoaded?(1, MediaFormatInfo(sampleRateHz: 44_100))
        let cues = try await CuePoints.load(for: player)
        let point = CuePoint(time: 0.2, name: "Point")
        try cues.save(point, in: player)
        let draft = MediaMetadataEditDraft(title: "Renamed track", artist: "Artist", album: "", genre: "")
        try LibraryService.writeEmbeddedMetadata(draft, to: url)
        for _ in 0..<3 {
            let reloaded = try await CuePoints.load(for: player)
            #expect(reloaded.points(for: player) == [point])
        }
        let file = try AVAudioFile(forReading: url)
        let reader = try AudioLoopReader(file: file, frames: 1_000..<file.length, startingAt: 1_000,
                                         format: file.processingFormat)
        for _ in 0..<12 {
            let buffer = try reader.nextBuffer()
            #expect(buffer.frameLength > 0)
        }
    }
}
