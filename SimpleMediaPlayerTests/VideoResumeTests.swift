import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

// Test doubles deliver onFinished directly, without the service's intermediate notification.
extension VideoPlaybackControlling {
    var hasReachedNaturalEnd: Bool { false }
}

@MainActor
struct VideoResumeTests {
    enum Checkpoint: CaseIterable { case pause, changeMovie, background, stop }

    @Test(arguments: Checkpoint.allCases)
    func reopenedLibraryOffersTheLastCheckpoint(_ checkpoint: Checkpoint) async throws {
        let storage = try ArtworkStorageTestDirectory()
        defer { storage.remove() }
        let id = UUID()
        defer { VideoResumePosition.remove(for: id) }
        do {
            let container = try storage.makeContainer()
            let movie = makeItem(id: id)
            let other = makeItem()
            container.mainContext.insert(movie)
            container.mainContext.insert(other)
            try container.mainContext.save()
            let fixture = makePlayerFixture(urlsByID: [id: url, other.id: url])
            let player = fixture.player
            fixture.video.duration = 120
            await player.playAndWait(item: movie, in: [movie, other])
            fixture.video.currentTime = 32.75
            player.synchronizePlaybackClock()
            #expect(VideoResumePosition.seconds(for: id) == 0)
            switch checkpoint {
            case .pause: player.pause()
            case .changeMovie:
                player.next()
                await player.pendingPlaybackStart?.value
                #expect(player.currentItem === other)
                #expect(player.isPlaying)
            case .background: player.setInBackground(true)
            case .stop: player.stop()
            }
            #expect(VideoResumePosition.seconds(for: id) == 32.75)
        }
        let reopened = try storage.makeContainer()
        let items = try reopened.mainContext.fetch(FetchDescriptor<MediaItem>())
        let movie = try #require(items.first { $0.id == id })
        let fixture = makePlayerFixture(urlsByID: [id: url])
        let player = fixture.player
        fixture.video.duration = 120
        await player.playAndWait(item: movie, in: [movie])
        let prompt = try #require(player.videoResume.prompt)
        #expect(prompt.time == 32.75)
        #expect(!player.isPlaying)
        #expect(fixture.video.playCallCount == 0)
        player.chooseVideoStart(prompt, fromBeginning: false)
        player.showVideoArea = false
        player.showVideoArea = true
        player.pause()
        player.resume()
        #expect(player.isPlaying)
        #expect(fixture.video.seekTimes == [32.75])
        #expect(player.videoResume.prompt == nil)
    }

    @Test func startFromBeginningAndNaturalFinishBothDiscardOldPositions() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeSavedMovie(in: storage)
        let id = movie.id
        defer { VideoResumePosition.remove(for: id) }
        let fixture = makePlayerFixture(urlsByID: [id: url])
        fixture.video.duration = 120
        let player = fixture.player
        await player.playAndWait(item: movie, in: [movie])
        let cancelled = try #require(player.videoResume.prompt)
        player.cancelVideoResume(cancelled)
        player.resume()
        player.chooseVideoStart(cancelled, fromBeginning: false)
        #expect(!player.isPlaying)
        let prompt = try #require(player.videoResume.prompt)
        player.chooseVideoStart(prompt, fromBeginning: true)
        #expect(player.isPlaying)
        #expect(fixture.video.seekTimes.isEmpty)
        #expect(VideoResumePosition.seconds(for: id) == 0)

