import Foundation

/// The outcome of one `importFiles` request. Imports are serialized, so a caller reads its own result
/// from here rather than from the service's shared progress state, which the next request resets.
nonisolated struct MediaImportSummary: Sendable, Equatable {
    var createdCount = 0
    var duplicateCount = 0
    var errors: [String] = []

    /// File imports are silent on success. A warning can accompany a saved file, so the
    /// number of messages does not tell us how many files reached the library.
    var errorMessage: String? {
        guard !errors.isEmpty else { return nil }
        let details = errors.joined(separator: "\n")
        guard createdCount > 0 else { return details }
        let saved = createdCount == 1
            ? L10n.string("Imported 1 file.")
            : L10n.format("Imported %d files.", createdCount)
        return saved + "\n" + details
    }
}

/// Metadata that outranks a file's embedded tags during import, such as the values of the Music
/// library song a file was exported from. Edits made after the import outrank both, as usual.
nonisolated struct MediaImportOverride: Sendable, Equatable {
    var values = MediaMetadataEmbeddedValues()
    var artworkData: Data?
    var lyrics: String?
    var musicLibraryItemID: String?
    /// True when `values` is the complete set of text fields: a nil field clears the embedded value.
    /// False applies only the fields that are present.
    var replacesTextFields = false
    /// True when the same values were already written into the file, so the file and the item agree.
    var isEmbeddedInFile = false
}
