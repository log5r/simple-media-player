import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class LibraryListProjection {
    private(set) var items: [MediaItem] = []

    struct Metrics {
        var fullCaptures = 0
        var capturedItems = 0
        var comparisons = 0
    }

    @ObservationIgnored private(set) var metrics = Metrics()
    @ObservationIgnored private var capturedModels: [MediaItem] = []
    @ObservationIgnored private var inputs: Inputs?
    @ObservationIgnored private var snapshot: LibraryListSnapshot?
    @ObservationIgnored private var sourceByID: [UUID: MediaItem] = [:]
    @ObservationIgnored private var sourceEntriesByID: [UUID: PlaylistEntry] = [:]
    @ObservationIgnored private var registeredModels: [ObjectIdentifier: any PersistentModel] = [:]
    @ObservationIgnored private var visibleByID: [UUID: MediaItem] = [:]
    @ObservationIgnored private var visibleEntriesByID: [UUID: [PlaylistEntry]] = [:]
    @ObservationIgnored private var visibleIDs: [UUID] = []
    @ObservationIgnored private var visibleEntryIDs: [UUID?]?
    @ObservationIgnored private let sourceObservation = LibraryListSourceObservation()
    @ObservationIgnored private let rulesObservation = LibraryListSourceObservation()
    @ObservationIgnored private var requestGeneration: UInt64 = 0
    @ObservationIgnored private var worker: Task<LibraryListResult, Never>?
    @ObservationIgnored private var completion: Task<Void, Never>?
    @ObservationIgnored private var deferredCapture: Task<Void, Never>?
    @ObservationIgnored private var lastCapture: ContinuousClock.Instant?
    @ObservationIgnored private let compute: @Sendable (LibraryListSnapshot) async -> LibraryListResult
    @ObservationIgnored private let insertionCaptureInterval: Duration

    init(
        insertionCaptureInterval: Duration = .milliseconds(500),
        compute: @escaping @Sendable (LibraryListSnapshot) async -> LibraryListResult = { $0.result() }
    ) {
        self.insertionCaptureInterval = insertionCaptureInterval
        self.compute = compute
    }

    deinit {
        worker?.cancel()
        completion?.cancel()
        deferredCapture?.cancel()
    }

    /// Includes result validation and publication, even when a replaced worker ignores cancellation.
    var pendingCompletion: Task<Void, Never>? { completion }

    func selectedItem(id: UUID) -> MediaItem? {
        // Register the same dependency as list/count/queue consumers.
        _ = items
        guard let item = visibleByID[id], isAvailable(item) else { return nil }
        if let playlist = inputs?.playlist {
            guard isAvailable(playlist) else { return nil }
            if snapshot?.smartRules == nil, visibleEntriesByID[id]?.contains(where: isAvailable) != true { return nil }
        }
        return item
    }

    func update(items: [MediaItem], playlist: Playlist?, request: LibraryListRequest, importBatch: UUID? = nil) {
        let previous = inputs?.playlist
        let sameItems = inputs?.hasSameItems(items) == true
        let sameSource = sameItems && previous === playlist
        let generationIsCurrent = sourceObservation.isCurrent && rulesObservation.isCurrent
        if sameSource, generationIsCurrent, inputs?.request == request { return }
        let requestChanged = inputs?.request != request
        let onlyInserts = !sameSource && generationIsCurrent
            && inputs?.onlyInserted(into: items, playlist: playlist, importBatch: importBatch) == true
        clearItemsIfDestinationChanged(playlist: playlist, request: request)
        inputs = Inputs(items: items, playlist: playlist, request: request, importBatch: importBatch)
        if sameSource, generationIsCurrent {
            refreshRequest()
        } else if sameItems, generationIsCurrent, deferredCapture == nil, playlist?.isSmart != false,
                  previous == nil || snapshot?.smartRules != nil {
            if let previous { registeredModels[ObjectIdentifier(previous)] = nil }
            if let playlist, playlist.modelContext != nil { registeredModels[ObjectIdentifier(playlist)] = playlist }
            refreshRules()
        } else if onlyInserts {
            if requestChanged { captureInsertions() } else { captureSourceAfterInsertion() }
        } else {
            captureSource()
        }
    }

    /// Query changes reuse the observed metadata snapshot without scanning model references.
    func update(request: LibraryListRequest) {
        guard let inputs else { return }
        if inputs.request == request, sourceObservation.isCurrent, rulesObservation.isCurrent { return }
        clearItemsIfDestinationChanged(playlist: inputs.playlist, request: request)
        self.inputs?.request = request
        refreshRequest()
    }

    /// The localized display values, collation and search predicate all depend on the current locale.
    func localeDidChange() {
        captureSource()
    }

    private func refreshRequest() {
        if !sourceObservation.isCurrent {
            captureSource()
        } else if !rulesObservation.isCurrent {
            refreshRules()
        } else if deferredCapture != nil {
            captureInsertions()
        } else {
            startComputation()
        }
    }

    func cancel() {
        sourceObservation.reset()
        rulesObservation.reset()
        requestGeneration &+= 1
        worker?.cancel()
        completion?.cancel()
        deferredCapture?.cancel()
        worker = nil
        completion = nil
        deferredCapture = nil
        lastCapture = nil
        inputs = nil
        capturedModels = []
        snapshot = nil
        sourceByID = [:]
        sourceEntriesByID = [:]
        registeredModels = [:]
        publish(LibraryListResult(identifiers: []))
    }

    private func clearItemsIfDestinationChanged(playlist: Playlist?, request: LibraryListRequest) {
        guard let inputs,
              inputs.playlist !== playlist || inputs.request.section != request.section else { return }
        items = []
        visibleByID = [:]
        visibleEntriesByID = [:]
        visibleIDs = []
        visibleEntryIDs = nil
    }

    /// Imports insert one model per file, and each insertion replaces the query array. The
    /// published models stay valid when nothing was removed, so recapture at most once per
    /// interval instead of rereading the whole library for every file.
    private func captureSourceAfterInsertion() {
        guard deferredCapture == nil else { return }
        guard let lastCapture, ContinuousClock.now < lastCapture + insertionCaptureInterval else {
            captureInsertions()
            return
        }
        let deadline = lastCapture + insertionCaptureInterval
        deferredCapture = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard Task.isCancelled == false, let self else { return }
            self.captureInsertions()
        }
    }

    private func captureInsertions() {
        guard let inputs, inputs.playlist == nil || snapshot?.smartRules != nil,
              sourceObservation.isCurrent, rulesObservation.isCurrent,
              sourceByID.count == capturedModels.count,
              let additions = LibraryListInsertion.additions(to: capturedModels, in: inputs.items) else {
            captureSource()
            return
        }
        deferredCapture?.cancel()
        deferredCapture = nil
        lastCapture = .now
        // Keep the original subscriptions live. Every batch shares one invalidation
        // token until an edit, removal or destination change retires the whole set.
        var registrations: [ObjectIdentifier: any PersistentModel] = [:]
        let values = sourceObservation.observe {
            additions.compactMap { item -> LibraryListItemSnapshot? in
                guard registerIfAvailable(item, registrations: &registrations) else { return nil }
                return LibraryListItemSnapshot(item: item)
            }
        } onChange: { [weak self] in self?.captureSource() }
        guard values.count == additions.count, Set(values.map(\.id)).count == values.count,
              values.allSatisfy({ sourceByID[$0.id] == nil }) else {
            captureSource()
            return
        }
        for (value, item) in zip(values, additions) { sourceByID[value.id] = item }
        for (id, model) in registrations { registeredModels[id] = model }
        snapshot?.items.append(contentsOf: values)
        capturedModels = inputs.items
        metrics.capturedItems += values.count
        startComputation()
    }

    private func observeRules(_ playlist: Playlist?) -> LibraryListRequest? {
        rulesObservation.reset()
        guard let playlist, isAvailable(playlist), playlist.isSmart else { return nil }
        return rulesObservation.observe { playlist.smartRules } onChange: { [weak self] in self?.refreshRules() }
    }

    private func refreshRules() {
        guard let inputs else { return }
        let rules = observeRules(inputs.playlist)
        guard sourceObservation.isCurrent, deferredCapture == nil, snapshot?.playlistEntries == nil,
              inputs.playlist == nil || rules != nil else {
            captureSource()
            return
        }
        snapshot?.smartRules = rules
        snapshot?.order = nil
        startComputation()
    }

    private func captureSource() {
        guard let inputs else { return }
        deferredCapture?.cancel()
        deferredCapture = nil
        lastCapture = .now
        sourceObservation.reset()
        let rules = observeRules(inputs.playlist)
        let captured = sourceObservation.observe {
            makeSnapshot(inputs, rules: rules)
        } onChange: { [weak self] in self?.captureSource() }
        capturedModels = inputs.items
        metrics.fullCaptures += 1
        metrics.capturedItems += captured.snapshot.items.count
        snapshot = captured.snapshot
        sourceByID = captured.references
        sourceEntriesByID = captured.entriesByID
        registeredModels = captured.registrations
        // Relationship deletion may precede a new worker result; never expose removed models.
        publish(LibraryListResult(identifiers: visibleIDs, entryIDs: visibleEntryIDs))
        startComputation()
    }
}

