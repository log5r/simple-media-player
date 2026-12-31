import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct QueuePreloadTests {
    @Test func candidateFollowsOccurrenceAndRepeatWithoutMovingPlayback() async throws {
        let tracks = ["A", "B", "C"].map(item)
        let fixture = makePlayerFixture(urlsByID: Dictionary(uniqueKeysWithValues: tracks.map {
            ($0.id, URL(fileURLWithPath: "/queue-tests/\($0.fileName)"))
        }))
        let player = fixture.player
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: tracks[0], in: tracks)
        player.seek(to: 4)
        let firstRequest = try #require(player.nextAudio)
        #expect(firstRequest.target.item === tracks[1])
        player.enqueue(tracks[1], at: .next)
        let duplicate = try #require(player.nextAudio)
        #expect(duplicate.entryID != firstRequest.entryID)
        #expect(duplicate.target.item === tracks[1])
        player.playbackQueue.moveUpcoming(duplicate.entryID, by: 1)
        #expect(player.nextAudio?.entryID == firstRequest.entryID)
        player.removeDeletedItems([tracks[1].id])
        #expect(player.nextAudio?.target.item === tracks[2])
        player.playbackQueue.repeatMode = .one
        #expect(player.nextAudio?.target.item === tracks[0])
        player.playbackQueue.repeatMode = .off
        #expect(player.currentItem === tracks[0])
        #expect(player.currentTime == 4)
        #expect(fixture.audio.playCallCount == 1)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === tracks[2])
        #expect(player.nextAudio == nil)
        player.playbackQueue.repeatMode = .all
        #expect(player.nextAudio?.target.item === tracks[0])
        let video = item("Movie")
        video.isVideo = true
        player.enqueue(video, at: .next)
        #expect(player.nextAudio == nil)
    }

    @Test(arguments: [true, false])
    func completedLookupIsUsedForTheNextOccurrenceOnly(automatic: Bool) async throws {
        let recorder = BookmarkResolutionRecorder()
        let files = try BookmarkFixture(recorder: recorder)
        defer { files.remove() }
        let file = try files.makeAudio(named: "source.wav", frameCount: 4_410)
        let first = try files.insertItem(copying: file)
        let next = try files.insertItem(copying: file)
        let audio = FakeAudioEngine()
        let player = makePlayer(files, audio: audio)
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: first, in: [first, next])
        await player.nextAudio?.resolution?.value
        await player.nextAudio?.audio?.task.value
        try #require(player.nextAudio?.audio?.version != nil)
        #expect(recorder.workerCount == 2)
        #expect(audio.loadedURLs.count == 1)
        if automatic { audio.onFinished?() } else { player.next() }
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === next)
        #expect(recorder.workerCount == 2)
        #expect(audio.loadedURLs.last?.lastPathComponent == next.fileName)
        #expect(audio.playCallCount == 2)
    }

    @Test func blockedSpeculationNeverBlocksForegroundOrRestartsPausedPlayback() async throws {
        let recorder = BookmarkResolutionRecorder(blocking: { $0 == 2 })
        let files = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); files.remove() }
        let file = try files.makeAudio(named: "source.wav", frameCount: 4_410)
        let first = try files.insertItem(copying: file)
        let next = try files.insertItem(copying: file)
        let audio = FakeAudioEngine()
        let player = makePlayer(files, audio: audio)
        defer { player.clearCurrentItem() }
        await player.playAndWait(item: first, in: [first, next])
        try await recorder.waitForCalls(2)
        let old = player.nextAudio?.resolution
        player.pause()
        #expect(player.nextAudio == nil)
        player.seek(to: 0.05)
        await old?.value
        #expect(player.isPaused && audio.playCallCount == 1)
        player.resume()
        #expect(player.nextAudio?.target.item === next)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.currentItem === next && player.isPlaying)
        #expect(recorder.blockedCallCount == 1)
        #expect(recorder.mainThreadCount == 0)
        recorder.release()
        #expect(audio.loadedURLs.count == 2)
        #expect(player.nextAudio == nil)
    }

    @Test func reloadAndNormalizationChangesInvalidateEarlierWork() async throws {
        let first = item("first")
        let next = item("next")
        let fixture = makePlayerFixture(urlsByID: [
            first.id: URL(fileURLWithPath: "/first"), next.id: URL(fileURLWithPath: "/next")
        ])
        let player = fixture.player
        let tracks = [first, next]
        await player.playAndWait(item: first, in: tracks)
        let initial = try #require(player.nextAudio)
        player.setVolumeNormalizationEnabled(true)
        #expect(player.nextAudio !== initial)
        #expect(player.nextAudio?.normalize == true)
        player.setVolumeNormalizationEnabled(false)
        #expect(player.nextAudio?.normalize == false)
        await player.playAndWait(item: first, in: tracks)
        #expect(player.nextAudio?.generation != initial.generation)
        player.stop()
        #expect(player.nextAudio == nil)
        player.resume()
        #expect(player.nextAudio?.target.item === next)
        player.clearCurrentItem()
        #expect(player.nextAudio == nil)
    }

    private func item(_ title: String) -> MediaItem {
        MediaItem(title: title, duration: 10, isVideo: false, bookmarkData: Data(), fileName: title + ".wav")
    }

    private func makePlayer(_ fixture: BookmarkFixture, audio: FakeAudioEngine) -> PlayerViewModel {
        PlayerViewModel(
            libraryService: fixture.service, audioEngine: audio, videoService: FakeVideoService(),
            startsClock: false, musicAnalysis: MusicAnalysisController(analyze: { _ in throw CancellationError() })
        )
    }
}
