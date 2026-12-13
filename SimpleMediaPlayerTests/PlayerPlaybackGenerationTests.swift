import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct PlayerPlaybackGenerationTests {
    enum VideoReplacement: CaseIterable { case stop, clear, audio, video, reload }

    @Test(arguments: VideoReplacement.allCases)
    func supersededVideoLoadNeverStarts(_ action: VideoReplacement) async throws {
        let movie = makeItem(title: "Movie", isVideo: true)
        let next = makeItem(title: "Next", isVideo: action == .video)
        let movieURL = URL(fileURLWithPath: "/tmp/movie.mov")
        let nextURL = URL(fileURLWithPath: "/tmp/next.mov")
        let fixture = makePlayerFixture(urlsByID: [movie.id: movieURL, next.id: nextURL])
        let player = fixture.player
        player.play(item: movie, in: [movie])
        let oldLoad = try #require(player.pendingMediaLoad)

        // Keep the main actor until the first selection has been superseded.
        switch action {
        case .stop: player.stop()
        case .clear: player.clearCurrentItem()
        case .audio, .video: player.play(item: next, in: [next])
        case .reload: player.play(item: movie, in: [movie])
        }
        await oldLoad.value
        await player.pendingPlaybackStart?.value
        let expected = action == .reload ? [movieURL] : (action == .video ? [nextURL] : [])
        #expect(fixture.video.loadedURLs == expected)
        #expect(fixture.video.playCallCount == expected.count)
        #expect(fixture.audio.playCallCount == (action == .audio ? 1 : 0))
        #expect(player.formatInfo == .empty)
    }

    @Test func pausedVideoLoadAppliesOnlyTheLatestSeekBeforeResuming() async throws {
        let movie = makeItem(title: "Movie", isVideo: true)
        let fixture = makePlayerFixture(urlsByID: [movie.id: URL(fileURLWithPath: "/tmp/movie.mov")])
        let player = fixture.player
        player.play(item: movie, in: [movie])
        let load = try #require(player.pendingMediaLoad)
        player.pause()
        player.seek(to: 5)
        player.seek(to: 12)
        player.synchronizePlaybackClock()
        #expect(fixture.video.seekTimes.isEmpty)
        await load.value

        #expect(player.isPaused)
        #expect(player.currentTime == 12)
        #expect(fixture.video.seekTimes == [12])
        #expect(fixture.video.playCallCount == 0)
        player.resume()
        #expect(fixture.video.loadedURLs.count == 1)
        #expect(fixture.video.playCallCount == 1)
    }

    @Test func earlierVideoFormatCannotReplaceTheCurrentDisplay() async throws {
        let movie = makeItem(title: "Movie", isVideo: true)
        let fixture = makePlayerFixture(urlsByID: [movie.id: URL(fileURLWithPath: "/tmp/movie.mov")])
        let player = fixture.player
        await player.playAndWait(item: movie, in: [movie])
        let previousFormat = try #require(fixture.video.onFormatLoaded)
        await player.playAndWait(item: movie, in: [movie])
        let currentFormat = MediaFormatInfo(sampleRateHz: 48_000, bitrateKbps: 192)
        fixture.video.onFormatLoaded?(currentFormat)
        previousFormat(MediaFormatInfo(sampleRateHz: 44_100, bitrateKbps: 128))
        #expect(player.formatInfo == currentFormat)
        player.stop()
        #expect(player.formatInfo == .empty)
    }

    @Test func failureDuringVideoLoadCancelsStartAndCannotAffectRetry() async throws {
        let movie = makeItem(title: "Movie", isVideo: true)
        let video = DelayedVideoLoadService()
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [movie.id: URL(fileURLWithPath: "/tmp/movie.mov")]),
            audioEngine: FakeAudioEngine(), videoService: video, startsClock: false
        )
        player.play(item: movie, in: [movie])
        let firstStart = try #require(player.pendingPlaybackStart)
        await video.waitUntilLoading()
        let failed = try #require(video.onError)
        failed("Cannot load movie")
        #expect(player.errorMessage == "Cannot load movie")
        #expect(player.canResume)
        #expect(!player.canPause)
        video.completeLoading()
        await firstStart.value
        #expect(video.playCallCount == 0)

        player.errorMessage = nil
        player.resume()
        let retry = try #require(player.pendingPlaybackStart)
        await video.waitUntilLoading()
        failed("First load failed again")
        video.completeLoading()
        await retry.value
        #expect(video.playCallCount == 1)
        #expect(player.isPlaying)
        #expect(player.errorMessage == nil)
    }

    @Test func reloadingTheSameItemInvalidatesAnEarlierSeekTarget() async {
        let item = makeItem(title: "Same item")
        let url = URL(fileURLWithPath: "/tmp/generation-audio.wav")
        let fixture = makePlayerFixture(urlsByID: [item.id: url])
        await fixture.player.playAndWait(item: item, in: [item])
        let target = captureSeekTarget(from: fixture.player)
        fixture.player.seek(to: 12)

        await fixture.player.playAndWait(item: item, in: [item])

        #expect(fixture.player.currentItem?.id == target.itemID)
        #expect(fixture.player.currentTime == 0)
        #expect(fixture.audio.loadedURLs == [url, url])
        #expect(!target.isValid(
            itemID: fixture.player.currentItem?.id, generation: fixture.player.playbackGeneration
        ))
    }

    @Test(arguments: PlaybackGenerationInvalidation.allCases)
    func playbackInvalidationRejectsAnEarlierSeekTarget(_ invalidation: PlaybackGenerationInvalidation) async {
        let item = makeItem(title: "Before invalidation")
        let fixture = makePlayerFixture(urlsByID: [item.id: URL(fileURLWithPath: "/tmp/generation-audio.wav")])
        await fixture.player.playAndWait(item: item, in: [item])
        let target = captureSeekTarget(from: fixture.player)

        switch invalidation {
        case .stop:
            fixture.player.stop()
        case .clear:
            fixture.player.clearCurrentItem()
        case .engineReset:
            fixture.player.resetAudioEngine()
        case .decodeFailure:
            fixture.audio.onError?(.preparation("decode failed"))
        case .resolutionFailure:
            fixture.player.play(item: makeItem(title: "Missing"), in: [])
        }

        #expect(fixture.player.playbackGeneration != target.generation)
        #expect(!target.isValid(
            itemID: fixture.player.currentItem?.id, generation: fixture.player.playbackGeneration
        ))
    }

    @Test func pauseResumeAndSeekingRetainThePlaybackGeneration() async {
        let item = makeItem(title: "Stable playback")
        let fixture = makePlayerFixture(urlsByID: [item.id: URL(fileURLWithPath: "/tmp/generation-audio.wav")])
        await fixture.player.playAndWait(item: item, in: [item])
        let target = captureSeekTarget(from: fixture.player)

        fixture.player.pause()
        fixture.player.seek(to: 12)
        fixture.player.resume()
        fixture.player.setVolume(0.5)
        fixture.player.setPitchSemitones(2)
        fixture.player.setPlaybackRate(1.25)

        #expect(fixture.player.isPlaying)
        #expect(fixture.audio.loadedURLs.count == 1)
        #expect(fixture.audio.resetEngineCallCount == 0)
        #expect(fixture.player.currentTime == 12)
        #expect(fixture.player.playbackGeneration == target.generation)
        #expect(target.isValid(
            itemID: fixture.player.currentItem?.id, generation: fixture.player.playbackGeneration
        ))
    }

    @Test func stoppingVideoInvalidatesItsSeekTarget() async throws {
        let item = makeItem(title: "Video", isVideo: true)
        let fixture = makePlayerFixture(urlsByID: [item.id: URL(fileURLWithPath: "/tmp/generation-video.mov")])
        fixture.player.play(item: item, in: [item])
        try await waitForPlaybackToStart(fixture.player)
        let target = captureSeekTarget(from: fixture.player)

        fixture.player.stop()

        #expect(fixture.video.closeCallCount == 1)
        #expect(fixture.player.currentItem == nil)
        #expect(fixture.player.playbackGeneration != target.generation)
        #expect(!target.isValid(
            itemID: fixture.player.currentItem?.id, generation: fixture.player.playbackGeneration
        ))
    }

    @Test func resettingTheAudioEngineWhileVideoIsLoadingDoesNotDiscardItsCompletion() async throws {
        let item = makeItem(title: "Loading video", isVideo: true)
        let fixture = makePlayerFixture(urlsByID: [item.id: URL(fileURLWithPath: "/tmp/loading-video.mov")])
        fixture.player.play(item: item, in: [item])
        let generation = fixture.player.playbackGeneration

        fixture.player.resetAudioEngine()
        try await waitForPlaybackToStart(fixture.player)

        #expect(fixture.audio.resetEngineCallCount == 1)
        #expect(fixture.video.loadedURLs.count == 1)
        #expect(fixture.video.playCallCount == 1)
        #expect(fixture.player.isPlaying)
        #expect(fixture.player.playbackGeneration == generation)
    }

    @Test func delayedAudioFailureDoesNotInvalidateTheCurrentVideoLoad() async throws {
        let audioItem = makeItem(title: "Previous audio")
        let videoItem = makeItem(title: "Current video", isVideo: true)
        let videoURL = URL(fileURLWithPath: "/tmp/current-video.mov")
        let resolver = FakeMediaURLResolver(urlsByID: [
            audioItem.id: URL(fileURLWithPath: "/tmp/previous-audio.wav"), videoItem.id: videoURL
        ])
        let audio = FakeAudioEngine()
        let video = DelayedVideoLoadService()
        let player = PlayerViewModel(
            libraryService: resolver, audioEngine: audio, videoService: video, startsClock: false
        )
        await player.playAndWait(item: audioItem, in: [audioItem, videoItem])
        player.play(item: videoItem, in: [audioItem, videoItem])
        await video.waitUntilLoading()
        let generation = player.playbackGeneration

        audio.onError?(.preparation("Previous audio engine failed"))

        #expect(video.loadedURL == videoURL)
        #expect(video.playCallCount == 0)
        #expect(player.playbackGeneration == generation)
        #expect(player.currentItem?.id == videoItem.id)
        #expect(player.errorMessage == nil)
        video.completeLoading()
        try await waitForPlaybackToStart(player)

        #expect(video.playCallCount == 1)
        #expect(player.isPlaying)
        #expect(player.playbackGeneration == generation)
        audio.onError?(.playback("Another delayed audio engine failure"))
        #expect(player.isPlaying)
        #expect(player.errorMessage == nil)
        #expect(player.playbackGeneration == generation)
    }

    private func captureSeekTarget(from player: PlayerViewModel) -> PlaybackSeekTarget {
        PlaybackSeekTarget(itemID: player.currentItem?.id, generation: player.playbackGeneration)
    }

    private func makeItem(title: String, isVideo: Bool = false) -> MediaItem {
        MediaItem(title: title, duration: 30, isVideo: isVideo, bookmarkData: Data([1]), fileName: title)
    }
}

