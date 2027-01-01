import Foundation
import SwiftData

/// Lifetime is one playing generation and one upcoming queue occurrence. A new occurrence of the
/// same MediaItem does not inherit a superseded lookup.
@MainActor
final class NextAudioRequest {
    let entryID: UUID
    let generation: UInt64
    let target: MediaFileTarget
    let normalize: Bool
    private(set) var resolution: Task<Void, Never>?
    var reservation: Task<Void, Never>?
    private(set) var audio: AudioPreload?

    init(
        entry: PlaybackQueue.Entry, generation: UInt64, normalize: Bool,
        service: any MediaURLResolving, limiter: FileSystemWorkLimiter
    ) {
        entryID = entry.id
        self.generation = generation
        self.normalize = normalize
        target = MediaFileTarget(entry.item)
        resolution = Task(priority: .utility) { [weak self, target] in
            guard !Task.isCancelled, let url = try? await service.preloadURL(for: target),
                  let self, !Task.isCancelled, target.matchesItem, !target.item.isVideo else { return }
            audio = AudioPreload(url: url, normalize: normalize, limiter: limiter)
        }
    }

    deinit {
        resolution?.cancel()
        reservation?.cancel()
    }

    func matches(_ entry: PlaybackQueue.Entry, generation: UInt64, normalize: Bool) -> Bool {
        entryID == entry.id && self.generation == generation && self.normalize == normalize
            && target.item === entry.item && target.matchesItem && !entry.item.isVideo
    }
}

extension PlayerViewModel {
    private func discardNextAudio() {
        guard let nextAudio else { return }
        nextAudio.reservation?.cancel()
        self.nextAudio = nil
        audioEngine.cancelReservation()
    }

    func updateAudioPreload() {
        guard isPlaying, playbackQueue.current?.item === currentItem,
              let index = playbackQueue.automaticNextIndex,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            discardNextAudio()
            return
        }
        let entry = playbackQueue.entries[index]
        guard !entry.item.isDeleted, !entry.item.isVideo else {
            discardNextAudio()
            return
        }
        if nextAudio?.matches(entry, generation: playbackGeneration, normalize: volumeNormalizationEnabled) == true {
            return
        }
        discardNextAudio()
        nextAudio = NextAudioRequest(
            entry: entry, generation: playbackGeneration, normalize: volumeNormalizationEnabled,
            service: libraryService, limiter: audioPreloadLimiter
        )
        prepareGaplessPlayback()
    }

    // Recheck the file version close to the join, off the main actor. Use the engine clock
    // even when the UI clock is suspended. Leave a late preload for the ordinary finish path.
    func prepareGaplessPlayback() {
        guard !isVideoMode, practice.active == nil, audioEngine.hasStartedOutput,
              let request = nextAudio, request.reservation == nil else { return }
        request.reservation = Task { [weak self, weak request, audioEngine] in
            await request?.resolution?.value
            guard let preload = request?.audio else { return }
            while !Task.isCancelled, audioEngine.hasStartedOutput {
                let remaining = audioEngine.duration - audioEngine.currentTime
                guard remaining > 0.25 else { return }
                if remaining <= 2, preload.version != nil { break }
                // Even at maximum speed, wake before the final two seconds.
                try? await Task.sleep(for: .seconds(max(0.05, (remaining - 2) / 4)))
            }
            guard !Task.isCancelled, audioEngine.hasStartedOutput,
                  (try? await FileSystemWorkQueue.runCancellable({ preload.validateVersion() })) == true,
                  !Task.isCancelled, let self, let request, validNextIndex(request) != nil else { return }
            audioEngine.reserveNext(preload) { [weak self, weak request] duration, info, position in
                guard let self, let request, let index = validNextIndex(request) else { return false }
                advanceGaplessly(to: index, url: preload.url, duration: duration, info: info, position: position)
                return true
            }
        }
    }

    private func advanceGaplessly(
        to index: Int, url: URL, duration: TimeInterval, info: MediaFormatInfo, position: TimeInterval
    ) {
        listeningHistory.pause(playbackTarget)
        listeningHistory.reset()
        nextAudio = nil
        beginEntry()
        currentItem = playbackQueue.entries[index].item
        self.duration = duration
        formatInfo = info
        sectionSeek = nil
        trackTransientAnalysis(musicAnalysis.load(url: url, target: playbackTarget))
        currentTime = position
        audioFrame = .silent(bandCount: audioFrame.bandsL.count, currentTime: position, isPlaying: true)
        resetVisualizationInput()
        resetSpectrumFrameRate()
        observePlaybackFinish()
        listeningHistory.observe(playbackTarget, output: true)
        anchorNowPlaying()
        playbackQueue.select(index)
        nowPlayingPublisher?.publish(self)
    }

    private func validNextIndex(_ request: NextAudioRequest) -> Int? {
        guard isPlaying, !isVideoMode, practice.active == nil, nextAudio === request,
              playbackTarget?.matchesItem == true, playbackQueue.current?.item === currentItem,
              let index = playbackQueue.automaticNextIndex,
              request.matches(playbackQueue.entries[index], generation: playbackGeneration,
                              normalize: volumeNormalizationEnabled) else { return nil }
        return index
    }

    func preloadForSelection(at index: Int) -> AudioPreload? {
        guard isPlaying, index == playbackQueue.automaticNextIndex, let nextAudio,
              nextAudio.matches(
                playbackQueue.entries[index], generation: playbackGeneration, normalize: volumeNormalizationEnabled
              ) else { return nil }
        return nextAudio.audio
    }
}

extension MediaURLResolving {
    func playbackURL(for target: MediaFileTarget, preload: AudioPreload?) async throws -> URL {
        if let url = preload?.url, let version = preload?.version,
           try await FileSystemWorkQueue.runCancellable(qos: .userInitiated, {
               version == AudioFileVersion(url)
           }) {
            guard target.matchesItem else { throw CancellationError() }
            return url
        }
        return try await playbackURL(for: target)
    }
}
