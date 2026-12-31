import SwiftUI

/// Only the frontmost playback surface presents the shared player's decision.
struct VideoResumePrompt: ViewModifier {
    let player: PlayerViewModel
    var isVisible = true
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        let request = isVisible && appearsActive ? player.videoResume.prompt : nil
        content.alert("Resume Video?", isPresented: .constant(request != nil), presenting: request) { request in
            Button(L10n.format("Resume from %@", request.time.mediaTime)) {
                player.chooseVideoStart(request, fromBeginning: false)
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(L10n.format("Resume from %@", Duration.seconds(request.time).formatted(
                .units(allowed: [.hours, .minutes, .seconds], width: .wide)
            )))
            Button("Start from Beginning") {
                player.chooseVideoStart(request, fromBeginning: true)
            }
            Button("Cancel", role: .cancel) {
                player.cancelVideoResume(request)
            }
        } message: { request in
            Text(request.title)
        }
    }
}