nonisolated enum PlaybackGenerationInvalidation: CaseIterable {
    case stop
    case clear
    case engineReset
    case decodeFailure
    case resolutionFailure
}

@MainActor
private final class DelayedVideoLoadService: VideoPlaybackControlling {
    let player = AVPlayer()
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 30
    var onFinished: (() -> Void)?
    var onError: (@MainActor (String) -> Void)?
    var onFormatLoaded: (@MainActor (MediaFormatInfo) -> Void)?
    private(set) var loadedURL: URL?
    private(set) var playCallCount = 0
    private var pendingLoad: CheckedContinuation<Void, Never>?
    private var loadStarted: CheckedContinuation<Void, Never>?

    func load(url: URL) async {
        loadedURL = url
        await withCheckedContinuation { continuation in
            pendingLoad = continuation
            loadStarted?.resume()
            loadStarted = nil
        }
    }

    func waitUntilLoading() async {
        guard pendingLoad == nil else { return }
        await withCheckedContinuation { loadStarted = $0 }
    }

    func completeLoading() {
        pendingLoad?.resume()
        pendingLoad = nil
    }

    func play() { playCallCount += 1 }
    func pause() {}
    func setVolume(_ volume: Float) {}
    func setEqualizer(_ settings: EqualizerSettings) {}
    func stop() {}
    func close() {}
    func seek(to time: TimeInterval) {}
}
