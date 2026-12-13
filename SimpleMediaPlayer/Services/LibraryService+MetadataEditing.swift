import AVFoundation
import Foundation
import SwiftData

extension LibraryService {
    func saveLyrics(_ lyrics: String, for item: MediaItem, embedInFile: Bool, in context: ModelContext) async throws {
        var draft = MediaMetadataEditDraft(item: item)
        draft.lyrics = lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : lyrics
        draft.editsTextMetadata = false
        draft.editsLyrics = true
        try await saveMetadata(draft, for: item, embedInFile: embedInFile, in: context)
    }

    func updateEmbeddedMetadata(
        for item: MediaItem,
        draft: MediaMetadataEditDraft,
        in context: ModelContext
    ) async throws {
        try await saveMetadata(draft, for: item, embedInFile: true, in: context)
    }

    private func saveMetadata(
        _ draft: MediaMetadataEditDraft, for item: MediaItem, embedInFile: Bool, in context: ModelContext
    ) async throws {
        let reference = fileReference(for: item)
        let id = reference.id
        // Serialize lyrics and metadata through both the SwiftData save and any file restoration.
        let entry = metadataWrites[id] ?? (limiter: FileSystemWorkLimiter(limit: 1), users: 0)
        metadataWrites[id] = (entry.limiter, entry.users + 1)
        defer {
            metadataWrites[id]?.users -= 1
            if metadataWrites[id]?.users == 0 { metadataWrites[id] = nil }
        }
        try await entry.limiter.acquire()
        defer { entry.limiter.release() }
        try Task.checkCancellation()
        try validateMetadataTarget(reference, item: item, context: context)
        guard item.pendingTagBackupID == nil else { throw MetadataRecoveryError() }
        if draft.editsLyrics { lyricsLoadRequests[id] = nil }
        guard embedInFile else {
            try saveChanges(in: context) { item.setEditedLyrics(draft.lyrics, embeddedInFile: false) }
            return
        }

        let url = try await FileSystemWorkQueue.runCancellable { [self] in resolvedURL(for: reference) }
        try Task.checkCancellation()
        try validateMetadataTarget(reference, item: item, context: context)
        try await beforeMetadataWrite(url)
        try Task.checkCancellation()
        let canWriteMetadata = try await editabilityChecker.canWriteMetadata(to: url)
        try validateMetadataTarget(reference, item: item, context: context)
        guard canWriteMetadata else {
            guard draft.editsArtwork else { throw MediaMetadataEditError.unsupportedFileFormat }
            try saveChanges(in: context) {
                applyMetadataValues(draft, to: item, fileURL: url, canWriteMetadata: false)
            }
            return
        }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        try await writeAndSave(draft, to: url, reference: reference, item: item, context: context)
    }

    private func writeAndSave(
        _ draft: MediaMetadataEditDraft, to url: URL, reference: MediaFileReference,
        item: MediaItem, context: ModelContext
    ) async throws {
        let backup = MetadataBackup(original: url)
        let stop = FileWorkStopSignal()
        try await withTaskCancellationHandler {
            try await FileSystemWorkQueue.run { [self] in
                Result { try backup.prepare(in: mediaDirectoryURL(), fileName: reference.fileName, stop: stop) }
            }.get()
        } onCancel: { stop.request() }

        do {
            try Task.checkCancellation()
            try validateMetadataTarget(reference, item: item, context: context)
            try saveChanges(in: context) { item.pendingTagBackupID = backup.id }
        } catch {
            await FileSystemWorkQueue.run { backup.discard() }
            throw error
        }

        // Once started, finish even on cancellation. A deleted or replaced item no longer owns this write.
        let writer = metadataWriter
        let write = await FileSystemWorkQueue.run { Result { try writer(draft, url) } }
        do {
            try validateMetadataTarget(reference, item: item, context: context)
        } catch {
            if isLibraryItemLive(item, in: context), item.pendingTagBackupID == backup.id {
                item.pendingTagBackupID = nil
            }
            await FileSystemWorkQueue.run { backup.discard() }
            throw error
        }
        do {
            try write.get()
            try saveChanges(in: context) {
                applyMetadataValues(draft, to: item, fileURL: url, canWriteMetadata: true)
                item.pendingTagBackupID = nil
            }
        } catch {
            let restored = await FileSystemWorkQueue.run { (try? backup.restore()) != nil }
            guard restored else { throw MetadataRecoveryError() }
            if isLibraryItemLive(item, in: context), item.pendingTagBackupID == backup.id {
                item.pendingTagBackupID = nil
            }
            throw error
        }
        await FileSystemWorkQueue.run { backup.discard() }
    }

