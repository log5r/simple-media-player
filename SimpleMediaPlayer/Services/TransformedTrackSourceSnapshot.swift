import Foundation
import SwiftData

enum CopyLyricsPolicy: Sendable {
    case inherit
    case appOnly
    case embed(AppOnlyLyrics)
}

/// Approval covers only this track and the lyrics saved at the time of the choice.
struct AppOnlyLyrics: Equatable, Sendable {
    private let itemID: UUID
    private let text: String

    @MainActor init?(item: MediaItem) {
        guard !item.lyricsEmbeddedInFile, let lyrics = item.lyricsRaw,
              !lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        itemID = item.id
        text = lyrics
    }

    @MainActor func matches(_ item: MediaItem) -> Bool {
        itemID == item.id && text == item.lyricsRaw
    }
}

/// Values belonging to the source when an export starts, independent of later edits or deletion.
struct TransformedTrackSourceSnapshot: Sendable {
    let registeredID: UUID?
    let metadata: MediaMetadataModelValues
    let editedArtist: String?
    let editedAlbum: String?
    let hasEditedTextMetadata: Bool
    let lyricsRaw: String?
    let hasEditedLyrics: Bool
    let lyricsEmbeddedInFile: Bool
    var artworkData: Data?

    @MainActor init(item: MediaItem, lyricsPolicy: CopyLyricsPolicy = .inherit) {
        registeredID = item.modelContext == nil ? nil : item.id
        metadata = MediaMetadataModelValues(
            title: item.title, artist: item.artist, album: item.album, genre: item.genre,
            year: item.year, trackNumber: item.trackNumber, comment: item.comment,
            albumArtist: item.albumArtist, composer: item.composer, discNumber: item.discNumber,
            isCompilation: item.isCompilation
        )
        lyricsRaw = item.lyricsRaw
        hasEditedLyrics = item.hasEditedLyrics
        lyricsEmbeddedInFile = switch lyricsPolicy {
        case .inherit: item.lyricsEmbeddedInFile
        case .appOnly: false
        case let .embed(approved): approved.matches(item)
        }
        editedArtist = item.editedArtist
        editedAlbum = item.editedAlbum
        hasEditedTextMetadata = item.hasEditedTextMetadata
        // Filled from the asynchronous artwork read after the model values have been frozen.
        artworkData = nil
    }

    @MainActor func applyEditedMetadata(to item: MediaItem, title: String) throws {
        try Task.checkCancellation()
        item.editedTitle = hasEditedTextMetadata ? title : nil
        item.editedArtist = editedArtist
        item.editedAlbum = editedAlbum
        item.hasEditedTextMetadata = hasEditedTextMetadata
        item.hasEditedLyrics = hasEditedLyrics
        item.lyricsEmbeddedInFile = lyricsEmbeddedInFile
    }
}
