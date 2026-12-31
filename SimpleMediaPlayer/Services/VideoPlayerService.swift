import AVFoundation
import Foundation
import MediaToolbox
import Synchronization

@MainActor
@Observable
final class VideoPlayerService {
    private struct PlaybackRequest {
        let id: UUID
        let endObserver: NSObjectProtocol
        let failureObserver: NSObjectProtocol
        var reachedEnd = false
    }

    private(set) var player = AVPlayer()
    private let analyzer: SpectrumAnalyzer
    private let deliverFinishNotification: PlaybackFinishDelivery
    private let formatLoader: VideoFormatLoader
    private let trackLoader: VideoTrackSelection.Loader
    private(set) var trackSelection: VideoTrackSelection?
    @ObservationIgnored private var formatTask: Task<Void, Never>?
    private var playbackRequest: PlaybackRequest?
    @ObservationIgnored private var statusObservations: [NSKeyValueObservation] = []
    private var audioTapProcessors: [VideoAudioTapProcessor] = []
    private var equalizerSettings = EqualizerSettings.flat
    private var loadGeneration = 0
    private var seekGeneration = 0
    private var pendingSeekTime: TimeInterval?

    var currentTime: TimeInterval {
        // Until the latest seek completes, pausing or leaving the video must save the target,
        // not AVPlayer's clock from before the seek.
        if let pendingSeekTime { return pendingSeekTime }
        let time = player.currentTime().seconds
        return time.isFinite ? max(0, time) : 0
    }
    var duration: TimeInterval = 0
    // Pause invalidates the pending callback, but the movie still reached its end.
    private(set) var hasReachedNaturalEnd = false
    var onFinished: (() -> Void)?
    var onError: (@MainActor (String) -> Void)?
    var onFormatLoaded: (@MainActor (MediaFormatInfo) -> Void)?

    init(
        analyzer: SpectrumAnalyzer,
        formatLoader: VideoFormatLoader = .asset,
        trackLoader: @escaping VideoTrackSelection.Loader = VideoTrackSelection.loadGroups,
        deliverFinishNotification: @escaping PlaybackFinishDelivery = { notification in
            Task { @MainActor in notification() }
        }
    ) {
        self.analyzer = analyzer
        self.formatLoader = formatLoader
        self.trackLoader = trackLoader
        self.deliverFinishNotification = deliverFinishNotification
    }

    func load(url: URL) async {
        trackSelection?.invalidate()
        trackSelection = nil
        formatTask?.cancel()
        formatTask = nil
        loadGeneration += 1
        statusObservations.removeAll()
        pause()
        duration = 0
        hasReachedNaturalEnd = false
        pendingSeekTime = nil
        seekGeneration &+= 1
        let generation = loadGeneration
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let tracks = try? await asset.loadTracks(withMediaType: .audio)
        guard generation == loadGeneration else { return }
        installAudioTaps(on: item, tracks: tracks ?? [])
        // A failed AVPlayer cannot play another item.
        if player.status == .failed {
            let replacement = AVPlayer()
            replacement.volume = player.volume
            player = replacement
        }
        #if os(iOS)
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        #endif
        observeFailures(of: item, generation: generation)
        player.replaceCurrentItem(with: item)
        let loadedDuration = (try? await asset.load(.duration).seconds) ?? 0
        guard generation == loadGeneration else { return }
        duration = loadedDuration.isFinite && loadedDuration > 0 ? loadedDuration : 0
        guard item.status != .failed, player.status != .failed else { return failPlayback() }

        trackSelection = VideoTrackSelection(item: item, loader: trackLoader)

        // Only the audio tap and the duration used for seeking belong to playback preparation.
        // The same paused item can still receive details. Closing or replacing it invalidates them.
        let itemID = ObjectIdentifier(item)
        formatTask = Task.detached(
            executorPreference: BlockingWorkExecutor.shared, priority: .utility
        ) { [weak self, formatLoader, duration] in
            await formatLoader.read(asset, duration) { [weak self] info in
                guard let self, !Task.isCancelled, generation == loadGeneration,
                      let current = player.currentItem, ObjectIdentifier(current) == itemID else { return }
                onFormatLoaded?(info)
            }
        }
    }

