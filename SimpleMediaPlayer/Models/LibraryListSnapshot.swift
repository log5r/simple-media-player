import Foundation

/// The metadata used by list searches and ordering, without a dependency on SwiftData.
nonisolated protocol LibraryListItemValues {
    var id: UUID { get }
    var title: String { get }
    var artist: String { get }
    var album: String { get }
    var genre: String? { get }
    var albumArtist: String? { get }
    var composer: String? { get }
    var year: String? { get }
    var trackNumber: String? { get }
    var discNumber: String? { get }
    var duration: TimeInterval { get }
    var isVideo: Bool { get }
    var analysisSummary: TrackAnalysisSummary? { get }
    var addedAt: Date { get }
    var fileName: String { get }
    var displayArtist: String { get }
    var displayAlbum: String { get }
    var displayGenre: String { get }
    var displayContentType: String { get }
}

extension MediaItem: LibraryListItemValues {}

nonisolated struct LibraryListItemSnapshot: LibraryListItemValues, Sendable {
    let id: UUID
    let title: String
    let artist: String
    let album: String
    let genre: String?
    let albumArtist: String?
    let composer: String?
    let year: String?
    let trackNumber: String?
    let discNumber: String?
    let duration: TimeInterval
    let isVideo: Bool
    let analysisSummary: TrackAnalysisSummary?
    let addedAt: Date
    let fileName: String
    let displayArtist: String
    let displayAlbum: String
    let displayGenre: String
    let displayContentType: String

    @MainActor init(item: MediaItem) {
        id = item.id
        title = item.title
        artist = item.artist
        album = item.album
        genre = item.genre
        albumArtist = item.albumArtist
        composer = item.composer
        year = item.year
        trackNumber = item.trackNumber
        discNumber = item.discNumber
        duration = item.duration
        isVideo = item.isVideo
        analysisSummary = item.analysisSummary
        addedAt = item.addedAt
        fileName = item.fileName
        displayArtist = item.displayArtist
        displayAlbum = item.displayAlbum
        displayGenre = item.displayGenre
        displayContentType = item.displayContentType
    }
}

nonisolated struct LibraryListRequest: Equatable, Sendable, Codable {
    var section: LibrarySection?
    var searchText = ""
    var searchFilter = LibrarySearchFilter()
    var sortField: LibrarySortField = .dateAdded
    var sortDirection: LibrarySortDirection = .ascending

    init(
        section: LibrarySection? = nil,
        searchText: String = "",
        searchFilter: LibrarySearchFilter = LibrarySearchFilter(),
        sortField: LibrarySortField = .dateAdded,
        sortDirection: LibrarySortDirection = .ascending
    ) {
        self.section = section
        self.searchText = searchText
        self.searchFilter = searchFilter
        self.sortField = sortField
        self.sortDirection = sortDirection
    }
}

nonisolated struct LibraryListPlaylistEntrySnapshot: Sendable {
    let id: UUID
    let sortIndex: Int
}

/// Indices stay valid until a full capture. Insertions extend the snapshot, even if
/// the underlying query places a new model in the middle of its array.
nonisolated struct LibraryListOrder: Sendable {
    let request: LibraryListRequest
    let indices: [Int]
    let matches: [Bool]
}

nonisolated struct LibraryListResult: Sendable {
    let identifiers: [UUID]
    var entryIDs: [UUID?]?
    var order: LibraryListOrder?
    var comparisons = 0
}

nonisolated struct LibraryListSnapshot: Sendable {
    var items: [LibraryListItemSnapshot]
    // When present, each entry corresponds to the item at the same offset, including duplicates.
    let playlistEntries: [LibraryListPlaylistEntrySnapshot]?
    var request: LibraryListRequest
    var order: LibraryListOrder?
    // Fixed for this observed source. The live search can further narrow a saved list.
    var smartRules: LibraryListRequest?

    func result() -> LibraryListResult {
        do {
            var comparisons = 0
            let indices = try sortedIndices(comparisons: &comparisons)
            let matches = try matchingItems()
            var ids: [UUID] = []
            var entryIDs: [UUID?]? = playlistEntries == nil ? nil : []
            for index in indices where matches[index] {
                ids.append(items[index].id)
                entryIDs?.append(playlistEntries?[index].id)
            }
            try Task.checkCancellation()
            return LibraryListResult(
                identifiers: ids, entryIDs: entryIDs,
                order: LibraryListOrder(request: request, indices: indices, matches: matches),
                comparisons: comparisons
            )
        } catch {
            return LibraryListResult(identifiers: [])
        }
    }

    private func matchingItems() throws -> [Bool] {
        var matches: [Bool] = []
        if let order, order.request.section == request.section,
           order.request.searchText == request.searchText, order.request.searchFilter == request.searchFilter {
            matches = order.matches
        }
        let predicate = request.searchFilter.prepared(searchText: request.searchText)
        let saved = smartRules.map { $0.searchFilter.prepared(searchText: $0.searchText) }
        let section = (smartRules ?? request).section
        for index in matches.count..<items.count {
            try Task.checkCancellation()
            let item = items[index]
            matches.append((playlistEntries != nil || matchesSection(item, section))
                && saved?.matches(item) != false && predicate.matches(item))
        }
        return matches
    }

    private func sortedIndices(comparisons: inout Int) throws -> [Int] {
        try Task.checkCancellation()
        var previous: [Int] = []
        if let order, playlistEntries != nil || (order.request.sortField == request.sortField
            && order.request.sortDirection == request.sortDirection) {
            previous = order.indices
        }
        if previous.count == items.count { return previous }

        let sort = smartRules ?? request
        func precedes(_ lhs: Int, _ rhs: Int) throws -> Bool {
            comparisons += 1
            if comparisons.isMultiple(of: 128) { try Task.checkCancellation() }
            if let playlistEntries {
                let first = playlistEntries[lhs]
                let second = playlistEntries[rhs]
                if first.sortIndex == second.sortIndex { return first.id.uuidString < second.id.uuidString }
                return first.sortIndex < second.sortIndex
            }
            return sort.sortField.isOrderedBefore(items[lhs], items[rhs], direction: sort.sortDirection)
        }

        let additions = try (previous.count..<items.count).sorted(by: precedes)
        guard previous.isEmpty == false else { return additions }
        // Binary search only the remaining suffix. Avoid comparing every old title
        // again when only a few items arrived in an import interval.
        var merged: [Int] = []
        merged.reserveCapacity(items.count)
        var start = 0
        for index in additions {
            try Task.checkCancellation()
            var low = start
            var high = previous.count
            while low < high {
                let middle = low + (high - low) / 2
                if try precedes(index, previous[middle]) { high = middle } else { low = middle + 1 }
            }
            merged.append(contentsOf: previous[start..<low])
            merged.append(index)
            start = low
        }
        merged.append(contentsOf: previous[start...])
        return merged
    }

    private func matchesSection(_ item: LibraryListItemSnapshot, _ section: LibrarySection?) -> Bool {
        switch section {
        case nil: true
        case .allVideos: item.isVideo
        case .allSongs, .albums, .artists, .genres: item.isVideo == false
        }
    }
}
