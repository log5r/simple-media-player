import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct LibraryImportBatchTests {
    enum Removal: CaseIterable { case delete, discardUnsaved }

    @Test(arguments: Removal.allCases)
    func queryMustContainLatestRegistrationAndCannotReuseBatchAfterRemoval(_ removal: Removal) async throws {
        let second = ImportRegistrationHold()
        let third = ImportRegistrationHold()
        let fourth = ImportRegistrationHold()
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder(), beforeImportRegistration: { url in
            if url.lastPathComponent == "second.wav" { await second.hold(url) }
            if url.lastPathComponent == "third.wav" { await third.hold(url) }
            if url.lastPathComponent == "fourth.wav" { await fourth.hold(url) }
        })
        defer { fixture.remove() }
        defer { second.release(); third.release(); fourth.release() }
        let sources = try [
            fixture.makeAudio(named: "first.wav"),
            fixture.makeAudio(named: "second.wav", amplitude: 0.2),
            fixture.makeAudio(named: "third.wav", amplitude: 0.3),
            fixture.makeAudio(named: "fourth.wav", amplitude: 0.4)
        ]
        let service = fixture.service
        let context = fixture.context
        let task = Task {
            defer { second.taskEnded(); third.taskEnded(); fourth.taskEnded() }
            return await service.importFiles(from: sources, into: context, existingItems: [])
        }
        try #require(await second.waitUntilHeld())
        let firstQuery = try fixture.items()
        try #require(firstQuery.count == 1)
        let batch = try #require(service.importBatch(for: firstQuery, in: context))
        #expect(service.importBatch(for: firstQuery, in: ModelContext(fixture.container)) == nil)

        second.release()
        try #require(await third.waitUntilHeld())
        let query = FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.addedAt)])
        let items = try context.fetch(query)
        try #require(items.count == 2 && items.first === firstQuery.first)
        #expect(service.importBatch(for: firstQuery, in: context) == nil)
        #expect(service.importBatch(for: items, in: context) == batch)

        // Remove the older item, so even the stale array still ends in the latest registration.
        let removed = try #require(items.first)
        let cleanup = try remove(removed, using: removal, fixture: fixture)
        #expect(service.importBatch(for: items, in: context) == nil)
        #expect(service.importBatch(for: Array(items.dropFirst()), in: context) == nil)
        third.release()
        try #require(await fourth.waitUntilHeld())
        let afterRemoval = try context.fetch(query)
        let nextBatch = try #require(service.importBatch(for: afterRemoval, in: context))
        #expect(nextBatch != batch)
        #expect(service.importBatch(for: items, in: context) == nil)
        fourth.release()
        let result = await task.value
        #expect(result.errors.isEmpty)
        let finalQuery = try context.fetch(query)
        #expect(service.importBatch(for: finalQuery, in: context) == nil)
        await cleanup?.value
    }

    @Test func failedDeletionDuringImportProtectsCheckpointedTrackWhenFinalSaveFails() async throws {
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder())
        defer { fixture.remove() }
        let second = ImportRegistrationHold()
        defer { second.release() }
        let context = fixture.context
        context.autosaveEnabled = false
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory, removalJournal: fixture.journal,
            saveContext: { context in
                // Only the checkpoint preceding the deletion succeeds.
                guard try fixture.savedItemCount() == 0 else { throw CocoaError(.fileWriteOutOfSpace) }
                try context.save()
            },
            beforeImportRegistration: { url in
                if url.lastPathComponent == "second.wav" { await second.hold(url) }
            }
        )
        let sources = try [
            fixture.makeAudio(named: "first.wav"),
            fixture.makeAudio(named: "second.wav", amplitude: 0.2)
        ]
        let task = Task {
            defer { second.taskEnded() }
            return await service.importFiles(from: sources, into: context, existingItems: [])
        }
        try #require(await second.waitUntilHeld())
        let first = try #require(fixture.items().first)
        let name = first.fileName
        let otherFiles = try fixture.managedFiles().filter { $0.lastPathComponent != name }
        try #require(otherFiles.count == 1)
        #expect(throws: CocoaError.self) { try service.delete(first, from: context) }
        #expect(try fixture.savedItemCount() == 1)
        second.release()
        let result = await task.value
        #expect(result.createdCount == 1)
        #expect(result.errors.count == 1)
        #expect(await waitUntilRemoved(otherFiles))
        #expect(try fixture.managedFiles().map(\.lastPathComponent) == [name])
        #expect(try fixture.items().map(\.fileName) == [name])
        let reloaded = try ModelContext(fixture.container).fetch(FetchDescriptor<MediaItem>())
        #expect(reloaded.map(\.fileName) == [name])
    }

    private func remove(
        _ item: MediaItem, using method: Removal, fixture: InspectionFixture
    ) throws -> Task<Void, Never>? {
        switch method {
        case .delete:
            return try fixture.service.delete(item, from: fixture.context)
        case .discardUnsaved:
            var summary = MediaImportSummary()
            fixture.service.discardUnsavedImports([item], from: fixture.context, summary: &summary)
            return nil
        }
    }
}