    // Status belongs to the load, including while paused. Replacing the item starts preparation.
    private func observeFailures(of item: AVPlayerItem, generation: Int) {
        let report: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, generation == loadGeneration, player.currentItem === item else { return }
                failPlayback()
            }
        }
        statusObservations = [
            item.observe(\.status, options: [.initial, .new]) { item, _ in
                if item.status == .failed { report() }
            },
            player.observe(\.status, options: [.initial, .new]) { player, _ in
                if player.status == .failed { report() }
            }
        ]
    }

    private func failPlayback(_ error: Error? = nil) {
        let message = (error ?? player.currentItem?.error ?? player.error ?? AVError(.unknown)).localizedDescription
        close()
        onError?(message)
    }

    // A seek or resume keeps the same item. Give each playback a new observer so even
    // a notification already awaiting delivery on the main actor retains its original request.
    private func observePlaybackEnd() {
        invalidatePlaybackRequest()
        guard let item = player.currentItem else { return }
        let itemID = ObjectIdentifier(item)
        let generation = loadGeneration
        let requestID = UUID()
        let observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.receivedEnd(of: itemID, generation: generation, requestID: requestID)
            }
        }
        let failureObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                self?.receivedEnd(of: itemID, generation: generation, requestID: requestID,
                                  failure: error ?? AVError(.unknown))
            }
        }
        playbackRequest = PlaybackRequest(id: requestID, endObserver: observer, failureObserver: failureObserver)
    }

    private func receivedEnd(of itemID: ObjectIdentifier, generation: Int, requestID: UUID, failure: Error? = nil) {
        guard playbackRequest?.id == requestID else { return }
        if playbackRequest?.reachedEnd == false { hasReachedNaturalEnd = failure == nil }
        playbackRequest?.reachedEnd = true
        deliverFinishNotification { [weak self] in
            guard let self, playbackRequest?.id == requestID, loadGeneration == generation,
                  let current = player.currentItem, ObjectIdentifier(current) == itemID else { return }
            if let failure { return failPlayback(failure) }
            invalidatePlaybackRequest()
            onFinished?()
        }
    }

    private func invalidatePlaybackRequest() {
        guard let request = playbackRequest else { return }
        playbackRequest = nil
        NotificationCenter.default.removeObserver(request.endObserver)
        NotificationCenter.default.removeObserver(request.failureObserver)
    }

    func play() {
        guard let item = player.currentItem, item.status != .failed, player.status != .failed else {
            return failPlayback()
        }
        observePlaybackEnd()
        setAudioTapsActive(pendingSeekTime == nil)
        player.play()
    }

    func pause() {
        invalidatePlaybackRequest()
        setAudioTapsActive(false)
        player.pause()
    }

    func setVolume(_ volume: Float) {
        player.volume = max(0, min(1, volume))
    }

    func setEqualizer(_ settings: EqualizerSettings) {
        equalizerSettings = settings
        for processor in audioTapProcessors { processor.setEqualizer(settings) }
    }

    func stop() {
        formatTask?.cancel()
        formatTask = nil
        pause()
        seek(to: 0)
    }

    func close() {
        loadGeneration += 1
        trackSelection?.invalidate()
        trackSelection = nil
        statusObservations.removeAll()
        stop()
        player.replaceCurrentItem(with: nil)
        duration = 0
        audioTapProcessors.removeAll()
    }

    func seek(to time: TimeInterval) {
        hasReachedNaturalEnd = false
        let resumeFromEnd = playbackRequest?.reachedEnd == true
        if playbackRequest != nil { observePlaybackEnd() }
        setAudioTapsActive(false)
        seekGeneration &+= 1
        pendingSeekTime = time
        let request = seekGeneration
        let generation = loadGeneration
        let target = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, generation == self.loadGeneration, request == self.seekGeneration else { return }
                self.pendingSeekTime = nil
                self.setAudioTapsActive(
                    self.playbackRequest != nil, seekTime: finished ? target.seconds : -.infinity
                )
            }
        }
        // AVPlayer has already paused at the end. Restore the requested rate with this
        // seek, before a later pause or switch can supersede it.
        if resumeFromEnd { player.play() }
    }

    private func setAudioTapsActive(_ active: Bool, seekTime: TimeInterval? = nil) {
        for processor in audioTapProcessors { processor.state.setActive(active, seekTime: seekTime) }
    }

    private func installAudioTaps(on item: AVPlayerItem, tracks: [AVAssetTrack]) {
        // AVPlayer prepares the tap of the selected alternative and unprepares the old one.
        // Keep the filters and sample rings independent, including while the two overlap.
        audioTapProcessors.removeAll()
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = tracks.compactMap { track in
            let processor = VideoAudioTapProcessor(analyzer: analyzer, equalizerSettings: equalizerSettings)
            guard let tap = processor.makeTap() else { return nil }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            audioTapProcessors.append(processor)
            return parameters
        }
        item.audioMix = audioTapProcessors.isEmpty ? nil : audioMix
    }
}

