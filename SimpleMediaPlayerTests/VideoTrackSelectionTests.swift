import AVFoundation
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct VideoTrackSelectionTests {
    @Test func languageAndSubtitleChoicesReflectTheCurrentItem() async throws {
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer())
        defer { service.close() }
        await service.load(url: try movie())
        let item = try #require(service.player.currentItem)
        let controller: any VideoPlaybackControlling = service
        let tracks = try #require(controller.trackSelection)
        try await waitUntil {
            tracks.audio != nil && tracks.subtitles != nil && item.status == .readyToPlay
        }
        let audio = try #require(tracks.audio)
        let subtitles = try #require(tracks.subtitles)
        #expect(!audio.canDisable && subtitles.canDisable)
        #expect(audio.options.count == 2)
        #expect(audio.options.map { $0.displayName(with: Locale(identifier: "en")) } == ["English", "Japanese"])
        #expect(audio.options.map { $0.displayName(with: Locale(identifier: "ja")) } == ["英語", "日本語"])
        #expect(audio.selected == item.currentMediaSelection.selectedMediaOption(in: audio.group))
        tracks.select(nil, in: audio)
        #expect(tracks.audio?.selected == audio.selected)

        // AVFoundation may also offer forced subtitles and on-device translations.
        for language in ["en", "ja"] {
            let option = try #require(subtitles.options.first {
                $0.locale?.language.languageCode?.identifier == language
                    && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                    && !$0.hasMediaCharacteristic(.machineGenerated)
            })
            tracks.select(option, in: subtitles)
            #expect(tracks.subtitles?.selected == option)
            #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles.group) == option)
        }
        tracks.select(nil, in: subtitles)
        #expect(tracks.subtitles?.selected == nil)
        #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles.group) == nil)

        // Changes originating outside this menu must update both presentations.
        let alternate = try #require(audio.options.first { $0 != audio.selected })
        item.select(alternate, in: audio.group)
        try await waitUntil { tracks.audio?.selected == alternate }

        await service.load(url: try movie())
        let previous = try #require(audio.selected)
        tracks.select(previous, in: audio)
        #expect(item.currentMediaSelection.selectedMediaOption(in: audio.group) == alternate)
        #expect(tracks.audio == nil && tracks.subtitles == nil)
    }

    @Test func postEqualizerSpectrumFollowsTheSelectedAudioDuringPlaybackAndPause() async throws {
        let analyzer = SpectrumAnalyzer()
        var frames: [AudioFrameData] = []
        analyzer.onFrame = { frames.append($0) }
        let service = VideoPlayerService(analyzer: analyzer)
        defer { service.close() }
        service.setVolume(0)
        await service.load(url: try movie())
        let tracks = try #require(service.trackSelection)
        try await waitUntil { tracks.audio != nil && service.player.currentItem?.status == .readyToPlay }
        let audio = try #require(tracks.audio)
        let low = try #require(audio.options.first { $0.locale?.language.languageCode == "en" })
        let high = try #require(audio.options.first { $0.locale?.language.languageCode == "ja" })
        tracks.select(low, in: audio)
        analyzer.setPlaybackActive(true, currentTime: 0)
        service.play()
        try await waitUntil { service.currentTime > 0.1 && frames.last?.hasTone(low: true) == true }

        let before = service.currentTime
        frames.removeAll()
        tracks.select(high, in: audio)
        #expect(service.currentTime >= before - 0.05)
        // Ignore priming after a language change. The steady-state -21 dBFS tone
        // has a normalized level of 0.65, falling to 0.45 with -12 dB preamp.
        try await waitUntil {
            service.currentTime > before && frames.contains { $0.hasTone(low: false) && $0.rmsL > 0.59 }
        }
        frames.removeAll()
        service.setEqualizer(EqualizerSettings(
            isEnabled: true, preampDecibels: -12, bandGains: Array(repeating: 0, count: EqualizerSettings.bandCount)
        ))
        try await waitUntil { frames.contains { $0.hasTone(low: false) && (0.40...0.50).contains($0.rmsL) } }

        service.pause()
        let pausedAt = service.currentTime
        frames.removeAll()
        tracks.select(low, in: audio)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.player.rate == 0)
        #expect(abs(service.currentTime - pausedAt) < 0.05)
        #expect(frames.isEmpty)
        service.play()
        try await waitUntil { frames.contains { $0.hasTone(low: true) && (0.40...0.50).contains($0.rmsL) } }
    }

    @Test(arguments: [true, false])
    func lateGroupsCannotRestoreOldChoicesOrAudioProcessing(replace: Bool) async throws {
        var waiting: CheckedContinuation<Void, Never>?
        var returned = false
        let service = VideoPlayerService(analyzer: SpectrumAnalyzer(), trackLoader: { asset in
            let groups = await VideoTrackSelection.loadGroups(for: asset)
            if groups.audio != nil {
                await withCheckedContinuation { waiting = $0 }
                returned = true
            }
            return groups
        })
        defer {
            waiting?.resume()
            service.close()
        }
        service.setVolume(0)
        await service.load(url: try movie())
        let old = try #require(service.trackSelection)
        service.play()
        try await waitUntil { waiting != nil && service.currentTime > 0 }
        if replace {
            await service.load(url: try movie("fragmented-video"))
        } else {
            service.close()
        }
        waiting?.resume()
        waiting = nil
        try await waitUntil { returned }
        #expect(old.audio == nil && old.subtitles == nil)
        #expect(service.trackSelection?.audio == nil && service.trackSelection?.subtitles == nil)
        #expect(service.player.currentItem?.audioMix == nil)
    }

    @Test func singleAudioAndNoSubtitlesHaveNoChoices() async throws {
        let asset = AVURLAsset(url: try movie("untagged-aac", extension: "m4a"))
        let item = AVPlayerItem(asset: asset)
        let groups = await VideoTrackSelection.loadGroups(for: asset)
        #expect(VideoTrackSelection.Choices(item: item, group: groups.audio, subtitles: false) == nil)
        #expect(VideoTrackSelection.Choices(item: item, group: groups.subtitles, subtitles: true) == nil)
    }

    private func movie(_ name: String = "language-options", extension fileExtension: String = "mp4") throws -> URL {
        try #require(Bundle.allBundles.compactMap { $0.url(forResource: name, withExtension: fileExtension) }.first)
    }

    private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }
}

private extension AudioFrameData {
    // The fixture contains 300 Hz (English) and 3 kHz (Japanese).
    func hasTone(low: Bool) -> Bool {
        guard isPlaying, !isSilent, let peak = bandsL.max(), let index = bandsL.firstIndex(of: peak) else {
            return false
        }
        return low ? (5...7).contains(index) : (10...13).contains(index)
    }
}