    /// Rollback includes artwork insertions and deletions. Checkpoint unrelated edits first and
    /// never suspend between that checkpoint and the save, even on the shared UI context.
    private func saveChanges(in context: ModelContext, _ change: () -> Void) throws {
        if context.hasChanges { try saveContext(context) }
        change()
        do {
            try saveContext(context)
        } catch {
            // SwiftData needs the pending artwork relationship deletion registered before rollback.
            context.processPendingChanges()
            context.rollback()
            throw error
        }
    }

    /// A started file write finishes even after cancellation, but its result belongs only to the captured item.
    private func validateMetadataTarget(
        _ reference: MediaFileReference, item: MediaItem, context: ModelContext
    ) throws {
        guard isLibraryItemLive(item, in: context), item.id == reference.id,
              item.bookmarkData == reference.bookmarkData, item.fileName == reference.fileName else {
            throw CancellationError()
        }
    }

    nonisolated static func writeEmbeddedMetadata(_ draft: MediaMetadataEditDraft, to url: URL) throws {
        if ID3TagWriter.canWriteMetadata(to: url) {
            try ID3TagWriter.write(draft, to: url)
        } else if MP4MetadataWriter.canWriteMetadata(to: url) {
            try MP4MetadataWriter.write(draft, to: url)
        } else if AIFFMetadataWriter.canWriteMetadata(to: url) {
            try AIFFMetadataWriter.write(draft, to: url)
        } else {
            try AdditionalAudioMetadata.write(draft, to: url)
        }
    }

    private func applyMetadataValues(
        _ draft: MediaMetadataEditDraft, to item: MediaItem, fileURL url: URL, canWriteMetadata: Bool
    ) {
        if canWriteMetadata && draft.editsTextMetadata {
            item.applyTextValues(of: draft, fileURL: url)
            item.setEditedTextMetadata(draft)
        }
        if draft.editsArtwork {
            item.artworkData = draft.artworkData
            // Unwritable formats keep the edit only on the item, so it must outrank the file's artwork.
            if canWriteMetadata == false { item.hasEditedArtwork = true }
        }
        if draft.editsLyrics {
            item.setEditedLyrics(draft.lyrics, embeddedInFile: canWriteMetadata)
        }
    }

    /// Items are written one at a time. Cancelling the calling task stops before the next item; an item
    /// whose file write has started still finishes and counts as updated, or as failed if the write or
    /// save fails. Only the items that were never attempted count as unprocessed.
    func updateEmbeddedMetadata(
        for items: [MediaItem],
        patch: MediaMetadataEditPatch,
        in context: ModelContext,
        progress: @MainActor (BulkMetadataEditProgress) -> Void = { _ in }
    ) async -> BulkMetadataEditResult {
        var result = BulkMetadataEditResult(updatedCount: 0, failures: [])
        guard patch.isEmpty == false else { return result }

        for (index, item) in items.enumerated() {
            guard Task.isCancelled == false else {
                result.unprocessedCount = items.count - index
                break
            }
            do {
                // Only the patched fields are written. Resolve ambiguous placeholders for the
                // first text edit without loading artwork or the full set of tags.
                let baseDraft = try await itemDraftResolvingPlaceholders(for: item, patching: patch.fields)
                let patchedDraft = patch.applying(to: baseDraft)
                try await updateEmbeddedMetadata(for: item, draft: patchedDraft, in: context)
                result.updatedCount += 1
            } catch {
                // Only the cancellation of a stopped request leaves this item unprocessed. Any other error
                // is a failure even after a stop, since the file may already have been rewritten; the stop
                // then takes effect before the next item. Without a stop, a cancellation means the item
                // was deleted or replaced while it was read, which is also a failure.
                if error is CancellationError, Task.isCancelled {
                    result.unprocessedCount = items.count - index
                    break
                }
                if error is MetadataRecoveryError { result.needsRecovery = true }
                result.failures.append(
                    BulkMetadataEditFailure(fileName: item.fileName, message: error.localizedDescription)
                )
            }
            progress(BulkMetadataEditProgress(completedCount: index + 1, totalCount: items.count))
        }

        return result
    }

}
