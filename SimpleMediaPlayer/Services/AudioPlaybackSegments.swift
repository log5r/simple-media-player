import AVFoundation

/// File positions are 64-bit, but each player-node request takes a 32-bit count.
nonisolated struct AudioPlaybackSegments: IteratorProtocol {
    struct Segment: Equatable, Sendable {
        let startFrame: AVAudioFramePosition
        let frameCount: AVAudioFrameCount
        let isLast: Bool

        var endFrame: AVAudioFramePosition { startFrame + AVAudioFramePosition(frameCount) }
    }

    var nextFrame: AVAudioFramePosition
    let length: AVAudioFramePosition
    let maximumFrameCount: AVAudioFrameCount

    mutating func next() -> Segment? {
        guard nextFrame >= 0, nextFrame < length else { return nil }
        let remaining = length - nextFrame
        let count = min(remaining, AVAudioFramePosition(max(1, maximumFrameCount)))
        let segment = Segment(startFrame: nextFrame, frameCount: AVAudioFrameCount(count), isLast: count == remaining)
        nextFrame = segment.endFrame
        return segment
    }
}