private extension LibraryListProjection {
    func makeSnapshot(_ inputs: Inputs, rules: LibraryListRequest?) -> CapturedSource {
        var playlistEntries: [LibraryListPlaylistEntrySnapshot]?
        var registrations: [ObjectIdentifier: any PersistentModel] = [:]
        var entriesByID: [UUID: PlaylistEntry] = [:]
        // Register before reading IDs/metadata. Saved deletions clear their context and
        // reset isDeleted, so preserve the registration of models still in stale inputs.
        let libraryItems = inputs.items.filter { registerIfAvailable($0, registrations: &registrations) }
        let source: [MediaItem]
        let playlist = inputs.playlist.flatMap { registerIfAvailable($0, registrations: &registrations) ? $0 : nil }
        if let playlist, rules == nil {
            let libraryIDs = Set(libraryItems.map(\.id))
            let entries = playlist.entries.filter { registerIfAvailable($0, registrations: &registrations) }
            var playlistItems: [MediaItem] = []
            playlistEntries = entries.compactMap { entry in
                let item = entry.item.flatMap { candidate in
                    registerIfAvailable(candidate, registrations: &registrations) ? candidate : nil
                }
                guard let item, libraryIDs.contains(item.id) else { return nil }
                playlistItems.append(item)
                entriesByID[entry.id] = entry
                return LibraryListPlaylistEntrySnapshot(id: entry.id, sortIndex: entry.sortIndex)
            }
            source = playlistItems
        } else {
            source = playlist == nil && inputs.playlist != nil ? [] : libraryItems
        }
        var references: [UUID: MediaItem] = [:]
        let values = source.map { item in
            references[item.id] = item
            return LibraryListItemSnapshot(item: item)
        }
        return CapturedSource(
            snapshot: LibraryListSnapshot(items: values, playlistEntries: playlistEntries,
                                          request: inputs.request, smartRules: rules),
            references: references, registrations: registrations, entriesByID: entriesByID
        )
    }

