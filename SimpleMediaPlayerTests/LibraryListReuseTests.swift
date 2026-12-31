import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct LibraryListReuseTests {
    @Test(arguments: LibrarySortField.allCases, LibrarySortDirection.allCases)
    func typingAndChangingFiltersReuseOrder(
        field: LibrarySortField, direction: LibrarySortDirection
    ) async {
        let projection = LibraryListProjection()
        defer { projection.cancel() }
        let source = [
            item("Track 10"), item("Track 2"), item("Track 2"), item("曲 1", artist: "夏"),
            item("Été"), item("E\u{301}te\u{301}", artist: ""), item("", artist: "夏")
        ]
        var request = LibraryListRequest(sortField: field, sortDirection: direction)
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        let initial = projection.metrics.comparisons
        #expect(initial > 0)
        for query in ["t", "tr", "t", "", "ete", "夏", "曲", ""] {
            request.searchText = query
            projection.update(request: request)
            await projection.pendingCompletion?.value
            check(projection, source, request)
        }
        for filter in [LibrarySearchFilter(artist: "夏"), LibrarySearchFilter(title: "2"), LibrarySearchFilter()] {
            request.searchFilter = filter
            projection.update(request: request)
            await projection.pendingCompletion?.value
            check(projection, source, request)
        }
        #expect(projection.metrics.comparisons == initial)
        #expect(projection.metrics.fullCaptures == 1)
    }

    @Test(arguments: LibrarySortDirection.allCases)
    func insertionOnlyReadsNewMetadataAndMergesWithCommittedOrder(direction: LibrarySortDirection) async {
        let projection = LibraryListProjection(insertionCaptureInterval: .zero)
        defer { projection.cancel() }
        var source = (0..<100).map { item("Track \($0 * 2)") }
        var request = LibraryListRequest(searchText: "track", sortField: .title, sortDirection: direction)
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        let initial = projection.metrics.comparisons
        source.append(item("Track 77"))
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.metrics.comparisons - initial <= 7)

        source.reverse()
        source.insert(contentsOf: [item("Other"), item("Track 1"), item("Track 99")], at: 4)
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        request.searchText = ""
        projection.update(request: request)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.metrics.fullCaptures == 1)
        #expect(projection.metrics.capturedItems == source.count)
    }

    @Test(arguments: [0, 2, 3])
    func eachBatchStaysObservedAfterLaterInsertions(changedIndex: Int) async throws {
        let projection = LibraryListProjection(insertionCaptureInterval: .zero)
        defer { projection.cancel() }
        let source = [item("Alpha"), item("Beta"), item("Gamma"), item("Omega")]
        let request = LibraryListRequest(sortField: .title)
        for count in 2...4 {
            projection.update(items: Array(source.prefix(count)), playlist: nil, request: request)
            await projection.pendingCompletion?.value
        }
        #expect(projection.metrics.fullCaptures == 1)
        source[changedIndex].title = "New"
        try await waitUntil { projection.metrics.fullCaptures == 2 }
        await projection.pendingCompletion?.value
        check(projection, source, request)

        let modified = [source[0], source[2], source[3], item("Delta"), item("Echo")]
        projection.update(items: modified, playlist: nil, request: request)
        #expect(projection.selectedItem(id: source[1].id) == nil)
        await projection.pendingCompletion?.value
        check(projection, modified, request)
        #expect(projection.metrics.fullCaptures == 3)
    }

    @Test func changingColumnDirectionOrLocaleBuildsAFreshOrder() async {
        let projection = LibraryListProjection()
        defer { projection.cancel() }
        let source = [item("Beta", artist: "Z"), item("Gamma", artist: "A"), item("Alpha", artist: "Z")]
        var request = LibraryListRequest(sortField: .artist)
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        var comparisons = projection.metrics.comparisons
        for field in [LibrarySortField.title, .artist] {
            request.sortField = field
            request.sortDirection = .descending
            projection.update(request: request)
            await projection.pendingCompletion?.value
            check(projection, source, request)
            #expect(projection.metrics.comparisons > comparisons)
            comparisons = projection.metrics.comparisons
        }
        request.sortDirection = .ascending
        projection.update(request: request)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.metrics.comparisons > comparisons)
        comparisons = projection.metrics.comparisons
        projection.localeDidChange()
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.metrics.comparisons > comparisons)
        #expect(projection.metrics.fullCaptures == 2)
    }

    @Test func cancelledSortCannotReplaceTheLatestOrder() async throws {
        let probe = LibraryListComputationProbe()
        let projection = LibraryListProjection(insertionCaptureInterval: .zero, compute: probe.compute)
        defer { projection.cancel(); probe.finishAll() }
        var source = [item("Track 2"), item("Track 1")]
        var request = LibraryListRequest(sortField: .title)
        projection.update(items: source, playlist: nil, request: request)
        try await waitUntil { probe.count == 1 }
        let old = try #require(projection.pendingCompletion)
        source.append(item("Track 3"))
        request.sortDirection = .descending
        projection.update(items: source, playlist: nil, request: request)
        try await waitUntil { probe.count == 2 }
        probe.finish(1)
        await projection.pendingCompletion?.value
        let comparisons = projection.metrics.comparisons
        probe.finish(0)
        await old.value
        request.searchText = "track"
        projection.update(request: request)
        try await waitUntil { probe.count == 3 }
        probe.finish(2)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.metrics.comparisons == comparisons)
    }

    @Test func filteredPlaylistAndPlaybackQueueKeepEveryOccurrenceInEntryOrder() async {
        let projection = LibraryListProjection()
        defer { projection.cancel() }
        let first = item("First")
        let last = item("Last")
        let playlist = Playlist(name: "Duplicate")
        playlist.entries = [first, last, first].enumerated().map {
            PlaylistEntry(sortIndex: $0.offset, playlist: playlist, item: $0.element)
        }.reversed()
        var request = LibraryListRequest(sortField: .title, sortDirection: .descending)
        projection.update(items: [first, last], playlist: playlist, request: request)
        await projection.pendingCompletion?.value
        let comparisons = projection.metrics.comparisons
        let browsing = LibraryBrowsingState()
        for text in ["fir", ""] {
            request.searchText = text
            projection.update(request: request)
            await projection.pendingCompletion?.value
            let expected = text.isEmpty ? [first.id, last.id, first.id] : [first.id, first.id]
            #expect(projection.items.map(\.id) == expected)
            #expect(browsing.playbackQueue(from: projection.items).map(\.id) == expected)
        }
        #expect(projection.metrics.comparisons == comparisons)
    }

    @Test(arguments: [true, false])
    func cancelledImportAndFailedSaveMatchAFreshQuery(cancel: Bool) async throws {
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder())
        defer { fixture.remove() }
        let context = fixture.context
        context.autosaveEnabled = false
        let hold = ImportRegistrationHold()
        defer { hold.release() }
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory, removalJournal: fixture.journal, libraryID: fixture.libraryID,
            saveContext: { context in
                guard cancel else { throw CocoaError(.fileWriteOutOfSpace) }
                try context.save()
            },
            beforeImportRegistration: { url in if url.lastPathComponent == "last.wav" { await hold.hold(url) } }
        )
        let urls = try [
            fixture.makeAudio(named: "second.wav"), fixture.makeAudio(named: "first.wav", amplitude: 0.2),
            fixture.makeAudio(named: "last.wav", amplitude: 0.3)
        ]
        let projection = LibraryListProjection(insertionCaptureInterval: .zero)
        defer { projection.cancel() }
        let request = LibraryListRequest(sortField: .title)
        projection.update(items: [], playlist: nil, request: request)
        await projection.pendingCompletion?.value
        let task = Task {
            defer { hold.taskEnded() }
            return await service.importFiles(from: urls, into: context, existingItems: [])
        }
        try #require(await hold.waitUntilHeld())
        projection.update(items: try fixture.items(), playlist: nil, request: request)
        await projection.pendingCompletion?.value
        #expect(projection.items.count == 2)
        #expect(projection.metrics.fullCaptures == 1)
        if cancel { task.cancel() }
        hold.release()
        let summary = await task.value
        #expect(summary.createdCount == (cancel ? 2 : 0))
        let source = try fixture.items()
        projection.update(items: source, playlist: nil, request: request)
        await projection.pendingCompletion?.value
        check(projection, source, request)
        #expect(projection.items.count == summary.createdCount)
    }

    private func check(_ projection: LibraryListProjection, _ source: [MediaItem], _ request: LibraryListRequest) {
        let matches = source.filter { request.searchFilter.matches($0, searchText: request.searchText) }
        let expected = request.sortField.sorted(matches, direction: request.sortDirection)
        #expect(projection.items.map(\.id) == expected.map(\.id))
    }

    private func item(_ title: String, artist: String = "Artist") -> MediaItem {
        MediaItem(
            title: title, artist: artist, duration: 120, isVideo: false,
            bookmarkData: Data(), addedAt: .distantPast, fileName: "\(title).mp3"
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while condition() == false, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(condition())
    }
}
