import Foundation

extension MediaMetadataEditDraft {
    nonisolated func forSaving(comparedTo original: MediaMetadataEditDraft) -> MediaMetadataEditDraft {
        // Another window may have saved a newer value for any field left untouched here.
        var changes: Set<MediaMetadataEditField> = []
        func compare<Value: Equatable>(_ field: MediaMetadataEditField, _ keyPath: KeyPath<Self, Value>) {
            if self[keyPath: keyPath] != original[keyPath: keyPath] { changes.insert(field) }
        }
        compare(.title, \.title)
        compare(.artist, \.artist)
        compare(.album, \.album)
        compare(.genre, \.genre)
        compare(.year, \.year)
        compare(.trackNumber, \.trackNumber)
        compare(.comment, \.comment)
        compare(.albumArtist, \.albumArtist)
        compare(.composer, \.composer)
        compare(.discNumber, \.discNumber)
        compare(.isCompilation, \.isCompilation)

        var draft = self
        draft.textFields = changes
        draft.editsTextMetadata = !changes.isEmpty
        return draft
    }
}
