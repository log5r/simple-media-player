import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct InterruptedManagedCopyTests {
    /// Snapshot the whole directory while the real operation is held. Only the original directory
    /// has a live writer. The snapshot models the files left behind by process termination.
    @Test(arguments: [true, false])
    func interruptedImportRemovesOnlyTheUnregisteredCopy(duringCopy: Bool) async throws {
        let hold = ImportWorkerHold()
        let fixture = try InspectionFixture(
            recorder: ImportOperationRecorder(),
            beforeBookmark: { _ in if !duringCopy { hold.hold() } },
            copyFile: { source, destination, _ in
                let data = try Data(contentsOf: source)
                try data.prefix(32).write(to: destination)
                if duringCopy { hold.hold() }
                try data.write(to: destination)
            }
        )
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav")
        let task = Task {
            defer { hold.taskEnded() }
            return await fixture.service.importFiles(from: [source], into: fixture.context, existingItems: [])
        }
        defer { hold.release() }
        try #require(await hold.waitUntilHeld())
        let snapshot = fixture.directory.appendingPathComponent("Snapshot")
        try FileManager.default.copyItem(at: fixture.mediaDirectory, to: snapshot)
        let copy = try #require(try visibleFiles(in: snapshot).first)
        let expected = try Data(contentsOf: source)
        #expect(try Data(contentsOf: copy) == (duringCopy ? expected.prefix(32) : expected))
        let unrelated = snapshot.appendingPathComponent("\(UUID().uuidString).wav")
        try expected.write(to: unrelated)
        let caches = try writeDerivedCacheEntries(for: copy) + [writeDecodedCache(for: copy)]
        defer { caches.forEach { try? FileManager.default.removeItem(at: $0) } }
        let relaunched = LibraryService(mediaDirectoryURL: snapshot, libraryID: fixture.libraryID)
        await relaunched.resumePendingFileRemovals(in: fixture.container).value
        #expect(try FileManager.default.contentsOfDirectory(atPath: snapshot.path) == [unrelated.lastPathComponent])
        #expect(await waitUntilRemoved(caches))

        await fixture.service.resumePendingFileRemovals(in: fixture.container).value
        #expect(try visibleFiles(in: fixture.mediaDirectory).count == 1)
        hold.release()
        #expect(await task.value.createdCount == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.mediaDirectory.path).count == 1)
        #expect(try Data(contentsOf: source) == expected)
    }

    @Test func reopeningAPartlyCommittedBatchKeepsSavedItemsAndRetriesFailedRemoval() async throws {
        let storage = try ArtworkStorageTestDirectory()
        defer { storage.remove() }
        let directory = storage.url.appendingPathComponent("Media")
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let service = LibraryService(mediaDirectoryURL: directory)
        let names = try autoreleasepool {
            let container = try storage.makeContainer()
            let context = container.mainContext
            context.autosaveEnabled = false
            let copies = ManagedCopyJournal()
            var names: [String] = []
            for index in 0..<3 {
                let id = UUID()
                let name = "\(id.uuidString).wav"
                names.append(name)
                let url = directory.appendingPathComponent(name)
                try copies.record(url, id: id, libraryID: service.libraryID)
                try Data([UInt8(index)]).write(to: url)
                // Protect either a matching ID or a matching name, even if the other has changed.
                context.insert(MediaItem(
                    id: index == 1 ? UUID() : id, title: "Track", duration: 1, isVideo: false,
                    bookmarkData: Data(), fileName: index == 0 ? "renamed.wav" : name
                ))
                if index == 1 { try context.save() }
            }
            return names
        }
        let reopened = try storage.makeContainer()
        #expect(try reopened.mainContext.fetchCount(FetchDescriptor<MediaItem>()) == 2)
        let other = LibraryService(mediaDirectoryURL: directory, libraryID: "other")
        await other.resumePendingFileRemovals(in: reopened).value
        #expect(try visibleFiles(in: directory).count == 3)

        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        await service.resumePendingFileRemovals(in: reopened).value
        #expect(try visibleFiles(in: directory).count == 3)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        await service.resumePendingFileRemovals(in: reopened).value
        #expect(try Set(manager.contentsOfDirectory(atPath: directory.path)) == Set(names.prefix(2)))
    }

    @Test func transformedCopyBeforeRegistrationIsRecoveredWithoutRemovingTheSource() async throws {
        let hold = ImportWorkerHold()
        let fixture = try TransformedExportFixture(importFileOperations: ImportFileOperations(makeBookmark: { url in
            hold.hold()
            return try ImportFileOperations.managedFileBookmark(for: url)
        }))
        defer { fixture.remove() }
        let task = Task {
            defer { hold.taskEnded() }
            let copy = try await fixture.service.registerTransformedCopy(
                of: fixture.source, renderedFileURL: fixture.sourceURL, title: "Copy", duration: 1, in: fixture.context
            )
            return copy.fileName
        }
        defer { hold.release() }
        try #require(await hold.waitUntilHeld())
        let snapshot = fixture.directory.appendingPathComponent("Snapshot")
        try FileManager.default.copyItem(at: fixture.mediaDirectory, to: snapshot)
        #expect(try visibleFiles(in: snapshot).count == 2)
        let committed = fixture.directory.appendingPathComponent("Committed")
        try FileManager.default.copyItem(at: snapshot, to: committed)
        let relaunched = LibraryService(mediaDirectoryURL: snapshot, libraryID: fixture.service.libraryID)
        await relaunched.resumePendingFileRemovals(in: fixture.container).value
        #expect(try FileManager.default.contentsOfDirectory(atPath: snapshot.path) == [fixture.source.fileName])
        hold.release()
        let fileName = try await task.value
        let copy = fixture.mediaDirectory.appendingPathComponent(fileName)
        #expect(try Data(contentsOf: copy) == fixture.originalData)

        // The same files, but the app exited after saving the item and before removing its journal.
        let afterSave = LibraryService(mediaDirectoryURL: committed, libraryID: fixture.service.libraryID)
        await afterSave.resumePendingFileRemovals(in: fixture.container).value
        let names = try FileManager.default.contentsOfDirectory(atPath: committed.path)
        #expect(Set(names) == [fixture.source.fileName, fileName])
        #expect(try Data(contentsOf: committed.appendingPathComponent(fileName)) == fixture.originalData)
    }

    @Test func aChangedDestinationCannotRedirectRecoveryOrCauseRecursiveRemoval() async throws {
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder())
        defer { fixture.remove() }
        let manager = FileManager.default
        let directory = fixture.mediaDirectory
        let source = try fixture.makeAudio(named: "original.wav")
        let data = try Data(contentsOf: source)
        let linkID = UUID()
        let folderID = UUID()
        let link = fixture.service.mediaDirectoryURL(for: source, id: linkID)
        let folder = fixture.service.mediaDirectoryURL(for: source, id: folderID)
        let copies = ManagedCopyJournal()
        try copies.record(link, id: linkID, libraryID: fixture.libraryID)
        try copies.record(folder, id: folderID, libraryID: fixture.libraryID)
        copies.keepForRetry()
        copies.finish()
        try manager.createSymbolicLink(at: link, withDestinationURL: source)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let other = folder.appendingPathComponent("keep.wav")
        try data.write(to: other)

        await fixture.service.resumePendingFileRemovals(in: fixture.container).value
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == source.path)
        #expect(try Data(contentsOf: source) == data)
        #expect(try Data(contentsOf: other) == data)
        #expect(try visibleFiles(in: directory).count == 2)
    }

    private func visibleFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
    }
}
