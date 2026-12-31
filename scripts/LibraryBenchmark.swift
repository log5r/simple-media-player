import AppKit
import SwiftData
import SwiftUI
import Synchronization

// benchmark-library.py instruments only the copies compiled into this executable.
enum Probe {
    static let comparisons = Atomic<Int>(0)
    static let ruleDecodes = Atomic<Int>(0)
    static let summaryReads = Atomic<Int>(0)
    static let workerNS = Atomic<UInt64>(0)
    @MainActor static var sample = Sample()
    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func elapsed(_ start: UInt64) -> Double { Double(now - start) / 1e6 }

    @MainActor static func measure(_ metric: WritableKeyPath<Sample, Double>, _ body: () -> Void) {
        let start = now
        body()
        let duration = elapsed(start)
        sample[keyPath: metric] += duration
        sample.maxSyncMS = max(sample.maxSyncMS, duration)
    }
}

struct Sample: Encodable {
    var operation = ""
    var query = ""
    var count = 0
    var requestMS = 0.0
    var fetchMS = 0.0
    var updateMS = 0.0
    var workerMS = 0.0
    var publishMS = 0.0
    var drawMS = 0.0
    var maxSyncMS = 0.0
    var cpuMS = 0.0
    var peakMiB = 0.0
    var comparisons = 0
    var ruleDecodes = 0
    var summaryReads = 0
    var fullCaptures = 0
    var capturedItems = 0
    var scrollWaitMS: [Double] = []

    @MainActor static func begin(_ name: String, query: String = "") -> (UInt64, clock_t) {
        Probe.sample = Sample(operation: name, query: query)
        Probe.comparisons.store(0, ordering: .relaxed)
        Probe.ruleDecodes.store(0, ordering: .relaxed)
        Probe.summaryReads.store(0, ordering: .relaxed)
        Probe.workerNS.store(0, ordering: .relaxed)
        return (Probe.now, clock())
    }

    @MainActor static func finish(_ start: (UInt64, clock_t), count: Int) throws {
        Probe.sample.count = count
        Probe.sample.requestMS = Probe.elapsed(start.0)
        Probe.sample.cpuMS = Double(clock() - start.1) * 1000 / Double(CLOCKS_PER_SEC)
        Probe.sample.comparisons = Probe.comparisons.load(ordering: .relaxed)
        Probe.sample.ruleDecodes = Probe.ruleDecodes.load(ordering: .relaxed)
        Probe.sample.summaryReads = Probe.summaryReads.load(ordering: .relaxed)
        Probe.sample.workerMS = Double(Probe.workerNS.load(ordering: .relaxed)) / 1e6
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        Probe.sample.peakMiB = Double(usage.ru_maxrss) / 1_048_576
        print(String(decoding: try JSONEncoder().encode(Probe.sample), as: UTF8.self))
    }
}

// Draw a fixed-size SwiftUI table offscreen. No window activation, keyboard input or UI test runner.
private struct Rows: View {
    var items: [MediaItem]
    var body: some View {
        Table(items) {
            TableColumn("Title", value: \.title)
            TableColumn("Artist", value: \.artist)
            TableColumn("Album", value: \.album)
        }
    }
}

@MainActor
private final class Viewport {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
        styleMask: .borderless, backing: .buffered, defer: false
    )
    private let host = NSHostingView(rootView: Rows(items: []))
    private var table: NSTableView!
    private var timer: DispatchSourceTimer?

    init() {
        window.contentView = host
        window.layoutIfNeeded()
    }

    func display(_ items: [MediaItem]) {
        let start = Probe.now
        host.rootView = Rows(items: items)
        host.layoutSubtreeIfNeeded()
        table = findTable(in: host)
        precondition(table.numberOfRows == items.count, "SwiftUI table hasn't received the result")
        draw()
        Probe.sample.drawMS += Probe.elapsed(start)
    }

    private func draw() {
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
    }

    private func findTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = findTable(in: child) { return table }
        }
        return nil
    }

    func startScrolling() {
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        source.schedule(deadline: .now(), repeating: .milliseconds(50))
        source.setEventHandler { @Sendable [weak self] in
            let sent = Probe.now
            DispatchQueue.main.async { [weak self] in
                guard let self, self.timer != nil else { return }
                Probe.sample.scrollWaitMS.append(Probe.elapsed(sent))
                let start = Probe.now
                let before = self.table.visibleRect.minY
                self.table.scrollRowToVisible(before > 0 ? 0 : 50)
                self.draw()
                precondition(before != self.table.visibleRect.minY, "Scroll did not move")
                Probe.sample.drawMS += Probe.elapsed(start)
            }
        }
        timer = source
        source.resume()
    }

    func stopScrolling() {
        timer?.cancel()
        timer = nil
        precondition(!Probe.sample.scrollWaitMS.isEmpty)
    }
}

