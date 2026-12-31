import AVFoundation
import CoreGraphics
import Foundation

/// One generator per request. Starting and cancelling it are serialized even if the caller
/// leaves just as decoding begins. The completion releases its caller's concurrency slot.
actor VideoFrameGenerator {
    private let generator: AVAssetImageGenerator

    static func image(asset: AVURLAsset, at time: CMTime, maxPixelSize: Int, tolerance: CMTime) async -> CGImage? {
        guard !Task.isCancelled, time.isNumeric, time >= .zero, maxPixelSize > 0 else { return nil }
        let request = VideoFrameGenerator(asset: asset, maxPixelSize: maxPixelSize, tolerance: tolerance)
        return await request.image(at: time)
    }

    private init(asset: AVURLAsset, maxPixelSize: Int, tolerance: CMTime) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
    }

    private func image(at time: CMTime) async -> CGImage? {
        let image: CGImage? = await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                generator.generateCGImageAsynchronously(for: time) { image, _, _ in
                    continuation.resume(returning: image)
                }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
        return Task.isCancelled ? nil : image
    }

    private func cancel() {
        generator.cancelAllCGImageGeneration()
    }
}
