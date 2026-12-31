import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct PlaybackQueueTests {
    @Test func editsTargetAnOccurrenceAndKeepPlaybackAndPlaylistIntact() async throws {
        let first = item("A")
        let second = item("B")
        let last = item("C")
        let playlist = Playlist(name: "Original", entries: [
            PlaylistEntry(sortIndex: 0, item: first), PlaylistEntry(sortIndex: 1, item: second)
        ])
        let fixture = makePlayerFixture(urlsByID: urls([first, second, last]))
        let player = fixture.player
        await player.playAndWait(item: first, in: playlist.orderedItems)
        player.seek(to: 12)
        let generation = player.playbackGeneration
        player.enqueue(first, at: .next)
        player.enqueue(last, at: .last)
        let entries = player.playbackQueue.entries
        #expect(entries[0].id != entries[1].id)
        #expect(entries.map(\.itemID) == [first.id, first.id, second.id, last.id])
        player.playbackQueue.moveUpcoming(entries[1].id, by: -1)
        player.playbackQueue.removeUpcoming(entries[0].id)
        #expect(player.playbackQueue.current?.id == entries[0].id)
        player.playbackQueue.moveUpcoming(entries[1].id, by: 1)
        let reorderedIDs = [first.id, second.id, first.id, last.id]
        #expect(player.queue.map(\.id) == reorderedIDs)
        #expect(player.isPlaying)
        #expect(player.currentTime == 12)
        #expect(player.playbackGeneration == generation)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === second)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.playbackQueue.current?.id == entries[1].id)
        #expect(player.queuePosition == 3)
        // An old row menu must not remove an occurrence that is now current or in the past.
        player.playbackQueue.removeUpcoming(entries[1].id)
        player.playbackQueue.moveUpcoming(entries[2].id, by: 1)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === last)
        player.previous()
        await player.pendingPlaybackStart?.value
        #expect(player.playbackQueue.current?.id == entries[1].id)
        player.playQueueEntry(entries[0].id)
        await player.pendingPlaybackStart?.value
        player.playbackQueue.removeUpcoming(entries[1].id)
        player.playQueueEntry(entries[1].id)
        #expect(player.queuePosition == 1)
        #expect(player.queue.map(\.id) == [first.id, second.id, last.id])
        #expect(playlist.orderedItems.map(\.id) == [first.id, second.id])
    }

    @Test func shufflingKeepsHistoryAndRestoresTheSelectedOccurrence() async throws {
        let tracks = (0..<10).map { item(String($0)) }
        let fixture = makePlayerFixture(urlsByID: urls(tracks))
        let player = fixture.player
        let playlist = Playlist(name: "Original", entries: tracks.enumerated().map {
            PlaylistEntry(sortIndex: $0.offset, item: $0.element)
        })
        await player.playAndWait(item: tracks[1], in: playlist.orderedItems)
        player.enqueue(tracks[1], at: .next)
        player.seek(to: 8)
        let original = player.playbackQueue.entries
        var random = FixedRandom()
        player.playbackQueue.toggleShuffle(using: &random)
        let shuffled = player.playbackQueue.entries
        #expect(shuffled.prefix(2).map(\.id) == original.prefix(2).map(\.id))
        #expect(shuffled.map(\.id) != original.map(\.id))
        #expect(shuffled.count == original.count)
        #expect(Set(shuffled.map(\.id)) == Set(original.map(\.id)))
        #expect(player.currentTime == 8)
        #expect(fixture.audio.playCallCount == 1)
        player.playbackQueue.toggleShuffle()
        random = FixedRandom()
        player.playbackQueue.toggleShuffle(using: &random)
        #expect(player.playbackQueue.entries.map(\.id) == shuffled.map(\.id))
        player.next()
        #expect(player.playbackQueue.current?.id == shuffled[2].id)
        player.previous()
        #expect(player.playbackQueue.current?.id == original[1].id)
        player.playQueueEntry(original[2].id)
        await player.pendingPlaybackStart?.value
        player.pause()
        player.seek(to: 11)
        player.playbackQueue.toggleShuffle()
        #expect(player.playbackQueue.entries.map(\.id) == original.map(\.id))
        #expect(player.queuePosition == 3)
        #expect(player.isPaused)
        #expect(player.currentTime == 11)
        #expect(playlist.orderedItems.map(\.id) == tracks.map(\.id))
    }

    @Test func shuffleAtTheEndOfRepeatAllUsesTheSameOrderAfterWrapping() throws {
        let tracks = (0..<10).map { item(String($0)) }
        var queue = PlaybackQueue()
        queue.replace(with: tracks, startingAt: tracks[9])
        let original = queue.entries.map(\.id)
        queue.repeatMode = .all
        var random = FixedRandom()
        queue.toggleShuffle(using: &random)
        let shuffled = queue.entries.map(\.id)
        #expect(original != shuffled)
        #expect(queue.current?.id == original.last)
        var cycle: [UUID] = []
        for _ in tracks {
            let next = try #require(queue.automaticNextIndex)
            #expect(next == queue.nextIndex)
            let previous = queue.currentIndex
            queue.select(next)
            #expect(queue.previousIndex == previous)
            cycle.append(try #require(queue.current?.id))
        }
        #expect(cycle == shuffled)
        #expect(Set(cycle) == Set(original))
        queue.toggleShuffle()
        #expect(queue.entries.map(\.id) == original)
        #expect(queue.currentIndex == 9)
    }

    @Test func editsAndLibraryDeletionUpdateBothOrders() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let tracks = ["A", "B", "C", "D"].map { item($0) }
        for track in tracks { storage.context.insert(track) }
        try storage.context.save()
        let fixture = makePlayerFixture(urlsByID: urls(tracks))
        let player = fixture.player
        await player.playAndWait(item: tracks[1], in: Array(tracks.prefix(3)))
        player.playbackQueue.toggleShuffle()
        player.enqueue(tracks[2], at: .last)
        player.enqueue(tracks[3], at: .next)
        let next = player.playbackQueue.entries[2]
        player.playbackQueue.removeUpcoming(next.id)
        #expect(tracks[3].isInLibrary)
        player.enqueue(tracks[3], at: .last)
        let id = tracks[2].id
        let cleanup = try storage.service.delete(tracks[2], from: storage.context)
        player.removeDeletedItems([id])
        await cleanup?.value
        #expect(player.queue.map(\.title) == ["A", "B", "D"])
        player.removeDeletedItems([tracks[0].id])
        #expect(player.queuePosition == 1)
        player.playbackQueue.toggleShuffle()
        #expect(player.queue.map(\.title) == ["B", "D"])
        #expect(player.isPlaying)
        let finish = try #require(fixture.audio.onFinished)
        player.removeDeletedItems([tracks[1].id])
        finish()
        #expect(player.queue.isEmpty)
        #expect(player.currentItem == nil)
        #expect(!player.isPlaying)
    }

    @Test func discardedImportsAndCommittedDeletionReachTheSharedPlayer() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let player = PlayerViewModel(libraryService: storage.service)
        let first = item("First")
        storage.context.insert(first)
        try storage.context.save()
        let discarded = item("Unsaved")
        storage.context.insert(discarded)
        player.enqueue(first, at: .next)
        player.enqueue(discarded, at: .next)
        player.playbackQueue.toggleShuffle()
        player.enqueue(discarded, at: .last)
        storage.service.discardUnsavedImports([first, discarded], from: storage.context)
        player.playbackQueue.toggleShuffle()
        #expect(player.queue.map(\.id) == [first.id])
        let cleanup = try storage.service.delete(first, from: storage.context)
        #expect(player.currentItem == nil)
        #expect(player.queue.isEmpty)
        await cleanup?.value
    }

}

