import Accelerate
import AVFoundation
import Foundation
import Synchronization

nonisolated final class SpectrumAnalyzer: @unchecked Sendable {
    private let queue: DispatchQueue
    private let stateLock = NSLock()
    private var requestedBandCount = 16
    private var levelsL = Array(repeating: Float(0), count: 16)
    private var levelsR = Array(repeating: Float(0), count: 16)
    private var peaksL = Array(repeating: Float(0), count: 16)
    private var peaksR = Array(repeating: Float(0), count: 16)
    private var peakAgesL = Array(repeating: 0, count: 16)
    private var peakAgesR = Array(repeating: 0, count: 16)
    private var rmsL: Float = 0
    private var rmsR: Float = 0
    private var hasSignal: (left: Bool, right: Bool) = (false, false)
    private var peakRmsL: Float = 0
    private var peakRmsR: Float = 0
    private var rmsPeakAgeL = 0
    private var rmsPeakAgeR = 0
    private var playbackActive = false
    // False while no one draws the frames, such as in the background. Guarded by stateLock.
    private var analysisEnabled = true
    private var generation = 0
    // Read by the audio and video taps without entering stateLock.
    private let tapGeneration = Atomic<Int>(0)
    private let videoSamples = VideoSpectrumAccumulator()
    // Confined to the FFT queue. An old AVPlayer tap can outlive its replacement.
    private weak var videoRing: VideoAudioSampleRing?
    private var videoTimer: DispatchSourceTimer?

    var realtimeAnalysisGeneration: Int {
        tapGeneration.load(ordering: .acquiring)
    }
    private var responseMode = VisualizerResponseMode.normal
    private var chunkHistoryL: [Float] = []
    private var chunkHistoryR: [Float] = []
    private let fft = SpectrumFFT()
    private var lastFrameTime: TimeInterval = 0
    var onFrame: (@MainActor (AudioFrameData) -> Void)?

    init(queue: DispatchQueue = DispatchQueue(label: "SimpleMediaPlayer.SpectrumAnalyzer", qos: .userInitiated)) {
        self.queue = queue
    }

    func setPlaybackActive(_ active: Bool, currentTime: TimeInterval) {
        stateLock.withLock {
            playbackActive = active
            let enabled = analysisEnabled
            advanceGenerationLocked { generation in
                self.chunkHistoryL.removeAll()
                self.chunkHistoryR.removeAll()
                self.videoSamples.reset()
                if active { self.resetAnalysisState() }
                // While disabled nothing decays; enabling starts again from silence.
                if active == false, enabled {
                    self.decayUntilSilent(
                        currentTime: currentTime,
                        generation: generation,
                        deadline: ProcessInfo.processInfo.systemUptime + 3
                    )
                }
            }
        }
    }

    func setResponseMode(_ mode: VisualizerResponseMode) {
        queue.async {
            guard mode != self.responseMode else { return }
            self.responseMode = mode
            self.videoSamples.reset()
            self.chunkHistoryL.removeAll()
            self.chunkHistoryR.removeAll()
        }
    }

    func setBandCount(_ count: Int?) {
        queue.async {
            let newCount = max(1, count ?? 16)
            guard newCount != self.requestedBandCount else { return }
            self.requestedBandCount = newCount
            self.resetAnalysisState()
            let state = self.stateLock.withLock { (self.playbackActive, self.generation, self.analysisEnabled) }
            // A disabled analyzer publishes the new layout when it is enabled again.
            guard state.2 else { return }
            self.emit(currentTime: self.lastFrameTime, isPlaying: state.0, generation: state.1)
        }
    }

    private func processChunk(
        chunkL: [Float], chunkR: [Float], sampleRate: Float,
        currentTime: TimeInterval, isPlaying: Bool, params: SpectrumSmoothing, generation: Int,
        isSourceCurrent: (@Sendable () -> Bool)? = nil
    ) {
        let windowSize = SpectrumFFT.windowSize(sampleRate: sampleRate, bandCount: requestedBandCount)
        var historyL = chunkHistoryL
        var historyR = chunkHistoryR
        appendChunkHistory(&historyL, chunkL, windowSize: windowSize)
        appendChunkHistory(&historyR, chunkR, windowSize: windowSize)
        let newL = fft.bandLevels(for: historyL, sampleRate: sampleRate, bandCount: requestedBandCount)
        let newR = fft.bandLevels(for: historyR, sampleRate: sampleRate, bandCount: requestedBandCount)
        let rms = (left: vDSP.rootMeanSquare(chunkL), right: vDSP.rootMeanSquare(chunkR))
        // FFT and RMS run without stateLock. Revalidate before applying their result.
        guard isCurrent(generation), isSourceCurrent?() != false else { return }
        chunkHistoryL = historyL
        chunkHistoryR = historyR
        levelsL = zip(newL, levelsL).map { $0 > $1 ? min(1, $0 * 1.12) : max($0, $1 * params.levelRelease) }
        levelsR = zip(newR, levelsR).map { $0 > $1 ? min(1, $0 * 1.12) : max($0, $1 * params.levelRelease) }
        params.updatePeaks(levels: levelsL, peaks: &peaksL, ages: &peakAgesL)
        params.updatePeaks(levels: levelsR, peaks: &peaksR, ages: &peakAgesR)
        updateRMS(levels: rms, params: params)
        emit(
            currentTime: currentTime, isPlaying: isPlaying, generation: generation,
            isSourceCurrent: isSourceCurrent
        )
    }

    private func resetAnalysisState() {
        chunkHistoryL.removeAll()
        chunkHistoryR.removeAll()
        levelsL = Array(repeating: 0, count: requestedBandCount)
        levelsR = levelsL
        peaksL = levelsL
        peaksR = levelsL
        peakAgesL = Array(repeating: 0, count: requestedBandCount)
        peakAgesR = peakAgesL
        rmsL = 0
        rmsR = 0
        hasSignal = (false, false)
        peakRmsL = 0
        peakRmsR = 0
        rmsPeakAgeL = 0
        rmsPeakAgeR = 0
    }

    private func appendChunkHistory(_ history: inout [Float], _ chunk: [Float], windowSize: Int) {
        history.append(contentsOf: chunk)
        if history.count > windowSize {
            history.removeFirst(history.count - windowSize)
        }
    }

    // Call with stateLock held. Queue the reset before allowing a tap to submit
    // the new generation, so its first FFT cannot inherit the previous history.
    private func advanceGenerationLocked(_ reset: @escaping @Sendable (Int) -> Void) {
        generation += 1
        let next = generation
        queue.async {
            // isCurrent acquires stateLock, so the timer sees the tapGeneration store below.
            guard self.isCurrent(next) else { return }
            reset(next)
            self.updateVideoTimer()
        }
        tapGeneration.store(playbackActive && analysisEnabled ? next : 0, ordering: .releasing)
    }

    private func isCurrent(_ generation: Int) -> Bool {
        stateLock.withLock { self.generation == generation }
    }

    private func decayUntilSilent(currentTime: TimeInterval, generation: Int, deadline: TimeInterval) {
        guard isCurrent(generation) else { return }
        let params = SpectrumSmoothing.parameters(for: responseMode)
        let release = Float(pow(0.64, 30 / responseMode.framesPerSecond))
        func released(_ value: Float) -> Float {
            let result = value * release
            return result < 0.001 ? 0 : result
        }
        levelsL = levelsL.map(released)
        levelsR = levelsR.map(released)
        params.updatePeaks(levels: levelsL, peaks: &peaksL, ages: &peakAgesL)
        params.updatePeaks(levels: levelsR, peaks: &peaksR, ages: &peakAgesR)
        rmsL = released(rmsL)
        rmsR = released(rmsR)
        updateRMSPeak(params: params)
        peaksL = peaksL.map { $0 < 0.001 ? 0 : $0 }
        peaksR = peaksR.map { $0 < 0.001 ? 0 : $0 }
        peakRmsL = peakRmsL < 0.001 ? 0 : peakRmsL
        peakRmsR = peakRmsR < 0.001 ? 0 : peakRmsR
        if ProcessInfo.processInfo.systemUptime >= deadline {
            levelsL = Array(repeating: 0, count: requestedBandCount)
            levelsR = levelsL
            peaksL = levelsL
            peaksR = levelsL
            rmsL = 0
            rmsR = 0
            peakRmsL = 0
            peakRmsR = 0
        }
        let frame = emit(currentTime: currentTime, isPlaying: false, generation: generation)
        guard frame.isSilent == false else { return }
        queue.asyncAfter(deadline: .now() + 1 / responseMode.framesPerSecond) { [weak self] in
            self?.decayUntilSilent(currentTime: currentTime, generation: generation, deadline: deadline)
        }
    }

    private func updateRMS(levels input: (left: Float, right: Float), params: SpectrumSmoothing) {
        // Silence is based on the input, independently of the meter floor and the RMS release.
        hasSignal = (input.left > 0, input.right > 0)
        let levels = (left: SpectrumFFT.normalizedDB(input.left), right: SpectrumFFT.normalizedDB(input.right))
        rmsL = levels.left > rmsL ? levels.left : max(levels.left, rmsL * params.rmsRelease)
        rmsR = levels.right > rmsR ? levels.right : max(levels.right, rmsR * params.rmsRelease)
        updateRMSPeak(params: params)
    }

    private func updateRMSPeak(params: SpectrumSmoothing) {
        if rmsL >= peakRmsL {
            peakRmsL = rmsL
            rmsPeakAgeL = 0
        } else if rmsPeakAgeL > params.peakHoldUpdates {
            peakRmsL = max(rmsL, peakRmsL - params.peakFall)
        } else {
            rmsPeakAgeL += 1
        }

        if rmsR >= peakRmsR {
            peakRmsR = rmsR
            rmsPeakAgeR = 0
        } else if rmsPeakAgeR > params.peakHoldUpdates {
            peakRmsR = max(rmsR, peakRmsR - params.peakFall)
        } else {
            rmsPeakAgeR += 1
        }
    }

    @discardableResult
    private func emit(
        currentTime: TimeInterval,
        isPlaying: Bool,
        generation: Int,
        isSourceCurrent: (@Sendable () -> Bool)? = nil
    ) -> AudioFrameData {
        lastFrameTime = currentTime
        let frame = AudioFrameData(
            bandsL: levelsL,
            bandsR: levelsR,
            peaksL: peaksL,
            peaksR: peaksR,
            rmsL: rmsL,
            rmsR: rmsR,
            peakRmsL: peakRmsL,
            peakRmsR: peakRmsR,
            isPlaying: isPlaying,
            currentTime: currentTime,
            hasSignal: isPlaying ? hasSignal : (false, false)
        )
        Task { @MainActor in
            guard self.isCurrent(generation), isSourceCurrent?() != false else { return }
            self.onFrame?(frame)
        }
        return frame
    }
}

