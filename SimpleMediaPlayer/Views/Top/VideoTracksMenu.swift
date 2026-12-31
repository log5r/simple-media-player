import AVFoundation
import SwiftUI

struct VideoTracksMenu: View {
    let player: PlayerViewModel
    var fullScreen = false
    @Environment(\.usesTouchControls) private var usesTouchControls
    @Environment(\.locale) private var locale

    var body: some View {
        if let tracks = player.videoService.trackSelection, tracks.audio != nil || tracks.subtitles != nil {
            Menu {
                if let audio = tracks.audio {
                    picker("Audio Track", choices: audio, tracks: tracks)
                }
                if let subtitles = tracks.subtitles {
                    picker("Subtitles", choices: subtitles, tracks: tracks)
                }
            } label: {
                Label("Audio and Subtitles", systemImage: "captions.bubble")
                    .labelStyle(.iconOnly)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .menuStyle(.button)
            .buttonStyle(.borderedProminent)
            .frame(minWidth: usesTouchControls ? 44 : nil, minHeight: usesTouchControls ? 44 : nil)
            .accessibilityIdentifier(fullScreen ? "videoFullScreenTracksMenu" : "videoTracksMenu")
        }
    }

    private func picker(
        _ title: LocalizedStringKey, choices: VideoTrackSelection.Choices, tracks: VideoTrackSelection
    ) -> some View {
        Picker(title, selection: Binding(
            get: { choices.selected },
            set: { tracks.select($0, in: choices) }
        )) {
            if choices.canDisable {
                Text("Off").tag(nil as AVMediaSelectionOption?)
            }
            ForEach(choices.options, id: \.self) { option in
                Text(verbatim: option.displayName(with: locale)).tag(Optional(option))
            }
        }
        .pickerStyle(.inline)
    }
}