// MARK: - Manual and automatic transitions

extension PlaybackQueueTests {
    @Test(arguments: PlaybackQueue.RepeatMode.allCases)
    func emptyAndSingleItemQueues(_ mode: PlaybackQueue.RepeatMode) async {
        let track = item("Only")
        let fixture = makePlayerFixture(urlsByID: urls([track]))
        let player = fixture.player
        player.playbackQueue.repeatMode = mode
        player.playbackQueue.toggleShuffle()
        #expect(!player.canSkipToNext && !player.canSkipToPrevious)
        #expect(player.playbackQueue.automaticNextIndex == nil)
        player.enqueue(track, at: .last)
        await player.pendingMediaLoad?.value
        #expect(!player.isPlaying)
        player.resume()
        await player.pendingPlaybackStart?.value
        let occurrence = player.playbackQueue.current?.id
        fixture.audio.onFinished?()
        await player.pendingPlaybackStart?.value
        #expect(player.isPlaying == (mode != .off))
        #expect(player.playbackQueue.current?.id == occurrence)
        #expect(player.currentTime == 0)
        #expect(fixture.audio.playCallCount == (mode == .off ? 1 : 2))
        player.clearCurrentItem()
        player.playbackQueue.toggleShuffle()
        #expect(player.queue.isEmpty)
        #expect(player.queuePosition == nil)
    }

