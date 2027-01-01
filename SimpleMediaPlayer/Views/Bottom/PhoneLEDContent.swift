import SwiftUI

struct PhoneLEDContent: View {
    let player: PlayerViewModel
    let palette: LEDDisplayPalette
    let mediaInfoStyle: MediaInfoDisplayStyle
    let layout: LEDDisplayLayout
    let visualizerHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: layout == .phoneDeck ? 8 : 3) {
            if layout == .phoneDeck {
                HStack {
                    Text(trackNumber)
                    Spacer()
                    Text(player.currentItem?.displayContentType ?? "")
                }
                .font(.custom("Dotrice-Regular", size: 14))
            }
            MarqueeText(
                text: player.currentItem?.title ?? L10n.string("No Track"),
                font: mediaInfoStyle.titleFont(scale: layout == .phoneDeck ? 1.6 : 1),
                tracking: mediaInfoStyle.textTracking, color: palette.primaryColor,
                shadowOpacity: palette.textShadowOpacity, shadowRadius: palette.textShadowRadius,
                isScrollingPaused: player.isPlaying == false
            )
            .frame(height: layout == .phoneDeck ? 30 : 18)
            if layout == .phoneDeck {
                MarqueeText(
                    text: subtitle, font: mediaInfoStyle.subtitleFont(scale: 1.2),
                    color: palette.primaryColor, shadowOpacity: palette.textShadowOpacity,
                    shadowRadius: palette.textShadowRadius, isScrollingPaused: player.isPlaying == false
                )
                .frame(height: 20)
            }
            if layout == .phoneDeck {
                // A narrow LED column must fit both the fixed-width clock and the format information.
                ViewThatFits(in: .horizontal) {
                    playbackInformation(timeScale: 1.5)
                    playbackInformation(timeScale: 1)
                }
            } else {
                playbackInformation(timeScale: 0.7)
            }
            if layout == .phoneDeck {
                Spacer(minLength: 0)
                MusicAnalysisStripView(player: player, palette: palette, mediaInfoStyle: mediaInfoStyle)
                VisualizerHostView(player: player, palette: palette).frame(height: visualizerHeight)
                    #if DEBUG && os(iOS)
                    .modifier(DuoPanelRegionDiagnostics(regionID: "phoneDeckSpectrum"))
                    #endif
            } else {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 0) {
                        MusicAnalysisStripView(player: player, palette: palette, mediaInfoStyle: mediaInfoStyle)
                        PlaybackProgressStrip(player: player, color: palette.primaryColor)
                    }
                    PlaybackProgressStrip(player: player, color: palette.primaryColor)
                }
            }
        }
        .foregroundStyle(palette.primaryColor)
        #if DEBUG && os(iOS)
        .modifier(DuoPanelRegionDiagnostics(regionID: "phoneDeckLEDContent"))
        #endif
    }

    private func playbackInformation(timeScale: CGFloat) -> some View {
        HStack(spacing: 8) {
            PlaybackTimeView(
                player: player, color: palette.primaryColor, scale: timeScale,
                shadowOpacity: palette.timeShadowOpacity, shadowRadius: palette.timeShadowRadius
            )
            Spacer(minLength: 0)
            if layout == .phoneDeck {
                AuxiliaryLEDColumns(player: player, palette: palette, informationScale: 1)
            } else if player.isVideoMode == false && player.pitchSemitones != 0 {
                Text("KEY " + PitchSpeedTextFormatter.pitch(player.pitchSemitones))
                    .font(.custom("Dotrice-Regular", size: 9))
            }
        }
    }

    private var trackNumber: String {
        if let number = player.currentItem?.trackNumber, !number.isEmpty { return number }
        return player.queuePosition.map(String.init) ?? "—"
    }

    private var subtitle: String {
        guard let item = player.currentItem, !item.isVideo else { return "" }
        return "\(item.displayArtist) - \(item.displayAlbum)"
    }
}
