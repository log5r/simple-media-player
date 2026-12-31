import Foundation

struct ParsedLyrics {
    var lines: [Line]
    var hasTimeTags: Bool

    struct Line: Identifiable {
        let id = UUID()
        var text: String
        var timestamp: TimeInterval?

        /// Seeking to the exact end of a track could advance to the next queue item.
        func seekTime(in duration: TimeInterval) -> TimeInterval? {
            guard let timestamp, timestamp >= 0, duration.isFinite, timestamp < duration else { return nil }
            return timestamp
        }
    }

    /// Returns the last timed line at or before `time`.
    ///
    /// `LyricsParser.parse` places timed lines first in ascending order and untimed lines after them,
    /// so a binary search over that order selects the same line as scanning from the end: the last of
    /// several lines sharing a timestamp, and never an untimed line.
    func activeLineIndex(at time: TimeInterval) -> Int? {
        guard time.isNaN == false else { return nil }
        var lower = lines.startIndex
        var upper = lines.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if let timestamp = lines[middle].timestamp, timestamp <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower > lines.startIndex ? lower - 1 : nil
    }
}

enum LyricsParser {
    private static let metadataPrefixes = ["ar", "ti", "al", "by", "offset", "length", "re"]

    static func parse(_ raw: String?) -> ParsedLyrics {
        guard let raw, raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return ParsedLyrics(lines: [], hasTimeTags: false)
        }

        var output: [ParsedLyrics.Line] = []
        var foundTimeTag = false

        raw.components(separatedBy: .newlines).forEach { originalLine in
            let trimmed = originalLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.isEmpty == false else {
                output.append(.init(text: "", timestamp: nil))
                return
            }

            if isMetadataLine(trimmed) {
                return
            }

            let parsed = parseTimedLine(trimmed)
            if parsed.timestamps.isEmpty {
                output.append(.init(text: trimmed, timestamp: nil))
            } else {
                foundTimeTag = true
                parsed.timestamps.forEach { time in
                    output.append(.init(text: parsed.text, timestamp: time))
                }
            }
        }

        output.sort {
            switch ($0.timestamp, $1.timestamp) {
            case let (lhs?, rhs?): lhs < rhs
            case (.some, .none): true
            default: false
            }
        }

        return ParsedLyrics(lines: output, hasTimeTags: foundTimeTag)
    }

    private static func isMetadataLine(_ line: String) -> Bool {
        guard line.hasPrefix("["),
              let close = line.firstIndex(of: "]"),
              close == line.index(before: line.endIndex)
        else { return false }

        let body = String(line[line.index(after: line.startIndex)..<close]).lowercased()
        return metadataPrefixes.contains { body.hasPrefix($0 + ":") }
    }

    private static func parseTimedLine(_ line: String) -> (timestamps: [TimeInterval], text: String) {
        var remainder = line[...]
        var timestamps: [TimeInterval] = []

        while remainder.first == "[", let close = remainder.firstIndex(of: "]") {
            let tag = String(remainder[remainder.index(after: remainder.startIndex)..<close])
            guard let time = parseTimestamp(tag) else { break }
            timestamps.append(time)
            remainder = remainder[remainder.index(after: close)...]
        }

        return (timestamps, String(remainder).trimmingCharacters(in: .whitespaces))
    }

    private static func parseTimestamp(_ tag: String) -> TimeInterval? {
        // Double also accepts signs, exponents and non-finite values. Only accept decimal time fields.
        func digits(_ field: Substring) -> Bool {
            !field.isEmpty && field.utf8.allSatisfy { (48...57).contains($0) }
        }
        let parts = tag.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, digits(parts[0]), let minutes = Double(parts[0]) else { return nil }
        let secondsParts = parts[1].split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard secondsParts.allSatisfy(digits), let seconds = Double(parts[1]), seconds < 60 else { return nil }
        let time = minutes * 60 + seconds
        return time < Double(Int.max) ? time : nil
    }
}
