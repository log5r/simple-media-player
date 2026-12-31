import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct LyricsPlaybackTests {
    @Test(arguments: [
        "-1:03", "00:-2", "00:60", "01:01.bad", "01:.", "01:", ":02", "00:01.", "00:1e1",
        "00:1.2.3", "00:01:02", "00:nan", "999999999999999999999:01"
    ])
    func malformedTimesRemainPlainText(_ tag: String) {
        let raw = "[\(tag)]untimed"
        let parsed = LyricsParser.parse(raw)
        #expect(!parsed.hasTimeTags)
        #expect(parsed.lines.first?.text == raw)
        #expect(parsed.lines.first?.seekTime(in: 300) == nil)
    }

    @Test func repeatedTimestampsShareTheirDestinationAndOnlyInRangeTimesAreSeekable() {
        let parsed = LyricsParser.parse("""
        [00:00.00]first
        [00:04.125][00:08.5]repeat
        [00:04.125]translation
        [00:20]end
        [00:21.00]after end
        plain text
        """)
        #expect(parsed.lines.map { $0.seekTime(in: 20) } == [0, 4.125, 4.125, 8.5, nil, nil, nil])
        #expect(parsed.activeLineIndex(at: 4.125) == 2)
        #expect(parsed.lines.first?.seekTime(in: 0) == nil)
        #expect(parsed.lines.first?.seekTime(in: .infinity) == nil)
        #expect(parsed.lines.first?.seekTime(in: .nan) == nil)
    }

    @Test func seekingLyricsUsesTransportWithoutChangingPlaybackState() async {
        let song = makeItem()
        let fixture = makePlayerFixture(urlsByID: [song.id: url])
        let player = fixture.player
        await player.playAndWait(item: song, in: [song])
        let source = LyricsSource(item: song, generation: player.playbackGeneration)
        let lines = LyricsParser.parse(source.raw).lines

        source.seek(to: lines[1], in: player)
        #expect(player.currentTime == 10.25)
        #expect(player.isPlaying)
        #expect(fixture.audio.seekRequests.last?.autoPlay == true)
        player.pause()
        source.seek(to: lines[0], in: player)
        #expect(player.isPaused)
        #expect(fixture.audio.seekRequests.last?.autoPlay == false)
        player.duration = 9
        source.seek(to: lines[1], in: player)
        #expect(player.currentTime == 2)
        #expect(fixture.audio.seekRequests.map(\.time) == [10.25, 2])
    }

    @Test func preparationRetainsOnlyTheLastValidLineEvenWhenPaused() async {
        let song = makeItem()
        let fixture = makePlayerFixture(urlsByID: [song.id: url])
        let player = fixture.player
        player.play(item: song, in: [song])
        let source = LyricsSource(item: song, generation: player.playbackGeneration)
        let lines = LyricsParser.parse(source.raw).lines
        source.seek(to: lines[0], in: player)
        player.pause()
        source.seek(to: lines[1], in: player)
        source.seek(to: lines[2], in: player)
        source.seek(to: lines[3], in: player)
        #expect(fixture.audio.seekRequests.isEmpty)
        await player.pendingMediaLoad?.value

        #expect(fixture.audio.seekRequests.map(\.time) == [10.25])
        #expect(fixture.audio.seekRequests.last?.autoPlay == false)
        #expect(player.isPaused)
        #expect(fixture.audio.playCallCount == 0)
    }

    @Test func editsSwitchesAndReloadsInvalidateRenderedLyrics() async throws {
        let song = makeItem()
        let next = makeItem()
        let fixture = makePlayerFixture(urlsByID: [song.id: url, next.id: url])
        let player = fixture.player
        await player.playAndWait(item: song, in: [song, next])
        let source = LyricsSource(item: song, generation: player.playbackGeneration)
        let line = try #require(LyricsParser.parse(source.raw).lines.first)
        song.lyricsRaw = "[00:06]new line"
        source.seek(to: line, in: player)
        #expect(fixture.audio.seekRequests.isEmpty)
        song.lyricsRaw = source.raw

        player.play(item: next, in: [song, next])
        source.seek(to: line, in: player)
        await player.pendingPlaybackStart?.value
        #expect(player.currentTime == 0)
        await player.playAndWait(item: song, in: [song, next])
        source.seek(to: line, in: player)
        #expect(player.currentTime == 0)
        #expect(fixture.audio.seekRequests.isEmpty)
    }

    @Test func videoHasNoLyricsOrLineActions() async throws {
        let movie = makeItem()
        movie.isVideo = true
        let fixture = makePlayerFixture(urlsByID: [movie.id: url])
        await fixture.player.playAndWait(item: movie, in: [movie])
        let source = LyricsSource(item: movie, generation: fixture.player.playbackGeneration)
        #expect(source.raw == nil)
        let line = try #require(LyricsParser.parse(movie.lyricsRaw).lines.first)
        source.seek(to: line, in: fixture.player)
        #expect(fixture.video.seekTimes.isEmpty)
    }

    private var url: URL { URL(fileURLWithPath: "/tmp/lyrics.wav") }

    private func makeItem() -> MediaItem {
        MediaItem(
            title: "Timed", duration: 20, isVideo: false,
            lyricsRaw: "[00:02]first\n[00:10.25]second\n[00:30]outside\nplain",
            bookmarkData: Data([1]), fileName: "lyrics.wav"
        )
    }
}
