import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct LibraryPreparationTests {
    @Test func retryOpensOriginalStoreAndMigratesLegacyArtwork() async throws {
        try await withTemporaryArtworkStorage { directory in
            let bytes = Data([4, 5, 6])
            let trackID = try autoreleasepool {
                let container = try directory.makeContainer()
                let track = MediaItem(
                    title: "Track", duration: 1, isVideo: false, bookmarkData: Data(), fileName: "track.mp3"
                )
                track.legacyArtworkData = bytes
                container.mainContext.insert(track)
                try container.mainContext.save()
                return track.id
            }
            var attempts = 0
            var resumed: [ModelContainer] = []
            let preparation = LibraryPreparation(open: {
                attempts += 1
                if attempts == 1 { throw CocoaError(.fileReadNoPermission) }
                return try directory.makeContainer()
            }, resumeFileRemovals: { resumed.append($0) })

            await preparation.prepare()
            #expect(preparation.readyContainer == nil)
            #expect(preparation.errorMessage != nil)
            #expect(resumed.isEmpty)

            await preparation.prepare(retry: true)
            let container = try #require(preparation.readyContainer)
            #expect(preparation.errorMessage == nil)
            #expect(attempts == 2)
            #expect(resumed.count == 1 && resumed.first === container)
            let context = ModelContext(container)
            let tracks = try context.fetch(FetchDescriptor<MediaItem>())
            #expect(tracks.map(\.id) == [trackID])
            let track = try #require(tracks.first)
            #expect(track.legacyArtworkData == nil)
            #expect(track.artworkData == bytes)
            #expect(try context.fetchCount(FetchDescriptor<MediaArtwork>()) == 1)
        }
    }

    @Test func repeatedOpenFailuresRequireExplicitRetryAndKeepLibraryUnavailable() async {
        var attempts = 0
        let preparation = LibraryPreparation(open: {
            attempts += 1
            throw CocoaError(.fileReadCorruptFile)
        }, migrate: { _ in
            Issue.record("Migration requires an open store")
        }, resumeFileRemovals: { _ in
            Issue.record("File removal requires a prepared library")
        })

        for attempt in 1...2 {
            await preparation.prepare(retry: attempt > 1)
            await preparation.prepare()
            #expect(attempts == attempt)
            #expect(preparation.readyContainer == nil)
            #expect(preparation.errorMessage?.isEmpty == false)
        }
    }

    @Test func migrationRetryUsesTheAlreadyOpenStore() async throws {
        try await withTemporaryArtworkStorage { directory in
            let container = try directory.makeContainer()
            var opens = 0
            var migrations = 0
            var removals = 0
            let preparation = LibraryPreparation(open: {
                opens += 1
                return container
            }, migrate: { store in
                #expect(store === container)
                migrations += 1
                if migrations == 1 { throw CocoaError(.fileWriteOutOfSpace) }
            }, resumeFileRemovals: { _ in removals += 1 })

            await preparation.prepare()
            #expect(preparation.readyContainer == nil)
            #expect(preparation.errorMessage != nil)
            #expect(removals == 0)

            await preparation.prepare(retry: true)
            #expect(preparation.readyContainer === container)
            #expect(preparation.errorMessage == nil)
            #expect(opens == 1)
            #expect(migrations == 2)
            #expect(removals == 1)
        }
    }

    @Test func concurrentWindowsSharePreparationAndResumeRemovalsOnce() async throws {
        try await withTemporaryArtworkStorage { directory in
            let gate = ImportRegistrationGate()
            defer { gate.release() }
            var migrations = 0
            var removals = 0
            let preparation = LibraryPreparation(open: {
                await gate.hold(directory.url)
                try Task.checkCancellation()
                return try directory.makeContainer()
            }, migrate: { _ in migrations += 1 }, resumeFileRemovals: { _ in removals += 1 })

            let first = Task { await preparation.prepare() }
            try await gate.waitUntilBlocked()
            #expect(preparation.readyContainer == nil)
            #expect(removals == 0)
            // Close the first window while the second waits for the shared store.
            Task {
                first.cancel()
                gate.release()
            }
            await preparation.prepare()
            await first.value
            await preparation.prepare()
            #expect(preparation.readyContainer != nil)
            #expect(gate.sourceURLs.count == 1)
            #expect(migrations == 1)
            #expect(removals == 1)
        }
    }

    @Test func inMemoryLibraryNeverResumesFileRemovals() async throws {
        let schema = LibrarySchema.make()
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let preparation = LibraryPreparation(open: { container }, resumeFileRemovals: { _ in
            Issue.record("An in-memory library cannot establish that a file is unreferenced")
        })

        await preparation.prepare()
        #expect(preparation.readyContainer === container)
    }
}
