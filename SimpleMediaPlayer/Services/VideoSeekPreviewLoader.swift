import AVFoundation
import Foundation

/// Shared across windows. Even a superseded decode that ignores cancellation counts against the limit.
actor VideoSeekPreviewLoader {
    static let shared = VideoSeekPreviewLoader()
    typealias Generate = @Sendable (URL, CMTime) async -> CGImage?

    private struct Key: Hashable {
        let version: AudioFileVersion
        let time: Int64
    }

    private let limiter = FileSystemWorkLimiter(limit: 2)
    private let generate: Generate
    private var cache: ThumbnailCache<Key>
    var cachedByteCount: Int { cache.cachedByteCount }

    init(byteLimit: Int = 8 * 1_024 * 1_024, generate: @escaping Generate = { url, time in
        await VideoFrameGenerator.image(
            asset: AVURLAsset(url: url), at: time, maxPixelSize: 320, tolerance: CMTime(value: 1, timescale: 10)
        )
    }) {
        cache = ThumbnailCache(byteLimit: byteLimit)
        self.generate = generate
    }

    /// Group nearby pointer updates, but never round the last frame up to the end of the asset.
    nonisolated static func tick(for seconds: TimeInterval, duration: TimeInterval) -> Int64? {
        guard seconds.isFinite, duration.isFinite, duration > 0 else { return nil }
        let time = min(max(seconds, 0), max(0, duration - 1 / 600))
        return Int64(exactly: (time * 20).rounded(.down))
    }

    func image(url: URL, tick: Int64) async -> CGImage? {
        do {
            try await limiter.acquire()
        } catch {
            return nil
        }
        defer { limiter.release() }
        guard !Task.isCancelled, let version = await FileSystemWorkQueue.run(
            qos: .userInitiated, { AudioFileVersion(url) }
        ), !Task.isCancelled else { return nil }
        let key = Key(version: version, time: tick)
        if let image = cache.image(for: key) { return image }
        guard let image = await generate(url, CMTime(value: tick, timescale: 20)), !Task.isCancelled,
              await FileSystemWorkQueue.run(qos: .userInitiated, { AudioFileVersion(url) }) == version,
              !Task.isCancelled else { return nil }
        cache.insert(image, for: key)
        return image
    }
}
