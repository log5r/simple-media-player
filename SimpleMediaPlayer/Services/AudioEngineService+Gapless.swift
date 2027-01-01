import AVFoundation
import Foundation

typealias GaplessAdvance = @MainActor @Sendable (TimeInterval, MediaFormatInfo, TimeInterval) -> Bool

/// Owned by the control queue. While the old file drains, the segment iterator already belongs
/// to the new file. Keep both leases alive until the old file's played-back callback.
nonisolated final class GaplessReservation {
    let id = UUID()
    let previousGeneration: Int
    let audio: PreparedAudio
    let preload: AudioPreload
    let advance: GaplessAdvance
    var reachedBoundary = false
    var finished = false

    init(previousGeneration: Int, audio: PreparedAudio, preload: AudioPreload, advance: @escaping GaplessAdvance) {
        self.previousGeneration = previousGeneration
        self.audio = audio
        self.preload = preload
        self.advance = advance
    }
}

nonisolated extension AudioEngineService {
    func reserveNext(_ preload: AudioPreload, advance: @escaping GaplessAdvance) {
        let requestID = stateLock.withLock { activePlaybackRequestID }
        controlQueue.async {
            guard self.appliedPlaybackRequestID == requestID, self.isActivePlaybackRequest(requestID),
                  self.engine.isRunning, self.playerNode.isPlaying,
                  self.hasReservationTime else { return }
            self.appendNext(preload, advance: advance)
        }
    }

    // The output tap can arrive in batches. Check the player timeline as well so that
    // a late open cannot append after the node has already rendered the end.
    private var hasReservationTime: Bool {
        let margin = 0.25 * Double(timePitch.rate)
        guard duration - currentTime > margin else { return false }
        guard let render = playerNode.lastRenderTime, let time = playerNode.playerTime(forNodeTime: render),
              time.isSampleTimeValid, time.sampleRate > 0 else { return true }
        return scheduledEndTime - Double(time.sampleTime) / time.sampleRate > margin
    }

    func appendNext(_ preload: AudioPreload, advance: @escaping GaplessAdvance) {
        guard gapless == nil, let audioFile, let segments = playbackSegments,
              segments.nextFrame == segments.length,
              let audio = preload.takeValidatedAudio(matching: audioFile.processingFormat) else { return }
        gapless = GaplessReservation(
            previousGeneration: scheduleGeneration, audio: audio, preload: preload, advance: advance
        )
        scheduleGeneration += 1
        playbackSegments = AudioPlaybackSegments(
            nextFrame: 0, length: audio.file.length, maximumFrameCount: maximumSegmentFrameCount
        )
        scheduleNextSegment(of: audio.file)
        scheduleNextSegment(of: audio.file)
    }

    // AVAudioPlayerNode can only discard the entire schedule. Rebuild the audible remainder
    // only if an edit actually removed a queued file. A newer transport operation owns its own reset.
    func cancelReservation() {
        controlQueue.async {
            guard let gapless = self.gapless, let request = self.appliedPlaybackRequestID,
                  self.isActivePlaybackRequest(request), let file = self.audioFile else { return }
            if gapless.reachedBoundary {
                self.finishPlayback(at: file.length)
                return
            }
            self.seekFrame = self.frame(for: self.currentTime)
            self.setDisplayClock(playing: false)
            self.invalidateScheduledSegment()
            self.playerNode.stop()
            self.resetPitchProcessors()
            self.performPlay()
        }
    }

    // Signed media time relative to the end of the outgoing track, under stateLock.
    private var boundaryOffsetLocked: TimeInterval {
        displayBaseTime + displayElapsedTime - cachedDuration
    }

    func reachBoundary(_ reservation: GaplessReservation) {
        guard !reservation.reachedBoundary, let requestID = appliedPlaybackRequestID else { return }
        reservation.reachedBoundary = true
        let id = reservation.id
        let duration = reservation.audio.duration
        let info = reservation.audio.formatInfo
        let advance = reservation.advance
        let version = reservation.audio.version
        let preload = reservation.preload
        stateLock.withLock { pendingBoundaryID = id }
        deliverFinishNotification { [weak self] in
            guard let self, let position = self.stateLock.withLock({ () -> TimeInterval? in
                guard self.activePlaybackRequestID == requestID, self.pendingBoundaryID == id else { return nil }
                self.pendingBoundaryID = nil
                return min(duration, max(0, self.boundaryOffsetLocked))
            }) else { return }
            let accepted = preload.version == version && advance(duration, info, position)
            if accepted {
                self.stateLock.withLock {
                    self.activeLoadID = UUID()
                    // A tap may have arrived during advance(). Rebase the latest clock
                    // before replacing the outgoing duration, retaining any remaining lag.
                    self.displayElapsedTime = self.boundaryOffsetLocked
                    self.displayBaseTime = 0
                    self.cachedDuration = duration
                }
            }
            self.controlQueue.async {
                guard let reservation = self.gapless, reservation.id == id else { return }
                if accepted {
                    self.adoptNext(reservation)
                } else if let file = self.audioFile {
                    self.finishPlayback(at: file.length)
                }
            }
        }
    }

    private func adoptNext(_ reservation: GaplessReservation) {
        gapless = nil
        let audio = reservation.audio
        releaseLoadedAudio()
        currentURL = reservation.preload.url
        audioFile = audio.file
        currentReadableFile = audio.readable
        seekFrame = 0
        scheduledEndTime += audio.duration
        loudnessNormalization.load(currentURL, version: audio.version, preload: reservation.preload)
        if reservation.finished { finishPlayback(at: audio.file.length) }
    }
}
