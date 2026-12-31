import Foundation

nonisolated extension MusicAnalysis {
    /// Use the median detected beat interval, excluding gaps across excerpt seams.
    /// Fall back to the whole-song estimate when no usable pair is available.
    private var originalBPM: Double? {
        var intervals = [Double]()
        var region = 0
        let regions = rhythmRegions ?? []
        for (start, end) in zip(beats, beats.dropFirst()) {
            guard start >= 0, start < end, end <= duration, end.isFinite else { continue }
            if !regions.isEmpty {
                while region < regions.count && regions[region].end <= start { region += 1 }
                guard region < regions.count, regions[region].contains(start), regions[region].contains(end)
                else { continue }
            }
            intervals.append(end - start)
        }
        if !intervals.isEmpty {
            intervals.sort()
            let middle = intervals.count / 2
            let median = (intervals[middle] + intervals[(intervals.count - 1) / 2]) / 2
            let value = 60 / median
            if value.isFinite && value >= 1 { return value.rounded() }
        }
        guard let bpm, bpm.isFinite, bpm >= 1 else { return nil }
        return bpm.rounded()
    }

    func summary() -> TrackAnalysisSummary {
        func span(_ range: Interval) -> Double {
            guard range.end.isFinite, range.start.isFinite else { return 0 }
            return max(0, min(duration, range.end) - max(0, range.start))
        }
        // Enharmonic spellings share a pitch class. Major and minor are distinct.
        // Resolve equal total durations by earliest occurrence, then pitch class.
        var times = [Double](repeating: 0, count: 24)
        var first = [Double](repeating: .infinity, count: 24)
        for key in keys where (0..<12).contains(key.pitchClass) && span(key.interval) > 0 {
            let index = key.pitchClass + (key.isMinor ? 12 : 0)
            times[index] += span(key.interval)
            first[index] = min(first[index], key.interval.start)
        }
        let dominant = times.indices.filter { times[$0] > 0 }.max {
            if times[$0] != times[$1] { return times[$0] < times[$1] }
            return first[$0] > first[$1]
        }
        var weighted = 0.0
        var seconds = 0.0
        for sample in pace where sample.value.isFinite && sample.value >= 0 {
            let length = span(sample.interval)
            weighted += sample.value * length
            seconds += length
        }
        return TrackAnalysisSummary(
            bpm: originalBPM, tonic: dominant.map { $0 % 12 }, isMinor: dominant.map { $0 >= 12 },
            pace: seconds > 0 && weighted.isFinite ? weighted / seconds : nil
        )
    }
}