    func startComputation() {
        guard let inputs else { return }
        snapshot?.request = inputs.request
        guard let values = snapshot else { return }
        requestGeneration &+= 1
        let request = requestGeneration
        worker?.cancel()
        completion?.cancel()
        let compute = compute
        let operation = Task.detached(priority: .userInitiated) { await compute(values) }
        worker = operation
        completion = Task { [weak self] in
            let result = await operation.value
            guard Task.isCancelled == false, let self,
                  self.requestGeneration == request,
                  self.sourceObservation.isCurrent, self.rulesObservation.isCurrent else { return }
            // Only an accepted result may replace the order for this snapshot.
            self.snapshot?.order = result.order
            self.metrics.comparisons += result.comparisons
            self.publish(result)
            self.worker = nil
            self.completion = nil
        }
    }

    func publish(_ result: LibraryListResult) {
        visibleByID = [:]
        visibleEntriesByID = [:]
        visibleIDs = []
        visibleEntryIDs = result.entryIDs == nil ? nil : []
        var values: [MediaItem] = []
        let playlistIsAvailable = inputs?.playlist.map(isAvailable) ?? true
        for (index, id) in result.identifiers.enumerated() {
            guard playlistIsAvailable, let item = sourceByID[id], isAvailable(item) else { continue }
            let entryID = result.entryIDs?[index]
            if inputs?.playlist != nil, snapshot?.smartRules == nil {
                guard let entryID, let entry = sourceEntriesByID[entryID], isAvailable(entry) else { continue }
                visibleEntriesByID[id, default: []].append(entry)
            }
            visibleIDs.append(id)
            visibleEntryIDs?.append(entryID)
            visibleByID[id] = item
            values.append(item)
        }
        items = values
    }

