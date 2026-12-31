import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct SmartPlaylistTests {
    @Test func tempoRangeAndKeyEachFormOneCriterion() {
        let item = track("Track")
        var filter = LibrarySearchFilter(
            title: "Missing", minimumBPM: " 100,5", maximumBPM: "120", tonic: 1, isMinor: true, matchMode: .any
        )
        #expect(filter.activeCriteriaCount == 3)
        for bpm in [100.5, 110, 120] {
            item.analysisSummary = TrackAnalysisSummary(bpm: bpm, tonic: 1, isMinor: false)
            #expect(filter.matches(item))
        }
        for bpm in [100.49, 120.01, nil] {
            item.analysisSummary = TrackAnalysisSummary(bpm: bpm, tonic: 1, isMinor: false)
            #expect(!filter.matches(item))
        }
        item.analysisSummary = TrackAnalysisSummary(bpm: nil, tonic: 1, isMinor: true)
        #expect(filter.matches(item))
        #expect(!filter.matches(item, searchText: "Elsewhere"))
        filter.matchMode = .all
        filter.title = "Track"
        #expect(!filter.matches(item))
        item.analysisSummary = TrackAnalysisSummary(bpm: 120, tonic: 1, isMinor: true)
        #expect(filter.matches(item))
        #expect(LibrarySearchFilter(tonic: 1).matches(item))
        #expect(LibrarySearchFilter(isMinor: true).matches(item))
        filter.clear()
        #expect(!filter.isActive)
        #expect(filter.matches(item))
    }

    @Test func statusesMissingDataAndInvalidRanges() {
        let item = track("Track")
        let unanalysed = LibrarySearchFilter(analysisStatus: .notAnalyzed)
        let failed = LibrarySearchFilter(analysisStatus: .failed)
        let analyzed = LibrarySearchFilter(analysisStatus: .analyzed)
        #expect(unanalysed.matches(item))
        #expect(!failed.matches(item))
        item.analysisSummary = TrackAnalysisSummary(bpm: 120, tonic: 1, isMinor: true, failed: true)
        #expect(failed.matches(item))
        #expect(!unanalysed.matches(item))
        #expect(!analyzed.matches(item))
        #expect(!LibrarySearchFilter(maximumBPM: "120").matches(item))
        #expect(!LibrarySearchFilter(tonic: 1).matches(item))
        item.analysisSummary = TrackAnalysisSummary(bpm: 110, tonic: nil, isMinor: nil)
        #expect(analyzed.matches(item))
        #expect(!LibrarySearchFilter(isMinor: false).matches(item))
        for bad in ["-1", "NaN", "120.1", "inf", "x"] {
            let filter = LibrarySearchFilter(minimumBPM: bad, maximumBPM: "120")
            #expect(filter.bpmRange == nil)
            #expect(!filter.matches(item))
        }
        item.isVideo = true
        #expect(!unanalysed.matches(item))
    }

    @Test func creationAndReopeningRestoreAllRulesAndOrderWithoutEntries() async throws {
        let directory = try ArtworkStorageTestDirectory()
        defer { directory.remove() }
        let rules = LibraryListRequest(
            section: .allSongs, searchText: "Song",
            searchFilter: LibrarySearchFilter(
                title: "title", album: "album", artist: "artist", albumArtist: "band", composer: "composer",
                genre: "Jazz", minimumBPM: "100", maximumBPM: "120", tonic: 5, isMinor: true,
                analysisStatus: .failed, matchMode: .any
            ), sortField: .title, sortDirection: .descending
        )
        try autoreleasepool {
            let container = try directory.makeContainer()
            let context = container.mainContext
            for title in ["Song 2", "Song 10", "Song 1", "Missing"] {
                let item = track(title)
                item.analysisSummary = TrackAnalysisSummary(bpm: 120, tonic: 4, isMinor: false)
                context.insert(item)
            }
            let store = SmartPlaylistStore(context: context)
            try store.store(name: "  Saved  ", rules: rules)
            try store.store(name: "Empty", rules: LibraryListRequest(searchText: "xyz"))
        }
        let container = try directory.makeContainer()
        let context = container.mainContext
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        let playlist = try #require(playlists.first { $0.name == "Saved" })
        #expect(playlist.smartRules == rules)
        #expect(playlist.entries.isEmpty)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let projection = LibraryListProjection()
        defer { projection.cancel() }
        projection.update(items: items, playlist: playlist, request: LibraryListRequest())
        await projection.pendingCompletion?.value
        let expected = ["Song 10", "Song 2", "Song 1"]
        #expect(projection.items.map(\.title) == expected)
        projection.update(items: items, playlist: nil, request: rules)
        await projection.pendingCompletion?.value
        #expect(projection.items.map(\.title) == expected)
        try SmartPlaylistStore(context: context).delete(playlist)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 4)
        #expect(try context.fetch(FetchDescriptor<Playlist>()).first?.smartRules?.searchText == "xyz")
    }

    @Test func metadataAnalysisAndRuleChangesDoNotReplaceThePlayingQueue() async throws {
        let container = try testContainer()
        let context = container.mainContext
        let first = track("Song 1")
        let second = track("Song 2")
        let store = SmartPlaylistStore(context: context)
        var rules = LibraryListRequest(section: .allSongs, searchFilter: .init(title: "Song"), sortField: .title)
        let playlist = try store.store(name: "Saved", rules: rules)
        let projection = LibraryListProjection(insertionCaptureInterval: .zero)
        defer { projection.cancel() }
        projection.update(items: [], playlist: playlist, request: .init())
        await projection.pendingCompletion?.value
        #expect(projection.items.isEmpty && playlist.smartRules == rules)
        context.insert(first)
        context.insert(second)
        try context.save()
        projection.update(items: [first, second], playlist: playlist, request: .init())
        await projection.pendingCompletion?.value
        #expect(projection.selectedItem(id: second.id) === second)
        var queue = PlaybackQueue()
        queue.replace(with: projection.items, startingAt: second)
        first.title = "New"
        try context.save()
        try await waitUntil { projection.items.map(\.id) == [second.id] }
        rules.searchFilter = LibrarySearchFilter(minimumBPM: "120")
        try store.store(name: "Tempo", rules: rules, editing: playlist)
        try await waitUntil { projection.items.isEmpty }
        first.analysisSummary = TrackAnalysisSummary(bpm: 120, tonic: 0, isMinor: false)
        try context.save()
        try await waitUntil { projection.items.map(\.id) == [first.id] }
        #expect(queue.currentIndex == 1)
        #expect(queue.entries.map(\.itemID) == [first.id, second.id])
        context.delete(first)
        try context.save()
        projection.update(items: [second], playlist: playlist, request: .init())
        #expect(projection.items.isEmpty)
        #expect(playlist.name == "Tempo")
    }

    @Test func failedSavesRestoreRulesAndRetainUnrelatedEdits() async throws {
        let container = try testContainer()
        let context = container.mainContext
        let item = track("Song")
        context.insert(item)
        let rules = LibraryListRequest(searchText: "Song")
        let playlist = try SmartPlaylistStore(context: context).store(name: "Saved", rules: rules)
        let failing = SmartPlaylistStore(context: context) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        let projection = LibraryListProjection()
        defer { projection.cancel() }
        projection.update(items: [item], playlist: playlist, request: .init())
        await projection.pendingCompletion?.value
        item.title = "Other"
        #expect(throws: CocoaError.self) {
            try failing.store(name: "Edited", rules: .init(searchText: "Other"), editing: playlist)
        }
        try await waitUntil { projection.items.isEmpty }
        #expect(playlist.name == "Saved" && playlist.smartRules == rules)
        #expect(item.title == "Other")
        #expect(throws: CocoaError.self) { try failing.delete(playlist) }
        #expect(throws: CocoaError.self) { try failing.store(name: "New", rules: .init()) }
        #expect(try context.fetchCount(FetchDescriptor<Playlist>()) == 1)
        #expect(playlist.modelContext === context && !playlist.isDeleted)
    }

    @Test func browseFiltersRemainSeparateFromTemporaryPlaylistSearch() throws {
        let state = LibraryBrowsingState()
        state.selectPhoneTab(3)
        state.searchText = "Jazz"
        state.searchFilter = LibrarySearchFilter(minimumBPM: "120")
        state.sortField = .genre
        state.sortDirection = .descending
        let rules = try #require(state.smartPlaylistDraft)
        #expect(rules.section == nil && rules.searchText == "Jazz")
        #expect(rules.searchFilter == state.searchFilter)
        #expect(rules.sortField == .genre && rules.sortDirection == .descending)
        state.select(.playlist(UUID()))
        #expect(state.smartPlaylistDraft == nil)
        state.smartSearchText = "Song"
        state.select(.playlist(UUID()))
        #expect(state.smartSearchText.isEmpty && state.searchText == "Jazz")
        state.select(.library(.allVideos))
        #expect(state.smartPlaylistDraft?.section == .allVideos)
    }

    @Test func listSwitchAndRuleChangesReuseMetadataAndRejectStaleResults() async throws {
        let container = try testContainer()
        let context = container.mainContext
        let source = [track("First"), track("Second")]
        for item in source { context.insert(item) }
        let store = SmartPlaylistStore(context: context)
        let first = try store.store(name: "1", rules: .init(searchText: "First"))
        let second = try store.store(name: "2", rules: .init(searchText: "Second"))
        let probe = LibraryListComputationProbe()
        let list = LibraryListProjection(compute: probe.compute)
        defer { list.cancel(); probe.finishAll() }
        list.update(items: source, playlist: first, request: .init())
        try await waitUntil { probe.count == 1 }
        let oldResult = list.pendingCompletion
        list.update(items: source, playlist: second, request: .init())
        try await waitUntil { probe.count == 2 }
        probe.finish(1)
        await list.pendingCompletion?.value
        probe.finish(0, identifiers: [source[0].id])
        await oldResult?.value
        #expect(list.items.map(\.title) == ["Second"])

        try store.store(name: "Changed", rules: .init(searchText: "Other"), editing: first)
        list.update(request: .init(searchText: "Sec"))
        try await waitUntil { probe.count == 3 }
        let beforeEdit = list.pendingCompletion
        probe.finish(2, identifiers: [source[1].id])
        try store.store(name: "Changed", rules: .init(searchText: "First"), editing: second)
        try await waitUntil { probe.count == 4 }
        probe.finish(3)
        await beforeEdit?.value
        await list.pendingCompletion?.value
        #expect(list.items.isEmpty)
        #expect(list.metrics.fullCaptures == 1)
        #expect(list.metrics.capturedItems == 2)

        source[0].title = "Second First"
        try await waitUntil { probe.count == 5 }
        probe.finish(4)
        await list.pendingCompletion?.value
        #expect(list.items.map(\.title) == ["Second First"])
    }

    private func testContainer() throws -> ModelContainer {
        try ModelContainer(for: MediaItem.self, Playlist.self, configurations: ModelConfiguration(
            isStoredInMemoryOnly: true, cloudKitDatabase: .none
        ))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private func track(_ title: String) -> MediaItem {
        MediaItem(title: title, artist: "A", album: "B", duration: 90, isVideo: false,
                  bookmarkData: Data(), fileName: "\(title).mp3")
    }
}
