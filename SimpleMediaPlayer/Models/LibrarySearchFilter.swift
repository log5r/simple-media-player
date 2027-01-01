import Foundation

nonisolated enum LibraryFilterMatchMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case all
    case any

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: L10n.string("All (AND)")
        case .any: L10n.string("Any (OR)")
        }
    }
}

nonisolated enum LibraryAnalysisStatus: String, CaseIterable, Sendable, Codable {
    case any, analyzed, notAnalyzed, failed

    func matches(_ summary: TrackAnalysisSummary?) -> Bool {
        switch self {
        case .any: true
        case .analyzed: summary?.failed == false
        case .notAnalyzed: summary == nil
        case .failed: summary?.failed == true
        }
    }

    var title: String {
        switch self {
        case .any: L10n.string("Any")
        case .analyzed: L10n.string("Analyzed")
        case .notAnalyzed: L10n.string("Not Analyzed")
        case .failed: L10n.string("Analysis Failed")
        }
    }
}

nonisolated struct LibrarySearchFilter: Equatable, Sendable, Codable {
    var title = ""
    var album = ""
    var artist = ""
    var albumArtist = ""
    var composer = ""
    var genre = ""
    var minimumBPM = ""
    var maximumBPM = ""
    var tonic: Int?
    var isMinor: Bool?
    var analysisStatus: LibraryAnalysisStatus = .any
    var matchMode: LibraryFilterMatchMode = .all

    var isActive: Bool {
        activeCriteria.isEmpty == false
    }

    var activeCriteriaCount: Int {
        activeCriteria.count
    }

    mutating func clear() {
        self = Self(matchMode: matchMode)
    }

    func matches<Item: LibraryListItemValues>(_ item: Item, searchText: String = "") -> Bool {
        prepared(searchText: searchText).matches(item)
    }

    func prepared(searchText: String = "") -> Prepared {
        Prepared(searchQuery: normalized(searchText), criteria: activeCriteria, matchMode: matchMode)
    }

    nonisolated struct Prepared: Sendable {
        fileprivate let searchQuery: String
        fileprivate let criteria: [Criterion]
        fileprivate let matchMode: LibraryFilterMatchMode

        func matches<Item: LibraryListItemValues>(_ item: Item) -> Bool {
            if searchQuery.isEmpty == false {
                guard LibrarySearchFilter.contains(searchQuery, in: item.title)
                    || LibrarySearchFilter.contains(searchQuery, in: item.artist)
                    || LibrarySearchFilter.contains(searchQuery, in: item.album)
                    || LibrarySearchFilter.contains(searchQuery, in: item.albumArtist ?? "")
                    || LibrarySearchFilter.contains(searchQuery, in: item.composer ?? "")
                    || LibrarySearchFilter.contains(searchQuery, in: item.genre ?? "") else {
                    return false
                }
            }

            guard criteria.isEmpty == false else { return true }
            switch matchMode {
            case .all: return criteria.allSatisfy { $0.matches(item) }
            case .any: return criteria.contains { $0.matches(item) }
            }
        }
    }

    nonisolated fileprivate enum Criterion: Sendable {
        case text(String, Field)
        case tempo(ClosedRange<Double>?)
        case key(tonic: Int?, isMinor: Bool?)
        case analysis(LibraryAnalysisStatus)

        func matches<Item: LibraryListItemValues>(_ item: Item) -> Bool {
            switch self {
            case let .text(query, field):
                return LibrarySearchFilter.contains(query, in: field.value(item))
            case let .tempo(range):
                guard !item.isVideo, let summary = item.analysisSummary, !summary.failed,
                      let bpm = summary.bpm, bpm > 0 else { return false }
                return range?.contains(bpm) == true
            case let .key(tonic, isMinor):
                guard !item.isVideo, let summary = item.analysisSummary, !summary.failed else { return false }
                return (tonic == nil || summary.tonic == tonic) && (isMinor == nil || summary.isMinor == isMinor)
            case let .analysis(status):
                return !item.isVideo && status.matches(item.analysisSummary)
            }
        }
    }

    nonisolated fileprivate enum Field: Sendable {
        case title, album, artist, albumArtist, composer, genre

        func value<Item: LibraryListItemValues>(_ item: Item) -> String {
            switch self {
            case .title: item.title
            case .album: item.album
            case .artist: item.artist
            case .albumArtist: item.albumArtist ?? ""
            case .composer: item.composer ?? ""
            case .genre: item.genre ?? ""
            }
        }
    }

    // Parse once per request. Both endpoints are inclusive and form one criterion, even in OR mode.
    var bpmRange: ClosedRange<Double>? {
        func bound(_ value: String, fallback: Double) -> Double? {
            let text = normalized(value)
            return text.isEmpty ? fallback : Double(text.replacingOccurrences(of: ",", with: "."))
        }
        guard let low = bound(minimumBPM, fallback: 0),
              let high = bound(maximumBPM, fallback: .greatestFiniteMagnitude),
              low.isFinite, high.isFinite, low >= 0, low <= high else { return nil }
        return low...high
    }

    private var activeCriteria: [Criterion] {
        let fields: [(String, Field)] = [
            (title, .title), (album, .album), (artist, .artist), (albumArtist, .albumArtist),
            (composer, .composer), (genre, .genre)
        ]
        var criteria = fields.compactMap { value, field -> Criterion? in
            let query = normalized(value)
            return query.isEmpty ? nil : .text(query, field)
        }
        if !normalized(minimumBPM).isEmpty || !normalized(maximumBPM).isEmpty {
            criteria.append(.tempo(bpmRange))
        }
        if tonic != nil || isMinor != nil { criteria.append(.key(tonic: tonic, isMinor: isMinor)) }
        if analysisStatus != .any { criteria.append(.analysis(analysisStatus)) }
        return criteria
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func contains(_ query: String, in value: String) -> Bool {
        value.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        ) != nil
    }
}