    @Test func naturalFinishAndManualAdvanceRespectMixedQueueAndRepeat() async {
        let track = item("Track")
        let movie = item("Movie", video: true)
        let fixture = makePlayerFixture(urlsByID: urls([track, movie]))
        let player = fixture.player
        await player.playAndWait(item: track, in: [track, movie])
        player.playbackQueue.repeatMode = .one
        fixture.audio.onFinished?()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === track)
        #expect(player.canSkipToNext)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === movie)
        fixture.video.onFinished?()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === movie)
        #expect(fixture.video.playCallCount == 2)
        player.playbackQueue.repeatMode = .all
        #expect(player.canSkipToNext)
        fixture.video.onFinished?()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === track)
        player.previous()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === movie)
        player.playbackQueue.repeatMode = .off
        fixture.video.onFinished?()
        #expect(!player.isPlaying)
        #expect(player.currentItem == nil)
    }

    @Test(arguments: [false, true])
    func delayedFinishCannotRestartOrAdvanceAnotherRequest(video: Bool) async throws {
        let first = item("First", video: video)
        let other = item("Other", video: video)
        let fixture = makePlayerFixture(urlsByID: urls([first, other]))
        let player = fixture.player
        player.playbackQueue.repeatMode = .one
        await player.playAndWait(item: first, in: [first, first, other])
        func callback() throws -> () -> Void {
            if video { return try #require(fixture.video.onFinished) }
            return try #require(fixture.audio.onFinished)
        }
        let beforePause = try callback()
        player.pause()
        beforePause()
        #expect(player.isPaused)
        player.resume()
        beforePause()
        #expect(player.isPlaying)
        let beforeNext = try callback()
        player.next()
        await player.pendingPlaybackStart?.value
        let generation = player.playbackGeneration
        beforeNext()
        #expect(player.playbackGeneration == generation)
        #expect(player.queuePosition == 2)
        let beforeStop = try callback()
        player.stop()
        beforeStop()
        #expect(!player.isPlaying)
        await player.playAndWait(item: other, in: [first, other])
        beforeStop()
        #expect(player.isPlaying)
        #expect(player.currentItem === other)
        let beforeDelete = try callback()
        player.removeDeletedItems([other.id])
        beforeDelete()
        #expect(!player.isPlaying)
        #expect(player.queue.isEmpty)
    }

    private func item(_ title: String, video: Bool = false) -> MediaItem {
        MediaItem(title: title, duration: 30, isVideo: video, bookmarkData: Data(), fileName: "\(title).wav")
    }

    private func urls(_ tracks: [MediaItem]) -> [UUID: URL] {
        Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, URL(fileURLWithPath: "/tmp/\($0.fileName)")) })
    }
}

nonisolated private struct FixedRandom: RandomNumberGenerator {
    var seed: UInt64 = 42
    mutating func next() -> UInt64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return seed
    }
}
