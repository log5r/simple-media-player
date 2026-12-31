import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class PlayerViewModel {
    private(set) var playbackTarget: MediaFileTarget? {
        didSet {
            practice = PracticeLoop()
            if playbackTarget == nil { nowPlayingPublisher?.clear() }
        }
    }
    @ObservationIgnored weak var nowPlayingPublisher: NowPlayingPublisher?
    var currentItem: MediaItem? {
        get { playbackTarget?.item }
        set { playbackTarget = newValue.map(MediaFileTarget.init) }
    }
    @ObservationIgnored let audioPreloadLimiter = FileSystemWorkLimiter(limit: 1)
    @ObservationIgnored var nextAudio: NextAudioRequest?
    @ObservationIgnored let listeningHistory: ListeningHistory
    var similarityRevision: UInt64 = 0
    var playbackQueue = PlaybackQueue() {
        didSet { updateAudioPreload() }
    }
    var queue: [MediaItem] { playbackQueue.entries.map(\.item) }
    var queuePosition: Int? { playbackQueue.currentIndex.map { $0 + 1 } }
    var videoResume = VideoResumeState.idle
    var practice = PracticeLoop()
    private(set) var isPaused = false
    var interruption: PlaybackIdentity?
    var nowPlayingPosition = NowPlayingPosition()
    @ObservationIgnored var videoOutputObservation: NSKeyValueObservation?
    var isPlaying = false {
        didSet {
            if isPlaying { isPaused = false }
            if !isPlaying {
                listeningHistory.pause(playbackTarget)
                videoOutputObservation = nil
                anchorNowPlaying()
            }
            guard isPlaying != oldValue else { return }
            updateAudioPreload()
            audioFrame.isPlaying = isPlaying
            updateVisualizerIdle()
            resetVisualizationInput()
            updateClock()
        }
    }
    let pictureInPicture = PictureInPictureSession()
    private(set) var playbackGeneration: UInt64 = 0 {
        didSet { pictureInPicture.invalidate() }
    }
    /// Pause and resume also invalidate deferred actions, even if the same item is playing again.
    private(set) var transportGeneration: UInt64 = 0 {
        didSet { interruption = nil }
    }
    @ObservationIgnored private(set) var deferredPlaybackRequestID: UUID?
    @ObservationIgnored private let playbackClock = PlaybackClock()
    var currentTime: TimeInterval {
        get { playbackClock.time }
        set { playbackClock.update(to: newValue); updateNextSectionAvailability() }
    }
    @ObservationIgnored var sectionSeek: SectionSeek?
    var hasNextSectionBoundary = false
    var elapsedSeconds: Int { playbackClock.elapsedSeconds }
    var canPlayPrevious: Bool {
        canSkipToPrevious || (currentItem != nil && playbackClock.canRestart)
    }
    var duration: TimeInterval = 0
    var audioFrame = AudioFrameData.silent()
    /// True while nothing plays and the last frame is silent. It is assigned only when it changes, so a view
    /// that pauses its timeline with it is not invalidated by every analysis frame.
    var isVisualizerIdle = true
    var isVideoMode = false
    var showVideoArea = false
    var errorMessage: String?
    var volume = 0.75
    var isMuted = false
    var formatInfo = MediaFormatInfo.empty
    var spectrumFrameRate = 0
    var pitchSemitones = 0
    var playbackRate = 1.0
    let musicAnalysis: MusicAnalysisController
    var volumeNormalizationEnabled: Bool
    var equalizer: EqualizerSettings
    var userEqualizerPresets: [UserEqualizerPreset]

    static let pitchSemitoneRange = -6...6
    static let playbackRateRange = 0.5...2.0
    static let playbackRateStep = 0.05

    @ObservationIgnored let audioSession: PlaybackAudioSession
    var isPreparingPlayback = false
    @ObservationIgnored var pendingPlaybackStart: Task<Void, Never>?
    @ObservationIgnored var pendingMediaLoad: Task<Void, Never>?
    @ObservationIgnored private(set) var needsReload = false

    @ObservationIgnored let libraryService: any MediaURLResolving
    @ObservationIgnored let analyzer: SpectrumAnalyzer
    @ObservationIgnored let audioEngine: any AudioPlaybackControlling
    @ObservationIgnored let videoService: any VideoPlaybackControlling
    @ObservationIgnored let equalizerDefaults: UserDefaults
    @ObservationIgnored var timer: Timer?
    /// The repeating interval of the playback clock, or nil while it rests or is disabled.
    @ObservationIgnored var playbackClockInterval: TimeInterval?
    /// Views on screen that draw `audioFrame`. Analysis stops while there are none or the app is in the background.
    @ObservationIgnored var visualizationConsumers: Set<UUID> = []
    @ObservationIgnored var isInBackground = false
    @ObservationIgnored var isVisualizationSuspended = false
    @ObservationIgnored let clockEnabled: Bool
    /// Alive while a transient item is current or queued; see `TransientPlaybackSession`.
    @ObservationIgnored private(set) var transientSession: TransientPlaybackSession?
    @ObservationIgnored var transientAnalysis: Task<Void, Never>?
    var lastAudibleVolume = 0.75
    @ObservationIgnored var spectrumFrameRateCounter = SpectrumFrameRateCounter()

    convenience init(libraryService: LibraryService) {
        let analyzer = SpectrumAnalyzer()
        self.init(
            libraryService: libraryService,
            analyzer: analyzer,
            audioEngine: AudioEngineService(analyzer: analyzer),
            videoService: VideoPlayerService(analyzer: analyzer),
            volumeNormalizationEnabled: UserDefaults.standard.object(
                forKey: AppSettingsKey.volumeNormalizationEnabled
            ) as? Bool ?? AppSettingsDefault.volumeNormalizationEnabled,
            equalizer: EqualizerSettings.load(),
            audioSession: .system()
        )
        libraryService.onItemsRemoved = { [weak self] ids in self?.removeDeletedItems(ids) }
        #if os(iOS)
        audioSession.notifications = PlaybackSessionNotifications(player: self)
        #endif
    }

    init(
        libraryService: any MediaURLResolving,
        analyzer: SpectrumAnalyzer = SpectrumAnalyzer(),
        audioEngine: any AudioPlaybackControlling,
        videoService: any VideoPlaybackControlling,
        startsClock: Bool = true,
        volumeNormalizationEnabled: Bool = AppSettingsDefault.volumeNormalizationEnabled,
        equalizer: EqualizerSettings = .flat,
        equalizerDefaults: UserDefaults = .standard,
        musicAnalysis: MusicAnalysisController = MusicAnalysisController(),
        audioSession: PlaybackAudioSession = PlaybackAudioSession()
    ) {
        self.libraryService = libraryService
        self.analyzer = analyzer
        self.audioEngine = audioEngine
        self.videoService = videoService
        self.volumeNormalizationEnabled = volumeNormalizationEnabled
        self.equalizer = equalizer
        self.equalizerDefaults = equalizerDefaults
        self.listeningHistory = ListeningHistory(defaults: equalizerDefaults)
        self.musicAnalysis = musicAnalysis
        self.audioSession = audioSession
        self.clockEnabled = startsClock
        self.userEqualizerPresets = UserEqualizerPreset.load(from: equalizerDefaults)
        analyzer.onFrame = { [weak self] frame in
            self?.acceptAudioFrame(frame)
        }
        configurePlaybackCallbacks()
        musicAnalysis.onSectionBoundariesChange = { [weak self] in self?.updateNextSectionAvailability() }
        updateVisualizationSuspension()
        audioEngine.setVolumeNormalizationEnabled(volumeNormalizationEnabled)
        audioEngine.setEqualizer(equalizer)
        videoService.setEqualizer(equalizer)
        applyVolume()
    }
}

