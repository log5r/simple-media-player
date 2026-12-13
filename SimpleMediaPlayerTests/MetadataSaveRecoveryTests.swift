import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct MetadataSaveRecoveryTests {
    @Test func failedLyricsSaveRestoresPreviouslyEditedLyrics() async throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let url = fixture.source.url
        let original = try Data(contentsOf: url)
        var wroteLyrics = false
        let service = LibraryService(mediaDirectoryURL: fixture.source.directory, saveContext: { context in
            if fixture.first.lyricsRaw == nil {
                wroteLyrics = try ID3TagWriter.readEmbeddedTag(Data(contentsOf: url))?.lyrics == nil
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try context.save()
        })

        await #expect(throws: CocoaError.self) {
            try await service.saveLyrics("", for: fixture.first, embedInFile: true, in: fixture.context)
        }

        #expect(wroteLyrics)
        #expect(try Data(contentsOf: url) == original)
        #expect(fixture.first.lyricsRaw == "Saved lyrics")
        try fixture.context.save()
        let store = try TagSaveFixture.open(in: fixture.source.directory)
        defer { withExtendedLifetime(store) {} }
        let reopened = try store.mainContext.fetch(FetchDescriptor<MediaItem>())
        let saved = try #require(reopened.first { $0.id == fixture.first.id })
        #expect(saved.hasEditedLyrics && saved.lyricsEmbeddedInFile)
        #expect(saved.lyricsRaw == "Saved lyrics")
        #expect(try await service.editableMetadataDraft(for: saved).lyrics == "Saved lyrics")
    }

    @Test func laterBulkSuccessCannotCommitAFailedEdit() async throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let url = fixture.source.url
        let original = try Data(contentsOf: url)
        var failed = false
        let service = LibraryService(mediaDirectoryURL: fixture.source.directory, saveContext: { context in
            if !failed && fixture.first.title == "New" {
                failed = true
                #expect(try ID3TagWriter.readMetadata(from: url)?.title == "New")
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try context.save()
        })
        let result = await service.updateEmbeddedMetadata(
            for: [fixture.first, fixture.second],
            patch: MediaMetadataEditPatch(fields: [.title], draft: titleDraft("New")), in: fixture.context
        )

        #expect(result.updatedCount == 1)
        #expect(result.failures.map(\.fileName) == [fixture.first.fileName])
        #expect(result.unprocessedCount == 0)
        #expect(fixture.first.title == "Original")
        #expect(!fixture.first.hasEditedTextMetadata)
        #expect(try Data(contentsOf: url) == original)
        let store = try TagSaveFixture.open(in: fixture.source.directory)
        defer { withExtendedLifetime(store) {} }
        let reopened = try store.mainContext.fetch(FetchDescriptor<MediaItem>())
        #expect(reopened.count == 2)
        for item in reopened {
            let expected = item.id == fixture.first.id ? "Original" : "New"
            let file = fixture.source.directory.appendingPathComponent(item.fileName)
            #expect(try ID3TagWriter.readMetadata(from: file)?.title == expected)
            #expect(item.title == expected)
            #expect(try await service.editableMetadataDraft(for: item).title == expected)
        }
    }

    @Test(arguments: [false, true])
    func restartRestoresOnlyUncommittedWrites(committed: Bool) async throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let directory = fixture.source.directory
        let url = fixture.source.url
        let copy = try fixture.checkpoint()
        let replacement = String(repeating: "Replacement", count: 1_000)
        try ID3TagWriter.write(titleDraft(replacement), to: url)
        if committed {
            fixture.first.title = replacement
            fixture.first.pendingTagBackupID = nil
            try fixture.context.save()
        }

        let store = try TagSaveFixture.open(in: directory)
        try MetadataBackup.recover(in: directory, context: ModelContext(store))
        try MetadataBackup.recover(in: directory, context: ModelContext(store))

        let saved = try #require(store.mainContext.fetch(FetchDescriptor<MediaItem>()).first {
            $0.id == fixture.first.id
        })
        let expected = committed ? replacement : "Original"
        let service = LibraryService(mediaDirectoryURL: directory)
        #expect(saved.pendingTagBackupID == nil)
        #expect(saved.title == expected)
        #expect(try ID3TagWriter.readMetadata(from: url)?.title == expected)
        #expect(try await service.editableMetadataDraft(for: saved).title == expected)
        #expect(!FileManager.default.fileExists(atPath: copy.backup.path))
    }

    @Test func failedRestorePreventsAnotherEditUntilRecovery() async throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let directory = fixture.source.directory
        let url = fixture.source.url
        let service = LibraryService(mediaDirectoryURL: directory, saveContext: { context in
            if fixture.first.title == "New" {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try context.save()
        })
        await #expect(throws: MetadataRecoveryError.self) {
            try await service.updateEmbeddedMetadata(for: fixture.first, draft: titleDraft("New"), in: fixture.context)
        }
        #expect(fixture.first.pendingTagBackupID != nil)
        await #expect(throws: MetadataRecoveryError.self) {
            try await service.saveLyrics("Later", for: fixture.first, embedInFile: false, in: fixture.context)
        }
        try FileManager.default.removeItem(at: url)
        let store = try TagSaveFixture.open(in: directory)
        try MetadataBackup.recover(in: directory, context: ModelContext(store))
        #expect(try ID3TagWriter.readMetadata(from: url)?.title == "Original")
    }

    @Test func failedRecoveryKeepsTheBackupAndCanBeRetried() throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let directory = fixture.source.directory
        let copy = try fixture.checkpoint()
        let manager = FileManager.default
        try manager.removeItem(at: copy.original)
        try manager.createDirectory(at: copy.original, withIntermediateDirectories: false)
        let store = try TagSaveFixture.open(in: directory)
        #expect(throws: MetadataRecoveryError.self) {
            try MetadataBackup.recover(in: directory, context: ModelContext(store))
        }
        #expect(manager.fileExists(atPath: copy.backup.path))
        try manager.removeItem(at: copy.original)
        try MetadataBackup.recover(in: directory, context: ModelContext(store))
        #expect(try ID3TagWriter.readMetadata(from: copy.original)?.title == "Original")
        #expect(!manager.fileExists(atPath: copy.backup.path))
    }

    @Test(arguments: [true, false])
    func failedArtworkSaveRestoresRelationshipAndPreservesUnrelatedChanges(clear: Bool) async throws {
        let fixture = try TagSaveFixture()
        defer { fixture.source.remove() }
        let oldArtwork = try makeDraftArtwork()
        fixture.first.artworkData = oldArtwork
        try fixture.context.save()
        let oldID = try #require(fixture.first.artworkID)
        fixture.second.comment = "Keep this"
        let service = LibraryService(mediaDirectoryURL: fixture.source.directory, saveContext: { context in
            if fixture.first.artworkID != oldID { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        })
        var draft = MediaMetadataEditDraft(item: fixture.first)
        draft.editsArtwork = true
        draft.artworkData = clear ? nil : oldArtwork
        draft.editsTextMetadata = false
        await #expect(throws: CocoaError.self) {
            try await service.updateEmbeddedMetadata(for: fixture.first, draft: draft, in: fixture.context)
        }
        try fixture.context.save()
        #expect(fixture.first.artworkID == oldID)
        #expect(fixture.first.artworkData == oldArtwork)
        let context = ModelContext(fixture.container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.first { $0.id == fixture.second.id }?.comment == "Keep this")
        #expect(items.first { $0.id == fixture.first.id }?.artworkID == oldID)
        #expect(try context.fetchCount(FetchDescriptor<MediaArtwork>()) == 1)
    }
}

