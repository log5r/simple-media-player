import AVFoundation
import Foundation

nonisolated extension AudioEngineService {
    // 設定を再生中に切り替えても段差ノイズが出ないよう、補正量を短くランプさせる。
    // controlQueue 上でのみ呼ぶこと。
    func applyLoudnessGain(_ decibels: Float) {
        let target = max(
            AudioLoudnessNormalizer.minimumGainDecibels,
            min(AudioLoudnessNormalizer.maximumGainDecibels, decibels)
        )
        let start = loudnessGain.bypass ? 0 : loudnessGain.globalGain
        guard start != target else { return }
        loudnessGain.bypass = false
        let steps = 10
        for step in 1...steps {
            loudnessGain.globalGain = start + (target - start) * Float(step) / Float(steps)
            if playerNode.isPlaying {
                usleep(5000)
            }
        }
        loudnessGain.bypass = target == 0
    }

    func configureGraphicEqualizerBands() {
        for (band, parameters) in zip(
            graphicEQ.bands,
            zip(EqualizerSettings.bandFrequencies, EqualizerSettings.bandBandwidths)
        ) {
            let (frequency, bandwidth) = parameters
            band.filterType = .parametric
            band.frequency = Float(frequency)
            band.bandwidth = bandwidth
            band.bypass = false
        }
    }

    func applyEqualizer(_ settings: EqualizerSettings) {
        for (band, gain) in zip(graphicEQ.bands, settings.bandGains) {
            band.gain = EqualizerSettings.clampedGain(gain)
            band.bypass = false
        }
        graphicEQ.globalGain = EqualizerSettings.clampedGain(settings.preampDecibels)
        graphicEQ.bypass = settings.isEnabled == false

        let wetDryMix = EqualizerSettings.clampedReverbWetDryMix(settings.reverbWetDryMix)
        if loadedReverbPreset != settings.reverbPreset {
            reverb.loadFactoryPreset(settings.reverbPreset.avAudioUnitPreset)
            loadedReverbPreset = settings.reverbPreset
        }
        reverb.wetDryMix = wetDryMix
        reverb.bypass = settings.isEnabled == false || wetDryMix == 0
    }

    // ピッチ処理の後でフェードする。入力側の音量を落とすだけでは、DSPの遅延分が
    // 排出される前にresetして波形を切ることになる。controlQueue 上でのみ呼ぶこと。
    func stopWithFadeOut() {
        // A route loss can stop the engine but leave the node marked as playing.
        guard engine.isRunning, playerNode.isPlaying else {
            playerNode.stop()
            resetPitchProcessors()
            return
        }
        let original = fadeMixer.outputVolume
        if original > 0 {
            let steps = 10
            for step in 1...steps {
                fadeMixer.outputVolume = original * Float(steps - step) / Float(steps)
                waitForFadeStep(6000)
            }
            // 最後の音量変更(→0)のミキサー内部平滑が完了するのを待ってから止める。
            // 待ちが足りないと小さな段差が残って微かにプツッと鳴る
            waitForFadeStep(15000)
        }
        playerNode.stop()
        resetPitchProcessors()
        fadeMixer.outputVolume = original
    }

    func resetPitchProcessors() {
        timePitch.reset()
        pitchEffect.reset()
    }

    var playbackProcessingLatency: TimeInterval {
        // TimePitch buffers real-time audio even in bypass; offline rendering can report zero.
        max(0, timePitch.latency + pitchEffect.latency + outputProtection.latency)
    }

    func performPendingSeek(for requestID: UUID, stage: PendingSeek.Stage) {
        let waitingForAudio = audioFile == nil && preparationTask != nil
        let request = stateLock.withLock { () -> PendingSeek? in
            guard activeLoadID == requestID, let request = pendingSeek,
                  request.loadID == requestID, request.stage == stage else { return nil }
            // 準備完了側が引き取れるのは、制御キューでシークの再生要求 ID を適用した後だけ。
            if waitingForAudio {
                pendingSeek?.stage = .waitingForAudio
            } else {
                pendingSeek = nil
            }
            return request
        }
        guard let request else { return }
        if waitingForAudio {
            playWhenReady = request.autoPlay
            if request.autoPlay == false { suspendAfterTail() }
            return
        }
        guard audioFile != nil else { return }
        playWhenReady = false
        loopFrames = request.loop.flatMap { bounds in
            let lower = frame(for: bounds.lowerBound)
            let upper = frame(for: bounds.upperBound)
            guard upper > lower, Double(upper - lower) >= sampleRate * PracticeLoop.minimumLength - 1 else {
                return nil
            }
            return lower..<upper
        }
        let target = frame(for: request.time)
        seekFrame = target
        setDisplayClock(playing: false)
        invalidateScheduledSegment()
        stopWithFadeOut()
        resetDisplayClock(to: Double(target) / sampleRate)
        if request.autoPlay {
            performPlay()
        } else {
            loudnessNormalization.cancel()
            suspendAfterTail()
        }
    }

    func schedule(file: AVAudioFile, from frame: AVAudioFramePosition) throws {
        invalidateScheduledSegment()
        seekFrame = frame
        let loop = loopFrames.map { Double($0.lowerBound) / sampleRate..<Double($0.upperBound) / sampleRate }
        resetDisplayClock(to: Double(frame) / sampleRate, latency: playbackProcessingLatency, loop: loop)
        if let loopFrames {
            loopReader = try AudioLoopReader(file: file, frames: loopFrames, startingAt: frame,
                                             format: playerNode.outputFormat(forBus: 0))
            // One second ahead, including the next pass even for the shortest loop.
            for _ in 0..<4 { try scheduleLoopBuffer() }
            return
        }
        scheduledEndTime = Double(file.length - frame) / sampleRate
        playbackSegments = AudioPlaybackSegments(
            nextFrame: frame, length: file.length, maximumFrameCount: maximumSegmentFrameCount
        )
        // Keep one segment ahead so playback can cross a boundary before the callback runs.
        scheduleNextSegment(of: file)
        scheduleNextSegment(of: file)
    }

    func scheduleNextSegment(of file: AVAudioFile) {
        guard let segment = playbackSegments?.next() else { return }
        let generation = scheduleGeneration
        playerNode.scheduleSegment(
            file,
            startingFrame: segment.startFrame,
            frameCount: segment.frameCount,
            at: nil,
            completionCallbackType: segment.isLast ? .dataPlayedBack : .dataConsumed
        ) { [weak self] _ in
            guard let self else { return }
            self.controlQueue.async {
                self.segmentCompleted(segment, generation: generation)
            }
        }
    }

    func segmentCompleted(_ segment: AudioPlaybackSegments.Segment, generation: Int) {
        // stop() also invokes callbacks. A stale callback must neither refill nor finish a new schedule.
        guard engine.isRunning, let audioFile else { return }
        if let gapless, generation == gapless.previousGeneration {
            if segment.isLast { reachBoundary(gapless) }
            return
        }
        guard generation == scheduleGeneration else { return }
        if !segment.isLast {
            scheduleNextSegment(of: gapless?.audio.file ?? audioFile)
        } else if let gapless {
            // The next file can end before the main actor has accepted a very short track.
            gapless.finished = true
        } else {
            finishPlayback(at: segment.endFrame)
        }
    }

    func invalidateScheduledSegment() {
        scheduleGeneration += 1
        gapless = nil
        stateLock.withLock { pendingBoundaryID = nil }
        playbackSegments = nil
        loopReader = nil
    }

    func frame(for time: TimeInterval) -> AVAudioFramePosition {
        guard let audioFile, time > 0 else { return 0 }
        let length = audioFile.length
        let position = time * sampleRate
        // Double(Int64.max) rounds up, so clamp before converting a seek back to a frame.
        guard position < Double(length) else { return length }
        return AVAudioFramePosition(position)
    }

    // 実ファイルサイズ ÷ 再生時間からの概算(可変ビットレートやロスレスでも実測値になる)
    static func estimatedBitrateKbps(url: URL, duration: TimeInterval) -> Int {
        guard duration > 0,
              let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              fileSize > 0
        else {
            return 0
        }
        return Int((Double(fileSize) * 8 / duration / 1000).rounded())
    }

    func reportError(_ error: Error, playbackRequestID: UUID) {
        let message = error.localizedDescription
        Task { @MainActor in
            guard self.isActivePlaybackRequest(playbackRequestID) else { return }
            self.onError?(.playback(message))
        }
    }

    func isActiveLoad(_ requestID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeLoadID == requestID
    }

    func isActivePlaybackRequest(_ requestID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activePlaybackRequestID == requestID
    }

    // stateLock を保持した状態で呼ぶこと
    func renewPlaybackRequestLocked() -> UUID {
        let requestID = UUID()
        activePlaybackRequestID = requestID
        analysisStartTime = nil
        return requestID
    }

    func installTap() throws {
        let outputNode = outputProtection.outputNode
        // AVAudioNode delivers taps in batches of up to 400 ms even when fewer frames are requested.
        let sampleRate = outputNode.outputFormat(forBus: 0).sampleRate
        let samples = AudioTapSamples(capacity: max(512, Int(ceil(sampleRate * 0.4))))
        try outputNode.installAudioTap(onBus: 0, bufferSize: 512, format: nil) { [weak self] buffer, when in
            guard let self else { return }
            let clock = self.advanceDisplayClock(
                byFrames: AVAudioFrameCount(buffer.frameLength), sampleRate: buffer.format.sampleRate,
                capturedAt: when
            )
            self.analyzer.analyze(
                buffer, using: samples, currentTime: clock.time, generation: clock.analysisGeneration
            )
        }
    }

    func setCachedDuration(_ value: TimeInterval) {
        stateLock.lock()
        cachedDuration = value
        stateLock.unlock()
    }

    func setDisplayClock(playing: Bool) {
        stateLock.lock()
        displayIsPlaying = playing
        stateLock.unlock()
    }

    func resetDisplayClock(to time: TimeInterval, latency: TimeInterval = 0, loop: Range<TimeInterval>? = nil) {
        stateLock.lock()
        displayLoop = loop
        displayBaseTime = time
        displayElapsedTime = 0
        displayLatencyRemaining = latency
        stateLock.unlock()
    }

    // Call with stateLock held. Clamp only what we publish. A batched tap can leave
    // the internal clock on either side of the boundary when dataPlayedBack arrives.
    var displayPositionLocked: TimeInterval {
        min(cachedDuration, max(0, displayBaseTime + displayElapsedTime))
    }

    func advanceDisplayClock(
        byFrames frames: AVAudioFrameCount,
        sampleRate: Double,
        capturedAt time: AVAudioTime
    ) -> (time: TimeInterval, analysisGeneration: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        // Do not charge a late tap from an earlier seek to the new loop or its latency.
        var durationFrames = Double(frames)
        if let start = analysisStartTime {
            if time.isSampleTimeValid, let last = start.lastRenderedSample {
                // The first new render can start exactly at the previous render's end.
                let staleFrames = max(0, Double(last) - Double(time.sampleTime))
                durationFrames = max(0, durationFrames - staleFrames)
            } else if time.isHostTimeValid, time.hostTime < start.hostTime {
                return (displayPositionLocked, 0)
            }
        }
        if displayIsPlaying, sampleRate > 0 {
            let renderedDuration = durationFrames / sampleRate
            let delayedDuration = min(displayLatencyRemaining, renderedDuration)
            displayLatencyRemaining -= delayedDuration
            displayElapsedTime += (renderedDuration - delayedDuration) * displayRate
            if let loop = displayLoop, displayBaseTime + displayElapsedTime >= loop.upperBound {
                displayElapsedTime = (displayBaseTime + displayElapsedTime - loop.lowerBound)
                    .truncatingRemainder(dividingBy: loop.upperBound - loop.lowerBound)
                displayBaseTime = loop.lowerBound
            }
        }
        let position = displayPositionLocked
        guard displayIsPlaying, let start = analysisStartTime,
              time.isHostTimeValid || time.isSampleTimeValid else { return (position, 0) }
        if time.isHostTimeValid, time.hostTime < start.hostTime { return (position, 0) }
        if time.isSampleTimeValid, let lastSample = start.lastRenderedSample, time.sampleTime <= lastSample {
            return (position, 0)
        }
        return (position, analyzer.realtimeAnalysisGeneration)
    }
}

private extension EqualizerReverbPreset {
    nonisolated var avAudioUnitPreset: AVAudioUnitReverbPreset {
        switch self {
        case .smallRoom:
            .smallRoom
        case .mediumRoom:
            .mediumRoom
        case .largeHall:
            .largeHall2
        }
    }
}

extension AudioEngineService: AudioPlaybackControlling {}
