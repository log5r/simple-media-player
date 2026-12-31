import AVFoundation
import Foundation

/// The converter pulls from the file synchronously on the engine control queue. It stays alive
/// across the join, so converting sample rates never rounds each pass to a whole output frame.
nonisolated final class AudioLoopReader: @unchecked Sendable {
    private let file: AVAudioFile
    private let frames: Range<AVAudioFramePosition>
    private let converter: AVAudioConverter
    private let taper: AVAudioFramePosition
    private var position: AVAudioFramePosition
    private var failure: Error?

    init(
        file: AVAudioFile, frames: Range<AVAudioFramePosition>, startingAt position: AVAudioFramePosition,
        format: AVAudioFormat
    ) throws {
        guard frames.contains(position), frames.lowerBound >= 0, frames.upperBound <= file.length,
              let converter = AVAudioConverter(from: file.processingFormat, to: format) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.file = file
        self.frames = frames
        self.converter = converter
        self.position = position
        self.taper = max(1, AVAudioFramePosition(file.processingFormat.sampleRate * 0.002))
        file.framePosition = position
    }

    func nextBuffer() throws -> AVAudioPCMBuffer {
        let format = converter.outputFormat
        guard let output = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 4)
        ) else { throw CocoaError(.fileReadCorruptFile) }
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { [self] requested, status in
            do {
                let input = try read(requested)
                status.pointee = .haveData
                return input
            } catch {
                failure = error
                status.pointee = .endOfStream
                return nil
            }
        }
        if let failure { throw failure }
        if let conversionError { throw conversionError }
        guard status == .haveData, output.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return output
    }

    private func read(_ requested: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        if position == frames.upperBound {
            position = frames.lowerBound
            file.framePosition = position
        }
        let count = AVAudioFrameCount(min(AVAudioFramePosition(requested), frames.upperBound - position))
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: input, frameCount: count)
        guard input.frameLength > 0, let channels = input.floatChannelData else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Two 2 ms ramps remove a discontinuity at arbitrary cuts without inserting or deleting samples.
        let length = AVAudioFramePosition(input.frameLength)
        let head = position - frames.lowerBound
        let tail = frames.upperBound - position - length
        for channel in 0..<Int(input.format.channelCount) {
            let samples = channels[channel]
            for index in 0..<max(0, min(length, taper - head)) {
                samples[Int(index)] *= Float(head + index) / Float(taper)
            }
            for index in 0..<max(0, min(length, taper - tail)) {
                samples[Int(length - 1 - index)] *= Float(tail + index) / Float(taper)
            }
        }
        position += length
        return input
    }
}

nonisolated extension AudioEngineService {
    func scheduleLoopBuffer() throws {
        guard let loopReader else { return }
        let generation = scheduleGeneration
        let buffer = try loopReader.nextBuffer()
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            self?.controlQueue.async { [weak self] in
                guard let self, generation == scheduleGeneration, engine.isRunning,
                      let requestID = appliedPlaybackRequestID, isActivePlaybackRequest(requestID) else { return }
                do {
                    try scheduleLoopBuffer()
                } catch {
                    performStop(reset: false)
                    reportError(error, playbackRequestID: requestID)
                }
            }
        }
    }
}
