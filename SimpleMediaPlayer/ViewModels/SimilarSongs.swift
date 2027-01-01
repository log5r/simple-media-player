import Foundation

@MainActor
struct SimilarSongs {
    struct Request: Equatable {
        let generation: UInt64
        let revision: UInt64
        let id: UUID?
        let summary: TrackAnalysisSummary?

        init(_ player: PlayerViewModel) {
            generation = player.playbackGeneration
            revision = player.similarityRevision
            id = player.playbackTarget?.reference.id
            summary = player.currentItem?.isInLibrary == true && player.playbackTarget?.matchesItem == true
                ? player.currentItem?.analysisSummary : nil
        }
    }

    struct Song: Identifiable {
        let item: MediaItem
        let match: SongSimilarity.Match
        var id: UUID { match.candidate.id }

        var isCurrent: Bool {
            item.isInLibrary && item.id == id && !item.isVideo && item.analysisSummary == match.candidate.summary
        }
    }

    let request: Request
    let songs: [Song]

    func playNext(_ song: Song, on player: PlayerViewModel) -> Bool {
        guard request == Request(player), song.isCurrent, songs.contains(where: { $0.id == song.id }) else {
            return false
        }
        player.enqueue(song.item, at: .next)
        return true
    }

    static func find(
        _ request: Request, in items: [MediaItem], player: PlayerViewModel
    ) async throws -> Self? {
        guard let id = request.id, let summary = request.summary, !summary.failed,
              request == Request(player) else { return nil }
        var models = [UUID: MediaItem]()
        var candidates = [SongSimilarity.Candidate]()
        for start in stride(from: 0, to: items.count, by: 128) {
            await Task.yield()
            try Task.checkCancellation()
            guard request == Request(player) else { return nil }
            autoreleasepool {
                for item in items[start...].prefix(128) {
                    guard item.isInLibrary, !item.isVideo, item.id != id,
                          let features = item.analysisSummary, !features.failed else { continue }
                    models[item.id] = item
                    candidates.append(.init(id: item.id, summary: features))
                }
            }
        }
        let task = Task.detached(priority: .userInitiated) { [candidates] in
            try SongSimilarity.rank(seed: .init(id: id, summary: summary), candidates: candidates)
        }
        let matches = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard request == Request(player) else { return nil }
        let songs = matches.compactMap { match -> Song? in
            guard let item = models[match.candidate.id] else { return nil }
            let song = Song(item: item, match: match)
            return song.isCurrent ? song : nil
        }
        return Self(request: request, songs: songs)
    }
}
