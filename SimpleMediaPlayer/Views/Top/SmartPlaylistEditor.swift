import SwiftData
import SwiftUI

struct SmartPlaylistEditor: View {
    let playlist: Playlist
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var rules: LibraryListRequest
    @State private var saveError: String?

    init(playlist: Playlist) {
        self.playlist = playlist
        _name = State(initialValue: playlist.name)
        _rules = State(initialValue: playlist.smartRules ?? LibraryListRequest())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Search", text: $rules.searchText)
                    Picker("Media", selection: $rules.section) {
                        Text("All Media").tag(LibrarySection?.none)
                        Text("All Songs").tag(LibrarySection.allSongs)
                        Text("All Videos").tag(LibrarySection.allVideos)
                    }
                    Picker("Sort By", selection: $rules.sortField) {
                        ForEach(LibrarySortField.allCases) { field in Text(field.title).tag(field) }
                    }
                    Picker("Sort Direction", selection: $rules.sortDirection) {
                        ForEach(LibrarySortDirection.allCases) { direction in Text(direction.title).tag(direction) }
                    }
                }
                SearchFilterSections(filter: $rules.searchFilter)
            }
            .formStyle(.grouped)
            .navigationTitle("Edit Smart Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || rules.searchFilter.bpmRange == nil)
                        .accessibilityIdentifier("updateSmartPlaylist")
                }
            }
            .alert("Edit Smart Playlist", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480, idealHeight: 600)
        #endif
    }

    private func save() {
        do {
            try SmartPlaylistStore(context: modelContext).store(name: name, rules: rules, editing: playlist)
            dismiss()
        } catch {
            saveError = L10n.format("Could not save playlist: %@", error.localizedDescription)
        }
    }
}

struct EditSmartPlaylistButton: View {
    let playlist: Playlist
    let browsingState: LibraryBrowsingState

    var body: some View {
        Button("Edit Smart Playlist", systemImage: "slider.horizontal.3") {
            browsingState.smartPlaylistToEdit = playlist
        }
        .help("Edit Smart Playlist")
        .accessibilityIdentifier("editSmartPlaylist")
    }
}
