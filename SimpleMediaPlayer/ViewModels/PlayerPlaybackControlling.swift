import AVFoundation
import Foundation

typealias PlaybackFinishDelivery = @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

nonisolated enum AudioPlaybackFailure: Equatable, Sendable {
    /// A cancelled preparation also leaves no playable file, but needs no alert.
    case preparation(String?)
    case playback(String)
}

@MainActor
protocol MediaURLResolving: AnyObject {
    func playbackURL(for target: MediaFileTarget) async throws -> URL
    func preloadURL(for target: MediaFileTarget) async throws -> URL
}

@MainActor
protocol AudioPlaybackControlling: AnyObject {
    var hasStartedOutput: Bool { get }
    var onOutputStarted: (@MainActor () -> Void)? { get set }
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var onFinished: (@MainActor () -> Void)? { get set }
    var onError: (@MainActor (AudioPlaybackFailure) -> Void)? { get set }
    var onFormatLoaded: (@MainActor (_ duration: TimeInterval, _ formatInfo: MediaFormatInfo) -> Void)? { get set }

    func setVolume(_ volume: Float)
    func setPitchCents(_ cents: Float)
    func setPlaybackRate(_ rate: Float)
    func setVolumeNormalizationEnabled(_ enabled: Bool)
    func setEqualizer(_ settings: EqualizerSettings)
    func reserveNext(_ preload: AudioPreload, advance: @escaping GaplessAdvance)
    func cancelReservation()
    func load(url: URL, preload: AudioPreload?)
    func play()
    func pause()
    func stop(reset: Bool)
    func suspend()
    func seek(to time: TimeInterval, autoPlay: Bool, loop: Range<TimeInterval>?)
    func resetEngine()
}

@MainActor
protocol VideoPlaybackControlling: AnyObject {
    var player: AVPlayer { get }
    var trackSelection: VideoTrackSelection? { get }
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var hasReachedNaturalEnd: Bool { get }
    var onFinished: (() -> Void)? { get set }
    var onError: (@MainActor (String) -> Void)? { get set }
    var onFormatLoaded: (@MainActor (MediaFormatInfo) -> Void)? { get set }

    func load(url: URL) async
    func play()
    func pause()
    func setVolume(_ volume: Float)
    func setEqualizer(_ settings: EqualizerSettings)
    func stop()
    func close()
    func seek(to time: TimeInterval)
}

extension VideoPlaybackControlling {
    var trackSelection: VideoTrackSelection? { nil }
}

struct DeferredPlaybackRequest: Equatable {
    let id: UUID
    let transportGeneration: UInt64
}
