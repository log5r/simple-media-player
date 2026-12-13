import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct MetadataBookmarkTests {
    enum Operation: CaseIterable { case draft, saveLyrics, transform }

    @Test(arguments: Operation.allCases, [false, true])
    func cancelledOrReplacedSourcesNeverReachTheFileOperation(
        _ operation: Operation, cancel: Bool
    ) async throws {
        let recorder = BookmarkResolutionRecorder(blocking: { $0 == 1 })
        let fixture = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); fixture.remove() }
        let item = try fixture.insertItem(copying: fixture.makeAudio(named: "source.wav", frameCount: 441))
        let renderer = ControlledExportRenderer(behavior: .finishImmediately)
        let exporter = TransformedTrackExporter(renderer: renderer, temporaryDirectory: fixture.directory)
        let service = fixture.service
        let task = Task { @MainActor in
            switch operation {
            case .draft:
                _ = try await service.editableMetadataDraft(for: item)
            case .saveLyrics:
                try await service.saveLyrics("Edited", for: item, embedInFile: true, in: fixture.context)
            case .transform:
                _ = try await exporter.export(
                    item: item, title: "Copy", format: .wav, pitchSemitones: 0, rate: 1,
                    libraryService: service, context: fixture.context
                )
            }
        }
        try await recorder.waitForCalls(1)
        #expect(recorder.mainThreadCount == 0)
        #expect(recorder.blockedCallCount == 1)
        #expect(exporter.isExporting == (operation == .transform))
        if cancel {
            task.cancel()
        } else {
            item.fileName = "replacement.wav"
            recorder.release()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        if cancel { #expect(recorder.blockedCallCount == 1) }
        #expect(!renderer.started && !exporter.isExporting)
        #expect(exporter.errorMessage == nil)
        #expect(item.lyricsRaw == nil)
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test func newerLyricsRequestWinsEvenWhenTheOlderBookmarkReturnsLast() async throws {
        let recorder = BookmarkResolutionRecorder(blocking: { $0 == 1 })
        let fixture = try BookmarkFixture(recorder: recorder)
        defer { recorder.release(); fixture.remove() }
        let item = try fixture.insertItem(copying: fixture.makeAudio(named: "source.wav", frameCount: 441))
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory,
            lyricsReader: EmbeddedLyricsReader(readAsset: { _ in "Latest" }), resolveBookmark: recorder.resolve
        )
        let first = Task { await service.refreshMissingLyrics(for: item, in: fixture.context) }
        try await recorder.waitForCalls(1)
        await service.refreshMissingLyrics(for: item, in: fixture.context)
        #expect(recorder.mainThreadCount == 0)
        #expect(recorder.blockedCallCount == 1)
        #expect(item.lyricsRaw == "Latest")
        recorder.release()
        await first.value
        #expect(item.lyricsRaw == "Latest")
    }
}
