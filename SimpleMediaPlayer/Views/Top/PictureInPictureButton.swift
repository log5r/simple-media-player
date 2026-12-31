import AVKit
import SwiftUI

struct VideoInterfaceRestoration {
    let restore: @MainActor (_ fullScreen: Bool) -> Void
}

extension EnvironmentValues {
    @Entry var videoRestoration = VideoInterfaceRestoration { _ in }
}

struct PictureInPictureButton: View {
    let player: PlayerViewModel
    let source: PictureInPictureSource
    var fullScreen = false
    @Environment(\.usesTouchControls) private var usesTouchControls
    @Environment(\.videoRestoration) private var restoration

    var body: some View {
        if PictureInPictureSource.supported, player.isVideoMode {
            let session = player.pictureInPicture
            let generation = player.playbackGeneration
            let active = session.state == .active || session.state == .stopping
            let title = active ? L10n.string("Stop Picture in Picture") : L10n.string("Start Picture in Picture")
            Button {
                guard generation == player.playbackGeneration else { return }
                if active {
                    session.stop()
                } else {
                    #if os(macOS)
                    session.start(source, model: player) { [weak window = NSApp.keyWindow] in
                        window?.makeKeyAndOrderFront(nil)
                    }
                    #else
                    session.start(source, model: player) { [restoration, fullScreen] in
                        restoration.restore(fullScreen)
                    }
                    #endif
                }
            } label: {
                Label(title, systemImage: active ? "pip.exit" : "pip.enter")
                    .labelStyle(.iconOnly)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .frame(minWidth: usesTouchControls ? 44 : nil, minHeight: usesTouchControls ? 44 : nil)
            .disabled(session.state == .starting || session.state == .stopping ||
                (!active && (!source.isPossible || !(player.isPlaying || player.isPaused))))
            .help(title)
            .accessibilityIdentifier(
                fullScreen ? "videoFullScreenPictureInPictureButton" : "videoPictureInPictureButton"
            )
            .task(id: generation) {
                guard !Task.isCancelled, generation == player.playbackGeneration else { return }
                source.prepare(for: generation)
            }
        }
    }
}

/// Use each visible view's own AVPlayerLayer as the transition source. Only the user-selected
/// source is retained by the model while PiP is starting or active.
@MainActor
@Observable
final class PictureInPictureSource: NSObject, PictureInPictureControlling,
    @preconcurrency AVPictureInPictureControllerDelegate {
    static let supported = AVPictureInPictureController.isPictureInPictureSupported()
    @ObservationIgnored lazy var layer = AVPlayerLayer()
    var player: AVPlayer? { layer.player }
    private(set) var isPossible = false
    private var generation: UInt64?
    private var controller: AVPictureInPictureController?
    private var possibility: NSKeyValueObservation?
    private weak var session: PictureInPictureSession?

    func prepare(for generation: UInt64) {
        guard self.generation != generation, Self.supported else { return }
        self.generation = generation
        isPossible = false
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        possibility = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                self.isPossible = self.controller?.isPictureInPicturePossible == true
            }
        }
    }

    func start(_ session: PictureInPictureSession) {
        guard let controller, controller.isPictureInPicturePossible else { return session.finished(self) }
        self.session = session
        controller.startPictureInPicture()
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    func detach() {
        session = nil
        possibility = nil
        controller?.delegate = nil
        controller?.stopPictureInPicture()
        controller?.contentSource = nil
        controller = nil
        isPossible = false
        generation = nil
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        if self.controller === controller { session?.started(self) }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        if self.controller === controller { session?.finished(self) }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        if self.controller === controller { session?.finished(self) }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
    ) {
        completion(self.controller === controller && session?.restoreInterface(for: self) == true)
    }
}
