import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct VideoAreaView: View {
    let player: PlayerViewModel
    var showsBackToListButton = true
    var presentVideoFullScreen: (() -> Void)?
    @State private var pictureSource = PictureInPictureSource()
    @Environment(\.usesTouchControls) private var usesTouchControls
    @State private var isFullScreenPresented = false
    @State private var showsControls = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    #if os(macOS)
    @State private var fullScreenPresenter = VideoFullScreenPresenter()
    #endif

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            PlayerLayerView(player: player.videoService.player, playerLayer: pictureSource.layer)
                .padding(.vertical, 18)
                .contentShape(Rectangle())
                .gesture(videoTapGesture)
                .modifier(VideoPlaybackAccessibility(player: player))

            ViewThatFits(in: .horizontal) {
                controls
                controls.labelStyle(.iconOnly).controlSize(.small)
            }
            .padding(14)
            .opacity(showsControls || voiceOver ? 1 : 0)
            .allowsHitTesting(showsControls || voiceOver)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: showsControls)
        }
        .onAppear {
            showsControls = true
        }
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                showsControls = true
            case .ended:
                showsControls = false
            }
        }
        #else
        .onHover { hovering in
            showsControls = hovering
        }
        #endif
        #if !os(macOS)
        .fullScreenCover(isPresented: $isFullScreenPresented) {
            FullScreenVideoView(player: player)
        }
        #endif
    }

    private var controls: some View {
        HStack {
            if showsBackToListButton {
                Button {
                    player.showVideoArea = false
                } label: {
                    Label("Back to List", systemImage: "chevron.left")
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
            VideoTracksMenu(player: player)
            PictureInPictureButton(player: player, source: pictureSource)
            Button {
                presentFullScreen()
            } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: usesTouchControls ? 44 : nil)
        }
    }

    private var videoTapGesture: some Gesture {
        TapGesture(count: 2)
            .onEnded {
                presentFullScreen()
            }
            .exclusively(
                before: TapGesture()
                    .onEnded {
                        player.togglePlayPause()
                    }
            )
    }

    private func presentFullScreen() {
        #if os(macOS)
        fullScreenPresenter.present(player: player)
        #else
        guard player.isVideoMode, player.currentItem?.isVideo == true else { return }
        if let presentVideoFullScreen {
            presentVideoFullScreen()
        } else {
            isFullScreenPresented = true
        }
        #endif
    }
}

struct FullScreenVideoView: View {
    let player: PlayerViewModel
    var onClose: (() -> Void)?
    @State private var pictureSource = PictureInPictureSource()
    @Environment(\.usesTouchControls) private var usesTouchControls
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
                .ignoresSafeArea()

            fullScreenVideo
                .contentShape(Rectangle())
                .gesture(videoTapGesture)

            #if os(iOS)
            fullScreenControls
            #else
            HStack(spacing: 12) {
                videoOptions
                closeButton
            }
            .padding(18)
            .onChange(of: player.isVideoMode) { _, isVideo in
                if !isVideo { close() }
            }
            #endif
        }
        .modifier(VideoResumePrompt(player: player))
    }

    @ViewBuilder private var videoOptions: some View {
        VideoTracksMenu(player: player, fullScreen: true)
        PictureInPictureButton(player: player, source: pictureSource, fullScreen: true)
    }

    #if os(iOS)
    private var fullScreenControls: some View {
        GeometryReader { proxy in
            let frame = FullScreenVideoLayout.controlsFrame(
                in: CGRect(origin: .zero, size: proxy.size),
                activeDivisionFrames: DeckReservedRegions.activeDivisionFrames(in: proxy)
            )
            DeckSafeControlsOverlay {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        playbackButton
                        videoOptions
                        closeButton
                    }
                    VStack(alignment: .trailing, spacing: 12) {
                        HStack(spacing: 12) { playbackButton; closeButton }
                        HStack(spacing: 12) { videoOptions }
                    }
                    .labelStyle(.iconOnly)
                }
                .padding(18)
            }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
        }
    }
    #endif

    @ViewBuilder private var fullScreenVideo: some View {
        #if os(iOS)
        GeometryReader { proxy in
            let frame = FullScreenVideoLayout.videoFrame(
                in: CGRect(origin: .zero, size: proxy.size),
                activeDivisionFrames: DeckReservedRegions.activeDivisionFrames(in: proxy)
            )
            PlayerLayerView(player: player.videoService.player, playerLayer: pictureSource.layer)
                .frame(width: frame.width, height: frame.height)
                .modifier(VideoPlaybackAccessibility(player: player))
                #if DEBUG
                .modifier(DuoPanelRegionDiagnostics(regionID: "fullScreenVideo"))
                #endif
                .offset(x: frame.minX, y: frame.minY)
        }
        .ignoresSafeArea()
        #else
        PlayerLayerView(player: player.videoService.player, playerLayer: pictureSource.layer)
            .ignoresSafeArea()
            .modifier(VideoPlaybackAccessibility(player: player))
        #endif
    }

    private var closeButton: some View {
        Button {
            close()
        } label: {
            Label("Close", systemImage: "xmark")
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .frame(minWidth: usesTouchControls ? 44 : nil, minHeight: usesTouchControls ? 44 : nil)
        .accessibilityIdentifier("videoFullScreenCloseButton")
    }

    #if os(iOS)
    private var playbackButton: some View {
        Button { player.togglePlayPause() } label: {
            Label(player.canPause ? L10n.string("Pause") : L10n.string("Play"),
                  systemImage: player.canPause ? "pause.fill" : "play.fill")
                .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .frame(minWidth: 44, minHeight: 44)
        .disabled(!player.isVideoMode)
        .accessibilityIdentifier("videoFullScreenPlayPauseButton")
    }
    #endif

    private var videoTapGesture: some Gesture {
        TapGesture(count: 2)
            .onEnded {
                close()
            }
            .exclusively(
                before: TapGesture()
                    .onEnded {
                        player.togglePlayPause()
                    }
            )
    }

    private func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

private struct VideoPlaybackAccessibility: ViewModifier {
    let player: PlayerViewModel

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Video")
            .accessibilityValue(player.isPlaying ? Text("Playing") : Text("Paused"))
            .accessibilityHint("Activate to play or pause")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                player.togglePlayPause()
            }
    }
}

#if os(macOS)
@MainActor
private final class VideoFullScreenPresenter {
    private var window: NSWindow?

    func present(player: PlayerViewModel) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = NSWindow(
            contentRect: screenFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = player.currentItem?.title ?? L10n.string("Video")
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: FullScreenVideoView(player: player) { [weak self, weak window] in
                window?.close()
                self?.window = nil
            }
        )
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
        self.window = window
    }
}
#endif

#if os(macOS)
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    let playerLayer: AVPlayerLayer

    func makeNSView(context: Context) -> PlayerHostingView {
        let view = PlayerHostingView(playerLayer: playerLayer)
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerHostingView, context: Context) {
        nsView.playerLayer.player = player
    }
}

final class PlayerHostingView: NSView {
    let playerLayer: AVPlayerLayer

    init(playerLayer: AVPlayerLayer) {
        self.playerLayer = playerLayer
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
#else
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let playerLayer: AVPlayerLayer

    func makeUIView(context: Context) -> PlayerHostingView {
        let view = PlayerHostingView(playerLayer: playerLayer)
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerHostingView, context: Context) {
        uiView.playerLayer.player = player
    }
}

final class PlayerHostingView: UIView {
    let playerLayer: AVPlayerLayer

    init(playerLayer: AVPlayerLayer) {
        self.playerLayer = playerLayer
        super.init(frame: .zero)
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}
#endif
