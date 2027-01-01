import AVFoundation
import Foundation

/// An open file and its cache lease travel together from a worker to the playback control queue.
/// The worker stops touching the AVAudioFile as soon as it publishes the result.
nonisolated struct PreparedAudio: @unchecked Sendable {
    let file: AVAudioFile
    let readable: ExtendedAudioCache.ReadableFile
    let bitrateKbps: Int
    let version: AudioFileVersion?

    var duration: TimeInterval { Double(file.length) / file.fileFormat.sampleRate }
    var formatInfo: MediaFormatInfo {
        MediaFormatInfo(sampleRateHz: file.fileFormat.sampleRate, bitrateKbps: bitrateKbps > 0 ? bitrateKbps : nil)
    }

    init(url: URL, readable: ExtendedAudioCache.ReadableFile) throws {
        try Task.checkCancellation()
        self.readable = readable
        version = AudioFileVersion(url)
        file = try AVAudioFile(forReading: readable.url)
        // Empty files would immediately restart on repeat.
        guard file.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        bitrateKbps = AudioEngineService.estimatedBitrateKbps(
            url: url, duration: Double(file.length) / file.fileFormat.sampleRate
        )
        try Task.checkCancellation()
    }
}

/// Check the open file's identity as well as size and time. A replacement can preserve the timestamp.
nonisolated struct AudioFileVersion: Hashable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let seconds: Int
    private let nanoseconds: Int

    var identity: String { "\(device)|\(inode)" }

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

/// One occurrence only. Dropping the owner cancels both cache waits and measurements. When the user
/// advances during a decode the foreground open can join the shared CAF cache without cancelling its producer.
nonisolated final class AudioPreload: Sendable {
    private final class ResultSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var audio: PreparedAudio?
        private var version: AudioFileVersion?
        private var gain: Float?

        func publish(_ audio: PreparedAudio, version: AudioFileVersion) {
            lock.withLock {
                self.audio = audio
                self.version = version
            }
        }

        func publish(_ gain: Float) { lock.withLock { self.gain = gain } }
        var readyGain: Float? { lock.withLock { gain } }
        var readyVersion: AudioFileVersion? { lock.withLock { version } }
        var wasConsumed: Bool { lock.withLock { version != nil && audio == nil } }

        func take(invalidating: Bool = false, matching format: AVAudioFormat? = nil) -> PreparedAudio? {
            lock.withLock {
                if let format, audio?.file.processingFormat != format { return nil }
                defer { audio = nil }
                if invalidating {
                    version = nil
                    gain = nil
                }
                return audio
            }
        }
    }

    let url: URL
    let task: Task<Void, Never>
    private let slot = ResultSlot()
    var readyGain: Float? { slot.readyGain }
    var version: AudioFileVersion? { slot.readyVersion }
    var wasConsumed: Bool { slot.wasConsumed }

    init(
        url: URL, normalize: Bool, limiter: FileSystemWorkLimiter? = nil,
        open: @escaping @Sendable (URL) throws -> ExtendedAudioCache.ReadableFile = {
            try ExtendedAudioSource.readableFile(for: $0, preloading: true)
        },
        gain: @escaping @Sendable (URL) async throws -> Float = {
            try await AudioLoudnessNormalizer.playbackGain(for: $0, preloading: true)
        }
    ) {
        self.url = url
        task = Task.detached(executorPreference: BlockingWorkExecutor.shared, priority: .utility) { [slot] in
            do {
                // A blocked provider keeps its slot until the actual I/O returns. Foreground
                // opens never use this limiter.
                try await limiter?.acquire()
                defer { limiter?.release() }
                try Task.checkCancellation()
                guard let version = AudioFileVersion(url) else { return }
                let audio = try await ExtendedAudioSource.withCancellableCacheWaits {
                    try PreparedAudio(url: url, readable: open(url))
                }
                guard !Task.isCancelled, version == AudioFileVersion(url) else { return }
                slot.publish(audio, version: version)
                guard normalize, !Task.isCancelled else { return }
                let value = try? await gain(url)
                guard !Task.isCancelled, version == AudioFileVersion(url) else {
                    _ = slot.take(invalidating: true)
                    return
                }
                if let value { slot.publish(value) }
            } catch {
                // Speculative failure is silent. Playback can still retry the open or gain independently.
            }
        }
    }

    deinit {
        task.cancel()
        // AVAudioFile close can involve filesystem work, even for a discarded queue entry.
        if let unused = slot.take() {
            DispatchQueue.global(qos: .utility).async { withExtendedLifetime(unused) {} }
        }
    }

    /// Called on a blocking worker. Never wait for an unfinished speculative open.
    func takeAudio(for url: URL) -> PreparedAudio? {
        guard self.url == url, validateVersion() else { return nil }
        return slot.take()
    }

    func validateVersion() -> Bool {
        guard let version else { return false }
        guard version == AudioFileVersion(url) else {
            task.cancel()
            _ = slot.take(invalidating: true)
            return false
        }
        return true
    }

    // Called on the control queue after worker validation. An incompatible file stays
    // available for the foreground load, which will check the version again.
    func takeValidatedAudio(matching format: AVAudioFormat) -> PreparedAudio? {
        slot.take(matching: format)
    }
}
