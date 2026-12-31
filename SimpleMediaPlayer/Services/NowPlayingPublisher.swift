import NowPlaying

/// App-scoped so additional windows share one set of commands. The player points back weakly.
@MainActor
final class NowPlayingPublisher {
    private var session: MediaSession<PlayerViewModel>?
    private var promotion: Task<Void, Never>?

    func publish(_ player: PlayerViewModel) {
        guard player.audioSession.isReady, let identity = player.playbackIdentity else { return }
        let session = self.session ?? MediaSession(player)
        self.session = session
        promotion?.cancel()
        promotion = Task { [weak player] in
            guard !Task.isCancelled, let player, player.playbackIdentity == identity,
                  player.audioSession.isReady, player.canPause else { return }
            // Losing primary status to another app must never fail a local play request.
            if !session.isApplicationPrimary {
                try? await session.requestToBecomeApplicationPrimary()
            }
            #if os(iOS)
            guard !Task.isCancelled, player.playbackIdentity == identity, player.audioSession.isReady,
                  !player.isInBackground, player.isPlaying, !session.isSystemPrimary else { return }
            try? await session.requestToBecomeSystemPrimary()
            #endif
        }
    }

    func clear() {
        promotion?.cancel()
        promotion = nil
        session = nil
    }
}
