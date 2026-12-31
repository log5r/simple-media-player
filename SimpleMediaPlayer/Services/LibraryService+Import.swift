import Foundation
import SwiftData

extension LibraryService {
    /// `overrides` carry values that take precedence over the file's embedded metadata, keyed by source URL.
    /// Cancelling the caller stops this request: the file in progress is discarded and the rest are skipped,
    /// while files registered before then are still saved. Earlier and later requests are not cancelled.
    @discardableResult
    func importFiles(
        from urls: [URL], overrides: [URL: MediaImportOverride] = [:],
        into context: ModelContext, existingItems: [MediaItem]
    ) async -> MediaImportSummary {
        guard urls.isEmpty == false else { return MediaImportSummary() }
        // ModelContext does not keep the store alive. Even cancellation saves the already
        // registered part of a batch after the view that started the import can disappear.
        let container = context.container
        defer { withExtendedLifetime(container) {} }

        let previousTask = importTask?.task
        let requestID = UUID()
        let task = Task { @MainActor in
            self.importRequestStarted()
            _ = await previousTask?.value
            return await self.performImport(
                from: urls, overrides: overrides, into: context, existingItems: existingItems
            )
        }
        importTask = (requestID, task)
        let summary = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if importTask?.id == requestID { importTask = nil }
        return summary
    }

