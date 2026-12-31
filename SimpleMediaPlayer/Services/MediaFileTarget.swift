import Foundation
import SwiftData

/// Capture the source at selection time, before a task (or an earlier artwork read) can suspend.
/// Transient playback items have no context. Only the value reference crosses to the worker.
@MainActor
struct MediaFileTarget {
    let item: MediaItem
    private let context: ModelContext?
    let reference: MediaFileReference

    init(_ item: MediaItem) {
        self.item = item
        context = item.modelContext
        reference = MediaFileReference(id: item.id, bookmarkData: item.bookmarkData, fileName: item.fileName)
    }

    var matchesItem: Bool {
        item.modelContext === context && !item.isDeleted
            && item.id == reference.id && item.bookmarkData == reference.bookmarkData
            && item.fileName == reference.fileName
    }

    func isCurrent(in service: LibraryService) -> Bool {
        !service.deletedItemIDs.contains(reference.id) && matchesItem
    }

    func validate(in service: LibraryService) throws {
        try Task.checkCancellation()
        guard isCurrent(in: service) else { throw CancellationError() }
    }
}

extension LibraryService {
    func resolveFile(
        _ target: MediaFileTarget, limiter: FileSystemWorkLimiter, qos: DispatchQoS = .userInitiated
    ) async throws -> URL {
        try target.validate(in: self)
        let url = try await FileSystemWorkQueue.runCancellable(
            qos: qos, limiter: limiter
        ) { [self, reference = target.reference] in
            resolvedURL(for: reference)
        }
        try target.validate(in: self)
        return url
    }

    func preloadURL(for target: MediaFileTarget) async throws -> URL {
        try await resolveFile(target, limiter: preloadResolutionLimiter, qos: .utility)
    }

    func playbackURL(for target: MediaFileTarget) async throws -> URL {
        try await resolveFile(target, limiter: playbackResolutionLimiter)
    }
}
