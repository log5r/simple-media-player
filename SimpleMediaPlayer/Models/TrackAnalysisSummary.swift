import CryptoKit
import Foundation

/// Persist final, original-speed features on the library row. Never decode a song's
/// analysis file while capturing a search snapshot or ranking recommendations.
nonisolated struct TrackAnalysisSummary: Equatable, Sendable {
    static let analysisVersion = "v5"
    static let revision = analysisVersion + "-summary1"

    let bpm: Double?
    let tonic: Int?
    let isMinor: Bool?
    var failed = false
    var pace: Double?
    var activity: [Double]?
}

nonisolated extension MediaItem {
    // Validate the bookmark in memory even before the next playback or file probe.
    // SwiftData can update persisted properties without running property observers.
    private var currentSummaryVersion: String {
        var digest = SHA256()
        digest.update(data: Data(fileName.utf8))
        digest.update(data: bookmarkData)
        return TrackAnalysisSummary.revision + "-" + Data(digest.finalize()).base64EncodedString()
    }

    var analysisSummary: TrackAnalysisSummary? {
        get {
            guard let summaryVersion, !isVideo, summaryVersion == currentSummaryVersion else { return nil }
            return TrackAnalysisSummary(
                bpm: summaryBPM, tonic: summaryTonic, isMinor: summaryMinor, failed: summaryFailed,
                pace: summaryPace, activity: summaryActivity
            )
        }
        set {
            summaryVersion = newValue == nil ? nil : currentSummaryVersion
            summaryBPM = newValue?.bpm
            summaryTonic = newValue?.tonic
            summaryMinor = newValue?.isMinor
            summaryFailed = newValue?.failed ?? false
            summaryPace = newValue?.pace
            summaryActivity = newValue?.activity
            if newValue == nil { summarySourceKey = nil }
        }
    }
}
