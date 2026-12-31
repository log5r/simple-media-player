import Foundation
import Observation

@MainActor
@Observable
final class LibraryListObservationLifetime {
    var revision: UInt64 = 0
}

/// Only the generation counter is shared with Observation's synchronous callback.
/// Its lock never encloses model reads, snapshot work, or result publication.
nonisolated final class LibraryListGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            value &+= 1
            return value
        }
    }

    func invalidate(ifCurrent expected: UInt64) -> UInt64? {
        lock.withLock {
            guard value == expected else { return nil }
            value &+= 1
            return value
        }
    }

    func isCurrent(_ expected: UInt64) -> Bool {
        lock.withLock { value == expected }
    }
}

/// Media and saved search rules have independent lifetimes. Switching smart playlists
/// retires the rule subscription while keeping all observed library metadata available.
@MainActor
final class LibraryListSourceObservation {
    private let generation = LibraryListGeneration()
    private let lifetime = LibraryListObservationLifetime()
    private var revision: UInt64 = 0

    var isCurrent: Bool { generation.isCurrent(revision) }

    func reset() {
        revision = generation.advance()
        lifetime.revision &+= 1
    }

    func observe<Value>(_ capture: () -> Value, onChange: @escaping @MainActor () -> Void) -> Value {
        let generation = self.generation
        let revision = self.revision
        return withObservationTracking {
            _ = lifetime.revision
            return capture()
        } onChange: {
            // Observation fires before the setter finishes. Invalidate synchronously so a
            // completed worker cannot publish while the MainActor refresh is queued.
            guard let invalidation = generation.invalidate(ifCurrent: revision) else { return }
            Task { @MainActor in
                guard generation.isCurrent(invalidation) else { return }
                onChange()
            }
        }
    }
}
