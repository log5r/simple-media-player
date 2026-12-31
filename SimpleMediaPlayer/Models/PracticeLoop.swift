import Foundation

/// All timestamps are in the source track's timeline, independent of speed and pitch.
nonisolated struct PracticeLoop: Equatable, Sendable {
    static let minimumLength: TimeInterval = 0.5
    var start: TimeInterval?
    var end: TimeInterval?
    var active: Range<TimeInterval>?
    var selection: Selection?
    var snapToBeat = false

    func range(duration: TimeInterval) -> Range<TimeInterval>? {
        guard let start, let end, start.isFinite, end.isFinite, duration.isFinite,
              start >= 0, end <= duration, end > start, end >= start + Self.minimumLength else { return nil }
        return start..<end
    }

    mutating func set(_ endpoint: Endpoint, at time: TimeInterval, analysis: MusicAnalysis?) {
        guard time.isFinite, time >= 0 else { return }
        active = nil
        selection = nil
        let target = snapToBeat ? analysis?.nearbyBeat(at: time) ?? time : time
        switch endpoint {
        case .start: start = target
        case .end: end = target
        }
    }

    enum Endpoint { case start, end }
    enum Selection: Equatable { case bars(Int), section }
}

nonisolated extension MusicAnalysis {
    func nearbyBeat(at time: TimeInterval) -> TimeInterval? {
        guard time.isFinite, time >= 0, time <= duration else { return nil }
        let index = insertionIndex(in: beats, for: time)
        guard let nearest = [index - 1, index].filter({ beats.indices.contains($0) })
            .map({ beats[$0] }).min(by: { abs($0 - time) < abs($1 - time) }),
              nearest >= 0, nearest <= duration, abs(nearest - time) <= 0.25,
              !(uncertainRhythmRanges ?? []).contains(where: {
                  $0.start <= max(time, nearest) && $0.end > min(time, nearest)
              }) else { return nil }
        return nearest
    }

    func practiceRange(_ selection: PracticeLoop.Selection, at time: TimeInterval) -> Range<TimeInterval>? {
        guard time.isFinite, time >= 0, time < duration else { return nil }
        let loop: PracticeLoop
        switch selection {
        case .section:
            guard let section = sections.first(where: { $0.contains(time) }) else { return nil }
            loop = PracticeLoop(start: section.start, end: min(section.end, duration))
        case .bars(let count):
            let index = insertionIndex(in: bars, for: time, afterEqual: true) - 1
            // A final partial measure lacks a closing downbeat. Never synthesize one from BPM or meter.
            guard [1, 2, 4, 8].contains(count), index >= 0, bars.indices.contains(index + count) else { return nil }
            let start = bars[index]
            let end = bars[index + count]
            guard !(uncertainRhythmRanges ?? []).contains(where: { $0.start < end && $0.end > start }) else {
                return nil
            }
            loop = PracticeLoop(start: start, end: end)
        }
        return loop.range(duration: duration)
    }
}
