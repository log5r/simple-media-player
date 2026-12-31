import Foundation

/// One occurrence and one play/pause intent. An item can be queued more than once.
struct PlaybackIdentity: Equatable {
    let itemID: UUID
    let load: UInt64
    let transport: UInt64
}

extension PlayerViewModel {
    var playbackIdentity: PlaybackIdentity? {
        guard let target = playbackTarget, target.matchesItem else { return nil }
        return PlaybackIdentity(itemID: target.reference.id, load: playbackGeneration, transport: transportGeneration)
    }

    func sessionBecameInactive(allowResumption: Bool) {
        audioSession.invalidate()
        if allowResumption, interruption != nil { return }
        let shouldRemember = allowResumption && (isPlaying || isPreparingPlayback)
        pause()
        // Record the identity *after* cancelling the pending start. An explicit Pause
        // during the interruption must still be able to withdraw the intent to play.
        if shouldRemember { interruption = playbackIdentity }
    }

    func receivedResumptionRecommendation(shouldResume: Bool) {
        guard let interrupted = interruption else { return }
        interruption = nil
        guard shouldResume, interrupted == playbackIdentity, isPaused, canResume else { return }
        resume()
    }
}
