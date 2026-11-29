import SwiftUI
import SwiftData

struct LyricsPanelView: View {
    let item: MediaItem?
    let listIndex: Int?
    let libraryService: LibraryService
    var page: PanelContent?
    var playbackPlayer: PlayerViewModel?
    var browsingState: LibraryBrowsingState?
    /// Sheets can share page selection while keeping their nested editors locally presented.
    var contentSelection: Binding<PanelContent>?
    /// The phone deck edits from its navigation bar and More menu, so it hides the bottom edit bar.
    var showsEditBar = true
    /// Editors presented outside this panel advance this so the information reloads after they close.
    var informationRevision = 0
    @Environment(\.usesTouchControls) var usesTouchControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) var modelContext
    #if os(macOS)
    @Environment(\.openWindow) var openWindow
    #endif
    @State private var loadedLyrics = LoadedLyrics()
    @State private var selectedContent = PanelContent.lyrics
    #if !os(macOS)
    @State var isArtworkPreviewPresented = false
    #endif
    @State private var infoItem: MediaItem?
    @State private var lyricsItem: MediaItem?
    @State var informationDraft: MediaMetadataEditDraft?
    @State var informationDraftItemID: UUID?
    @State var informationDraftArtworkID: UUID?
    @State var informationLoadRequestID = UUID()

    var body: some View {
        let lyricsSource = LyricsSource(itemID: item?.id, raw: item?.lyricsRaw)
        VStack(alignment: .leading, spacing: 0) {
            if page == nil {
                Picker("Panel Content", selection: selectedContentBinding) {
                    ForEach(PanelContent.allCases) { content in
                        Label(content.title, systemImage: content.systemImage)
                            .tag(content)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("lyricsPanelContentPicker")
                .labelsHidden()
                .controlSize(.small)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(.bar)
            }
            switch page ?? selectedContentBinding.wrappedValue {
            case .lyrics:
                lyricsContent
                    .task(id: item?.id) {
                        guard let item else { return }
                        await libraryService.refreshMissingLyrics(for: item, in: modelContext)
                    }
            case .information:
                informationContent
                    .task(id: [item?.id, item?.artworkID]) {
                        await reloadInformation()
                    }
            }
        }
        .background(.background)
        .onChange(of: lyricsSource, initial: true) { _, source in
            loadedLyrics = LoadedLyrics(itemID: source.itemID, parsed: LyricsParser.parse(source.raw))
        }
        .onChange(of: browsingState?.infoItem?.id) { oldID, newID in
            if newID == nil, oldID == item?.id { Task { await reloadInformation() } }
        }
        .onChange(of: informationRevision) { _, _ in Task { await reloadInformation() } }
        .sheet(isPresented: Binding(
            get: { infoItem != nil },
            set: { if $0 == false { infoItem = nil } }
        ), onDismiss: {
            Task { await reloadInformation() }
        }, content: {
            if let infoItem {
                MediaInfoView(item: infoItem, libraryService: libraryService)
            }
        })
        .sheet(isPresented: Binding(
            get: { lyricsItem != nil },
            set: { if $0 == false { lyricsItem = nil } }
        )) {
            if let lyricsItem {
                LyricsEditorView(item: lyricsItem, libraryService: libraryService)
            }
        }
        .reportsNestedPresentation(infoItem != nil || lyricsItem != nil || presentsArtworkPreview)
    }

    private var selectedContentBinding: Binding<PanelContent> {
        if let contentSelection { return contentSelection }
        return Binding {
            browsingState?.panelContent ?? selectedContent
        } set: { content in
            if let browsingState {
                browsingState.panelContent = content
            } else {
                selectedContent = content
            }
        }
    }

    private var lyricsContent: some View {
        let parsed = loadedLyrics.parsed
        let activeIndex = activeLyricIndex
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    if parsed.lines.isEmpty || item?.isVideo == true {
                        Text("No lyrics available")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 36)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            // Iterate the indices directly so each playback clock update does not copy every line.
                            ForEach(parsed.lines.indices, id: \.self) { index in
                                let line = parsed.lines[index]
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(usesTouchControls ? .title3 : .system(size: 13))
                                    .fontWeight(activeIndex == index ? .bold : .regular)
                                    .foregroundStyle(activeIndex == index ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                                    .accessibilityAddTraits(activeIndex == index ? .isSelected : [])
                            }
                        }
                        .padding(14)
                    }
                }
                .onChange(of: activeIndex, initial: true) { _, index in
                    guard let index else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
            // Start each track at the top and run the initial active-line scroll after its lyrics load.
            .id(loadedLyrics.itemID)

            if showsEditBar {
                Divider()
                lyricsEditBar
            }
        }
    }

    private var activeLyricIndex: Int? {
        guard loadedLyrics.itemID == item?.id, loadedLyrics.parsed.hasTimeTags,
              let playbackTime = playbackPlayer?.currentTime else { return nil }
        return loadedLyrics.parsed.activeLineIndex(at: playbackTime)
    }

    private var lyricsButtonTitle: LocalizedStringKey {
        loadedLyrics.parsed.lines.isEmpty ? "Add Lyrics…" : "Edit Lyrics…"
    }

    #if !os(macOS)
    func artworkPreview(_ image: Image) -> some View {
        image
            .resizable()
            .scaledToFit()
            .accessibilityLabel("Artwork")
            .accessibilityIdentifier("artworkPreviewImage")
            .padding(28)
            .frame(
                minWidth: usesTouchControls ? 0 : 420,
                idealWidth: usesTouchControls ? nil : 520,
                maxWidth: usesTouchControls ? .infinity : 640,
                minHeight: usesTouchControls ? 0 : 420,
                idealHeight: usesTouchControls ? nil : 520,
                maxHeight: usesTouchControls ? .infinity : 640
            )
            .background(.background)
            .overlay(alignment: .topTrailing) {
                Button {
                    isArtworkPreviewPresented = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .frame(minWidth: usesTouchControls ? 44 : nil, minHeight: usesTouchControls ? 44 : nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .help("Close")
                .padding(12)
            }
    }
    #endif

    private var informationContent: some View {
        VStack(spacing: 0) {
            if let item {
                if informationDraftItemID == item.id {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(MediaListColumn.allCases) { column in
                                if column == .artwork {
                                    artworkInformationRow(
                                        item: item,
                                        artworkData: informationArtworkData(for: item)
                                    )
                                } else {
                                    informationRow(
                                        label: column.settingsTitle,
                                        value: informationValue(for: column, item: item)
                                    )
                                }

                                Divider()
                                    .padding(.leading, 14)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading...")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Text("No Track")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showsEditBar {
                Divider()
                informationEditBar
            }
        }
    }

}

private struct LyricsSource: Equatable {
    let itemID: UUID?
    let raw: String?
}

private struct LoadedLyrics {
    var itemID: UUID?
    var parsed = ParsedLyrics(lines: [], hasTimeTags: false)
}

private extension LyricsPanelView {
    var lyricsEditBar: some View {
        HStack {
            Spacer()
            Button {
                if let browsingState {
                    browsingState.lyricsItem = item
                } else {
                    lyricsItem = item
                }
            } label: {
                Label(lyricsButtonTitle, systemImage: "square.and.pencil")
                    .frame(minHeight: usesTouchControls ? 44 : nil)
            }
            .disabled(item?.isInLibrary != true || item?.isVideo == true)
        }
        .padding(12)
        .background(.bar)
    }

    var informationEditBar: some View {
        HStack {
            Spacer()
            Button {
                if let browsingState {
                    browsingState.infoItem = item
                } else {
                    infoItem = item
                }
            } label: {
                Label("Edit Information…", systemImage: "pencil")
                    .frame(minHeight: usesTouchControls ? 44 : nil)
            }
            .disabled(item?.isInLibrary != true || informationDraftItemID != item?.id)
        }
        .padding(12)
        .background(.bar)
    }
}
