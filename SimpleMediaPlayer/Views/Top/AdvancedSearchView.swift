import SwiftData
import SwiftUI

struct AdvancedSearchView: View {
    @Binding var filter: LibrarySearchFilter
    let browsingState: LibraryBrowsingState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesPhoneLayout) private var usesPhoneLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var playlistName = ""
    @State private var saveError: String?

    private var headerLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerLayout {
                Text("Advanced Search")
                    .font(.headline)

                if !dynamicTypeSize.isAccessibilitySize { Spacer() }

                Button("Clear Filters") {
                    filter.clear()
                }
                .accessibilityIdentifier("clearFiltersButton")
                .disabled(filter.isActive == false)

                Button("Done") {
                    dismiss()
                }
                .accessibilityIdentifier("advancedSearchDoneButton")
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()

            Divider()

            Form {
                SearchFilterSections(filter: $filter)

                if let rules = browsingState.smartPlaylistDraft {
                    Section {
                        TextField("Name", text: $playlistName)
                            .accessibilityIdentifier("smartPlaylistName")
                        Button("Save as Smart Playlist", systemImage: "gearshape.2") { save(rules) }
                            .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || filter.bpmRange == nil)
                            .accessibilityIdentifier("saveSmartPlaylist")
                        if let saveError { Text(saveError).foregroundStyle(.red) }
                    } footer: {
                        Text("Save the current search and sort order. Matching items update automatically.")
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(idealWidth: usesPhoneLayout ? nil : 440, idealHeight: usesPhoneLayout ? nil : 540)
    }

    private func save(_ rules: LibraryListRequest) {
        do {
            let playlist = try SmartPlaylistStore(context: modelContext).store(name: playlistName, rules: rules)
            dismiss()
            browsingState.select(.playlist(playlist.id))
        } catch {
            saveError = L10n.format("Could not save playlist: %@", error.localizedDescription)
        }
    }
}

struct SearchFilterSections: View {
    @Binding var filter: LibrarySearchFilter

    var body: some View {
        Section {
            AdaptiveSettingsPicker(
                title: "Match", selection: $filter.matchMode,
                options: LibraryFilterMatchMode.allCases.map { .init(value: $0, title: $0.title) },
                identifier: "libraryFilterMatch"
            )
        } footer: {
            Text("Choose whether media must match all filled filters or any filled filter.")
        }

        Section("Filters") {
            TextField("Title", text: $filter.title)
            TextField("Album", text: $filter.album)
            TextField("Artist", text: $filter.artist)
            TextField("Album Artist", text: $filter.albumArtist)
            TextField("Composer", text: $filter.composer)
            TextField("Genre", text: $filter.genre)
        }

        Section {
            Group {
                TextField("Minimum BPM", text: $filter.minimumBPM)
                    .accessibilityIdentifier("minimumBPM")
                TextField("Maximum BPM", text: $filter.maximumBPM)
                    .accessibilityIdentifier("maximumBPM")
            }
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            if filter.bpmRange == nil {
                Text("Enter a valid BPM range, with the minimum first.").foregroundStyle(.red)
            }

            Picker("Tonic", selection: $filter.tonic) {
                Text("Any").tag(Int?.none)
                ForEach(Self.notes.indices, id: \.self) { index in
                    Text(verbatim: Self.notes[index])
                        .accessibilityLabel(Self.spokenNotes[index])
                        .tag(index)
                }
            }
            .accessibilityIdentifier("originalTonic")
            Picker("Mode", selection: $filter.isMinor) {
                Text("Any").tag(Bool?.none)
                Text("Major").tag(false)
                Text("Minor").tag(true)
            }
            .accessibilityIdentifier("originalMode")
            Picker("Analysis Status", selection: $filter.analysisStatus) {
                ForEach(LibraryAnalysisStatus.allCases, id: \.self) { status in
                    Text(status.title).tag(status)
                }
            }
        } header: {
            Text("Original Tempo and Key")
        } footer: {
            Text("The BPM range counts as one filter. Tonic and mode together count as one key filter.")
        }
    }

    private static let notes = [
        "C", "C♯ / D♭", "D", "D♯ / E♭", "E", "F", "F♯ / G♭", "G", "G♯ / A♭", "A", "A♯ / B♭", "B"
    ]
    private static let spokenNotes: [LocalizedStringKey] = [
        "Note C", "C sharp or D flat", "Note D", "D sharp or E flat", "Note E", "Note F", "F sharp or G flat", "Note G",
        "G sharp or A flat", "Note A", "A sharp or B flat", "Note B"
    ]
}
