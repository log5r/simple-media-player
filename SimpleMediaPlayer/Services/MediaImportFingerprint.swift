import CryptoKit
import Foundation

nonisolated struct MediaImportFingerprint: Equatable, Sendable {
    private static let bufferSize = 1_048_576
    let value: String
    /// Count the bytes that produced the digest. The source path can point to another file by the next lookup.
    let byteCount: UInt64

    static func read(from url: URL) throws -> Self {
        try Task.checkCancellation()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var byteCount: UInt64 = 0
        while true {
            try Task.checkCancellation()
            // Release Foundation's temporary data after each bounded read.
            let reachedEnd = try autoreleasepool {
                guard let data = try handle.read(upToCount: bufferSize), !data.isEmpty else {
                    return true
                }
                hasher.update(data: data)
                byteCount += UInt64(data.count)
                return false
            }
            if reachedEnd { break }
        }
        try Task.checkCancellation()
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return Self(value: "sha256:\(digest)", byteCount: byteCount)
    }

    static func fileSize(of url: URL) throws -> UInt64 {
        try Task.checkCancellation()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        try Task.checkCancellation()
        return UInt64(size)
    }
}
