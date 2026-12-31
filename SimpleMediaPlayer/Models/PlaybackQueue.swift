import Foundation

/// An entry identifies one occurrence, even if the same library item is queued twice.
/// Keep the media ID separately so a successful SwiftData deletion never needs to read a deleted model.
struct PlaybackQueue {
    struct Entry: Identifiable {
        let id = UUID()
        let itemID: UUID
        let item: MediaItem

        init(_ item: MediaItem) {
            itemID = item.id
            self.item = item
        }
    }

    enum RepeatMode: CaseIterable {
        case off, all, one
    }

    enum Placement { case next, last }

    private(set) var entries: [Entry] = []
    private(set) var currentIndex: Int?
    private var original: [Entry]?
    private(set) var smartShuffle = false
    var repeatMode = RepeatMode.off

    var isShuffled: Bool { original != nil }
    var current: Entry? { currentIndex.map { entries[$0] } }

    var nextIndex: Int? {
        guard let currentIndex else { return nil }
        if currentIndex + 1 < entries.count { return currentIndex + 1 }
        return repeatMode == .all ? 0 : nil
    }

    var previousIndex: Int? {
        guard let currentIndex else { return nil }
        if currentIndex > 0 { return currentIndex - 1 }
        return repeatMode == .all ? entries.count - 1 : nil
    }

    var automaticNextIndex: Int? { repeatMode == .one ? currentIndex : nextIndex }

    mutating func replace(with items: [MediaItem], startingAt item: MediaItem, recent: [UUID] = []) {
        entries = items.map(Entry.init)
        if let index = entries.firstIndex(where: { $0.item === item }) {
            currentIndex = index
        } else {
            entries.insert(Entry(item), at: 0)
            currentIndex = 0
        }
        if isShuffled, let index = currentIndex {
            original = entries
            let first = entries.remove(at: index)
            var random = SystemRandomNumberGenerator()
            shuffleUpcoming(0..<entries.count, recent: recent, using: &random)
            entries.insert(first, at: 0)
            currentIndex = 0
        }
    }

    mutating func clear() {
        entries = []
        currentIndex = nil
        if isShuffled { original = [] }
    }

    mutating func select(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        currentIndex = index
    }

    mutating func toggleShuffle() {
        var random = SystemRandomNumberGenerator()
        toggleShuffle(using: &random)
    }

    mutating func toggleShuffle(using random: inout some RandomNumberGenerator) {
        setShuffle(enabled: !isShuffled, recent: nil, using: &random)
    }

    mutating func toggleSmartShuffle(recent: [UUID]) {
        var random = SystemRandomNumberGenerator()
        setShuffle(enabled: !smartShuffle, recent: recent, using: &random)
    }

    /// Keep the cursor fixed. Under Repeat All the prefix is also upcoming after wrapping.
    /// Switching directly between modes never overwrites the unshuffled order.
    mutating func setShuffle(enabled: Bool, recent: [UUID]?, using random: inout some RandomNumberGenerator) {
        smartShuffle = enabled && recent != nil
        if !enabled {
            guard let original else { return }
            let currentID = current?.id
            entries = original
            self.original = nil
            currentIndex = entries.firstIndex { $0.id == currentID }
            return
        }
        if original == nil { original = entries }
        let start = (currentIndex ?? -1) + 1
        shuffleUpcoming(start..<entries.count, recent: recent ?? [], using: &random)
        if repeatMode == .all, let currentIndex {
            shuffleUpcoming(0..<currentIndex, recent: recent ?? [], using: &random)
        }
    }

    /// Compare eight complete permutations. A newer song costs more, especially
    /// near the front. The bounded search always finishes even if every ID is recent.
    private mutating func shuffleUpcoming(
        _ range: Range<Int>, recent: [UUID], using random: inout some RandomNumberGenerator
    ) {
        guard range.count > 1 else { return }
        guard smartShuffle, !recent.isEmpty else {
            entries[range].shuffle(using: &random)
            return
        }
        let weights = Dictionary(recent.enumerated().map { ($1, recent.count - $0) }, uniquingKeysWith: max)
        var bestCost = Double.infinity
        var best: [Entry] = []
        for _ in 0..<8 {
            let candidate = entries[range].shuffled(using: &random)
            var cost = 0.0
            for (index, entry) in candidate.enumerated() {
                if let weight = weights[entry.itemID] { cost += Double(weight) / Double(index + 1) }
            }
            if cost < bestCost {
                best = candidate
                bestCost = cost
                if cost == 0 { break }
            }
        }
        entries.replaceSubrange(range, with: best)
    }

    mutating func insert(_ item: MediaItem, at placement: Placement) {
        let entry = Entry(item)
        if placement == .next, let currentIndex {
            if let index = original?.firstIndex(where: { $0.id == entries[currentIndex].id }) {
                original?.insert(entry, at: index + 1)
            }
            entries.insert(entry, at: currentIndex + 1)
        } else {
            entries.append(entry)
            original?.append(entry)
            if currentIndex == nil { currentIndex = 0 }
        }
    }

    mutating func moveUpcoming(_ id: UUID, by offset: Int) {
        guard let currentIndex, let index = entries.firstIndex(where: { $0.id == id }),
              index > currentIndex, offset == 1 || offset == -1,
              index + offset > currentIndex, entries.indices.contains(index + offset) else { return }
        entries.swapAt(index, index + offset)
    }

    mutating func removeUpcoming(_ id: UUID) {
        guard let currentIndex, let index = entries.firstIndex(where: { $0.id == id }),
              index > currentIndex else { return }
        entries.remove(at: index)
        original?.removeAll { $0.id == id }
    }

    mutating func removeDeletedItems(_ ids: Set<UUID>) {
        let currentID = current?.id
        entries.removeAll { ids.contains($0.itemID) }
        original?.removeAll { ids.contains($0.itemID) }
        currentIndex = entries.firstIndex { $0.id == currentID }
    }
}
