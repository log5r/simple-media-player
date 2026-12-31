import AVFoundation
import Foundation

/// Independent display fields are optional. A slow or missing track must not hold back the others.
nonisolated struct VideoFormatLoader: Sendable {
    typealias Publish = @MainActor @Sendable (MediaFormatInfo) -> Void
    let read: @Sendable (AVURLAsset, TimeInterval, Publish) async -> Void

    private enum Field: Sendable {
        case sampleRate(Double)
        case audioBitrate(Int)
        case frameRate(Double)
        case totalBitrate(Int)
    }

    static let asset = VideoFormatLoader { asset, duration, publish in
        await withTaskGroup(of: Field?.self) { group in
            group.addTask { await sampleRate(for: asset).map(Field.sampleRate) }
            group.addTask { await audioBitrate(for: asset).map(Field.audioBitrate) }
            group.addTask { await frameRate(for: asset).map(Field.frameRate) }
            group.addTask { await totalBitrate(for: asset, duration: duration).map(Field.totalBitrate) }

            var info = MediaFormatInfo()
            for await field in group {
                guard !Task.isCancelled else { return }
                switch field {
                case .sampleRate(let value): info.sampleRateHz = value
                case .audioBitrate(let value): info.bitrateKbps = value
                case .frameRate(let value): info.videoFrameRateFps = value
                case .totalBitrate(let value): info.totalBitrateKbps = value
                case nil: continue
                }
                await publish(info)
            }
        }
    }

    private static func sampleRate(for asset: AVURLAsset) async -> Double? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let description = try? await track.load(.formatDescriptions).first,
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mSampleRate,
              rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    private static func audioBitrate(for asset: AVURLAsset) async -> Int? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let rate = try? await track.load(.estimatedDataRate) else { return nil }
        return kbps(fromBitsPerSecond: Double(rate))
    }

    private static func frameRate(for asset: AVURLAsset) async -> Double? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let rate = try? await track.load(.nominalFrameRate),
              rate.isFinite, rate > 0 else { return nil }
        return Double(rate)
    }

    private static func totalBitrate(for asset: AVURLAsset, duration: TimeInterval) async -> Int? {
        if let tracks = try? await asset.load(.tracks) {
            var totalBitsPerSecond = 0.0
            for track in tracks {
                guard !Task.isCancelled else { return nil }
                if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                    totalBitsPerSecond += Double(rate)
                }
            }
            if let kbps = kbps(fromBitsPerSecond: totalBitsPerSecond) { return kbps }
        }

        guard !Task.isCancelled, duration > 0,
              let fileSize = (try? asset.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              fileSize > 0 else { return nil }
        return kbps(fromBitsPerSecond: Double(fileSize) * 8 / duration)
    }

    private static func kbps(fromBitsPerSecond bitsPerSecond: Double) -> Int? {
        guard let value = Int(exactly: (bitsPerSecond / 1000).rounded()), value > 0 else { return nil }
        return value
    }
}
