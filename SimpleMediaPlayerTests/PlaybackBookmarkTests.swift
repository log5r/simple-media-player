import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct PlaybackBookmarkTests {
    @Test func selectingAnotherTrackWhileResolutionIsBlockedLoadsOnlyTheNewTrack() async throws {
        let recorder = BookmarkResolutionRecorder(blockTimeout: .seconds(5), blocking: { $0 == 1 })
        let fixture = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); fixture.remove() }
        let file = try fixture.makeAudio(named: "song.wav", frameCount: 441)
        let first = try fixture.insertItem(copying: file)
        let next = try fixture.insertItem(copying: file)
        let audio = FakeAudioEngine()
        let player = makePlayer(fixture, audio: audio)
        defer { player.clearCurrentItem() }

        player.play(item: first, in: [first, next])
        try await recorder.waitForCalls(1)
        let old = player.pendingPlaybackStart
        #expect(recorder.mainThreadCount == 0)
        #expect(recorder.blockedCallCount == 1)
        #expect(player.canPause)
        #expect(!player.isPlaying)
        player.next()
        await player.pendingPlaybackStart?.value
        #expect(player.isPlaying)
        #expect(player.currentItem === next)
        #expect(recorder.blockedCallCount == 1)
        recorder.release()
        await old?.value
        #expect(audio.loadedURLs == [fixture.mediaDirectory.appendingPathComponent(next.fileName)])
        #expect(audio.playCallCount == 1)
    }

    private func makePlayer(
        _ fixture: BookmarkFixture, audio: FakeAudioEngine, video: FakeVideoService? = nil
    ) -> PlayerViewModel {
        PlayerViewModel(
            libraryService: fixture.service, audioEngine: audio, videoService: video ?? FakeVideoService(),
            startsClock: false, musicAnalysis: MusicAnalysisController(analyze: { _ in throw CancellationError() })
        )
    }
}

extension PlaybackBookmarkTests {
    enum Interruption: CaseIterable { case stop, clear, reset, replace, delete }

    @Test(arguments: Interruption.allCases)
    func invalidatedLookupCannotLoadOrPlay(_ action: Interruption) async throws {
        let recorder = BookmarkResolutionRecorder(blocking: { $0 == 1 })
        let fixture = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); fixture.remove() }
        let item = try fixture.insertItem(copying: fixture.makeAudio(named: "song.wav", frameCount: 441))
        let audio = FakeAudioEngine()
        let player = makePlayer(fixture, audio: audio)
        defer { player.clearCurrentItem() }
        player.play(item: item, in: [item])
        try await recorder.waitForCalls(1)
        let start = try #require(player.pendingPlaybackStart)
        #expect(recorder.blockedCallCount == 1)
        switch action {
        case .stop: player.stop()
        case .clear: player.clearCurrentItem()
        case .reset: player.resetAudioEngine()
        case .replace: item.bookmarkData = Data([42])
        case .delete:
            fixture.context.delete(item)
            try fixture.context.save()
        }
        recorder.release()
        await start.value
        #expect(audio.loadedURLs.isEmpty)
        #expect(audio.playCallCount == 0)
        #expect(!player.isPreparingPlayback && !player.isPlaying)
        #expect(player.errorMessage == nil)
        if action == .stop || action == .reset {
            #expect(player.canResume)
            player.resume()
            await player.pendingPlaybackStart?.value
            #expect(recorder.workerCount == 2)
            #expect(audio.playCallCount == 1)
        } else {
            #expect(player.currentItem == nil)
        }
    }

    @Test(arguments: [false, true])
    func pauseKeepsTheLastSeekButDoesNotStartPlayback(isVideo: Bool) async throws {
        let recorder = BookmarkResolutionRecorder(blocking: { _ in true })
        let fixture = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); fixture.remove() }
        let item = try fixture.insertItem(copying: fixture.makeAudio(named: "song.wav", frameCount: 441))
        item.isVideo = isVideo
        item.duration = 20
        let audio = FakeAudioEngine()
        let video = FakeVideoService()
        let player = makePlayer(fixture, audio: audio, video: video)
        defer { player.clearCurrentItem() }
        player.play(item: item, in: [item])
        try await recorder.waitForCalls(1)
        let start = try #require(player.pendingPlaybackStart)
        player.pause()
        player.seek(to: 5)
        player.seek(to: 9)
        player.synchronizePlaybackClock()
        #expect(player.currentTime == 9)
        #expect(audio.seekRequests.isEmpty && video.seekTimes.isEmpty)
        recorder.release()
        await start.value
        #expect(player.isPaused && !player.isPlaying)
        #expect(audio.playCallCount + video.playCallCount == 0)
        #expect((isVideo ? video.seekTimes : audio.seekRequests.map(\.time)) == [9])
        player.resume()
        #expect(audio.playCallCount + video.playCallCount == 1)
        #expect(recorder.workerCount == 1)
    }
}
