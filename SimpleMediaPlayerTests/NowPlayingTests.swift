import Foundation
import NowPlaying
import Observation
import Synchronization
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct NowPlayingTests {
    @Test func onlyTheSelectedItemsAvailableMetadataIsPublished() async throws {
        let first = track("First")
        first.artist = "Artist"
        first.artworkData = Data([1])
        let movie = track("Movie", video: true)
        movie.duration = 0
        let player = makePlayerFixture(urlsByID: urls([first, movie])).player
        #expect(player.content == nil)
        #expect(player.playbackSnapshot == nil)
        #expect(player.commands.isEmpty)
        await player.playAndWait(item: first, in: [first, movie])
        let audio = try #require(player.content as? GenericContent)
        #expect(audio.id == first.id.uuidString)
        #expect(audio.title == first.title)
        #expect(audio.subtitle == first.artist)
        #expect(audio.type == .audio)
        if case .finite(let length) = audio.duration {
            #expect(length == first.duration)
        } else {
            Issue.record("Missing finite duration")
        }
        #expect(audio.artwork?.id == first.artworkID?.uuidString)
        first.artworkData = nil
        #expect(player.content?.artwork == nil)
        await player.playAndWait(item: movie, in: [first, movie])
        let video = try #require(player.content as? GenericContent)
        #expect(video.title == movie.title)
        #expect(video.type == .video)
        #expect(video.subtitle == nil)
        #expect(video.duration == nil)
        #expect(video.artwork == nil)
        #expect(player.availableCommands?.actions.contains(.seek) == false)
        player.stop()
        #expect(player.content == nil)
        #expect(player.playbackSnapshot == nil)
    }

    @Test func clockTicksDoNotRepublishMetadataSnapshotsOrCommands() async throws {
        let item = track("Song")
        let (player, audio, _, _) = makePlayerFixture(urlsByID: urls([item]))
        audio.hasStartedOutput = false
        await player.playAndWait(item: item, in: [item])
        expectState(.buffering, elapsed: 0, player: player)
        audio.hasStartedOutput = true
        audio.onOutputStarted?()
        expectState(.playing(), elapsed: 0, player: player)
        let changed = Mutex(false)
        withObservationTracking {
            _ = player.content
            _ = player.playbackSnapshot
            _ = player.commands
        } onChange: {
            changed.withLock { $0 = true }
        }
        for tick in 1...60 {
            audio.currentTime = Double(tick) / 30
            player.synchronizePlaybackClock()
        }
        #expect(!changed.withLock { $0 })
        expectState(.playing(), elapsed: 0, player: player)
        let before = Date()
        player.setPlaybackRate(1.5)
        #expect(changed.withLock { $0 })
        #expect(player.nowPlayingPosition.timestamp >= before)
        expectState(.playing(rate: 1.5), elapsed: 2, player: player, rate: 1.5)
        player.seek(to: 24)
        expectState(.playing(rate: 1.5), elapsed: 24, player: player, rate: 1.5)
        player.pause()
        expectState(.paused, elapsed: 24, player: player, rate: 1.5)
        player.stop()
        expectState(.stopped, elapsed: 0, player: player, rate: 1.5)
        #expect(player.content?.id == item.id.uuidString)
        #expect(player.availableCommands?.actions.contains(.play) == true)
        player.clearCurrentItem()
        #expect(player.content == nil)
        #expect(player.playbackSnapshot == nil)
        #expect(player.commands.isEmpty)
    }

    @Test func videoDoesNotInheritAnAudioRateOrALateOutputCallback() async {
        let item = track("Movie", video: true)
        let (player, audio, _, _) = makePlayerFixture(urlsByID: urls([item]))
        player.setPlaybackRate(1.5)
        await player.playAndWait(item: item, in: [item])
        player.seek(to: 16)
        audio.currentTime = 42
        audio.onOutputStarted?()
        expectState(.playing(), elapsed: 16, player: player)
    }

    @Test func commandsFollowQueueEdgesRepeatAndRestartThreshold() async throws {
        let first = track("First")
        let last = track("Last")
        let (player, audio, _, _) = makePlayerFixture(urlsByID: urls([first, last]))
        await player.playAndWait(item: first, in: [first, last])
        let start = try #require(player.availableCommands)
        #expect(start.actions == [.pause, .toggle, .next, .seek])
        #expect(player.commands.count == start.actions.count)
        try player.performCommand(.seek, offered: start, time: 4)
        let later = try #require(player.availableCommands)
        #expect(later.actions.contains(.previous))
        try player.performCommand(.previous, offered: later)
        #expect(audio.seekRequests.map(\.time) == [4, 0])
        try player.performCommand(.next, offered: start)
        #expect(throws: MediaSessionError.invalidState) { try player.performCommand(.next, offered: start) }
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === last)
        #expect(audio.playCallCount == 2)
        player.playbackQueue.repeatMode = .one
        #expect(player.availableCommands?.actions == [.pause, .toggle, .previous, .seek])
        player.playbackQueue.repeatMode = .all
        let wrap = try #require(player.availableCommands)
        #expect(wrap.actions.contains(.next))
        try player.performCommand(.next, offered: wrap)
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === first)
        #expect(audio.playCallCount == 3)
    }

    @Test func removingAnUpcomingEntryCannotRedirectAnOldCommand() async throws {
        let queue = [track("One"), track("Two"), track("Three")]
        let player = makePlayerFixture(urlsByID: urls(queue)).player
        await player.playAndWait(item: queue[0], in: queue)
        let original = try #require(player.availableCommands)
        player.removeDeletedItems([queue[1].id])
        #expect(throws: MediaSessionError.invalidState) { try player.performCommand(.next, offered: original) }
        #expect(player.currentItem === queue[0])
        #expect(player.isPlaying)
    }

    @Test func loadingPauseReplacementAndDeletionRejectStaleCommands() async throws {
        let first = track("First")
        let second = track("Second")
        let (player, audio, _, _) = makePlayerFixture(urlsByID: urls([first, second]))
        player.play(item: first, in: [first, second])
        let pending = try #require(player.pendingPlaybackStart)
        let loading = try #require(player.availableCommands)
        try player.performCommand(.pause, offered: loading)
        let paused = try #require(player.availableCommands)
        await pending.value
        #expect(audio.playCallCount == 0)
        #expect(throws: MediaSessionError.invalidState) { try player.performCommand(.toggle, offered: loading) }
        await player.playAndWait(item: second, in: [first, second])
        #expect(throws: MediaSessionError.invalidState) { try player.performCommand(.play, offered: paused) }
        try player.performCommand(.toggle, offered: try #require(player.availableCommands))
        let resume = try #require(player.availableCommands)
        player.removeDeletedItems([second.id])
        #expect(throws: MediaSessionError.invalidState) { try player.performCommand(.play, offered: resume) }
        #expect(player.content == nil)
        #expect(player.playbackSnapshot == nil)
        #expect(player.commands.isEmpty)
        #expect(audio.playCallCount == 1)
    }

    private func expectState(
        _ state: MediaPlaybackSnapshot.PlaybackState, elapsed: TimeInterval, player: PlayerViewModel, rate: Float = 1
    ) {
        let snapshot = MediaPlaybackSnapshot(
            state: state, defaultPlaybackRate: rate,
            elapsedTime: elapsed, timestamp: player.nowPlayingPosition.timestamp
        )
        #expect(player.playbackSnapshot == snapshot)
    }

    private func track(_ title: String, video: Bool = false) -> MediaItem {
        MediaItem(title: title, duration: 60, isVideo: video, bookmarkData: Data(), fileName: title)
    }

    private func urls(_ items: [MediaItem]) -> [UUID: URL] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, URL(fileURLWithPath: "/tmp/\($0.fileName).wav")) })
    }
}
