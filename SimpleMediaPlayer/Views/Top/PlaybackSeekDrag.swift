import AVFoundation
import Foundation
import Observation

/// A slider may outlive its original selection. Ignore the rest of that drag, including the release.
@MainActor
@Observable
final class PlaybackSeekDrag {
    private let loader: VideoSeekPreviewLoader
    private var target: PlaybackSeekTarget?
    private(set) var value: TimeInterval?
    private(set) var image: CGImage?
    @ObservationIgnored private var tick: Int64?
    @ObservationIgnored private(set) var request: Task<Void, Never>?

    init(loader: VideoSeekPreviewLoader = .shared) {
        self.loader = loader
    }

    func begin(_ player: PlayerViewModel) {
        cancel()
        target = PlaybackSeekTarget(itemID: player.currentItem?.id, generation: player.playbackGeneration)
    }

    func update(_ seconds: TimeInterval, player: PlayerViewModel) {
        guard seconds.isFinite else { return }
        guard target != nil else {
            // Keyboard and accessibility adjustments don't necessarily begin an editing session.
            if player.playbackTarget?.matchesItem == true { player.seek(to: seconds) }
            return
        }
        guard isCurrent(player) else { return }
        value = seconds
        guard player.isVideoMode, let item = player.videoService.player.currentItem,
              let url = (item.asset as? AVURLAsset)?.url,
              let time = VideoSeekPreviewLoader.tick(for: seconds, duration: player.duration),
              time != tick else { return }
        cancelPreview()
        tick = time
        request = Task { [weak self, weak player, weak item, loader] in
            let result = await loader.image(url: url, tick: time)
            guard !Task.isCancelled, let self, let player, let item, self.tick == time,
                  isCurrent(player), item === player.videoService.player.currentItem else { return }
            image = result
        }
    }

    func finish(_ player: PlayerViewModel) {
        defer { cancel() }
        if let value, isCurrent(player) { player.seek(to: value) }
    }

    func isCurrent(_ player: PlayerViewModel) -> Bool {
        guard let target, let playback = player.playbackTarget, playback.matchesItem else { return false }
        return target.isValid(itemID: playback.reference.id, generation: player.playbackGeneration)
    }

    func cancel() {
        target = nil
        discardValue()
    }

    func discardValue() {
        value = nil
        cancelPreview()
    }

    private func cancelPreview() {
        request?.cancel()
        request = nil
        tick = nil
        image = nil
    }
}
