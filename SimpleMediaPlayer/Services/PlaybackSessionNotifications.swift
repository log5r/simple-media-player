#if os(iOS)
import AVFAudio
import Foundation

/// Keep the system notifications ordered with transport actions on the main queue.
@MainActor
final class PlaybackSessionNotifications {
    private let tokens: [NSObjectProtocol]

    init(player: PlayerViewModel) {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        tokens = [
            center.addObserver(
                forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: .main
            ) { [weak player] notification in
                let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                    as? AVAudioSession.DeactivationContext
                let canResume = context?.source == .system && context?.interruptionContext?.reason != .routeDisconnected
                MainActor.assumeIsolated { player?.sessionBecameInactive(allowResumption: canResume) }
            },
            center.addObserver(
                forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: .main
            ) { [weak player] notification in
                let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
                    as? AVAudioSession.ResumptionContext
                let resume = context?.recommendation == .shouldResume
                MainActor.assumeIsolated { player?.receivedResumptionRecommendation(shouldResume: resume) }
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
            ) { [weak player] notification in
                let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated { player?.pause() }
            }
        ]
    }

    isolated deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}
#endif
