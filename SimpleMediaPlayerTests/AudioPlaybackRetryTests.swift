import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import SimpleMediaPlayer

@MainActor
@Suite(.serialized)
struct AudioPlaybackRetryTests {
    enum Failure: CaseIterable { case openFile, startPlayer }

    @Test func cancelledPreparationKeepsTheLatestSeekForRetryWithoutAnAlert() async {
        let url = URL(fileURLWithPath: "/tmp/cancelled.wav")
        let item = MediaItem(title: "Retry", duration: 30, isVideo: false, bookmarkData: Data(), fileName: "retry")
        let fixture = makePlayerFixture(urlsByID: [item.id: url])
        let player = fixture.player
        await player.playAndWait(item: item, in: [item])
        fixture.audio.onError?(.preparation(nil))
        #expect(player.errorMessage == nil)
        #expect(player.canResume)
        player.seek(to: 8)
        player.seek(to: 12)
        player.synchronizePlaybackClock()
        #expect(fixture.audio.seekRequests.isEmpty)
        player.resume()
        await player.pendingPlaybackStart?.value
        #expect(fixture.audio.loadedURLs == [url, url])
        #expect(fixture.audio.seekRequests.map(\.time) == [12])
        #expect(fixture.audio.seekRequests.last?.autoPlay == false)
        #expect(player.isPlaying && fixture.audio.playCallCount == 2)
    }

    @Test(arguments: Failure.allCases)
    func playButtonRetriesTheSameTrackAndReopensOnlyAfterLoadFailure(_ failure: Failure) async throws {
        let source = try PitchProcessingSource(
            sampleRate: 48_000, channelCount: 1, samples: [Float](repeating: 0, count: 144_000)
        )
        defer { source.remove() }
        let item = MediaItem(
            title: "Retry", duration: 3, isVideo: false, bookmarkData: Data(), fileName: source.url.lastPathComponent
        )
        let probe = RetryProbe(failFirstOpen: failure == .openFile)
        let analyzer = SpectrumAnalyzer()
        let engine = AudioEngineService(
            analyzer: analyzer, openReadableFile: probe.open, waitForFadeStep: { _ in }, preparePlayer: probe.prepare
        )
        let player = PlayerViewModel(
            libraryService: FakeMediaURLResolver(urlsByID: [item.id: source.url]),
            analyzer: analyzer, audioEngine: engine, videoService: FakeVideoService(), startsClock: false,
            volumeNormalizationEnabled: false, musicAnalysis: MusicAnalysisController(analyze: { _ in
                throw CancellationError()
            })
        )
        defer { player.clearCurrentItem() }
        player.play(item: item, in: [item])
        try await waitUntil { player.errorMessage != nil }
        #expect(!player.isPlaying)
        #expect(player.currentItem?.id == item.id)
        #expect(engine.currentTime == 0)
        #expect(engine.duration == (failure == .openFile ? 0 : item.duration))
        #expect(probe.openedURLs == [source.url])

        player.errorMessage = nil
        player.togglePlayPause()
        try await waitUntil { engine.currentTime > 0.05 }
        player.synchronizePlaybackClock()
        #expect(player.currentTime > 0)
        #expect(player.isPlaying)
        #expect(player.currentItem?.id == item.id)
        #expect(player.errorMessage == nil)
        #expect(probe.openedURLs == (failure == .openFile ? [source.url, source.url] : [source.url]))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}

nonisolated private final class RetryProbe: Sendable {
    private let opened = Mutex([URL]())
    private let failFirstOpen: Bool
    private let failNextStart: Mutex<Bool>

    init(failFirstOpen: Bool) {
        self.failFirstOpen = failFirstOpen
        failNextStart = Mutex(!failFirstOpen)
    }

    var openedURLs: [URL] { opened.withLock { $0 } }

    func open(_ url: URL) throws -> ExtendedAudioCache.ReadableFile {
        let first = opened.withLock { urls in
            urls.append(url)
            return urls.count == 1
        }
        if first && failFirstOpen { throw CocoaError(.fileReadUnknown) }
        return ExtendedAudioCache.ReadableFile(url: url)
    }

    func prepare(_ player: AVAudioPlayerNode, frames: AVAudioFrameCount) {
        player.prepare(withFrameCount: frames)
        // Stopping the engine after scheduling makes only the first playAudio() throw.
        let shouldFail = failNextStart.withLock { armed in
            defer { armed = false }
            return armed
        }
        if shouldFail { player.engine?.stop() }
    }
}
