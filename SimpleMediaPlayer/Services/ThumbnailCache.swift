import CoreGraphics

/// Each owner keeps its own budget for decoded images and serializes access on its actor.
nonisolated struct ThumbnailCache<Key: Hashable> {
    private struct Entry {
        let image: CGImage
        let cost: Int
        var lastAccess: UInt64
    }

    private let byteLimit: Int
    private var entries: [Key: Entry] = [:]
    private var access: UInt64 = 0
    private(set) var cachedByteCount = 0
    var cachedImageCount: Int { entries.count }

    init(byteLimit: Int) {
        self.byteLimit = max(0, byteLimit)
    }

    mutating func image(for key: Key) -> CGImage? {
        guard let image = entries[key]?.image else { return nil }
        access &+= 1
        entries[key]?.lastAccess = access
        return image
    }

    mutating func insert(_ image: CGImage, for key: Key) {
        if let previous = entries.removeValue(forKey: key) {
            cachedByteCount -= previous.cost
        }
        let cost = image.bytesPerRow * image.height
        guard cost > 0, cost <= byteLimit else { return }
        while cachedByteCount > byteLimit - cost,
              let oldest = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) {
            cachedByteCount -= oldest.value.cost
            entries[oldest.key] = nil
        }
        access &+= 1
        entries[key] = Entry(image: image, cost: cost, lastAccess: access)
        cachedByteCount += cost
    }
}
