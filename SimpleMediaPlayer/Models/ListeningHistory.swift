import Foundation

/// Local to this installation. Only the IDs of the last 100 distinct library
/// songs are retained, newest first. Never store paths, titles or play dates.
@MainActor
final class ListeningHistory {
    private let defaults: UserDefaults
    private static let key = "recentlyPlayedSongIDs"
    private(set) var recent: [UUID]
    private var lastSample: ContinuousClock.Instant?
    private var elapsed: Duration = .zero
    private var recorded = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        recent = (defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:))
    }

    func reset() {
        lastSample = nil
        elapsed = .zero
        recorded = false
    }

    func pause(_ target: MediaFileTarget? = nil) {
        if lastSample != nil, let target { observe(target, output: true) }
        lastSample = nil
    }

    /// Count wall time with active output. Jumping the playhead, changing speed
    /// and looping cannot turn an immediate skip into ten seconds of listening.
    func observe(_ target: MediaFileTarget?, output: Bool, now: ContinuousClock.Instant = .now) {
        guard !recorded else { return }
        guard output else { return pause() }
        if let lastSample { elapsed += now - lastSample }
        lastSample = now
        guard elapsed >= .seconds(10) else { return }
        recorded = true
        guard let target, target.matchesItem, target.item.isInLibrary, !target.item.isVideo else { return }
        let id = target.reference.id
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(100))
        defaults.set(recent.map(\.uuidString), forKey: Self.key)
    }

    func remove(_ ids: Set<UUID>) {
        guard recent.contains(where: ids.contains) else { return }
        recent.removeAll(where: ids.contains)
        defaults.set(recent.map(\.uuidString), forKey: Self.key)
    }

    func clear() {
        reset()
        recent.removeAll()
        defaults.removeObject(forKey: Self.key)
    }
}
