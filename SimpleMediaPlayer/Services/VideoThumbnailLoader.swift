import CoreGraphics
import Foundation

/// Only library rows ask for these frames. Keeping them out of MediaArtwork also keeps them
/// out of editors, exports and Now Playing. Each request validates the actual file before reuse.
@MainActor
final class VideoThumbnailLoader {
    private nonisolated struct Source: Hashable, Sendable {
        let url: URL
        let version: AudioFileVersion

        init?(_ url: URL) {
            guard url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let version = AudioFileVersion(url) else { return nil }
            self.url = url
            self.version = version
        }
    }

    private struct Job {
        let task: Task<CGImage?, Never>
        var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
    }

    private let resolveLimiter = FileSystemWorkLimiter(limit: 2)
    private let analysisLimiter = FileSystemWorkLimiter(limit: 2)
    private let generate: @Sendable (URL) async -> CGImage?
    private var jobs: [Source: Job] = [:]
    private var cache: ThumbnailCache<Source>
    var cachedImageCount: Int { cache.cachedImageCount }
    var waiterCount: Int { jobs.values.reduce(0) { $0 + $1.waiters.count } }

    init(
        byteLimit: Int = 8 * 1_024 * 1_024,
        generate: @escaping @Sendable (URL) async -> CGImage? = VideoRepresentativeFrame.image
    ) {
        cache = ThumbnailCache(byteLimit: byteLimit)
        self.generate = generate
    }

    func image(for target: MediaFileTarget, in library: LibraryService) async -> CGImage? {
        func isCurrent() -> Bool {
            !Task.isCancelled && target.isCurrent(in: library) && target.item.needsVideoThumbnail
        }

        guard isCurrent(),
              let source = try? await FileSystemWorkQueue.runCancellable(
                  limiter: resolveLimiter, { [reference = target.reference] in
                      Source(library.resolvedURL(for: reference))
                  }
              ), isCurrent() else { return nil }
        if let image = cache.image(for: source) { return image }

        let waiter = UUID()
        let image: CGImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if jobs[source] == nil { start(source) }
                jobs[source]?.waiters[waiter] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.cancel(source, waiter: waiter) }
        }
        guard let image, isCurrent() else { return nil }
        cache.insert(image, for: source)
        return image
    }

    /// A disappearing row is released immediately. Even if analysis ignores cancellation
    /// it retains its slot until it finishes, without preventing other rows from leaving.
    private func cancel(_ source: Source, waiter: UUID) {
        guard let continuation = jobs[source]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: nil)
        if jobs[source]?.waiters.isEmpty == true {
            jobs.removeValue(forKey: source)?.task.cancel()
        }
    }

    private func start(_ source: Source) {
        let worker = Task<CGImage?, Never>.detached(
            executorPreference: BlockingWorkExecutor.shared, priority: .utility
        ) { [analysisLimiter, generate] in
            do { try await analysisLimiter.acquire() } catch { return nil }
            defer { analysisLimiter.release() }
            let url = source.url
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard !Task.isCancelled, source.version == AudioFileVersion(url),
                  let image = await generate(url),
                  !Task.isCancelled, source.version == AudioFileVersion(url) else { return nil }
            return image
        }
        jobs[source] = Job(task: worker)
        Task { [weak self] in
            let image = await worker.value
            guard let self, jobs[source]?.task == worker, let job = jobs.removeValue(forKey: source) else { return }
            for waiter in job.waiters.values { waiter.resume(returning: image) }
        }
    }
}

extension MediaItem {
    var needsVideoThumbnail: Bool {
        isVideo && artworkID == nil && !hasEditedArtwork && pendingTagBackupID == nil && isInLibrary
    }
}
