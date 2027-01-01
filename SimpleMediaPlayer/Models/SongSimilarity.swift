import Foundation

/// Unitless distances in 0...1. Features absent from the seed contribute no
/// weight. Missing candidate values cost 0.6, with at least one shared feature.
nonisolated enum SongSimilarity {
    struct Candidate: Sendable {
        let id: UUID
        let summary: TrackAnalysisSummary
    }

    enum Feature: Sendable {
        case tempo, key, pace, instruments

        var title: String {
            switch self {
            case .tempo: L10n.string("Tempo")
            case .key: L10n.string("Key")
            case .pace: L10n.string("Energy")
            case .instruments: L10n.string("Instrument activity")
            }
        }
    }

    struct Match: Sendable {
        let candidate: Candidate
        let score: Double
        let reasons: [Feature]
    }

    private struct Comparison {
        var penalty = 0.0
        var weight = 0.0
        var observations: [(feature: Feature, distance: Double)] = []

        mutating func add(_ feature: Feature, weight: Double, distance: Double?) {
            self.weight += weight
            penalty += weight * (distance ?? 0.6)
            if let distance { observations.append((feature, distance)) }
        }
    }

    private static func compare(_ seed: TrackAnalysisSummary, _ other: TrackAnalysisSummary) -> Comparison {
        var result = Comparison()
        if let bpm = seed.bpm, bpm.isFinite, bpm > 0 {
            let distance = other.bpm.flatMap { value -> Double? in
                guard value.isFinite, value > 0 else { return nil }
                return min(1, abs(log2(value / bpm)))
            }
            result.add(.tempo, weight: 0.35, distance: distance)
        }
        if let key = seed.tonic, (0..<12).contains(key), let minor = seed.isMinor {
            let distance = other.tonic.flatMap { tonic -> Double? in
                guard (0..<12).contains(tonic), let isMinor = other.isMinor else { return nil }
                // Distance around the circle of fifths, plus a mode mismatch.
                let steps = abs(tonic - key) * 7 % 12
                return 0.75 * Double(min(steps, 12 - steps)) / 6 + (isMinor == minor ? 0 : 0.25)
            }
            result.add(.key, weight: 0.30, distance: distance)
        }
        if let pace = seed.pace, pace.isFinite, pace >= 0 {
            let distance = other.pace.flatMap { value -> Double? in
                guard value.isFinite, value >= 0 else { return nil }
                return max(value, pace) > 0 ? abs(value - pace) / max(value, pace) : 0
            }
            result.add(.pace, weight: 0.20, distance: distance)
        }
        if let parts = seed.activity, parts.count == 4, parts.allSatisfy({ (0...1).contains($0) }) {
            let distance = other.activity.flatMap { values -> Double? in
                guard values.count == parts.count, values.allSatisfy({ (0...1).contains($0) }) else { return nil }
                return zip(parts, values).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(parts.count)
            }
            result.add(.instruments, weight: 0.15, distance: distance)
        }
        return result
    }

    static func rank(seed: Candidate, candidates: [Candidate], limit: Int = 10) throws -> [Match] {
        guard !seed.summary.failed, limit > 0 else { return [] }
        var best = [Match]()
        for candidate in candidates where candidate.id != seed.id && !candidate.summary.failed {
            try Task.checkCancellation()
            let comparison = compare(seed.summary, candidate.summary)
            guard !comparison.observations.isEmpty else { continue }
            let score = 1 - comparison.penalty / comparison.weight
            if best.count == limit, let last = best.last, score < last.score { continue }
            let reasons = comparison.observations.sorted { $0.distance < $1.distance }.map(\.feature)
            let match = Match(candidate: candidate, score: score, reasons: reasons)
            let index = best.firstIndex { other in
                if score != other.score { return score > other.score }
                if reasons.count != other.reasons.count { return reasons.count > other.reasons.count }
                return candidate.id.uuidString < other.candidate.id.uuidString
            } ?? best.endIndex
            best.insert(match, at: index)
            if best.count > limit { best.removeLast() }
        }
        return best
    }
}