extension PlayerViewModel {
    /// Starts a playback request whose result arrives later. Beginning another one, selecting another
    /// track, or clearing the player supersedes it, so only the latest selection, across all scenes,
    /// can still apply its result.
    func beginDeferredPlaybackRequest() -> DeferredPlaybackRequest {
        interruption = nil
        let request = DeferredPlaybackRequest(id: UUID(), transportGeneration: transportGeneration)
        deferredPlaybackRequestID = request.id
        return request
    }

    /// True only for the latest deferred request, and only if no transport action happened since it began.
    func canApply(_ request: DeferredPlaybackRequest) -> Bool {
        deferredPlaybackRequestID == request.id && transportGeneration == request.transportGeneration
    }

    /// True while no newer deferred request began, no track was selected, and the player was not cleared.
    /// Unlike `canApply`, pause, resume, and stop do not affect it, so a failure for the song the user
    /// last chose can still be reported.
    func isLatestDeferredRequest(_ request: DeferredPlaybackRequest) -> Bool {
        deferredPlaybackRequestID == request.id
    }

    /// Plays media that is not in the library. The previous transient session ends after the switch,
    /// so its files are removed only once nothing refers to them.
    /// Consumes the pending deferred request through `play(item:in:)`, so its result cannot apply twice.
    func play(transientSession session: TransientPlaybackSession) {
        guard let first = session.items.first else { return }
        if transientSession !== session { releaseTransientSession() }
        transientSession = session
        play(item: first, in: session.items)
    }

    func playbackFailed(_ message: String?, needsReload: Bool) {
        interruption = nil
        failVideoResumeSession()
        cancelPendingPlaybackStart()
        cancelPendingMediaLoad()
        playbackGeneration &+= 1
        self.needsReload = needsReload
        if let message { errorMessage = message }
        isPaused = false
        isPlaying = false
        if needsReload { formatInfo = .empty }
        resetSpectrumFrameRate()
    }

