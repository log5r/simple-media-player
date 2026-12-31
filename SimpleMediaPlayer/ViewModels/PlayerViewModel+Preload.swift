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

    deinit { resolution?.cancel() }

    func matches(_ entry: PlaybackQueue.Entry, generation: UInt64, normalize: Bool) -> Bool {
        entryID == entry.id && self.generation == generation && self.normalize == normalize
            && target.item === entry.item && target.matchesItem && !entry.item.isVideo
    }
}

extension PlayerViewModel {
    func updateAudioPreload() {
        guard isPlaying, playbackQueue.current?.item === currentItem,
              let index = playbackQueue.automaticNextIndex,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            nextAudio = nil
            return
        }
        let entry = playbackQueue.entries[index]
        guard !entry.item.isDeleted, !entry.item.isVideo else {
            nextAudio = nil
            return
        }
        if nextAudio?.matches(entry, generation: playbackGeneration, normalize: volumeNormalizationEnabled) == true {
            return
        }
        nextAudio = NextAudioRequest(
            entry: entry, generation: playbackGeneration, normalize: volumeNormalizationEnabled,
            service: libraryService, limiter: audioPreloadLimiter
        )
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