@MainActor
private struct TagSaveFixture {
    let source: InPlaceFixture
    let container: ModelContainer
    let first: MediaItem
    let second: MediaItem
    var context: ModelContext { container.mainContext }

    init() throws {
        source = try InPlaceTestFormat.mp3.preparedFixture()
        var original = titleDraft("Original")
        original.editsLyrics = true
        original.lyrics = "Saved lyrics"
        try ID3TagWriter.write(original, to: source.url)
        let other = source.directory.appendingPathComponent("other.mp3")
        try FileManager.default.copyItem(at: source.url, to: other)
        container = try Self.open(in: source.directory)
        func makeItem(_ url: URL) -> MediaItem {
            let item = MediaItem(
                title: "Original", duration: 1, isVideo: false, bookmarkData: Data(), fileName: url.lastPathComponent
            )
            item.setEditedLyrics(original.lyrics, embeddedInFile: true)
            return item
        }
        first = makeItem(source.url)
        second = makeItem(other)
        context.insert(first)
        context.insert(second)
        try context.save()
    }

    func checkpoint() throws -> MetadataBackup {
        let copy = MetadataBackup(original: source.url)
        try copy.prepare(in: source.directory, fileName: first.fileName, stop: FileWorkStopSignal())
        first.pendingTagBackupID = copy.id
        try context.save()
        return copy
    }

    static func open(in directory: URL) throws -> ModelContainer {
        let schema = LibrarySchema.make()
        let config = ModelConfiguration(
            schema: schema, url: directory.appendingPathComponent("library.store"), cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }
}