@main @MainActor
private enum Benchmark {
    static func main() async throws {
        _ = NSApplication.shared
        let count = Int(CommandLine.arguments[1])!
        let container = try ModelContainer(
            for: MediaItem.self, Playlist.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        context.autosaveEnabled = false
        let playlist = Playlist(name: "Empty")
        context.insert(playlist)
        var source = (0..<count).map { makeItem($0, count: count) }
        #if SMART_PLAYLISTS
        for (index, item) in source.enumerated() where index.isMultiple(of: 2) {
            item.analysisSummary = TrackAnalysisSummary(
                bpm: Double(80 + index % 90), tonic: index / 2 % 12, isMinor: (index / 24).isMultiple(of: 2)
            )
        }
        #endif
        for item in source { context.insert(item) }
        try context.save()
        let titleOrder = (0..<count).sorted { rank($0, count) < rank($1, count) }.map { source[$0] }
        let viewport = Viewport()
        let list = LibraryListProjection(insertionCaptureInterval: .zero)
        let batch = UUID()
        var request = LibraryListRequest(section: .allSongs, sortField: .title)

        var start = Sample.begin("first")
        let fetch = Probe.now
        let fetched = try context.fetch(FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.addedAt)]))
        Probe.sample.fetchMS = Probe.elapsed(fetch)
        Probe.measure(\.updateMS) {
            list.update(items: fetched, playlist: nil, request: request)
        }
        await list.pendingCompletion?.value
        try Sample.finish(start, count: list.items.count)
        try reportDisplay(viewport, items: list.items, expected: titleOrder)

        for query in ["T", "Tr", "Track 1", "Track 12", "Track 1", ""] {
            request.searchText = query
            start = Sample.begin("search", query: query)
            Probe.measure(\.updateMS) { list.update(request: request) }
            await list.pendingCompletion?.value
            try Sample.finish(start, count: list.items.count)
            let expected = query.isEmpty ? titleOrder : titleOrder.filter { $0.title.hasPrefix(query) }
            try reportDisplay(viewport, items: list.items, expected: expected)
        }

        request.sortField = .dateAdded
        start = Sample.begin("sort")
        Probe.measure(\.updateMS) { list.update(request: request) }
        await list.pendingCompletion?.value
        try Sample.finish(start, count: list.items.count)
        try reportDisplay(viewport, items: list.items, expected: source)

        let candidates = PlaylistAddCandidateProjection()
        start = Sample.begin("candidates")
        Probe.measure(\.updateMS) { candidates.update(items: source, playlist: playlist) }
        await candidates.pendingCompletion?.value
        try Sample.finish(start, count: candidates.items.count)
        try reportDisplay(viewport, items: candidates.items, expected: source)
        candidates.cancel()

        #if SMART_PLAYLISTS
        try await benchmarkSmartPlaylists(context: context, source: source, viewport: viewport)
        viewport.display(list.items)
        #endif

        // Deliver ten successive query arrays, each containing 50 new models. Bypass time-based
        // coalescing so both revisions receive exactly the same updates independent of speed.
        start = Sample.begin("import")
        viewport.startScrolling()
        for _ in 0..<10 {
            for _ in 0..<50 {
                let item = makeItem(source.count, count: count)
                context.insert(item)
                source.append(item)
            }
            try context.save()
            Probe.measure(\.updateMS) {
                list.update(items: source, playlist: nil, request: request, importBatch: batch)
            }
            await list.pendingCompletion?.value
            viewport.display(list.items)
        }
        viewport.stopScrolling()
        try Sample.finish(start, count: list.items.count)
        precondition(list.items.count == count + 500 && list.items.elementsEqual(source) { $0 === $1 })
    }

    #if SMART_PLAYLISTS
    static func benchmarkSmartPlaylists(context: ModelContext, source: [MediaItem], viewport: Viewport) async throws {
        let store = SmartPlaylistStore(context: context)
        let lists = try (0..<12).map { (index: Int) in
            try store.store(name: "Key \(index)", rules: LibraryListRequest(
                section: .allSongs, searchFilter: LibrarySearchFilter(tonic: index),
                sortField: .dateAdded, sortDirection: .descending
            ))
        }
        let list = LibraryListProjection()
        defer { list.cancel() }
        var request = LibraryListRequest()
        for index in [0, 7, 5] {
            let start = Sample.begin(index == 0 ? "smart" : "smart-switch")
            Probe.measure(\.updateMS) { list.update(items: source, playlist: lists[index], request: request) }
            await list.pendingCompletion?.value
            try Sample.finish(start, count: list.items.count)
            precondition(Probe.sample.ruleDecodes == 1)
            if index != 0 { precondition(Probe.sample.capturedItems == 0 && Probe.sample.summaryReads == 0) }
            let expected = source.reversed().filter { $0.analysisSummary?.tonic == index }
            try reportDisplay(viewport, items: list.items, expected: expected)
        }
        let expected = source.reversed().filter { $0.analysisSummary?.tonic == 5 }
        for minimum in ["1", "11", "115", "12", "120", ""] {
            request.searchFilter.minimumBPM = minimum
            let start = Sample.begin("smart-search", query: minimum)
            Probe.measure(\.updateMS) { list.update(request: request) }
            await list.pendingCompletion?.value
            try Sample.finish(start, count: list.items.count)
            precondition(Probe.sample.capturedItems == 0 && Probe.sample.comparisons == 0)
            precondition(Probe.sample.summaryReads == 0 && Probe.sample.ruleDecodes == 0)
            let filtered = expected.filter { ($0.analysisSummary?.bpm ?? 0) >= (Double(minimum) ?? 0) }
            try reportDisplay(viewport, items: list.items, expected: filtered)
        }
    }
    #endif

    static func reportDisplay(_ viewport: Viewport, items: [MediaItem], expected: [MediaItem]) throws {
        precondition(items.elementsEqual(expected) { $0 === $1 }, "Unexpected result or order")
        let start = Sample.begin(Probe.sample.operation + "-draw", query: Probe.sample.query)
        viewport.display(items)
        try Sample.finish(start, count: items.count)
    }

    static func rank(_ index: Int, _ count: Int) -> Int { index * 7919 % count }

    static func makeItem(_ index: Int, count: Int) -> MediaItem {
        MediaItem(
            title: "Track \(index < count ? rank(index, count) : index)", artist: "Artist \(index % 100)",
            album: "Album \(index % 250)", genre: "Pop", duration: 180, isVideo: false,
            bookmarkData: Data(), addedAt: Date(timeIntervalSinceReferenceDate: Double(index)),
            fileName: "\(index).wav"
        )
    }
}
