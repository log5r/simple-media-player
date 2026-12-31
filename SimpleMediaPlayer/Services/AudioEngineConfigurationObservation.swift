import AVFoundation
import Foundation

nonisolated final class AudioEngineConfigurationObservation {
    private let token: NSObjectProtocol

    init(engine: AVAudioEngine, didChange: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in
            #if os(iOS)
            // Let queued session deactivation and route-loss events invalidate the play request
            // before scheduling recovery. Never block the engine's notification thread on the UI.
            DispatchQueue.main.async(execute: didChange)
            #else
            didChange()
            #endif
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