// Input scheduling stays separate from the shared spectral and meter state.
nonisolated extension SpectrumAnalyzer {
    /// Stops analysis while no one draws its frames: later taps skip PCM copies and FFTs, and scheduled
    /// chunks, decay steps, and undelivered frames are invalidated. Enabling starts from silence and
    /// publishes it once, so a returning display neither freezes nor shows the old levels.
    func setAnalysisEnabled(_ enabled: Bool) {
        stateLock.withLock {
            guard analysisEnabled != enabled else { return }
            analysisEnabled = enabled
            let isPlaying = playbackActive
            advanceGenerationLocked { generation in
                self.videoSamples.reset()
                self.resetAnalysisState()
                guard enabled else { return }
                self.emit(currentTime: self.lastFrameTime, isPlaying: isPlaying, generation: generation)
            }
        }
    }

    func videoActivityChanged(for ring: VideoAudioSampleRing) {
        queue.async {
            // Late prepare/unprepare of an inactive source must not displace the current one.
            if ring.isActive, self.videoRing !== ring {
                self.videoRing = ring
                self.videoSamples.reset()
                self.resetAnalysisState()
            }
            self.updateVideoTimer()
        }
    }

    private func updateVideoTimer() {
        guard realtimeAnalysisGeneration != 0, videoRing?.isActive == true else {
            videoTimer?.cancel()
            videoTimer = nil
            return
        }
        guard videoTimer == nil else { return }
        // Drain on the FFT queue: if analysis falls behind, the ring fills and drops
        // visualization input instead of accumulating an unbounded dispatch backlog.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard let ring = self.videoRing, ring.isActive, self.realtimeAnalysisGeneration != 0 else {
                self.updateVideoTimer()
                return
            }
            ring.drain { batch in
                self.analyzeVideoSamples(batch) { ring.isCurrent(batch) }
            }
        }
        videoTimer = timer
        timer.resume()
    }

    func analyze(
        _ buffer: AVReadOnlyAudioPCMBuffer, using samples: AudioTapSamples,
        currentTime: TimeInterval, generation: Int
    ) {
        guard generation != 0, generation == realtimeAnalysisGeneration,
              samples.copyIfAvailable(buffer, generation: generation) else { return }
        let sampleRate = Float(buffer.format.sampleRate)
        queue.async {
            defer { samples.release() }
            guard self.isCurrent(generation) else { return }
            let mode = self.responseMode
            if mode == .slow {
                let (left, right) = samples.channels(in: 0..<samples.frameCount)
                self.processChunk(
                    chunkL: left, chunkR: right, sampleRate: sampleRate,
                    currentTime: currentTime, isPlaying: true, params: .slow, generation: generation
                )
            } else {
                self.scheduleChunkedAnalysis(
                    samples: samples, sampleRate: sampleRate, currentTime: currentTime,
                    mode: mode, generation: generation
                )
            }
        }
    }

    // Called only by the ring's consumer. Small tap buffers are accumulated into
    // full 10/30/60 Hz chunks; large buffers are emitted at playback cadence.
    func analyzeVideoSamples(
        _ batch: VideoAudioSampleRing.Batch,
        isSourceCurrent: @escaping @Sendable () -> Bool
    ) {
        queue.async {
            guard isSourceCurrent(), self.isCurrent(batch.analysisGeneration) else { return }
            let mode = self.responseMode
            let result = self.videoSamples.append(batch, mode: mode)
            if result.didReset { self.resetAnalysisState() }
            let revision = self.videoSamples.revision
            for chunk in result.chunks {
                self.queue.asyncAfter(deadline: .now() + max(0, chunk.time - batch.time)) {
                    guard isSourceCurrent(), self.isCurrent(batch.analysisGeneration),
                          self.responseMode == mode, self.videoSamples.revision == revision else { return }
                    self.processChunk(
                        chunkL: chunk.left, chunkR: chunk.right, sampleRate: Float(batch.sampleRate),
                        currentTime: chunk.time, isPlaying: true,
                        params: SpectrumSmoothing.parameters(for: mode), generation: batch.analysisGeneration,
                        isSourceCurrent: isSourceCurrent
                    )
                }
            }
        }
    }

    // オーディオタップは約100ms分(4800フレーム)単位でしか届かないため、
    // 通常・高速モードでは指定fps分のチャンクに分割し、実再生タイミングに
    // 合わせて時間差で解析・発光する。
    private func scheduleChunkedAnalysis(
        samples: AudioTapSamples, sampleRate: Float, currentTime: TimeInterval,
        mode: VisualizerResponseMode, generation: Int
    ) {
        let updateRate = mode.framesPerSecond
        let chunkFrames = max(1, Int(Double(sampleRate) / updateRate))
        let chunkCount = max(1, samples.frameCount / chunkFrames)
        for index in 0..<chunkCount {
            let start = index * chunkFrames
            let end = index == chunkCount - 1 ? samples.frameCount : start + chunkFrames
            let (chunkL, chunkR) = samples.channels(in: start..<end)
            let chunkTime = currentTime + Double(start) / Double(sampleRate)
            queue.asyncAfter(deadline: .now() + Double(index) / updateRate) {
                guard self.responseMode == mode, self.isCurrent(generation) else { return }
                self.processChunk(
                    chunkL: chunkL,
                    chunkR: chunkR,
                    sampleRate: sampleRate,
                    currentTime: chunkTime,
                    isPlaying: true,
                    params: SpectrumSmoothing.parameters(for: mode),
                    generation: generation
                )
            }
        }
    }
}
