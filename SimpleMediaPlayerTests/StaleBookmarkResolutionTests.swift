import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct StaleBookmarkResolutionTests {
    @Test func playbackOpensTheManagedCopyAfterAContainerMove() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let audio = FakeAudioEngine()
        let player = PlayerViewModel(
            libraryService: movedLibrary(fixture), audioEngine: audio, videoService: FakeVideoService(),
            startsClock: false, musicAnalysis: MusicAnalysisController(analyze: { _ in throw CancellationError() })
        )
        defer { player.clearCurrentItem() }

        await player.playAndWait(item: item, in: [item])

        let url = try #require(audio.loadedURLs.first)
        #expect(url == fixture.mediaDirectory.appendingPathComponent(item.fileName))
        #expect(try AVAudioFile(forReading: url).length == 4_410)
    }

    @Test func editingUpdatesTheManagedCopy() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let managed = fixture.mediaDirectory.appendingPathComponent(item.fileName)
        let service = movedLibrary(fixture)
        #expect(try await service.canEditEmbeddedMetadata(for: item))
        var draft = try await service.editableMetadataDraft(for: item)
        draft.title = "Updated"
        try await service.updateEmbeddedMetadata(for: item, draft: draft, in: fixture.context)
        #expect(try AdditionalAudioMetadata.read(from: managed).values.title == draft.title)
    }

    @Test func exportCopiesTheManagedFile() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let managed = fixture.mediaDirectory.appendingPathComponent(item.fileName)
        let service = movedLibrary(fixture)
        let plan = try await service.makeExportPlan(for: [item])
        #expect(plan.files.first?.sourceURL == managed)
        let files = plan.resolvedFiles(nameOverrides: [item.id: "Exported"])
        let file = try #require(files.first)
        let output = fixture.directory.appendingPathComponent("Export")
        let result = await service.export(files: files, to: output)
        #expect(result.exportedCount == 1)
        #expect(result.errors.isEmpty)
        let exported = output.appendingPathComponent(file.albumName).appendingPathComponent("\(file.title).wav")
        #expect(try Data(contentsOf: exported) == Data(contentsOf: managed))
    }

    @Test(arguments: [false, true])
    func duplicateChecksFindTheManagedCopy(hasFingerprint: Bool) async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        if hasFingerprint { item.importFingerprint = try MediaImportFingerprint.read(from: source).value }

        let result = await movedLibrary(fixture).importFiles(from: [source], into: fixture.context, existingItems: [])

        #expect(result.errors.isEmpty)
        #expect(result.createdCount == 0)
        #expect(result.duplicateCount == 1)
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test func existingOrInaccessibleBookmarkKeepsPrecedence() throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let service = movedLibrary(fixture)
        let manager = FileManager.default
        let oldDirectory = fixture.directory.appendingPathComponent("OldContainer/Media", isDirectory: true)
        let oldFile = oldDirectory.appendingPathComponent(item.fileName, isDirectory: false)
        try manager.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        try manager.copyItem(at: source, to: oldFile)
        #expect(service.resolvedURL(for: item) == oldFile)

        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oldDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldDirectory.path) }
        var info = stat()
        try #require(lstat(oldFile.path, &info) != 0 && errno == EACCES)
        #expect(service.resolvedURL(for: item) == oldFile)
    }

    @Test func missingBookmarkCannotSelectAnotherItemOrFollowALinkIntoAnotherLibrary() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let service = movedLibrary(fixture)
        let oldFile = fixture.directory.appendingPathComponent("OldContainer/Media/\(item.fileName)")
        let otherItem = MediaItem(
            title: "Other", duration: 1, isVideo: false, bookmarkData: Data(), fileName: item.fileName
        )
        #expect(service.resolvedURL(for: otherItem) == oldFile)
        #expect(try await service.canEditEmbeddedMetadata(for: otherItem) == false)

        let manager = FileManager.default
        let managed = fixture.mediaDirectory.appendingPathComponent(item.fileName)
        let elsewhere = fixture.directory.appendingPathComponent("OtherLibrary/Media")
        let otherFile = elsewhere.appendingPathComponent(item.fileName)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try manager.moveItem(at: managed, to: otherFile)
        #expect(service.resolvedURL(for: item) == oldFile)
        try manager.createSymbolicLink(at: managed, withDestinationURL: otherFile)
        #expect(service.resolvedURL(for: item) == oldFile)
        #expect(try await service.canEditEmbeddedMetadata(for: item) == false)
    }

    private func movedLibrary(_ fixture: BookmarkFixture) -> LibraryService {
        let oldDirectory = fixture.directory.appendingPathComponent("OldContainer/Media", isDirectory: true)
        return LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory,
            resolveBookmark: { _, fallback in
                oldDirectory.appendingPathComponent(fallback.lastPathComponent, isDirectory: false)
            },
            removalJournal: fixture.journal
        )
    }
}
