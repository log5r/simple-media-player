import AVFoundation
import Foundation

nonisolated struct PendingSeek {
    enum Stage: Equatable {
        case queued(UUID)
        case waitingForAudio
    }

    let time: TimeInterval
    let loop: Range<TimeInterval>?
    var autoPlay: Bool
    let loadID: UUID
    var stage: Stage
}

// AVAudio 系の操作(stop / scheduleSegment など)は内部で下位 QoS スレッドとの
// 同期待ちを伴うため、すべて専用の直列キュー(controlQueue)上で実行し、
// メインスレッドをブロックさせない。UI へ公開する currentTime / duration は
// ロックで守った表示用クロックのキャッシュのみを参照する。
nonisolated final class AudioEngineService: @unchecked Sendable {
    // resetEngine() でインスタンスごと作り直すため var(controlQueue 上でのみ差し替える)
    var engine: AVAudioEngine
    var playerNode = AVAudioPlayerNode()
    var timePitch = AudioProcessingQuality.makeTimePitch()
    var pitchEffectStorage: SMPPitchEffect?
    var fadeMixer = AVAudioMixerNode()
    var loudnessGain = AVAudioUnitEQ(numberOfBands: 0)
    var graphicEQ = AVAudioUnitEQ(numberOfBands: EqualizerSettings.bandCount)
    var reverb = AVAudioUnitReverb()
    var outputProtection = AudioOutputProtection()
    var configurationObservation: AudioEngineConfigurationObservation?
    let analyzer: SpectrumAnalyzer
    let openReadableFile: @Sendable (URL) throws -> ExtendedAudioCache.ReadableFile
    let waitForFadeStep: @Sendable (useconds_t) -> Void
    let engineFactory: @Sendable () -> AVAudioEngine
    let preparePlayer: @Sendable (AVAudioPlayerNode, AVAudioFrameCount) -> Void
    let maximumSegmentFrameCount: AVAudioFrameCount
    typealias IdleSchedule = @Sendable (TimeInterval, DispatchQueue, DispatchWorkItem) -> Void
    let scheduleIdleSuspension: IdleSchedule?
    let deliverFinishNotification: PlaybackFinishDelivery
    let controlQueue = DispatchQueue(label: "SimpleMediaPlayer.AudioEngineService.control", qos: .userInitiated)

    // controlQueue 上でのみ触る状態
    var loudnessNormalizationStorage: AudioLoudnessNormalization?
    var audioFile: AVAudioFile?
    var currentURL: URL?
    var currentReadableFile: ExtendedAudioCache.ReadableFile?
    // 最後に処理した再生操作の ID。終端通知をその操作に結び付ける
    var appliedPlaybackRequestID: UUID?
    var preparationTask: Task<Void, Never>?
    var loadGeneration = 0
    var playWhenReady = false
    var gapless: GaplessReservation?
    var scheduledEndTime: TimeInterval = 0
    var playbackSegments: AudioPlaybackSegments?
    var loopFrames: Range<AVAudioFramePosition>?
    var loopReader: AudioLoopReader?
    var seekFrame: AVAudioFramePosition = 0
    var sampleRate: Double = 44_100
    var scheduleGeneration = 0
    var currentEqualizerSettings = EqualizerSettings.flat
    var loadedReverbPreset: EqualizerReverbPreset?
    var idleSuspensionStorage: AudioEngineIdleSuspension?
    // 直近のグラフ構築で失敗した接続のエラー。次の再生開始時に接続をやり直す
    var engineGraphError: Error?

    // メインスレッド・タップコールバックと共有する公開状態(stateLock で保護)
    let stateLock = NSLock()
    var displayBaseTime: TimeInterval = 0
    var displayElapsedTime: TimeInterval = 0
    var displayLoop: Range<TimeInterval>?
    var displayLatencyRemaining: TimeInterval = 0
    var displayIsPlaying = false
    // Cleared as soon as a transport request supersedes the segment still audible on the control queue.
    var analysisStartTime: (hostTime: UInt64, lastRenderedSample: AVAudioFramePosition?)?
    var pendingBoundaryID: UUID?
    var displayOverflow: TimeInterval = 0
    var displayRate: Double = 1.0
    var cachedDuration: TimeInterval = 0
    var pendingSeek: PendingSeek?
    var activeLoadID = UUID()
    // 再生状態を変える操作を呼ぶたびに更新する。終端通知の有効性判定に使う
    var activePlaybackRequestID = UUID()

    var onFinished: (@MainActor () -> Void)?
    var onOutputStarted: (@MainActor () -> Void)?
    var hasStartedOutput: Bool {
        stateLock.withLock { displayIsPlaying && analysisStartTime != nil }
    }
    var onError: (@MainActor (AudioPlaybackFailure) -> Void)?
    var onFormatLoaded: (@MainActor (_ duration: TimeInterval, _ formatInfo: MediaFormatInfo) -> Void)?

    init(
        analyzer: SpectrumAnalyzer,
        openReadableFile: @escaping @Sendable (URL) throws -> ExtendedAudioCache.ReadableFile = {
            try ExtendedAudioSource.readableFile(for: $0)
        },
        waitForFadeStep: @escaping @Sendable (useconds_t) -> Void = { usleep($0) },
        scheduleIdleSuspension: IdleSchedule? = nil,
        engineFactory: @escaping @Sendable () -> AVAudioEngine = { AVAudioEngine() },
        maximumSegmentFrameCount: AVAudioFrameCount = .max,
        preparePlayer: @escaping @Sendable (AVAudioPlayerNode, AVAudioFrameCount) -> Void = {
            $0.prepare(withFrameCount: $1)
        },
        deliverFinishNotification: @escaping PlaybackFinishDelivery = { notification in
            Task { @MainActor in notification() }
        }
    ) {
        self.analyzer = analyzer
        self.openReadableFile = openReadableFile
        self.waitForFadeStep = waitForFadeStep
        self.scheduleIdleSuspension = scheduleIdleSuspension
        self.engineFactory = engineFactory
        self.maximumSegmentFrameCount = maximumSegmentFrameCount
        self.preparePlayer = preparePlayer
        self.deliverFinishNotification = deliverFinishNotification
        engine = engineFactory()
        controlQueue.async { self.buildEngineGraph() }
    }

}