    func isAvailable(_ model: any PersistentModel) -> Bool {
        model.isDeleted == false
            && (registeredModels[ObjectIdentifier(model)] == nil || model.modelContext != nil)
    }

    func registerIfAvailable(
        _ model: any PersistentModel,
        registrations: inout [ObjectIdentifier: any PersistentModel]
    ) -> Bool {
        let identity = ObjectIdentifier(model)
        let wasRegistered = registeredModels[identity] != nil
        if wasRegistered || model.modelContext != nil { registrations[identity] = model }
        return model.isDeleted == false && (wasRegistered == false || model.modelContext != nil)
    }

    struct CapturedSource {
        let snapshot: LibraryListSnapshot
        let references: [UUID: MediaItem]
        let registrations: [ObjectIdentifier: any PersistentModel]
        let entriesByID: [UUID: PlaylistEntry]
    }
}

private extension LibraryListProjection {
    struct Inputs {
        let items: [MediaItem]
        let playlist: Playlist?
        var request: LibraryListRequest
        let importBatch: UUID?

        func hasSameItems(_ items: [MediaItem]) -> Bool {
            self.items.count == items.count && zip(self.items, items).allSatisfy { $0 === $1 }
        }

        func onlyInserted(into items: [MediaItem], playlist: Playlist?, importBatch: UUID?) -> Bool {
            guard self.playlist === playlist, self.items.count < items.count else { return false }
            // Both full query results include an insertion from the same uninterrupted batch.
            if let importBatch, self.importBatch == importBatch { return true }
            return LibraryListInsertion.isStrictSubset(self.items, of: items)
        }
    }
}

nonisolated enum LibraryListInsertion {
    /// Validate across the entire coalesced interval, including the import batch fast path.
    static func additions<Model: AnyObject>(to current: [Model], in next: [Model]) -> [Model]? {
        guard current.count < next.count else { return nil }
        if next.starts(with: current, by: { $0 === $1 }) { return Array(next.dropFirst(current.count)) }
        var remaining = Set(current.map(ObjectIdentifier.init))
        let additions = next.filter { remaining.remove(ObjectIdentifier($0)) == nil }
        return remaining.isEmpty ? additions : nil
    }

    /// True when `next` contains every model in `current`, by identity, and at least one more.
    ///
    /// Used when the import cannot vouch for both query results. The query is sorted,
    /// and inserting models does not reorder the existing ones, so a pure
    /// insertion keeps `current` as an in-order subsequence of `next`; check that first without
    /// allocating. A changed sort key can reorder models without removing any, so fall back to an
    /// identity set before treating the change as a removal.
    static func isStrictSubset<Model: AnyObject>(_ current: [Model], of next: [Model]) -> Bool {
        guard current.count < next.count else { return false }
        if isOrderedSubsequence(current, of: next) { return true }
        let identities = Set(next.map(ObjectIdentifier.init))
        return current.allSatisfy { identities.contains(ObjectIdentifier($0)) }
    }

    private static func isOrderedSubsequence<Model: AnyObject>(_ current: [Model], of next: [Model]) -> Bool {
        var remaining = next[...]
        for model in current {
            guard let index = remaining.firstIndex(where: { $0 === model }) else { return false }
            remaining = remaining[(index + 1)...]
        }
        return true
    }
}
