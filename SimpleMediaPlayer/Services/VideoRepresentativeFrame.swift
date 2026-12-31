import AVFoundation
import CoreGraphics
import Foundation
import MediaIntelligence

nonisolated enum VideoRepresentativeFrame {
    static func image(for url: URL) async -> CGImage? {
        // A fresh identity keeps a replaced file from inheriting a previous analysis of the same path.
        let asset = MediaIntelligenceVideoAsset(id: .init(UUID().uuidString), kind: .url(url))
        guard let result = try? await VideoAnalyzer.shared.analyze(asset, for: KeyFrameAnalysisRequest()),
              !Task.isCancelled, let time = try? result.get().timestamp else { return nil }
        // A nearby sync sample can still be part of a black intro.
        return await VideoFrameGenerator.image(
            asset: AVURLAsset(url: url), at: time, maxPixelSize: 96, tolerance: .zero
        )
    }
}
