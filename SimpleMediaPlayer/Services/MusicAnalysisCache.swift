import Foundation

nonisolated enum MusicAnalysisCache {
    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SimpleMediaPlayer/MusicAnalysis", isDirectory: true)
    }

    static func entryURL(for url: URL, in directory: URL? = defaultDirectory) -> URL? {
        entryURL(forOriginalURL: url, attributesOf: url, in: directory)
    }

    /// The key `entryURL(for: original)` gave while the file was at `original`, for a file since moved
    /// to `fileURL` with its size and modification date unchanged.
    static func entryURL(
        forOriginalURL original: URL, attributesOf fileURL: URL, in directory: URL? = defaultDirectory
    ) -> URL? {
        guard let keys = keys(for: original, attributesOf: fileURL),
              let entry = entryURL(key: keys.current, in: directory) else { return nil }
        // Adopt each pre-upgrade whole-song entry once. A later atomic replacement
        // may preserve the path, size and timestamp but changes the file identity.
        let manager = FileManager.default
        if !manager.fileExists(atPath: entry.path),
           let old = entryURL(key: keys.legacy, in: directory), manager.fileExists(atPath: old.path) {
            try? manager.moveItem(at: old, to: entry)
        }
        return entry
    }

    static func entryURL(key: String, in directory: URL?) -> URL? {
        directory?.appendingPathComponent(key).appendingPathExtension("json")
    }

    static func sourceKey(for original: URL, attributesOf fileURL: URL) -> String? {
        keys(for: original, attributesOf: fileURL)?.current
    }

    private static func keys(for original: URL, attributesOf fileURL: URL) -> (current: String, legacy: String)? {
        guard let file = AudioFileVersion(fileURL),
              let attributes = FileAttributeCacheKey.attributes(of: fileURL) else { return nil }
        let legacy = FileAttributeCacheKey.name(
            version: TrackAnalysisSummary.analysisVersion, original: original,
            size: attributes.size, modificationDate: attributes.modificationDate
        )
        return (legacy + "-" + file.identity.replacingOccurrences(of: "|", with: "-"), legacy)
    }

    /// Preserve existing whole-song entries. Only explicitly requested instrument data uses this sibling.
    static func activityEntry(for base: URL) -> URL {
        base.deletingPathExtension().appendingPathExtension("instruments-v1.json")
    }

    static func removalEntries(
        forOriginalURL original: URL, attributesOf fileURL: URL, in directory: URL? = defaultDirectory
    ) -> [URL] {
        guard let entry = entryURL(forOriginalURL: original, attributesOf: fileURL, in: directory) else { return [] }
        return [entry, activityEntry(for: entry)]
    }

    static func read(at entry: URL) -> MusicAnalysis? {
        guard let data = try? Data(contentsOf: entry) else { return nil }
        return try? JSONDecoder().decode(MusicAnalysis.self, from: data)
    }

    static func write(_ analysis: some Encodable, at entry: URL) {
        guard let data = try? JSONEncoder().encode(analysis) else { return }
        try? FileManager.default.createDirectory(
            at: entry.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: entry, options: .atomic)
    }

    /// Writes `analysis` at `entry`, the key of the file at `url` when its analysis started, only if the file
    /// still has that key afterward, as `FileAttributeCacheKey.store` describes.
    static func store(_ analysis: MusicAnalysis, at entry: URL, for url: URL, in directory: URL?) {
        FileAttributeCacheKey.store(
            at: entry, currentEntry: { entryURL(for: url, in: directory) }, write: { write(analysis, at: entry) }
        )
    }

    /// Moves `entry` to the key of the file now at `url`.
    /// Call only after a rewrite that leaves the audio unchanged.
    static func carryOver(_ entry: URL?, to url: URL, in directory: URL? = defaultDirectory) {
        guard let entry, let destination = entryURL(for: url, in: directory) else { return }
        FileAttributeCacheKey.move(entry, to: destination)
        FileAttributeCacheKey.move(activityEntry(for: entry), to: activityEntry(for: destination))
    }
}
