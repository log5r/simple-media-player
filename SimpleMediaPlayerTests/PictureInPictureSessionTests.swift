import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct PictureInPictureSessionTests {
    @Test func unavailableAudioOrFailedStartKeepsNormalPlayer() async throws {
        let movie = makeItem()
        let audio = makeItem(video: false)
        let url = try videoURL()
        let fixture = makePlayerFixture(urlsByID: [movie.id: url, audio.id: url])
        let model = fixture.player
        let session = model.pictureInPicture
        let source = FakePictureSource(player: fixture.video.player)
        let queue = [movie, audio]
        await model.playAndWait(item: audio, in: queue)
        fixture.video.player.replaceCurrentItem(with: AVPlayerItem(url: url))
        session.start(source, model: model) {}
        #expect(source.starts == 0)
        await model.playAndWait(item: movie, in: queue)
        source.isPossible = false
        session.start(source, model: model) {}
        #expect(source.starts == 0)
        source.isPossible = true
        session.start(source, model: model) {}
        session.start(source, model: model) {}
        #expect(session.state == .starting && source.starts == 1)
        session.finished(source)
        #expect(session.state == .idle)
        #expect(model.isPlaying && fixture.video.playCallCount == 1)
    }

    @Test func libraryAndViewRecreationKeepTheSamePlayerAndPausedPosition() async throws {
        let movie = makeItem()
        let url = try videoURL()
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        let model = fixture.player
        let session = model.pictureInPicture
        await model.playAndWait(item: movie, in: [movie])
        fixture.video.player.replaceCurrentItem(with: AVPlayerItem(url: url))
        model.seek(to: 1)
        model.pause()
        var restored = false
        weak var retained: FakePictureSource?
        do {
            let source = FakePictureSource(player: fixture.video.player)
            retained = source
            session.start(source, model: model) { restored = true }
            session.started(source)
            model.showVideoArea = false
        }
        let original = try #require(retained)
        session.start(FakePictureSource(player: fixture.video.player), model: model) {}
        #expect(session.restoreInterface(for: original))
        #expect(restored && model.showVideoArea)
        session.stop()
        #expect(original.stops == 1 && session.state == .stopping)
        session.finished(original)
        #expect(model.isPaused && model.currentTime == 1)
        #expect(fixture.video.playCallCount == 1)
    }

    enum Change: CaseIterable { case deletion, next, end, reload, failure }

    @Test(arguments: Change.allCases)
    func lateCallbacksCannotAffectTheNextVideo(_ change: Change) async throws {
        let first = makeItem()
        let second = makeItem()
        let queue = [first, second]
        let url = try videoURL()
        let fixture = makePlayerFixture(urlsByID: [first.id: url, second.id: url])
        let model = fixture.player
        let session = model.pictureInPicture
        await model.playAndWait(item: first, in: queue)
        fixture.video.player.replaceCurrentItem(with: AVPlayerItem(url: url))
        let source = FakePictureSource(player: fixture.video.player)
        session.start(source, model: model) { Issue.record("Restored superseded video") }
        session.started(source)
        switch change {
        case .deletion: model.removeDeletedItems([first.id])
        case .next: model.next()
        case .end: fixture.video.onFinished?()
        case .reload: model.play(item: first, in: queue)
        case .failure: fixture.video.onError?("failed")
        }
        #expect(source.detached && session.state == .idle)
        if change == .deletion || change == .failure { model.play(item: second, in: queue) }
        await model.pendingPlaybackStart?.value
        let current = FakePictureSource(player: fixture.video.player)
        session.start(current, model: model) {}
        session.started(current)
        session.finished(source)
        #expect(!session.restoreInterface(for: source))
        #expect(model.isPlaying && session.state == .active)
        model.clearCurrentItem()
    }

    @Test func playerRateChangesPropagateAndNaturalEndStillAdvancesOnce() async throws {
        let url = try videoURL()
        let movie = makeItem()
        let next = makeItem(video: false)
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        let audio = FakeAudioEngine()
        let model = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [movie.id: url, next.id: url]),
            audioEngine: audio, videoService: service, startsClock: false
        )
        defer { model.clearCurrentItem() }
        await model.playAndWait(item: movie, in: [movie, next])
        try await waitFor { service.currentTime > 0 }
        let source = FakePictureSource(player: service.player)
        model.pictureInPicture.start(source, model: model) {}
        model.pictureInPicture.started(source)
        service.player.pause()
        try await waitFor { model.isPaused }
        let middle = CMTime(seconds: 1.3, preferredTimescale: 600)
        await service.player.seek(to: middle, toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitFor { abs(model.currentTime - 1.3) < 0.05 }
        #expect(model.isPaused && abs(model.nowPlayingPosition.elapsed - 1.3) < 0.05)
        service.player.play()
        try await waitFor { model.isPlaying }
        model.seek(to: service.duration - 0.2)
        try await waitFor { audio.playCallCount == 1 }
        #expect(source.detached && model.currentItem?.id == next.id)
    }

    private func makeItem(video: Bool = true) -> MediaItem {
        MediaItem(title: "Test", duration: 2.5, isVideo: video, bookmarkData: Data(), fileName: "test")
    }

    private func videoURL() throws -> URL {
        try #require(Bundle.allBundles.compactMap {
            $0.url(forResource: "fragmented-video", withExtension: "mp4")
        }.first)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

@MainActor
private final class FakePictureSource: PictureInPictureControlling {
    let player: AVPlayer?
    var isPossible = true
    var starts = 0
    var stops = 0
    var detached = false

    init(player: AVPlayer) { self.player = player }
    func start(_ session: PictureInPictureSession) { starts += 1 }
    func stop() { stops += 1 }
    func detach() { detached = true }
}
