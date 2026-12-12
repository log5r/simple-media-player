import Foundation
import Synchronization

nonisolated enum MediaFileRewriter {
    static let copyBufferSize = 1_048_576
    /// A lock per file, with the number of saves holding or waiting for it.
    private static let fileLocks = Mutex<[FileKey: (lock: NSLock, users: Int)]>([:])

    /// Replaces the `originalLength` bytes at `offset` with `data`, which must be the same length unless the range
    /// ends at the end of the file; the file then ends at `newFileLength`, the end of `data`.
    struct InPlaceEdit {
        let offset: UInt64
        let originalLength: UInt64
        let data: Data
        var newFileLength: UInt64?
    }

    /// Test hook: performs the write of an in-place edit, so tests can fail after a partial write.
    @TaskLocal static var inPlaceWrite: @Sendable (FileHandle, Data) throws -> Void = { handle, data in
        try handle.write(contentsOf: data)
    }
    /// Test hook for a failed replacement that moves the original to a recovery URL.
    @TaskLocal static var replaceItem: @Sendable (URL, URL) throws -> Void = { original, replacement in
        _ = try FileManager.default.replaceItemAt(original, withItemAt: replacement)
    }
    /// Test hook: false makes `update` always rewrite, so tests can compare both outputs.
    @TaskLocal static var allowsInPlaceEdits = true
    /// The largest FLAC or ID3 tag region a planner rewrites in place, which holds the region in memory twice: the
    /// new bytes and the original for rollback. Tags with a typical cover are far smaller; larger regions take the
    /// replacement, which keeps no rollback copy. A test hook so tests need no large files.
    @TaskLocal static var inPlaceTagLimit: UInt64 = 16 * 1_048_576
    /// The free space a full rewrite leaves in the metadata region when it changes the region's size, which moves
    /// the audio anyway, so a later save that grows the metadata a little fits in place. A rewrite that keeps the
    /// size adds none. 4 KiB holds typical text edits; larger growth, such as new artwork, takes another rewrite.
    static let rewritePadding = 4_096

    /// Overwrites only the range `plan` returns, or rewrites the whole file through `rewrite(at:_:)` when it returns
    /// nil or the file cannot be opened for writing. Cancellation is honored until the first write; after a failed
    /// write the original bytes and modification date are restored.
    /// Unlike the replacement, an interruption during the write (a crash or power loss) can leave a partial edit.
    /// Saves of the same file run one at a time; see `withExclusiveAccess(to:_:)`.
    static func update(
        at url: URL,
        analysisCacheDirectory: URL? = MusicAnalysisCache.defaultDirectory,
        loudnessCacheDirectory: URL? = AudioLoudnessCache.defaultDirectory,
        plan: (FileHandle, UInt64) throws -> InPlaceEdit?,
        rewrite write: (FileHandle, FileHandle, UInt64) throws -> Void
    ) throws {
        let caches = AudioDerivedCaches(analysis: analysisCacheDirectory, loudness: loudnessCacheDirectory)
        try withExclusiveAccess(to: url) {
            try updateHoldingLock(at: url, caches: caches, plan: plan, rewrite: write)
        }
    }

    private static func updateHoldingLock(
        at url: URL,
        caches: AudioDerivedCaches,
        plan: (FileHandle, UInt64) throws -> InPlaceEdit?,
        rewrite write: (FileHandle, FileHandle, UInt64) throws -> Void
    ) throws {
        guard allowsInPlaceEdits else {
            return try replace(at: url, caches: caches, write)
        }
        let cacheEntries = caches.entries(for: url)
        // The replacement only reads the source, so a file that cannot be opened for writing, such as a read-only
        // one, takes that path and fails or succeeds as the replacement does.
        guard let handle = try? FileHandle(forUpdating: url) else {
            return try replace(at: url, caches: caches, write)
        }
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard let edit = try plan(handle, fileSize), isValid(edit, fileSize: fileSize) else {
            try handle.close()
            return try replace(at: url, caches: caches, write)
        }
        let original = try read(from: handle, at: edit.offset, count: Int(edit.originalLength))
        var status = stat()
        let modified = fstat(handle.fileDescriptor, &status) == 0 ? status.st_mtimespec : nil
        try Task.checkCancellation()
        // Once writing starts, finish or restore instead of stopping for cancellation.
        do {
            try handle.seek(toOffset: edit.offset)
            try inPlaceWrite(handle, edit.data)
            if let newFileLength = edit.newFileLength { try handle.truncate(atOffset: newFileLength) }
            try handle.synchronize()
        } catch {
            guard (try? restore(original, at: edit.offset, fileSize: fileSize, in: handle)) != nil else { throw error }
            // With the original bytes back, the original date keeps date-keyed caches valid; the carry-over
            // covers a date that could not be restored.
            if let modified {
                _ = futimens(handle.fileDescriptor, [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modified])
            }
            cacheEntries.carryOver(to: url)
            throw error
        }
        try handle.close()
        cacheEntries.carryOver(to: url)
    }

    private static func restore(_ original: Data, at offset: UInt64, fileSize: UInt64, in handle: FileHandle) throws {
        try handle.truncate(atOffset: fileSize)
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: original)
        try handle.synchronize()
    }

    private static func isValid(_ edit: InPlaceEdit, fileSize: UInt64) -> Bool {
        let (end, overflow) = edit.offset.addingReportingOverflow(edit.originalLength)
        let isValid = overflow == false && end <= fileSize && edit.originalLength <= UInt64(Int.max)
            && (edit.newFileLength.map { $0 == edit.offset + UInt64(edit.data.count) && end == fileSize }
                ?? (UInt64(edit.data.count) == edit.originalLength))
        assert(isValid, "Invalid in-place edit")
        return isValid
    }

    /// `write` may change metadata only; the music analysis and loudness caches follow the rewritten file.
    /// Saves of the same file run one at a time; see `withExclusiveAccess(to:_:)`.
    static func rewrite(
        at url: URL,
        analysisCacheDirectory: URL? = MusicAnalysisCache.defaultDirectory,
        loudnessCacheDirectory: URL? = AudioLoudnessCache.defaultDirectory,
        _ write: (FileHandle, FileHandle, UInt64) throws -> Void
    ) throws {
        let caches = AudioDerivedCaches(analysis: analysisCacheDirectory, loudness: loudnessCacheDirectory)
        try withExclusiveAccess(to: url) {
            try replace(at: url, caches: caches, write)
        }
    }

    /// Two windows can save the same item. Without serializing, an in-place edit planned before another save
    /// finished could overwrite part of it or truncate it, a failed edit could restore a stale snapshot over it,
    /// and a replacement could copy bytes an in-place edit is changing.
    /// Waiting blocks the thread and ignores cancellation, which is checked once the lock is held. The holder
    /// does only synchronous file work, so it never needs the waiting thread. `body` must not save the same file.
    /// The lock follows the file, so hard links and symbolic links to it share one; saves from other processes
    /// are not coordinated.
    private static func withExclusiveAccess(to url: URL, _ body: () throws -> Void) throws {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        while true {
            let key = FileKey(path: path)
            let lock = fileLocks.withLock { locks in
                let entry = locks[key] ?? (NSLock(), 0)
                locks[key] = (entry.lock, entry.users + 1)
                return entry.lock
            }
            defer {
                fileLocks.withLock { locks in
                    guard let entry = locks[key] else { return }
                    locks[key] = entry.users > 1 ? (entry.lock, entry.users - 1) : nil
                }
            }
            lock.lock()
            defer { lock.unlock() }
            // A replacement by an earlier holder can give the path a new file, which another lock guards.
            guard FileKey(path: path) == key else { continue }
            try Task.checkCancellation()
            return try body()
        }
    }

    /// The file at `path` by device and inode, or the path itself while no file is there.
    private enum FileKey: Hashable {
        case file(device: dev_t, inode: ino_t)
        case path(String)

        init(path: String) {
            var status = stat()
            self = stat(path, &status) == 0 ? .file(device: status.st_dev, inode: status.st_ino) : .path(path)
        }
    }

    /// Caches of values computed from the audio, keyed by the file's size and date. A save that leaves the audio
    /// unchanged moves their entries to the rewritten file's key, so tag edits keep them.
    private struct AudioDerivedCaches {
        let analysis: URL?
        let loudness: URL?

        /// Read before the save, while the key matches the original file.
        func entries(for url: URL) -> AudioDerivedCacheEntries {
            AudioDerivedCacheEntries(
                caches: self,
                analysis: MusicAnalysisCache.entryURL(for: url, in: analysis),
                loudness: AudioLoudnessCache.entryURL(for: url, in: loudness)
            )
        }
    }

    private struct AudioDerivedCacheEntries {
        let caches: AudioDerivedCaches
        let analysis: URL?
        let loudness: URL?

        func carryOver(to url: URL) {
            MusicAnalysisCache.carryOver(analysis, to: url, in: caches.analysis)
            AudioLoudnessCache.carryOver(loudness, to: url, in: caches.loudness)
        }
    }

    private static func replace(
        at url: URL,
        caches: AudioDerivedCaches,
        _ write: (FileHandle, FileHandle, UInt64) throws -> Void
    ) throws {
        let cacheEntries = caches.entries(for: url)
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        let fileSize = try source.seekToEnd()
        let manager = FileManager.default
        // A sibling directory keeps the replacement on the source volume.
        let temporaryDirectory = url.deletingLastPathComponent()
            .appendingPathComponent(rewritePrefix + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        var removeTemporaryDirectory = true
        defer {
            if removeTemporaryDirectory { try? manager.removeItem(at: temporaryDirectory) }
        }

        let temporaryURL = temporaryDirectory.appendingPathComponent(replacementName)
        guard manager.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: temporaryURL)
        defer { try? output.close() }
        let marker = try markRewrite(in: temporaryDirectory, output: output)
        defer { try? marker.lock.close() }

        try write(source, output, fileSize)
        try Task.checkCancellation()
        try output.synchronize()
        try output.close()
        try source.close()
        // From here on even "replacement" might hold the original. Never hand the directory
        // to Foundation while the next launch could still reclaim its contents.
        try manager.removeItem(at: marker.url)
        do {
            try replaceItem(url, temporaryURL)
        } catch {
            // Foundation can leave the original at a recovery URL after replacement fails.
            if let recoveryURL = (error as NSError).userInfo["NSFileOriginalItemLocationKey"] as? URL,
               recoveryURL.resolvingSymlinksInPath().path
                .hasPrefix(temporaryDirectory.resolvingSymlinksInPath().path + "/") {
                removeTemporaryDirectory = false
            }
            throw error
        }
        cacheEntries.carryOver(to: url)
    }

    static func read(from handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard count > 0 else { return Data() }
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    static func copy(from source: FileHandle, range: Range<UInt64>, to output: FileHandle) throws {
        try source.seek(toOffset: range.lowerBound)
        var remaining = range.upperBound - range.lowerBound
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(UInt64(copyBufferSize), remaining))
            // FileHandle may return autoreleased NSData; release it after each chunk.
            try autoreleasepool {
                guard let data = try source.read(upToCount: count), data.count == count else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try output.write(contentsOf: data)
            }
            remaining -= UInt64(count)
        }
    }
}