nonisolated private final class VideoAudioTapProcessor: @unchecked Sendable {
    private let analyzer: SpectrumAnalyzer
    private let equalizer: VideoEqualizerProcessor
    let state = VideoAudioTapState()
    private var sampleRing: VideoAudioSampleRing?
    private var supportsFloat32 = false

    init(analyzer: SpectrumAnalyzer, equalizerSettings: EqualizerSettings) {
        self.analyzer = analyzer
        self.equalizer = VideoEqualizerProcessor(settings: equalizerSettings)
    }

    func setEqualizer(_ settings: EqualizerSettings) {
        equalizer.setSettings(settings)
    }

    func makeTap() -> MTAudioProcessingTap? {
        let retainedSelf = Unmanaged.passRetained(self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retainedSelf.toOpaque(),
            init: Self.initialize,
            finalize: Self.finalize,
            prepare: Self.prepare,
            unprepare: Self.unprepare,
            process: Self.process
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        if status != noErr {
            retainedSelf.release()
            return nil
        }
        return tap
    }

    private static func processor(from tap: MTAudioProcessingTap) -> VideoAudioTapProcessor? {
        let storage = MTAudioProcessingTapGetStorage(tap)
        return Unmanaged<VideoAudioTapProcessor>.fromOpaque(storage).takeUnretainedValue()
    }

    private static let initialize: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
        tapStorageOut.pointee = clientInfo
    }

    private static let finalize: MTAudioProcessingTapFinalizeCallback = { tap in
        let storage = MTAudioProcessingTapGetStorage(tap)
        Unmanaged<VideoAudioTapProcessor>.fromOpaque(storage).release()
    }

    private static let prepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, processingFormat in
        guard let processor = processor(from: tap),
              let format = AVAudioFormat(streamDescription: processingFormat)
        else {
            return
        }
        processor.equalizer.prepare(format: format)
        processor.supportsFloat32 = format.commonFormat == .pcmFormatFloat32
        guard processor.supportsFloat32, maxFrames > 0, format.channelCount > 0,
              format.sampleRate.isFinite, format.sampleRate > 0 else { return }
        let ring = VideoAudioSampleRing(maxFrames: maxFrames, format: format, state: processor.state)
        processor.sampleRing = ring
        ring.start(analyzer: processor.analyzer)
    }

    private static let unprepare: MTAudioProcessingTapUnprepareCallback = { tap in
        guard let processor = processor(from: tap) else { return }
        processor.sampleRing?.stop()
        processor.sampleRing = nil
        processor.supportsFloat32 = false
    }

    private static let process: MTAudioProcessingTapProcessCallback =
    { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
        guard let processor = processor(from: tap) else { return }
        // Capture validity before fetching audio, so a concurrent transport change
        // cannot assign old source audio to a new playback epoch.
        let sourceEpoch = processor.state.epoch.load(ordering: .acquiring)
        let analysisGeneration = processor.analyzer.realtimeAnalysisGeneration
        var timeRange = CMTimeRange.invalid
        let status = MTAudioProcessingTapGetSourceAudio(
            tap,
            numberFrames,
            bufferListInOut,
            flagsOut,
            &timeRange,
            numberFramesOut
        )
        guard status == noErr, processor.supportsFloat32, numberFramesOut.pointee > 0 else { return }
        let startsStream = flagsOut.pointee
            & MTAudioProcessingTapFlags(kMTAudioProcessingTapFlag_StartOfStream) != 0
        if startsStream { processor.equalizer.reset() }
        let frameCount = numberFramesOut.pointee
        processor.equalizer.process(bufferListInOut, frameCount: frameCount)
        let sourceEndTime = timeRange.end.seconds
        processor.sampleRing?.enqueue(
            bufferListInOut, frameCount: frameCount,
            stamp: VideoAudioSampleRing.Stamp(
                time: timeRange.start.seconds, analysisGeneration: analysisGeneration,
                sourceEpoch: sourceEpoch, startsStream: startsStream,
                sourceEndTime: sourceEndTime.isFinite ? sourceEndTime : nil
            )
        )
    }
}

extension VideoPlayerService: VideoPlaybackControlling {}
