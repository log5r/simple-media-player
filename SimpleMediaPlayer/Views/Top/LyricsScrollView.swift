import SwiftUI

/// Bind a rendered line to both the playback request and the lyrics before any subsequent edits.
struct LyricsSource: Equatable {
    let target: PlaybackSeekTarget
    let raw: String?

    init(item: MediaItem?, generation: UInt64) {
        target = PlaybackSeekTarget(itemID: item?.id, generation: generation)
        raw = item?.isVideo == false ? item?.lyricsRaw : nil
    }

    func seek(to line: ParsedLyrics.Line, in player: PlayerViewModel) {
        guard let item = player.currentItem, !item.isVideo, item.lyricsRaw == raw,
              target.isValid(itemID: item.id, generation: player.playbackGeneration),
              let time = line.seekTime(in: player.duration) else { return }
        player.seek(to: time)
    }
}

struct LyricsScrollView: View {
    let source: LyricsSource
    let parsed: ParsedLyrics
    let player: PlayerViewModel
    @State private var followsPlayback = true
    @Environment(\.usesTouchControls) private var usesTouchControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = activeIndex
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        // The clock changes frequently. Keep the binary search and avoid copying every line.
                        ForEach(parsed.lines.indices, id: \.self) { index in
                            lyricRow(parsed.lines[index], isActive: index == active)
                                .id(index)
                        }
                    }
                    .padding(14)
                }
                .accessibilityIdentifier("lyricsScrollView")
                .onScrollPhaseChange { _, phase in
                    if parsed.hasTimeTags && (phase == .interacting || phase == .decelerating) {
                        followsPlayback = false
                    }
                }
                .onChange(of: followsPlayback ? (active ?? 0) : nil, initial: true) { _, index in
                    guard let index, parsed.hasTimeTags else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
            if !followsPlayback {
                Button {
                    followsPlayback = true
                } label: {
                    Label("Follow Current Line", systemImage: "scope")
                        .frame(minHeight: usesTouchControls ? 44 : nil)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var activeIndex: Int? {
        guard parsed.hasTimeTags,
              source.target.isValid(itemID: player.currentItem?.id, generation: player.playbackGeneration),
              let index = parsed.activeLineIndex(at: player.currentTime),
              parsed.lines[index].seekTime(in: player.duration) != nil
        else { return nil }
        return index
    }

    @ViewBuilder
    private func lyricRow(_ line: ParsedLyrics.Line, isActive: Bool) -> some View {
        let text = Text(verbatim: line.text.isEmpty ? " " : line.text)
            .font(usesTouchControls ? .title3 : .system(size: 13))
            .fontWeight(isActive ? .bold : .regular)
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        if let time = line.seekTime(in: player.duration) {
            let action = { source.seek(to: line, in: player) }
            let hint = L10n.format("Seek to %@", time.mediaTime)
            Button(action: action) {
                text
                    .frame(minHeight: usesTouchControls ? 44 : nil)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text.isEmpty ? hint : line.text)
            .accessibilityHint(Text(hint))
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .help(hint)
            #if os(macOS)
            .onKeyPress(.return) {
                action()
                return .handled
            }
            #endif
        } else {
            text
        }
    }
}