    private func performImport(
        from urls: [URL], overrides: [URL: MediaImportOverride],
        into context: ModelContext, existingItems: [MediaItem]
    ) async -> MediaImportSummary {
        beginImportProgress(totalCount: urls.count)
        // Imports are serialized, so `lastImportErrors` belongs to this request until it returns.
        var summary = MediaImportSummary()
        defer {
            latestImportInsertion = nil
            finishImportProgress()
        }

        var duplicateIndex: ImportIndex
        do {
            duplicateIndex = ImportIndex(items: try importItems(existingItems, in: context))
        } catch {
            lastImportErrors.append(error.localizedDescription)
            return MediaImportSummary(errors: lastImportErrors)
        }
        let session = ImportSession(music: musicMetadataProvider.makeSession())
        var createdItems: [MediaItem] = []

        files: for (index, url) in urls.enumerated() {
            // A cancelled request is stopped, not failed, so the files left are not reported as errors.
            guard Task.isCancelled == false else { break }
            currentImportFileName = url.lastPathComponent
            importProgress = Double(index) / Double(urls.count)
            await Task.yield()

            do {
                if let item = try await importFile(
                    from: url, override: overrides[url], in: context, session: session, index: &duplicateIndex
                ) {
                    createdItems.append(item)
                } else {
                    summary.duplicateCount += 1
                }
            } catch is CancellationError where Task.isCancelled {
                break files
            } catch {
                lastImportErrors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            importCompletedFileCount = index + 1
            importProgress = Double(index + 1) / Double(urls.count)
        }

        do {
            try saveContext(context)
            await FileSystemWorkQueue.run { [copies = session.copies] in copies.finish() }
        } catch {
            // Keep the batch locked through cleanup. Some inserts may already have been saved.
            lastImportErrors.append(L10n.format("Could not save: %@", error.localizedDescription))
            discardUnsavedImports(createdItems, from: context, copies: session.copies)
        }
        // While importing another file, a playlist save can commit earlier inserts or the user can delete them.
        // Count only this request's remaining items after the final save or cleanup.
        summary.createdCount = createdItems.count { isLibraryItemLive($0, in: context) }
        summary.errors = lastImportErrors
        return summary
    }

    private func importFile(
        from url: URL, override: MediaImportOverride?, in context: ModelContext,
        session: ImportSession, index: inout ImportIndex
    ) async throws -> MediaItem? {
        let fingerprint = try await importFingerprint(for: url)
        // The duplicate checks share the import's limiter: a check left blocked by a cancelled request keeps
        // its slot, so cancel-and-retry cycles on a stalled volume cannot pile up blocked workers either.
        var isDuplicate = try await hasAvailableFileCancellable(
            for: index.byFingerprint[fingerprint.value] ?? [], in: context, limiter: importFileLimiter
        )
        if !isDuplicate, !index.legacyItems.isEmpty {
            if index.legacyItemsBySize == nil {
                index.legacyItemsBySize = try await groupImportCandidatesBySize(index.legacyItems)
            }
            var fingerprints = index.byFingerprint
            do {
                isDuplicate = try await hasMatchingLegacyFile(
                    fingerprint, candidates: index.legacyItemsBySize ?? [:],
                    index: &fingerprints, context: context
                )
            } catch {
                index.byFingerprint = fingerprints
                throw error
            }
            index.byFingerprint = fingerprints
        }
        // Exports of the same Music song never share bytes, so the song ID is checked here too.
        let isMusicDuplicate = try await isMusicLibraryDuplicate(override, in: index.byMusicID, context: context)
        // A check that finished after the request was cancelled does not count the file as a duplicate.
        try Task.checkCancellation()
        guard !isDuplicate, !isMusicDuplicate else { return nil }
        let (item, importedValues) = try await makeMediaItem(
            from: url, importFingerprint: fingerprint, musicSession: session.music, copies: session.copies
        )
        await apply(override, to: item, importedValues: importedValues)
        await beforeImportRegistration(url)
        if Task.isCancelled {
            await discardImportedCopy(named: item.fileName, id: item.id, copies: session.copies)
            throw CancellationError()
        }
        context.insert(item)
        latestImportInsertion = (latestImportInsertion?.batch ?? UUID(), item)
        index.insert(item)
        return item
    }

    /// A full addedAt-sorted query containing this newly registered model was fetched
    /// after the batch began. A delayed query or an unusual sort order may lack this anchor.
    func importBatch(for items: [MediaItem], in context: ModelContext) -> UUID? {
        guard let insertion = latestImportInsertion, items.last === insertion.item,
              insertion.item.modelContext === context else { return nil }
        return insertion.batch
    }

    private func importItems(_ existing: [MediaItem], in context: ModelContext) throws -> [MediaItem] {
        var items: [UUID: MediaItem] = [:]
        for item in existing { items[item.id] = item }
        for item in try context.fetch(FetchDescriptor<MediaItem>()) { items[item.id] = item }
        return Array(items.values)
    }

    private func hasMatchingLegacyFile(
        _ source: MediaImportFingerprint, candidates: [UInt64: [(item: MediaItem, url: URL)]],
        index: inout [String: [MediaItem]], context: ModelContext
    ) async throws -> Bool {
        for (candidate, url) in candidates[source.byteCount] ?? [] where candidate.importFingerprint == nil {
            // A failed read skips the candidate, but cancellation stops the comparison before the index changes.
            try Task.checkCancellation()
            let fingerprint = try? await importFingerprint(for: url)
            try Task.checkCancellation()
            guard let fingerprint, isLibraryItemLive(candidate, in: context) else { continue }
            candidate.importFingerprint = fingerprint.value
            index[fingerprint.value, default: []].append(candidate)
            if fingerprint == source { return true }
        }
        return false
    }

    /// Applied before the item is inserted. Override values replace the embedded ones; a nil text
    /// field keeps the embedded value unless the override replaces the whole set, and nil lyrics or
    /// artwork keep the embedded ones. When the override could not be written into the file, the item
    /// records the text, lyrics, and artwork as edited so later edits start from these values, not the file's tags.
    /// `importedValues` are the merged import values, with a nil artist or album when no source has one.
    private func apply(
        _ override: MediaImportOverride?, to item: MediaItem, importedValues: MediaMetadataEmbeddedValues
    ) async {
        guard let override else { return }
        var values = override.values
        if override.replacesTextFields {
            values.title = values.title ?? item.title
            values.artist = values.artist ?? "Unknown Artist"
            values.album = values.album ?? "Unknown Album"
            values.isCompilation = values.isCompilation ?? false
        }
        applyPrimaryValues(values, replacesAll: override.replacesTextFields, to: item)
        applySecondaryValues(values, replacesAll: override.replacesTextFields, to: item)
        if let lyrics = override.lyrics {
            if override.isEmbeddedInFile {
                item.lyricsRaw = lyrics
                item.lyricsEmbeddedInFile = true
            } else {
                item.setEditedLyrics(lyrics, embeddedInFile: false)
            }
        }
        var storedArtwork = false
        if let artwork = override.artworkData, let thumbnail = await artworkProcessor.thumbnail(from: artwork) {
            item.artworkData = thumbnail
            storedArtwork = true
        }
        item.musicLibraryItemID = override.musicLibraryItemID ?? item.musicLibraryItemID
        if override.isEmbeddedInFile == false {
            // The draft reads `Unknown Artist` and `Unknown Album` as display fallbacks, but a value from the
            // override or the file with that text is literal and stays an edit of that text.
            var draft = MediaMetadataEditDraft(item: item)
            let artist = override.values.artist ?? (override.replacesTextFields ? nil : importedValues.artist)
            let album = override.values.album ?? (override.replacesTextFields ? nil : importedValues.album)
            if artist == "Unknown Artist" { draft.artist = "Unknown Artist" }
            if album == "Unknown Album" { draft.album = "Unknown Album" }
            item.setEditedTextMetadata(draft)
            item.hasEditedArtwork = storedArtwork
        }
    }

    /// Runs inside the serialized import, so a second request for the same song that was queued
    /// before the first one registered its item still sees that item.
    private func isMusicLibraryDuplicate(
        _ override: MediaImportOverride?, in itemsByMusicID: [String: [MediaItem]], context: ModelContext
    ) async throws -> Bool {
        guard let musicID = override?.musicLibraryItemID, let items = itemsByMusicID[musicID] else { return false }
        return try await hasAvailableFileCancellable(for: items, in: context, limiter: importFileLimiter)
    }

    private func applyPrimaryValues(
        _ values: MediaMetadataEmbeddedValues, replacesAll: Bool, to item: MediaItem
    ) {
        if let title = values.title { item.title = title }
        if let artist = values.artist { item.artist = artist }
        if let album = values.album { item.album = album }
        if replacesAll || values.genre != nil { item.genre = values.genre }
        if replacesAll || values.year != nil { item.year = values.year }
        if replacesAll || values.trackNumber != nil { item.trackNumber = values.trackNumber }
    }

    private func applySecondaryValues(
        _ values: MediaMetadataEmbeddedValues, replacesAll: Bool, to item: MediaItem
    ) {
        if replacesAll || values.comment != nil { item.comment = values.comment }
        if replacesAll || values.albumArtist != nil { item.albumArtist = values.albumArtist }
        if replacesAll || values.composer != nil { item.composer = values.composer }
        if replacesAll || values.discNumber != nil { item.discNumber = values.discNumber }
        if let isCompilation = values.isCompilation { item.isCompilation = isCompilation }
    }

    private func beginImportProgress(totalCount: Int) {
        isImporting = true
        importProgress = 0
        importCompletedFileCount = 0
        importTotalFileCount = totalCount
        currentImportFileName = nil
        lastImportErrors = []
        didReportMusicLibraryAccessFailure = false
    }

    private func finishImportProgress() {
        isImporting = false
        importProgress = 1
        importCompletedFileCount = importTotalFileCount
        currentImportFileName = nil
    }

    func importFingerprint(for url: URL) async throws -> MediaImportFingerprint {
        let readFingerprint = importFileOperations.readFingerprint
        return try await Self.runDetached { try readFingerprint(url) }
    }

    /// Runs whole-file work in a detached task that the caller's cancellation reaches, which
    /// `Task.detached(...).value` alone does not, so a read that checks for cancellation stops early.
    nonisolated static func runDetached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility) { try work() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

}

private struct ImportSession {
    let music: MusicLibraryMetadataSession
    let copies = ManagedCopyJournal()
}

@MainActor
private struct ImportIndex {
    var byFingerprint: [String: [MediaItem]] = [:]
    var byMusicID: [String: [MediaItem]] = [:]
    let legacyItems: [MediaItem]
    var legacyItemsBySize: [UInt64: [(item: MediaItem, url: URL)]]?

    init(items: [MediaItem]) {
        legacyItems = items.filter { $0.importFingerprint == nil }
        for item in items { insert(item) }
    }

    mutating func insert(_ item: MediaItem) {
        if let fingerprint = item.importFingerprint {
            byFingerprint[fingerprint, default: []].append(item)
        }
        if let musicID = item.musicLibraryItemID {
            byMusicID[musicID, default: []].append(item)
        }
    }
}
