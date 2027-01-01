import Darwin
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct SimilarSongsTests {
    private let reference = TrackAnalysisSummary(
        bpm: 120, tonic: 0, isMinor: false, pace: 0.65, activity: [1, 0.25, 0, 0.5]
    )

    @Test func rankingsUseSharedNormalizedFeaturesAndBreakTiesByID() throws {
        typealias Candidate = SongSimilarity.Candidate
        let seed = Candidate(id: UUID(), summary: reference)
        let exact = Candidate(id: UUID(), summary: reference)
        let tie = Candidate(id: UUID(), summary: reference)
        var noActivity = reference
        noActivity.activity = nil
        let partial = Candidate(id: UUID(), summary: noActivity)
        let distant = Candidate(id: UUID(), summary: .init(
            bpm: 240, tonic: 6, isMinor: true, pace: 0, activity: [0, 1, 1, 0]
        ))
        let missing = Candidate(id: UUID(), summary: .init(bpm: nil, tonic: nil, isMinor: nil))
        let matches = try SongSimilarity.rank(seed: seed, candidates: [missing, partial, distant, tie, exact, seed])
        let order = [exact.id, tie.id].sorted { $0.uuidString < $1.uuidString } + [partial.id, distant.id]
        #expect(matches.map(\.candidate.id) == order)
        #expect(matches.first?.score == 1)
        #expect(matches.first?.reasons.count == 4)
        #expect(matches.allSatisfy { (0...1).contains($0.score) })
        #expect(try SongSimilarity.rank(seed: missing, candidates: [exact]).isEmpty)
    }

    @Test func onlySelectedLibrarySongIsEnqueuedAndObsoleteProposalsAreIgnored() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let tracks = (0..<5).map(makeSong)
        for track in tracks.prefix(4) { fixture.context.insert(track) }
        tracks[2].isVideo = true
        tracks[3].analysisSummary = nil
        try fixture.context.save()
        let player = makePlayerFixture().player
        player.currentItem = tracks[0]
        player.playbackQueue.replace(with: [tracks[0]], startingAt: tracks[0])
        let request = SimilarSongs.Request(player)
        let found = try await SimilarSongs.find(request, in: tracks, player: player)
        let results = try #require(found)
        #expect(results.songs.map(\.id) == [tracks[1].id])
        #expect(player.queue.count == 1)
        let song = try #require(results.songs.first)
        #expect(results.playNext(song, on: player))
        #expect(player.queue.map(\.id) == [tracks[0].id, tracks[1].id])
        player.currentItem = tracks[1]
        #expect(!results.playNext(song, on: player))
        #expect(try await SimilarSongs.find(request, in: tracks, player: player) == nil)
        player.currentItem = tracks[0]
        let removedID = tracks[1].id
        fixture.context.delete(tracks[1])
        try fixture.context.save()
        player.removeDeletedItems([removedID])
        #expect(!results.playNext(song, on: player))
        #expect(try await SimilarSongs.find(request, in: tracks, player: player) == nil)
        #expect(player.queue.map(\.id) == [tracks[0].id])
    }

    @Test func largeLibrary() async throws {
        guard ProcessInfo.processInfo.environment["SIMILARITY_BENCHMARK"] == "1" else { return }
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let tracks = (0..<10_000).map(makeSong)
        for (index, item) in tracks.enumerated() {
            fixture.context.insert(item)
            if index.isMultiple(of: 5) && index != 0 {
                item.analysisSummary = nil
            } else {
                item.summaryBPM = Double(60 + index % 120)
                item.summaryTonic = index % 12
            }
        }
        try fixture.context.save()
        let player = makePlayerFixture().player
        player.currentItem = tracks[0]
        for _ in 0..<3 {
            let baseline = residentBytes()
            let start = ContinuousClock.now
            let found = try await SimilarSongs.find(SimilarSongs.Request(player), in: tracks, player: player)
            let duration = start.duration(to: .now)
            let delta = residentBytes() - baseline
            print("Phase4Similarity \(duration) additionalResidentBytes=\(delta)")
            #expect(found?.songs.count == 10)
        }
    }

    private func makeSong(_ index: Int) -> MediaItem {
        let song = MediaItem(title: "\(index)", duration: 120, isVideo: false, bookmarkData: Data(), fileName: "a")
        song.analysisSummary = reference
        return song
    }

    private func residentBytes() -> Int64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return Int64(info.resident_size)
    }
}
