import Foundation
import SwiftData

/// A lookup belongs to a single load, including during a switch between two
/// occurrences of the same library item. The controller checks its generation.
@MainActor
struct TrackAnalysisIndex {
    let target: MediaFileTarget
    let key: String

    nonisolated static func key(for url: URL) -> String? {
        MusicAnalysisCache.entryURL(for: url)?.lastPathComponent
    }

    static func begin(for target: MediaFileTarget?, url: URL) async -> Self? {
        guard let target, target.item.isInLibrary, !target.item.isVideo else { return nil }
        let key = await FileSystemWorkQueue.run { Self.key(for: url) }
        guard !Task.isCancelled, target.matchesItem else { return nil }
        let item = target.item
        if item.summarySourceKey != key, item.summaryVersion != nil, item.pendingTagBackupID == nil {
            item.analysisSummary = nil
        }
        return key.map { Self(target: target, key: $0) }
    }

    func isCurrent(_ url: URL) async -> Bool {
        let current = await FileSystemWorkQueue.run { Self.key(for: url) }
        guard !Task.isCancelled, target.matchesItem else { return false }
        guard key == current else {
            if target.item.summarySourceKey == key, target.item.pendingTagBackupID == nil {
                target.item.analysisSummary = nil
            }
            return false
        }
        return true
    }

    func publish(_ summary: TrackAnalysisSummary) {
        guard target.matchesItem, target.item.isInLibrary, !target.item.isVideo,
              target.item.pendingTagBackupID == nil else { return }
        let item = target.item
        var summary = summary
        if item.summarySourceKey == key {
            if summary.activity == nil { summary.activity = item.summaryActivity }
            if summary == item.analysisSummary { return }
        }
        // Use the main context's autosave. A background analysis must not commit
        // unrelated pending edits or a batch import early.
        item.analysisSummary = summary
        item.summarySourceKey = key
    }
}

extension LibraryService {
    /// Once per open, validate persisted rows and pick up pre-index analysis files.
    /// No decoder or Music Understanding session is started by library browsing.
    func restoreAnalysisSummaries(in container: ModelContainer) async {
        let changes = await FileSystemWorkQueue.run { [self] in
            let context = ModelContext(container)
            let rows = (try? context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { !$0.isVideo }))) ?? []
            return rows.compactMap { item in
                autoreleasepool {
                    let row = AnalysisRow(item)
                    return row.update(for: resolvedURL(for: row.reference))
                }
            }
        }
        guard !Task.isCancelled else { return }
        // Publish a single burst. Observers of the library would otherwise recapture
        // all rows for every batch of legacy files converted at first launch.
        for change in changes {
            let row = change.row
            guard !deletedItemIDs.contains(row.reference.id),
                  let item = container.mainContext.model(for: row.modelID) as? MediaItem,
                  item.isInLibrary, item.pendingTagBackupID == nil, !item.isVideo,
                  item.summarySourceKey == row.key, fileReference(for: item) == row.reference,
                  item.analysisSummary == row.summary else { continue }
            item.analysisSummary = change.summary
            item.summarySourceKey = change.key
        }
    }
}

private nonisolated struct AnalysisRow: Sendable {
    let modelID: PersistentIdentifier
    let reference: MediaFileReference
    let key: String?
    let summary: TrackAnalysisSummary?

    init(_ item: MediaItem) {
        modelID = item.persistentModelID
        reference = .init(id: item.id, bookmarkData: item.bookmarkData, fileName: item.fileName)
        key = item.summarySourceKey
        summary = item.analysisSummary
    }

    struct Update: Sendable {
        let row: AnalysisRow
        let key: String?
        let summary: TrackAnalysisSummary?
    }

    func update(for url: URL) -> Update? {
        guard let entry = MusicAnalysisCache.entryURL(for: url) else {
            return key == nil ? nil : Update(row: self, key: nil, summary: nil)
        }
        guard key != entry.lastPathComponent || summary == nil else { return nil }
        var result = MusicAnalysisCache.read(at: entry)?.summary()
        if result != nil {
            result?.activity = InstrumentActivity.read(at: MusicAnalysisCache.activityEntry(for: entry))?.fractions
        }
        guard result != nil || key != nil, MusicAnalysisCache.entryURL(for: url) == entry else { return nil }
        return Update(row: self, key: result == nil ? nil : entry.lastPathComponent, summary: result)
    }
}