nonisolated extension MediaFileRewriter {
    private static let rewritePrefix = ".metadata-"
    private static let replacementName = "replacement"

    /// Before any media bytes are written, identify this particular output. The lock is released
    /// automatically on exit, so launch cleanup can skip a write already running in another window.
    private static func markRewrite(in directory: URL, output: FileHandle) throws -> (url: URL, lock: FileHandle) {
        var info = stat()
        guard fstat(output.fileDescriptor, &info) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let url = directory.appendingPathComponent(markerName(for: info), isDirectory: false)
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_CLOEXEC
        let descriptor = open(url.path, flags, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        return (url, FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
    }

    private static func markerName(for info: stat) -> String { ".writing-\(info.st_ino)" }

    /// Called on a file system worker at launch. Never sweep unmarked directories: Foundation
    /// may have left a recovery copy there, including during a rewrite by an older release.
    static func removeInterruptedRewrites(in mediaDirectory: URL) {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let media = open(mediaDirectory.path, flags)
        guard media >= 0 else { return }
        defer { close(media) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path)) ?? []
        for name in names where name.hasPrefix(rewritePrefix) {
            let suffix = String(name.dropFirst(rewritePrefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            // Use the directory descriptor for every child lookup; never follow a substituted symlink.
            let directory = openat(media, name, flags)
            guard directory >= 0 else { continue }
            defer { close(directory) }
            if removeInterruptedOutput(in: directory) {
                // Only an empty directory can go. Leave any other files untouched.
                _ = unlinkat(media, name, AT_REMOVEDIR)
            }
        }
    }

    private static func removeInterruptedOutput(in directory: Int32) -> Bool {
        var output = stat()
        guard fstatat(directory, replacementName, &output, AT_SYMLINK_NOFOLLOW) == 0,
              output.st_mode & S_IFMT == S_IFREG, output.st_nlink == 1 else { return false }
        let name = markerName(for: output)
        let marker = openat(directory, name, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard marker >= 0 else { return false }
        defer { close(marker) }
        var info = stat()
        guard fstat(marker, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size == 0, unlinkat(directory, replacementName, 0) == 0 else { return false }
        return unlinkat(directory, name, 0) == 0
    }
}