    func play(item: MediaItem, in queue: [MediaItem]) {
        listeningHistory.pause(playbackTarget)
        if !isTransientItem(item) { releaseTransientSession() }
        playbackQueue.replace(with: queue, startingAt: item, recent: listeningHistory.recent)
        loadCurrentEntry()
    }

    func loadCurrentEntry(
        allowResume: Bool = true, startImmediately: Bool = true, preload: AudioPreload? = nil
    ) {
        guard let item = playbackQueue.current?.item else { return }
        listeningHistory.pause(playbackTarget)
        listeningHistory.reset()
        endVideoResumeSession()
        cancelPendingPlaybackStart()
        cancelPendingMediaLoad()
        playbackGeneration &+= 1
        transportGeneration &+= 1
        needsReload = false
        // Selecting a track supersedes a pending deferred request, including its failure report.
        deferredPlaybackRequestID = nil
        // Silence the old track immediately. Its engine callbacks cannot update the pending selection.
        if isVideoMode || !item.isVideo { videoService.close() }
        if item.isVideo {
            audioEngine.suspend()
        } else if currentItem != nil && !isVideoMode {
            audioEngine.stop(reset: true)
        }
        musicAnalysis.reset()
        isPaused = false
        let target = MediaFileTarget(item)
        playbackTarget = target
        isVideoMode = item.isVideo
        showVideoArea = item.isVideo
        currentTime = 0
        duration = item.duration
        formatInfo = .empty
        resetSpectrumFrameRate()

        isPlaying = false

        beginVideoResumeSession(allowResume: allowResume)
        prepareMedia(for: target, preload: preload)
        if startImmediately { requestPlaybackStart() }
    }

    func togglePlayPause() {
        if canPause {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard let currentItem, isPlaying == false else { return }
        if needsReload {
            let target = currentTime
            loadCurrentEntry(allowResume: videoResume.shouldCheckOnRetry)
            if self.currentItem?.id == currentItem.id, target > 0 { seek(to: target) }
            return
        }
        transportGeneration &+= 1
        resetSpectrumFrameRate()
        requestPlaybackStart()
    }

    func pause() {
        guard canPause else {
            // A Music export can be the only pending start when headphones disconnect.
            if deferredPlaybackRequestID != nil { transportGeneration &+= 1 }
            return
        }
        transportGeneration &+= 1
        cancelPendingPlaybackStart()
        if isVideoMode {
            videoService.pause()
        } else {
            audioEngine.pause()
        }
        isPaused = true
        isPlaying = false
        saveVideoPosition()
        resetSpectrumFrameRate()
    }

    private func cancelPendingMediaLoad() {
        guard let pendingMediaLoad else { return }
        pendingMediaLoad.cancel()
        self.pendingMediaLoad = nil
        needsReload = true
    }

    func stop() {
        listeningHistory.pause(playbackTarget)
        listeningHistory.reset()
        practice = PracticeLoop()
        endVideoResumeSession()
        cancelPendingMediaLoad()
        cancelPendingPlaybackStart()
        playbackGeneration &+= 1
        transportGeneration &+= 1
        isPaused = false
        if isVideoMode {
            closeVideoSession()
        } else {
            audioEngine.stop(reset: true)
            currentTime = 0
            isPlaying = false
            resetVisualizationInput()
            resetSpectrumFrameRate()
        }
    }

    func clearCurrentItem() {
        deferredPlaybackRequestID = nil
        releaseTransientSession()
        musicAnalysis.reset()
        if isVideoMode == false { audioEngine.suspend() }
        stop()
        currentItem = nil
        playbackQueue.clear()
        duration = 0
        formatInfo = .empty
        isVideoMode = false
        showVideoArea = false
    }

    private func releaseTransientSession() {
        guard let session = transientSession else { return }
        transientSession = nil
        let pending = transientAnalysis
        transientAnalysis = nil
        Task { @MainActor in
            await pending?.value
            session.end()
        }
    }

    // 再生速度変更に起因する周波数欠落バグの切り分け用。エンジンを丸ごと
    // 作り直すが、再生位置・再生状態・各種設定はエンジン側が引き継ぐので
    // ViewModel の公開状態はそのままでよい
    func resetAudioEngine() {
        if !isVideoMode {
            interruption = nil
            cancelPendingPlaybackStart()
            cancelPendingMediaLoad()
            playbackGeneration &+= 1
            if isPlaying {
                observePlaybackFinish()
                updateAudioPreload()
            }
        }
        audioEngine.resetEngine()
    }
}

extension PlayerViewModel {
    private func closeVideoSession() {
        releaseTransientSession()
        playbackGeneration &+= 1
        musicAnalysis.reset()
        videoService.close()
        formatInfo = .empty
        currentItem = nil
        playbackQueue.clear()
        currentTime = 0
        duration = 0
        isPaused = false
        isPlaying = false
        isVideoMode = false
        showVideoArea = false
        resetVisualizationInput()
        resetSpectrumFrameRate()
    }
}
