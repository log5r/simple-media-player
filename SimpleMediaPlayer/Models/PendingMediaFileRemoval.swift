import Foundation
import SwiftData

nonisolated enum LibrarySchema {
    static func make() -> Schema {
        Schema([MediaItem.self, Playlist.self, PlaylistEntry.self, PendingMediaFileRemoval.self])
    }
}

/// Committed in the same save that removes the item. Keep the managed name across container moves.
@Model
nonisolated final class PendingMediaFileRemoval {
    var itemID: UUID
    var bookmarkData: Data
    var fileName: String
    var libraryID: String

    init(item: MediaItem, libraryID: String) {
        itemID = item.id
        bookmarkData = item.bookmarkData
        fileName = item.fileName
        self.libraryID = libraryID
    }

    var entry: PendingFileRemovalJournal.Entry {
        .init(id: itemID, bookmarkData: bookmarkData, fileName: fileName, libraryID: libraryID)
    }
}