        player.seek(to: 62)
        player.pause()
        #expect(VideoResumePosition.seconds(for: id) == 62)
        player.resume()
        fixture.video.onFinished?() // The last timer sample can still be well before the end.
        #expect(VideoResumePosition.seconds(for: id) == 0)
        await player.playAndWait(item: movie, in: [movie])
        #expect(player.videoResume.prompt == nil)
        #expect(player.isPlaying)
    }

    @Test(arguments: [0.0, 24, 50])
    func shorterOrUnknownLoadedDurationNeverSeeksPastEnd(_ length: TimeInterval) async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeSavedMovie(in: storage)
        defer { VideoResumePosition.remove(for: movie.id) }
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        fixture.video.duration = length
        await fixture.player.playAndWait(item: movie, in: [movie])
        #expect(fixture.player.isPlaying)
        #expect(fixture.player.videoResume.prompt == nil)
        #expect(fixture.video.seekTimes.isEmpty)
        if length > 0 { #expect(VideoResumePosition.seconds(for: movie.id) == 0) }
    }

    enum Replacement: CaseIterable { case stop, clear, otherMovie, reload, seek, seekToZero }

    @Test(arguments: Replacement.allCases, [false, true])
    func laterActionsSupersedeLookupAndPresentedChoice(_ action: Replacement, afterLoad: Bool) async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeSavedMovie(in: storage)
        let other = makeItem()
        storage.context.insert(other)
        defer { VideoResumePosition.remove(for: movie.id) }
        let fixture = makePlayerFixture(urlsByID: [movie.id: url, other.id: url])
        fixture.video.duration = 120
        let player = fixture.player
        player.play(item: movie, in: [movie, other])
        let pending = try #require(player.pendingPlaybackStart)
        if afterLoad { await pending.value }
        let prompt = player.videoResume.prompt
        #expect((prompt != nil) == afterLoad)
        switch action {
        case .stop: player.stop()
        case .clear: player.clearCurrentItem()
        case .otherMovie: player.next()
        case .reload: player.play(item: movie, in: [movie])
        case .seek: player.seek(to: 17)
        case .seekToZero: player.seek(to: 0)
        }
        await pending.value
        await player.pendingPlaybackStart?.value
        if let prompt { player.chooseVideoStart(prompt, fromBeginning: false) }
        #expect(!fixture.video.seekTimes.contains(50))
        #expect(player.currentTime == (action == .seek ? 17 : 0))
        #expect((player.videoResume.prompt != nil) == (action == .reload))
        if action == .otherMovie { #expect(player.currentItem === other) }
        if action == .stop || action == .clear { #expect(!player.isPlaying) }
    }

    @Test func pauseWhileLoadingKeepsTheCheckpointAndPausedSeekSupersedesThePrompt() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeSavedMovie(in: storage)
        defer { VideoResumePosition.remove(for: movie.id) }
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        fixture.video.duration = 120
        let player = fixture.player
        player.play(item: movie, in: [movie])
        player.pause()
        await player.pendingMediaLoad?.value
        #expect(player.isPaused)
        #expect(player.videoResume.prompt == nil)
        #expect(VideoResumePosition.seconds(for: movie.id) == 50)
        player.resume()
        let prompt = try #require(player.videoResume.prompt)
        player.seek(to: 19)
        player.chooseVideoStart(prompt, fromBeginning: false)
        #expect(fixture.video.seekTimes == [19])
        #expect(player.isPaused)
        #expect(!player.isPlaying)
        player.resume()
        #expect(player.isPlaying)
    }

    enum FailurePoint: CaseIterable { case beforeFirstStart, atPrompt, afterStart, seekAfterFailure }

    @Test(arguments: FailurePoint.allCases)
    func retryOffersOnlyAnOutstandingChoice(_ point: FailurePoint) async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeSavedMovie(in: storage)
        defer { VideoResumePosition.remove(for: movie.id) }
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        fixture.video.duration = 120
        let player = fixture.player
        player.play(item: movie, in: [movie])
        if point == .beforeFirstStart {
            player.pause()
            await player.pendingMediaLoad?.value
        } else {
            await player.pendingPlaybackStart?.value
        }
        let prompt = player.videoResume.prompt
        if point == .afterStart {
            player.chooseVideoStart(try #require(prompt), fromBeginning: false)
            player.seek(to: 81)
        }
        fixture.video.onError?("Video failed")
        #expect(player.videoResume.prompt == nil)
        if point == .seekAfterFailure { player.seek(to: 0) }
        player.resume()
        await player.pendingPlaybackStart?.value
        if let prompt { player.chooseVideoStart(prompt, fromBeginning: false) }
        switch point {
        case .beforeFirstStart, .atPrompt:
            #expect(player.videoResume.prompt?.time == 50)
            #expect(!player.isPlaying)
        case .afterStart, .seekAfterFailure:
            #expect(player.videoResume.prompt == nil)
            #expect(player.isPlaying)
            #expect(player.currentTime == (point == .afterStart ? 81 : 0))
        }
    }

    @Test func deletingMovieOnlyClearsItsPositionAfterCommit() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let movie = makeItem()
        storage.context.insert(movie)
        try storage.context.save()
        let id = movie.id
        defer { VideoResumePosition.remove(for: id) }
        let fixture = makePlayerFixture(urlsByID: [id: url])
        fixture.video.duration = 120
        let player = fixture.player
        await player.playAndWait(item: movie, in: [movie])
        player.seek(to: 12)
        player.pause()
        let failing = LibraryService(
            mediaDirectoryURL: storage.mediaDirectory, removalJournal: storage.journal,
            saveContext: { _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        #expect(throws: CocoaError.self) { try failing.delete(movie, from: storage.context) }
        #expect(VideoResumePosition.seconds(for: id) == 12)
        let cleanup = try storage.service.delete(movie, from: storage.context)
        player.removeDeletedItems([id])
        await cleanup?.value
        #expect(VideoResumePosition.seconds(for: id) == 0)
    }

    @Test func musicAndTemporaryMoviesAreExcluded() async throws {
        let storage = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { storage.remove() }
        let song = makeItem(isVideo: false)
        storage.context.insert(song)
        let temporary = makeItem()
        let fixture = makePlayerFixture(urlsByID: [song.id: url, temporary.id: url])
        let player = fixture.player
        await player.playAndWait(item: song, in: [song])
        player.seek(to: 22)
        player.pause()
        let session = TransientPlaybackSession(
            directory: storage.directory.appendingPathComponent("session"), items: [temporary]
        )
        player.play(transientSession: session)
        await player.pendingPlaybackStart?.value
        player.seek(to: 24)
        player.pause()
        player.clearCurrentItem()
        #expect(VideoResumePosition.seconds(for: song.id) == 0)
        #expect(VideoResumePosition.seconds(for: temporary.id) == 0)
    }

    private let url = URL(fileURLWithPath: "/tmp/movie.mov")
}

private extension VideoResumeTests {
    func makeSavedMovie(in storage: BookmarkFixture) -> MediaItem {
        let movie = makeItem()
        storage.context.insert(movie)
        VideoResumePosition.save(50, for: movie.id)
        return movie
    }

    func makeItem(id: UUID = UUID(), isVideo: Bool = true) -> MediaItem {
        MediaItem(
            id: id, title: "Movie", duration: 120, isVideo: isVideo, bookmarkData: Data(),
            fileName: "\(id).mov"
        )
    }
}
