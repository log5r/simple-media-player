import Foundation
import Testing
@testable import SimpleMediaPlayer

struct AudioSeek {
    let time: TimeInterval
    let autoPlay: Bool
    let loop: Range<TimeInterval>?
}

@MainActor
func waitForPlaybackToStart(_ player: PlayerViewModel) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !player.isPlaying, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
    }
    try #require(player.isPlaying, "Playback did not start before the deadline")
}

extension PlayerViewModel {
    /// Wait for the start attempt, including tests that expect resolution to fail.
    func playAndWait(item: MediaItem, in queue: [MediaItem]) async {
        play(item: item, in: queue)
        await pendingPlaybackStart?.value
    }
}

extension FakeMediaURLResolver {
    func preloadURL(for target: MediaFileTarget) async throws -> URL {
        try await playbackURL(for: target)
    }
}

extension FakeAudioEngine {
    func reserveNext(_ preload: AudioPreload, advance: @escaping GaplessAdvance) {}
    func cancelReservation() {}
}
