import Darwin
import Foundation
import SwiftData

/// Only a complete copy gets a reference in SwiftData. That reference is removed atomically
/// with the new metadata, so neither a partial copy nor a committed edit is ever rolled back.
nonisolated struct MetadataBackup: Sendable {
    private static func backupDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent(".tag-backups", isDirectory: true)
    }

    let id: UUID
    let original: URL
    let backup: URL

    init(original: URL, id: UUID = UUID()) {
        self.id = id
        self.original = original
        // A replacement with a different managed name must never receive this item's old bytes.
        let name = id.uuidString + "." + original.lastPathComponent
        backup = Self.backupDirectory(in: original.deletingLastPathComponent())
            .appendingPathComponent(name, isDirectory: false)
    }

    func prepare(in directory: URL, fileName: String, stop: FileWorkStopSignal) throws {
        guard original.lastPathComponent == fileName,
              PendingFileRemovalJournal.isDirectlyInside(directory, original),
              try Self.exists(original) else { throw MediaMetadataEditError.cannotResolveFile }
        let copies = Self.backupDirectory(in: directory)
        if mkdir(copies.path, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard try Self.exists(copies, type: S_IFDIR) else { throw CocoaError(.fileWriteUnknown) }
        do {
            try ManagedFileCopier.copy(from: original, to: backup) { stop.isRequested }
            guard try Self.exists(backup) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            discard()
            throw error
        }
    }

    func discard() { _ = unlink(backup.path) }

    /// A rename consumes the backup. If interrupted before the next save, retrying is a no-op.
    func restore() throws {
        guard try Self.exists(backup), rename(backup.path, original.path) == 0 else {
            throw MetadataRecoveryError()
        }
    }

    /// Runs on the library-opening worker before any windows, writes or file removals can start.
    static func recover(in directory: URL, context: ModelContext) throws {
        let copies = backupDirectory(in: directory)
        let hasDirectory = try exists(copies, type: S_IFDIR)
        let pending = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.pendingTagBackupID != nil })
        for item in try context.fetch(pending) {
            guard hasDirectory, let id = item.pendingTagBackupID else { throw MetadataRecoveryError() }
            let name = item.fileName
            guard !name.contains("/"), !name.utf8.contains(0), !name.isEmpty, name != ".", name != ".." else {
                throw MetadataRecoveryError()
            }
            let original = directory.appendingPathComponent(name, isDirectory: false)
            let copy = MetadataBackup(original: original, id: id)
            if try exists(copy.backup) {
                try copy.restore()
            } else if try !exists(original) {
                throw MetadataRecoveryError()
            }
            item.pendingTagBackupID = nil
        }
        if context.hasChanges { try context.save() }

        // Leftovers from a partial copy, a deleted item or an already committed edit.
        guard hasDirectory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []
        for name in names {
            let parts = name.split(separator: ".", maxSplits: 1)
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                  id.uuidString == parts[0] else { continue }
            let file = copies.appendingPathComponent(name, isDirectory: false)
            if (try? exists(file)) == true { _ = unlink(file.path) }
        }
    }

    private static func exists(_ url: URL, type: mode_t = S_IFREG) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == type else { throw MetadataRecoveryError() }
        return true
    }
}

nonisolated struct MetadataRecoveryError: LocalizedError {
    var errorDescription: String? {
        L10n.string("Could not restore the media file. Reopen the app to retry recovery.")
    }
}
