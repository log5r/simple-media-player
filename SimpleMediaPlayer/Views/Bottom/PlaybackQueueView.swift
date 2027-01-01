import SwiftUI

struct EnqueueButtons: View {
    let player: PlayerViewModel
    let item: MediaItem
    let browsingState: LibraryBrowsingState

    var body: some View {
        Button("Play Next", systemImage: "text.insert") {
            enqueue(at: .next)
        }
        .accessibilityIdentifier("playNext")
        Button("Play Last", systemImage: "text.append") {
            enqueue(at: .last)
        }
        .accessibilityIdentifier("playLast")
    }

    private func enqueue(at placement: PlaybackQueue.Placement) {
        guard item.isInLibrary else { return }
        if player.currentItem == nil { browsingState.playingListName = L10n.string("Up Next") }
        player.enqueue(item, at: placement)
        // Play/Space would otherwise replace the edited queue with the context menu's selection.
        if !browsingState.isBulkEditMode {
            browsingState.selectedItemID = player.isPlayingTransientItem ? nil : player.currentItem?.id
        }
    }
}

struct PlaybackQueueSheet: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PlaybackQueueView(player: player)
                .navigationTitle("Up Next")
                .toolbar {
                    ToolbarItemGroup { QueueControls(player: player) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .disablesVerticalToolbar()
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 320, idealHeight: 480)
        #endif
        .modifier(VideoResumePrompt(player: player))
    }
}

struct QueueControls: View {
    let player: PlayerViewModel

    var body: some View {
        let shuffled = player.playbackQueue.isShuffled
        let shuffleLabel: LocalizedStringKey = player.playbackQueue.smartShuffle
            ? "Smart Shuffle On" : (shuffled ? "Shuffle On" : "Shuffle Off")
        Group {
            Button(shuffleLabel, systemImage: shuffled ? "shuffle.circle.fill" : "shuffle") {
                player.playbackQueue.toggleShuffle()
            }
            .accessibilityIdentifier("queueShuffle")
            .help(shuffleLabel)
            Button(repeatLabel, systemImage: repeatSymbol) {
                switch player.playbackQueue.repeatMode {
                case .off: player.playbackQueue.repeatMode = .all
                case .all: player.playbackQueue.repeatMode = .one
                case .one: player.playbackQueue.repeatMode = .off
                }
            }
            .accessibilityIdentifier("queueRepeat")
            .help(repeatLabel)
            Button("Clear Queue", systemImage: "clear") { player.clearCurrentItem() }
                .disabled(player.playbackQueue.entries.isEmpty)
                .accessibilityIdentifier("clearQueue")
                .help("Clear Queue")
        }
        .labelStyle(.iconOnly)
    }

    private var repeatLabel: LocalizedStringKey {
        switch player.playbackQueue.repeatMode {
        case .off: "Repeat Off"
        case .all: "Repeat All"
        case .one: "Repeat One"
        }
    }

    private var repeatSymbol: String {
        switch player.playbackQueue.repeatMode {
        case .off: "repeat"
        case .all: "repeat.circle.fill"
        case .one: "repeat.1.circle.fill"
        }
    }
}

struct PlaybackQueueView: View {
    let player: PlayerViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let queue = player.playbackQueue
        ScrollViewReader { proxy in
            List {
                ForEach(queue.entries.enumerated(), id: \.element.id) { index, entry in
                    HStack {
                        trackButton(
                            entry, current: index == queue.currentIndex, next: index == queue.automaticNextIndex
                        )
                        if let cursor = queue.currentIndex, index > cursor {
                            editMenu(entry, at: index, cursor: cursor, count: queue.entries.count)
                        }
                    }
                    .id(entry.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if queue.entries.isEmpty {
                    ContentUnavailableView("Queue is Empty", systemImage: "music.note.list")
                }
            }
            .onChange(of: queue.current?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { QueueSongControls(player: player) }
    }

    private func trackButton(_ entry: PlaybackQueue.Entry, current: Bool, next: Bool) -> some View {
        Button { player.playQueueEntry(entry.id) } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(entry.item.title).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(entry.item.displayArtist).font(.caption).foregroundStyle(.secondary)
                    if next && !current { Text("Up Next").font(.caption.bold()).foregroundStyle(.tint) }
                }
                Spacer()
                if current { Image(systemName: "speaker.wave.2.fill").accessibilityHidden(true) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("phoneQueue.\(entry.id)")
        .accessibilityValue(current ? playbackState : "")
    }

    private var playbackState: String {
        if player.isPlaying { return L10n.string("Playing") }
        return player.isPaused ? L10n.string("Paused") : L10n.string("Stopped")
    }

    private func editMenu(_ entry: PlaybackQueue.Entry, at index: Int, cursor: Int, count: Int) -> some View {
        Menu {
            Button("Move Up", systemImage: "arrow.up") {
                player.playbackQueue.moveUpcoming(entry.id, by: -1)
            }.disabled(index <= cursor + 1)
            Button("Move Down", systemImage: "arrow.down") {
                player.playbackQueue.moveUpcoming(entry.id, by: 1)
            }.disabled(index + 1 >= count)
            Button("Remove from Queue", systemImage: "minus.circle") {
                player.playbackQueue.removeUpcoming(entry.id)
            }
        } label: {
            Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(L10n.format("Queue options for %lld, %@", index + 1, entry.item.title))
        .accessibilityIdentifier("queueOptions.\(entry.id)")
    }
}
