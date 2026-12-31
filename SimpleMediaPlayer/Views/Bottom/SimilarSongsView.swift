import SwiftData
import SwiftUI

struct SimilarSongsView: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<MediaItem> { !$0.isVideo && $0.summaryVersion != nil })
    private var items: [MediaItem]
    @State private var results: SimilarSongs?

    private struct Search: Equatable {
        let request: SimilarSongs.Request
        let count: Int
    }

    var body: some View {
        let request = SimilarSongs.Request(player)
        NavigationStack {
            Group {
                if request.summary?.failed == true {
                    ContentUnavailableView("Music analysis unavailable", systemImage: "waveform.slash")
                } else if request.summary == nil {
                    ContentUnavailableView("Play a library song and wait for analysis.", systemImage: "music.note")
                } else if let results, results.request == request {
                    suggestions(results)
                } else {
                    ProgressView("Finding similar songs…")
                }
            }
            .navigationTitle("Similar Songs")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("closeSimilarSongs")
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .disablesVerticalToolbar()
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 460, minHeight: 320, idealHeight: 480)
        #endif
        .task(id: Search(request: request, count: items.count)) {
            let found = try? await SimilarSongs.find(request, in: items, player: player)
            if !Task.isCancelled && request == SimilarSongs.Request(player) { results = found }
        }
    }

    private func suggestions(_ results: SimilarSongs) -> some View {
        List {
            if let item = player.currentItem {
                Text(L10n.format("Based on %@", item.title)).font(.headline)
            }
            ForEach(results.songs) { song in
                if song.isCurrent {
                    Button {
                        if results.playNext(song, on: player) { dismiss() }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(song.item.title).font(.headline)
                                Text(song.item.displayArtist).foregroundStyle(.secondary)
                                Text(explanation(song.match)).font(.caption)
                            }
                            Spacer()
                            Label("Play Next", systemImage: "text.insert").labelStyle(.iconOnly)
                                .foregroundStyle(.tint)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("similarSong.\(song.id)")
                    .accessibilityHint(Text("Play Next"))
                }
            }
            if results.songs.count(where: \.isCurrent) < 10 {
                Text(
                    "Only analyzed library songs with comparable features appear here. Play more songs to add matches."
                )
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func explanation(_ match: SongSimilarity.Match) -> String {
        let reasons = match.reasons.prefix(2).map(\.title).formatted(.list(type: .and))
        return L10n.format("%lld%% match · %@", Int((match.score * 100).rounded()), reasons)
    }
}

struct QueueSongControls: View {
    let player: PlayerViewModel
    @State private var showsSuggestions = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls.fixedSize(horizontal: true, vertical: false)
            controls.labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .reportsNestedPresentation(showsSuggestions)
        .sheet(isPresented: $showsSuggestions) { SimilarSongsView(player: player) }
    }

    private var controls: some View {
        HStack {
            PracticeControls(player: player)
            Button("Similar Songs", systemImage: "music.note.list") { showsSuggestions = true }
                .disabled(player.currentItem?.isInLibrary != true || player.isVideoMode)
                .accessibilityIdentifier("similarSongs")
                .help("Similar Songs")
            let active = player.playbackQueue.smartShuffle
            Button("Smart Shuffle", systemImage: active ? "checkmark.circle.fill" : "sparkles") {
                player.playbackQueue.toggleSmartShuffle(recent: player.listeningHistory.recent)
            }
            .accessibilityValue(active ? L10n.string("On") : L10n.string("Off"))
            .accessibilityIdentifier("smartShuffle")
            .help("Smart Shuffle")
        }
    }
}
