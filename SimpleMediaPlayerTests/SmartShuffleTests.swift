import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct SmartShuffleTests {
    private func song(_ index: Int) -> MediaItem {
        MediaItem(title: "\(index)", duration: 60, isVideo: false, bookmarkData: Data(), fileName: "\(index).wav")
    }

    @Test func fixedRandomCandidatesDeferRecentSongsAndPreserveOccurrences() throws {
        let songs = (0..<10).map(song)
        let tracks = songs + [songs[5]]
        var queue = PlaybackQueue()
        queue.replace(with: tracks, startingAt: tracks[0])
        let original = queue.entries.map(\.id)
        var random = SeededRandom()
        queue.toggleShuffle(using: &random)
        let recent = try #require(queue.entries.dropFirst().first?.itemID)
        queue.toggleShuffle()
        random = SeededRandom()
        queue.setShuffle(enabled: true, recent: [recent], using: &random)
        #expect(queue.smartShuffle)
        #expect(queue.entries[1].itemID != recent)
        #expect(queue.current?.id == original[0])
        #expect(Set(queue.entries.map(\.id)) == Set(original))
        queue.toggleShuffle()
        #expect(queue.entries.map(\.id) == original)
        queue.toggleSmartShuffle(recent: tracks.map(\.id))
        #expect(Set(queue.entries.map(\.id)) == Set(original))
        queue.replace(with: [songs[0]], startingAt: songs[0])
        #expect(queue.current?.itemID == songs[0].id && queue.entries.count == 1)
        queue.replace(with: tracks, startingAt: tracks[2])
        #expect(queue.current?.itemID == songs[2].id)
        #expect(queue.entries.map(\.itemID).sorted() == tracks.map(\.id).sorted())
    }

    @Test func historyCountsOutputAcrossPauseAndIsBoundedAndErasable() throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let name = "history-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let history = ListeningHistory(defaults: defaults)
        let now = ContinuousClock.now
        let first = song(0)
        storage.context.insert(first)
        let target = MediaFileTarget(first)
        history.observe(target, output: true, now: now)
        history.observe(target, output: true, now: now + .seconds(2))
        history.pause()
        history.observe(target, output: true, now: now + .seconds(80))
        #expect(history.recent.isEmpty)
        history.observe(target, output: true, now: now + .seconds(88))
        #expect(history.recent == [first.id])
        func listen(_ item: MediaItem) {
            history.reset()
            history.observe(MediaFileTarget(item), output: true, now: now)
            history.observe(MediaFileTarget(item), output: true, now: now + .seconds(11))
        }
        listen(song(1))
        let video = song(2)
        video.isVideo = true
        storage.context.insert(video)
        listen(video)
        #expect(history.recent == [first.id])
        for index in 1...100 {
            let item = song(index)
            storage.context.insert(item)
            listen(item)
        }
        #expect(history.recent.count == 100 && !history.recent.contains(first.id))
        #expect(ListeningHistory(defaults: defaults).recent == history.recent)
        history.clear()
        #expect(ListeningHistory(defaults: defaults).recent.isEmpty)
    }

    @Test func queueAndPreloadStayInSyncUntilExplicitEdit() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let tracks = (0..<5).map(song)
        for item in tracks { storage.context.insert(item) }
        let suite = "shuffle-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = makePlayerFixture(urlsByID: Dictionary(uniqueKeysWithValues: tracks.map {
            ($0.id, storage.directory.appendingPathComponent($0.fileName))
        }), equalizerDefaults: defaults)
        let player = fixture.player
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: tracks[0], in: tracks)
        player.playbackQueue.toggleSmartShuffle(recent: [])
        let order = player.playbackQueue.entries.map(\.id)
        let now = ContinuousClock.now
        player.listeningHistory.observe(player.playbackTarget, output: true, now: now)
        player.listeningHistory.observe(player.playbackTarget, output: true, now: now + .seconds(11))
        #expect(player.listeningHistory.recent == [tracks[0].id])
        #expect(player.playbackQueue.entries.map(\.id) == order)
        #expect(player.nextAudio?.entryID == order[1])
        player.enqueue(tracks[4], at: .next)
        let next = try #require(player.nextAudio?.entryID)
        #expect(next == player.playbackQueue.entries[1].id)
        player.next()
        #expect(player.playbackQueue.current?.id == next)
        player.removeDeletedItems([tracks[0].id])
        #expect(player.listeningHistory.recent.isEmpty)
    }
}

private nonisolated struct SeededRandom: RandomNumberGenerator {
    var seed: UInt64 = 42
    mutating func next() -> UInt64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return seed
    }
}
