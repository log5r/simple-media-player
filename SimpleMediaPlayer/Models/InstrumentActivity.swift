import CoreMedia
import Foundation
import MusicUnderstanding

/// Source-time ranges drive presence. A weak nonzero estimate outside a range is not a detection.
nonisolated struct InstrumentActivity: Codable, Sendable {
    enum Part: String, Codable, CaseIterable {
        case vocal, drum, bass, other

        var name: String {
            switch self {
            case .vocal: L10n.string("Vocals")
            case .drum: L10n.string("Drums")
            case .bass: L10n.string("Bass")
            case .other: L10n.string("Other instruments")
            }
        }

        var instrument: InstrumentActivityResult.Instrument {
            switch self {
            case .vocal: .vocal
            case .drum: .drum
            case .bass: .bass
            case .other: .other
            }
        }
    }

    struct Sample: Codable {
        let time: Double
        let percent: Int
    }

    struct Track: Codable {
        let ranges: [MusicAnalysis.Interval]
        let samples: [Sample]

        func isActive(at time: Double) -> Bool {
            preceding(in: ranges, time: time, start: \.start)?.contains(time) == true
        }

        func strength(at time: Double) -> Int? {
            preceding(in: samples, time: time, start: \.time)?.percent
        }

        /// The playhead may jump in either direction, including while paused.
        private func preceding<T>(in values: [T], time: Double, start: KeyPath<T, Double>) -> T? {
            guard time.isFinite else { return nil }
            var lower = 0
            var upper = values.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if values[middle][keyPath: start] <= time {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower > 0 ? values[lower - 1] : nil
        }
    }

    let duration: Double
    let tracks: [Part: Track]

    /// Stable order for similarity comparisons, including parts absent throughout the recording.
    var fractions: [Double] {
        Part.allCases.map { part in
            guard let track = tracks[part] else { return 0 }
            return min(1, track.ranges.reduce(0) { $0 + ($1.end - $1.start) } / duration)
        }
    }

    init(_ result: InstrumentActivityResult, duration: Double) throws {
        guard duration.isFinite, duration > 0 else { throw MusicUnderstandingError.invalidAsset }
        self.duration = duration
        var tracks: [Part: Track] = [:]
        for part in Part.allCases {
            let intervals = result.ranges[part.instrument] ?? []
            let activity = result.activity[part.instrument] ?? []
            let samples = activity.compactMap { entry -> Sample? in
                let time = entry.time.seconds
                guard time.isFinite, time >= 0, time < duration, entry.value.isFinite else { return nil }
                return Sample(time: time, percent: Int((min(1, max(0, entry.value)) * 100).rounded()))
            }.sorted { $0.time < $1.time }
            tracks[part] = Track(ranges: Self.merged(intervals, duration: duration), samples: samples)
        }
        self.tracks = tracks
    }

    private static func merged(_ intervals: [CMTimeRange], duration: Double) -> [MusicAnalysis.Interval] {
        let sorted = intervals.compactMap { interval -> MusicAnalysis.Interval? in
            let start = interval.start.seconds
            let end = interval.end.seconds
            guard start.isFinite, end.isFinite, start < duration, end > 0, end > start else { return nil }
            return .init(start: max(0, start), end: min(duration, end))
        }.sorted { $0.start < $1.start }
        var ranges: [MusicAnalysis.Interval] = []
        for range in sorted {
            if let last = ranges.last, last.end >= range.start {
                ranges[ranges.count - 1] = .init(start: last.start, end: max(last.end, range.end))
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    static func read(at entry: URL) -> Self? {
        guard let data = try? Data(contentsOf: entry),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              result.duration.isFinite, result.duration > 0, result.tracks.count == Part.allCases.count
        else { return nil }
        return result
    }
}
