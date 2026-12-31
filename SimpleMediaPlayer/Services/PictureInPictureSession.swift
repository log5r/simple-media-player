import AVFoundation
import Foundation
import Observation

@MainActor
protocol PictureInPictureControlling: AnyObject {
    var isPossible: Bool { get }
    var player: AVPlayer? { get }
    func start(_ session: PictureInPictureSession)
    func stop()
    func detach()
}

/// A single session belongs to the player, even if a library or full-screen view goes away.
@MainActor
@Observable
final class PictureInPictureSession {
    enum State { case idle, starting, active, stopping }

    private(set) var state = State.idle
    private var source: (any PictureInPictureControlling)?
    private weak var model: PlayerViewModel?
    private weak var item: AVPlayerItem?
    private var target: PlaybackSeekTarget?
    private var restore: (() -> Void)?
    @ObservationIgnored private var rateObserver: NSObjectProtocol?
    @ObservationIgnored private var seekObserver: NSObjectProtocol?

    func start(_ source: any PictureInPictureControlling, model: PlayerViewModel, restore: @escaping () -> Void) {
        guard state == .idle, source.isPossible, model.isVideoMode, model.playbackTarget?.matchesItem == true,
              model.isPlaying || model.isPaused, model.currentItem?.isVideo == true,
              let player = source.player, player === model.videoService.player,
              let item = player.currentItem else { return }
        self.source = source
        self.model = model
        self.item = item
        self.restore = restore
        let target = PlaybackSeekTarget(itemID: model.currentItem?.id, generation: model.playbackGeneration)
        self.target = target
        state = .starting
        // A PiP button calls AVPlayer directly. Ignore system pauses (interruptions, end, background)
        // and let the normal playback callbacks handle those.
        rateObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main
        ) { [weak self, key = AVPlayer.rateDidChangeReasonKey] note in
            guard note.userInfo?[key] as? String == AVPlayer.RateDidChangeReason.setRateCalled.rawValue else {
                return
            }
            // The app's own pause can also post synchronously, before isPlaying has been updated.
            MainActor.assumeIsolated {
                guard let identity = self?.currentModel?.playbackIdentity else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.target == target, self.model?.playbackIdentity == identity else { return }
                    self.syncPlayback()
                }
            }
        }
        // Native skip controls can jump while paused, when the playback clock is idle.
        seekObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.target == target, let model = self.currentModel else { return }
                model.synchronizePlaybackClock()
                if model.isPlaying { model.anchorNowPlaying() }
                if model.isPaused { model.saveVideoPosition() }
                model.resetVisualizationInput()
            }
        }
        source.start(self)
    }

    func started(_ source: any PictureInPictureControlling) {
        guard self.source === source, state == .starting else { return }
        state = .active
    }

    func stop() {
        guard state == .active else { return }
        state = .stopping
        source?.stop()
    }

    func restoreInterface(for source: any PictureInPictureControlling) -> Bool {
        guard self.source === source, let model = currentModel else { return false }
        model.showVideoArea = true
        restore?()
        return true
    }

    func finished(_ source: any PictureInPictureControlling) {
        guard self.source === source else { return }
        clear()
    }

    /// Disconnect AVKit before AVPlayer is reused for another movie. No delegate callback stops playback.
    func invalidate() {
        guard let source else { return }
        clear()
        source.detach()
    }

    private func clear() {
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        if let seekObserver { NotificationCenter.default.removeObserver(seekObserver) }
        rateObserver = nil
        seekObserver = nil
        source = nil
        model = nil
        item = nil
        target = nil
        restore = nil
        state = .idle
    }

    private var currentModel: PlayerViewModel? {
        guard let model, let item, model.isVideoMode, model.playbackTarget?.matchesItem == true,
              target?.isValid(itemID: model.currentItem?.id, generation: model.playbackGeneration) == true,
              model.videoService.player.currentItem === item else { return nil }
        return model
    }

    private func syncPlayback() {
        guard let model = currentModel, !model.videoService.hasReachedNaturalEnd else { return }
        let service = model.videoService
        if service.player.rate == 0, model.isPlaying {
            guard service.duration <= 0 || service.currentTime < service.duration else { return }
            model.synchronizePlaybackClock()
            model.pause()
        } else if service.player.rate > 0, model.isPaused, model.canResume {
            model.resume()
        }
    }
}
