import Foundation

/// Each library item owns a single value. Updating it neither saves unrelated SwiftData
/// edits nor requires reading and rewriting a dictionary of every movie in the library.
enum VideoResumePosition {
    private static func key(_ id: UUID) -> String {
        "videoResumePosition.\(id.uuidString)"
    }

    static func seconds(for id: UUID) -> TimeInterval {
        UserDefaults.standard.double(forKey: key(id))
    }

    static func save(_ time: TimeInterval, for id: UUID) {
        guard time.isFinite, time > 0 else { return remove(for: id) }
        UserDefaults.standard.set(time, forKey: key(id))
    }

    static func remove(for id: UUID) {
        UserDefaults.standard.removeObject(forKey: key(id))
    }
}
