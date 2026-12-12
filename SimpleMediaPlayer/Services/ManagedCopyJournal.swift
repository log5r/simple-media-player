import Darwin
import Foundation
import SwiftData
import Synchronization

/// One locked file per import batch or transformed copy. Each entry reaches the file system before
/// its destination is created. A process exit releases the lock, including during a partial copy.
nonisolated final class ManagedCopyJournal: Sendable {
    private static let prefix = ".pending-copies-"

    private struct Entry: Codable {
        let id: UUID
        let fileName: String
        let libraryID: String
    }

    private struct State {
        var file: (url: URL, handle: FileHandle)?
        var needsRetry = false
    }

    private let state = Mutex(State())

    func record(_ destination: URL, id: UUID, libraryID: String) throws {
        let entry = Entry(id: id, fileName: destination.lastPathComponent, libraryID: libraryID)
        let data = try JSONEncoder().encode(entry)
        try state.withLock { state in
            if state.file == nil {
                let url = destination.deletingLastPathComponent()
                    .appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: false)
                let flags = O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_CLOEXEC
                let descriptor = open(url.path, flags, 0o600)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                state.file = (url, FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
            }
            // A short write on a full disk must not join two entries if a later file succeeds.
            try state.file?.handle.write(contentsOf: Data([0x0A]) + data + Data([0x0A]))
        }
    }

    func keepForRetry() {
        state.withLock { $0.needsRetry = true }
    }

    /// Only after the library save or removal. A failed acknowledgement is safe to retry on launch.
    func finish() {
        state.withLock { state in
            guard let file = state.file else { return }
            if !state.needsRetry { _ = unlink(file.url.path) }
            try? file.handle.close()
            state.file = nil
        }
    }

    static func recover(in directory: URL, libraryID: String, context: ModelContext) {
        let media = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard media >= 0 else { return }
        defer { close(media) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let suffix = String(name.dropFirst(prefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            // Launch cleanup can overlap a new import. Never wait for or inspect an active batch.
            let descriptor = openat(media, name, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let data = try? (handle.readToEnd() ?? Data()) else { continue }
            var finished = true
            for line in data.split(separator: 0x0A) {
                // No copy follows an interrupted journal write.
                guard let entry = try? JSONDecoder().decode(Entry.self, from: line) else { continue }
                if entry.libraryID != libraryID || !recover(entry, in: media, directory: directory, context: context) {
                    finished = false
                }
            }
            if finished { _ = unlinkat(media, name, 0) }
        }
    }

    private static func recover(_ entry: Entry, in media: Int32, directory: URL, context: ModelContext) -> Bool {
        let id = entry.id
        let name = entry.fileName
        guard !name.contains("/"), !name.utf8.contains(0),
              name == id.uuidString || name.hasPrefix(id.uuidString + ".") else { return false }
        let references = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id || $0.fileName == name })
        guard let count = try? context.fetchCount(references) else { return false }
        if count > 0 { return true }
        var info = stat()
        guard fstatat(media, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        guard info.st_mode & S_IFMT == S_IFREG else { return false }
        let url = directory.appendingPathComponent(name, isDirectory: false)
        return LibraryService.removeFileAndDerivedEntries(at: url, spellings: [], in: media) != .failed
    }
}
