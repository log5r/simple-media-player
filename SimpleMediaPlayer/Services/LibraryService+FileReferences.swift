import Foundation
import SwiftData

/// Paths that resolve bookmarks or touch library files for many items at once. The main actor only captures
/// value snapshots; resolution and file system access run in workers.
extension LibraryService {
    func fileReference(for item: MediaItem) -> MediaFileReference {
        MediaFileReference(id: item.id, bookmarkData: item.bookmarkData, fileName: item.fileName)
    }

    /// Bulk operations resolve the bookmark and check for a moved copy on the same worker.
    nonisolated func resolvedURL(for reference: MediaFileReference) -> URL {
        reference.resolvedURL(
            fallbackURL: fallbackMediaURL(forFileName: reference.fileName), resolveBookmark: resolveBookmark
        )
    }

    /// Commit the removal request together with the item and playlist changes before touching the file.
    @discardableResult
    func delete(_ item: MediaItem, from context: ModelContext) throws -> Task<Void, Never>? {
        guard isLibraryItemLive(item, in: context) else { return nil }
        let itemID = item.id
        let wasVideo = item.isVideo
        // Rollback affects the whole shared context. Save unrelated edits first and leave them pending
        // if that save itself fails. No suspension between this checkpoint and the deletion save.
        if context.hasChanges { try saveContext(context) }
        let linkedEntries = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.item?.id == itemID })
        let entries = try context.fetch(linkedEntries)
        context.insert(PendingMediaFileRemoval(item: item, libraryID: libraryID))
        // The unidirectional item relationship has no inverse to nullify on deletion.
        for entry in entries { entry.item = nil }
        context.delete(item)
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw error
        }
        latestImportInsertion = nil
        deletedItemIDs.insert(itemID)
        if wasVideo { VideoResumePosition.remove(for: itemID) }
        onItemsRemoved?([itemID])
        return processFileRemovals(in: context.container, itemID: itemID)
    }

    /// Drops items an import inserted but could not save, so they are not reported as imported, and removes
    /// their copied files in the background. The journal lets the next launch retry an interrupted removal.
    func discardUnsavedImports(
        _ items: [MediaItem], from context: ModelContext, copies: ManagedCopyJournal? = nil
    ) {
        // A save on the shared context can commit part of this batch before the final save.
        let pending = context.insertedModelsArray
        let live = Set(items.filter { isLibraryItemLive($0, in: context) })
        let unsaved = live.intersection(pending.compactMap { $0 as? MediaItem })
        // Playlist additions can still be pending too. With no inverse on PlaylistEntry.item,
        // a dangling reference to a discarded insert would prevent the next save.
        for case let entry as PlaylistEntry in pending {
            guard let item = entry.item, unsaved.contains(item) else { continue }
            entry.item = nil
            context.delete(entry)
        }
        let removals = unsaved.map { item in
            let removal = PendingFileRemovalJournal.Entry(
                id: item.id, bookmarkData: item.bookmarkData, fileName: item.fileName, libraryID: libraryID
            )
            deletedItemIDs.insert(item.id)
            removalJournal.add(removal)
            deleteLibraryModel(item, from: context)
            return removal
        }
        if !removals.isEmpty { onItemsRemoved?(Set(removals.map(\.id))) }
        Task.detached(priority: .utility) { [self] in
            await FileSystemWorkQueue.run { [self] in
                for removal in removals { removeFile(for: removal, tracking: copies) }
                copies?.finish()
            }
        }
    }

    /// End the insertion-only interval before any MediaItem removal, including failed saves.
    func deleteLibraryModel(_ item: MediaItem, from context: ModelContext) {
        latestImportInsertion = nil
        if item.isVideo { VideoResumePosition.remove(for: item.id) }
        context.delete(item)
    }

    /// Finishes removals recorded by earlier launches; call once when the app starts.
    @discardableResult
    func resumePendingFileRemovals(in container: ModelContainer) -> Task<Void, Never> {
        processFileRemovals(in: container, itemID: nil)
    }

    private func processFileRemovals(in container: ModelContainer, itemID: UUID?) -> Task<Void, Never> {
        // A failed metadata save can still be renaming its backup over the managed file.
        // Deletion is already committed. Remove the bytes only after that writer has finished.
        let writer = itemID.flatMap { metadataWrites[$0]?.limiter }
        return Task.detached(priority: .utility) { [self] in
            do { try await writer?.acquire() } catch { return }
            defer { writer?.release() }
            await FileSystemWorkQueue.run { [self] in
                // Only committed state counts. Never pass the UI context or its models to the worker.
                let context = ModelContext(container)
                context.autosaveEnabled = false
                if itemID == nil { MediaFileRewriter.removeInterruptedRewrites(in: mediaDirectoryURL()) }
                let library = libraryID
                var pending = FetchDescriptor<PendingMediaFileRemoval>(
                    predicate: #Predicate { $0.libraryID == library }
                )
                if let itemID {
                    pending.predicate = #Predicate { $0.libraryID == library && $0.itemID == itemID }
                }
                guard let requests = try? context.fetch(pending) else { return }
                for request in requests where finishRemoval(request.entry, checking: context) {
                    context.delete(request)
                }
                // An interrupted or failed acknowledgement just retries an already missing file.
                if context.hasChanges { try? context.save() }
                if itemID == nil {
                    resumeJournaledRemovals(in: context)
                    ManagedCopyJournal.recover(in: mediaDirectoryURL(), libraryID: library, context: context)
                }
            }
        }
    }

    private nonisolated func resumeJournaledRemovals(in context: ModelContext) {
        let mediaDirectory = mediaDirectoryURL()
        let entries = removalJournal.entries(forLibrary: libraryID, mediaDirectory: mediaDirectory)
        for removal in entries where finishRemoval(removal, checking: context) {
            removalJournal.remove(id: removal.id)
        }
        for legacy in removalJournal.legacyEntries(outside: mediaDirectory) {
            guard let removal = adoptedLegacyRemoval(legacy, in: mediaDirectory) else { continue }
            removalJournal.add(removal)
            if finishRemoval(removal, checking: context) { removalJournal.remove(id: removal.id) }
        }
    }

    /// An entry of the earlier format whose path is outside the media directory belongs to this library only if
    /// its bookmark resolves to a file that exists directly in the directory, as when iOS moved the app's
    /// container. Such an entry is rewritten by name; any other is left, as it may be another library's.
    private nonisolated func adoptedLegacyRemoval(
        _ entry: PendingFileRemovalJournal.Entry, in mediaDirectory: URL
    ) -> PendingFileRemovalJournal.Entry? {
        guard case let .legacyPath(path) = entry.location else { return nil }
        // The old path is outside the directory, so a bookmark that does not resolve falls back outside it too.
        let url = resolveBookmark(entry.bookmarkData, URL(fileURLWithPath: path))
        guard PendingFileRemovalJournal.isDirectlyInside(mediaDirectory, url),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return PendingFileRemovalJournal.Entry(
            id: entry.id, bookmarkData: entry.bookmarkData, fileName: url.lastPathComponent, libraryID: libraryID,
            recordedPath: path
        )
    }

    /// Discarded import copies that were never registered have no store reference to check.
    nonisolated func removeFile(for removal: PendingFileRemovalJournal.Entry) {
        removeFile(for: removal, tracking: nil)
    }

    nonisolated func removeFile(for removal: PendingFileRemovalJournal.Entry, tracking copies: ManagedCopyJournal?) {
        if finishRemoval(removal, checking: nil) {
            removalJournal.remove(id: removal.id)
        } else {
            copies?.keepForRetry()
        }
    }

    /// The file is reached only by its bookmark or by its name in the current media directory. A file whose
    /// bookmark resolves to a path that no longer exists, as after iOS moves the app's container, is removed by
    /// its name instead. Returns true when the request is complete or a live reference cancels it.
    private nonisolated func finishRemoval(
        _ removal: PendingFileRemovalJournal.Entry, checking context: ModelContext?
    ) -> Bool {
        // Earlier-format entries are checked and turned into names when they are selected. An unchecked path
        // could name a file outside the library, so its entry is left for a later launch.
        guard case let .managed(fileName, _) = removal.location else { return false }
        let fallbackURL = fallbackMediaURL(forFileName: fileName)
        let url = resolveBookmark(removal.bookmarkData, fallbackURL)
        if let context {
            // Older versions recorded the intent before saving. Cancel it if the item or either
            // candidate name is still in use. On a read error keep both the file and the request.
            let itemID = removal.id
            let resolvedName = url.lastPathComponent
            let references = FetchDescriptor<MediaItem>(predicate: #Predicate {
                $0.id == itemID || $0.fileName == fileName || $0.fileName == resolvedName
            })
            guard let count = try? context.fetchCount(references) else { return false }
            if count > 0 { return true }
        }
        var candidates = [url]
        if url.standardizedFileURL.path != fallbackURL.standardizedFileURL.path {
            candidates.append(fallbackURL)
        }
        // Caches key a file by its path as written, so each of these that names the removed file has entries.
        let spellings = [url, fallbackURL] + (removal.recordedPath.map { [URL(fileURLWithPath: $0)] } ?? [])
        for candidate in candidates {
            switch Self.removeFileAndDerivedEntries(at: candidate, spellings: spellings) {
            case .removed:
                return true
            case .missing:
                continue
            case .failed:
                return false
            }
        }
        return true // Every location is already gone.
    }

    nonisolated enum FileRemovalOutcome { case removed, missing, failed }

    /// Removes one location of a managed file and the cache entries derived from that location, so when a
    /// stale bookmark sends the removal to a second location, each location's entries go with its own file.
    /// The caches key a file by its path as written, so the entries of each of `spellings` that names the same
    /// file, compared by device and inode rather than by path, are removed too.
    nonisolated static func removeFileAndDerivedEntries(
        at url: URL, spellings: [URL], in directory: Int32? = nil
    ) -> FileRemovalOutcome {
        var originals = [url]
        if let identity = fileIdentity(of: url) {
            originals += spellings.filter { fileIdentity(of: $0) == identity }
        }
        let decodedCaches = Set(originals.compactMap {
            ExtendedAudioSource.cacheURL(forOriginalURL: $0, attributesOf: url)
        })
        for cacheURL in decodedCaches {
            ExtendedAudioSource.removeCacheInBackground(at: cacheURL)
        }
        // These entries are keyed by the file's path and attributes, so nothing can find them once the file is
        // gone. The keys need the file, so they are read first; the entries are removed after the file, so a
        // loudness measurement that stores while the file is removed either finds it gone or is removed here.
        let derivedEntries = Set(originals.flatMap { original in
            [
                MusicAnalysisCache.entryURL(forOriginalURL: original, attributesOf: url),
                AudioLoudnessCache.entryURL(forOriginalURL: original, attributesOf: url)
            ].compactMap(\.self)
        })
        let outcome: FileRemovalOutcome
        do {
            if let directory {
                guard unlinkat(directory, url.lastPathComponent, 0) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                try FileManager.default.removeItem(at: url)
            }
            outcome = .removed
        } catch {
            // Keep the entries with a file that is still there, so the retry can read their keys again.
            guard isMissingFileError(error) else { return .failed }
            outcome = .missing
        }
        for entry in derivedEntries {
            try? FileManager.default.removeItem(at: entry)
        }
        return outcome
    }

    nonisolated private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private nonisolated static func fileIdentity(of url: URL) -> FileIdentity? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    /// Only a missing file needs no retry. Any other failure keeps the journal entry, even when the file's
    /// existence cannot be checked either, as when the media directory loses its search permission.
    nonisolated static func isMissingFileError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileNoSuchFile.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
    }

    /// Checked after every awaited probe: a deleted item's file can outlive the item until its removal runs.
    func isLibraryItemLive(_ item: MediaItem, in context: ModelContext) -> Bool {
        item.modelContext === context && !item.isDeleted && !deletedItemIDs.contains(item.id)
    }

    /// Stops waiting when the caller is cancelled; the abandoned probe keeps its `limiter` slot until it
    /// finishes, so cancel-and-retry cycles cannot pile up probes on a slow volume.
    func hasAvailableFileCancellable(
        for items: [MediaItem], in context: ModelContext, limiter: FileSystemWorkLimiter
    ) async throws -> Bool {
        guard let probe = availableFileProbe(for: items, in: context) else { return false }
        let availableIDs = try await FileSystemWorkQueue.runCancellable(
            qos: .userInitiated, limiter: limiter, probe.work
        )
        try Task.checkCancellation()
        return probe.liveItems.contains { availableIDs.contains($0.id) && isLibraryItemLive($0, in: context) }
    }

    /// Captures value snapshots of the live items; the returned work resolves them off the main actor.
    private func availableFileProbe(
        for items: [MediaItem], in context: ModelContext
    ) -> (liveItems: [MediaItem], work: @Sendable () -> Set<UUID>)? {
        let liveItems = items.filter { isLibraryItemLive($0, in: context) }
        guard liveItems.isEmpty == false else { return nil }
        let references = liveItems.map(fileReference(for:))
        return (liveItems, { [self] in
            let available = references.filter {
                (try? MediaImportFingerprint.fileSize(of: resolvedURL(for: $0))) != nil
            }
            return Set(available.map(\.id))
        })
    }

    /// Libraries imported before fingerprints existed can hold thousands of items, so every bookmark is
    /// resolved in the worker and the resolved URL is kept for the fingerprint comparison.
    /// A cancelled import stops waiting at once, and the worker stops before the next candidate; the abandoned
    /// worker keeps its slot of the import's limiter until then.
    func groupImportCandidatesBySize(
        _ items: [MediaItem]
    ) async throws -> [UInt64: [(item: MediaItem, url: URL)]] {
        let references = items.map(fileReference(for:))
        let stop = FileWorkStopSignal()
        let files = try await withTaskCancellationHandler {
            try await FileSystemWorkQueue.runCancellable(limiter: importFileLimiter) { [self] in
                var files: [UUID: (url: URL, size: UInt64)] = [:]
                for reference in references {
                    guard stop.isRequested == false else { break }
                    let url = resolvedURL(for: reference)
                    if let size = try? MediaImportFingerprint.fileSize(of: url) {
                        files[reference.id] = (url, size)
                    }
                }
                return files
            }
        } onCancel: {
            stop.request()
        }
        try Task.checkCancellation()
        var grouped: [UInt64: [(item: MediaItem, url: URL)]] = [:]
        for item in items {
            if let file = files[item.id] { grouped[file.size, default: []].append((item, file.url)) }
        }
        return grouped
    }
}
