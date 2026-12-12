import AVFoundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct LibraryDeletionPersistenceTests {
    @Test func failedDeletionKeepsPlaylistAndPlayableFileAfterReopening() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let storage = try ArtworkStorageTestDirectory()
        defer { storage.remove() }
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory, removalJournal: fixture.journal,
            saveContext: { context in
                #expect(context.deletedModelsArray.contains { $0 is MediaItem })
                #expect(context.insertedModelsArray.contains { $0 is PendingMediaFileRemoval })
                throw CocoaError(.fileWriteOutOfSpace)
            }
        )
        let id = try autoreleasepool {
            let container = try storage.makeContainer()
            let context = container.mainContext
            let item = try insertTrack(in: context, fixture: fixture)
            let playlist = Playlist(name: "Playlist")
            context.insert(playlist)
            context.insert(PlaylistEntry(sortIndex: 0, playlist: playlist, item: item))
            try context.save()

            #expect(throws: CocoaError.self) { try service.delete(item, from: context) }
            #expect(try context.fetchCount(FetchDescriptor<PendingMediaFileRemoval>()) == 0)
            #expect(service.isLibraryItemLive(item, in: context))
            #expect(playlist.orderedItems.first === item)
            #expect(fixture.pendingRemovals().isEmpty)
            return item.id
        }

        let reopened = try storage.makeContainer()
        await fixture.service.resumePendingFileRemovals(in: reopened).value
        let playlists = try reopened.mainContext.fetch(FetchDescriptor<Playlist>())
        let track = try #require(playlists.first?.orderedItems.first)
        #expect(track.id == id)
        let url = try #require(fixture.service.resolvedURL(for: track))
        #expect(try AVAudioFile(forReading: url).length == 4_410)
    }

    @Test(arguments: [false, true])
    func onlyCommittedRemovalSurvivesInterruption(committed: Bool) async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let storage = try ArtworkStorageTestDirectory()
        defer { storage.remove() }
        let file = try autoreleasepool {
            let container = try storage.makeContainer()
            let context = container.mainContext
            context.autosaveEnabled = false
            let item = try insertTrack(in: context, fixture: fixture)
            try context.save()
            let url = fixture.mediaDirectory.appendingPathComponent(item.fileName)
            context.insert(PendingMediaFileRemoval(item: item, libraryID: fixture.service.libraryID))
            context.delete(item)
            if committed { try context.save() }
            return url
        }

        let reopened = try storage.makeContainer()
        let context = reopened.mainContext
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == (committed ? 0 : 1))
        #expect(try context.fetchCount(FetchDescriptor<PendingMediaFileRemoval>()) == (committed ? 1 : 0))
        #expect(FileManager.default.fileExists(atPath: file.path))
        await fixture.service.resumePendingFileRemovals(in: reopened).value
        #expect(FileManager.default.fileExists(atPath: file.path) == !committed)
        #expect(try ModelContext(reopened).fetchCount(FetchDescriptor<PendingMediaFileRemoval>()) == 0)
    }

    @Test(arguments: [false, true])
    func failedSavePreservesUnrelatedEditsAndAllowsRetry(failBeforeDeletion: Bool) async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "track.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let playlist = Playlist(name: "New playlist")
        let context = fixture.context
        context.insert(playlist)
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory, removalJournal: fixture.journal,
            saveContext: { context in
                if failBeforeDeletion || !context.deletedModelsArray.isEmpty {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                try context.save()
            }
        )
        #expect(throws: CocoaError.self) { try service.delete(item, from: context) }
        #expect(service.isLibraryItemLive(item, in: context))
        #expect(playlist.modelContext === context)
        #expect(context.hasChanges == failBeforeDeletion)
        try await fixture.service.delete(item, from: context)?.value
        let saved = ModelContext(fixture.container)
        #expect(try saved.fetch(FetchDescriptor<Playlist>()).first?.name == "New playlist")
        #expect(try saved.fetchCount(FetchDescriptor<MediaItem>()) == 0)
    }

    enum JournalFormat: CaseIterable { case managed, absolutePath, movedDirectory, differentID, resolvedName }

    @Test(arguments: JournalFormat.allCases)
    func uncommittedLegacyRemovalLeavesReferencedFileAndCachesIntact(_ format: JournalFormat) async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "track.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        let file = fixture.mediaDirectory.appendingPathComponent(item.fileName)
        let caches = try writeDerivedCacheEntries(for: file)
        defer { caches.forEach { try? FileManager.default.removeItem(at: $0) } }
        let location: PendingFileRemovalJournal.Location
        switch format {
        case .managed, .differentID:
            location = .managed(fileName: item.fileName, libraryID: fixture.service.libraryID)
        case .absolutePath:
            location = .legacyPath(file.path)
        case .movedDirectory:
            location = .legacyPath(fixture.directory.appendingPathComponent("OldMedia/\(item.fileName)").path)
        case .resolvedName:
            location = .managed(fileName: "old.wav", libraryID: fixture.service.libraryID)
        }
        fixture.journal.add(.init(
            id: format == .differentID || format == .resolvedName ? UUID() : item.id,
            bookmarkData: item.bookmarkData, location: location
        ))
        // The in-memory deletion has not been committed. Only the stored reference counts.
        fixture.context.autosaveEnabled = false
        fixture.context.delete(item)
        let relaunched = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory, resolveBookmark: { _, _ in file },
            removalJournal: fixture.journal
        )
        await relaunched.resumePendingFileRemovals(in: fixture.container).value
        #expect(try AVAudioFile(forReading: file).length == 4_410)
        #expect(caches.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(fixture.pendingRemovals().isEmpty)
        #expect(fixture.journal.legacyEntries(outside: fixture.mediaDirectory).isEmpty)
    }

    private func insertTrack(in context: ModelContext, fixture: BookmarkFixture) throws -> MediaItem {
        let source = try fixture.makeAudio(named: "track.wav", frameCount: 4_410)
        let id = UUID()
        let file = fixture.mediaDirectory.appendingPathComponent("\(id).wav")
        try FileManager.default.copyItem(at: source, to: file)
        let item = MediaItem(
            id: id, title: "Track", duration: 0.1, isVideo: false,
            bookmarkData: Data(), fileName: file.lastPathComponent
        )
        context.insert(item)
        return item
    }
}
