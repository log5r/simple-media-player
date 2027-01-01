@preconcurrency import AVFoundation
import Foundation
import MusicUnderstanding
import Observation

/// One optional request serves every part. Switching between parts never reopens the source.
@MainActor
@Observable
final class InstrumentActivityController {
    private(set) var selectedPart: InstrumentActivity.Part?
    private(set) var status: MusicAnalysisController.Status = .idle
    private(set) var result: InstrumentActivity?
    // The user may hide the timeline before whole-song key refinement completes.
    @ObservationIgnored private(set) var fractions: [Double]?
    @ObservationIgnored var onStart: (@MainActor (Task<Void, Never>) -> Void)?
    @ObservationIgnored var onResult: (@MainActor (InstrumentActivity) -> Void)?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var target: MediaFileTarget?
    @ObservationIgnored private var index: TrackAnalysisIndex?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private let analyze: @Sendable (URL) async throws -> InstrumentActivity

    init(analyze: @escaping @Sendable (URL) async throws -> InstrumentActivity = {
        try await MusicAnalysisService.shared.instrumentActivity(url: $0)
    }) {
        self.analyze = analyze
    }

    func load(url: URL, target: MediaFileTarget? = nil, index: TrackAnalysisIndex? = nil) {
        reset()
        self.url = url
        self.target = target
        self.index = index
        startIfNeeded()
    }

    func select(_ part: InstrumentActivity.Part?) {
        selectedPart = part
        if part == nil {
            cancel()
        } else {
            startIfNeeded()
        }
    }

    func reset() {
        cancel()
        url = nil
        target = nil
        index = nil
        fractions = nil
        onResult = nil
    }

    private func cancel() {
        task?.cancel()
        task = nil
        generation = UUID()
        result = nil
        status = .idle
    }

    private func startIfNeeded() {
        guard selectedPart != nil, let url, status == .idle || status == .failed else { return }
        status = .analyzing
        let pending = Task(priority: .utility) { [weak self, analyze, generation, target, index] in
            do {
                let activity = try await analyze(url)
                if let index, !(await index.isCurrent(url)) { throw CancellationError() }
                guard !Task.isCancelled, let self, self.generation == generation else { return }
                guard target?.matchesItem != false else { throw CancellationError() }
                fractions = activity.fractions
                result = activity
                status = .ready
                onResult?(activity)
            } catch {
                guard !Task.isCancelled, let self, self.generation == generation else { return }
                status = .failed
            }
        }
        task = pending
        onStart?(pending)
    }

    deinit { task?.cancel() }
}

extension InstrumentActivityController {
    func readout(at time: TimeInterval) -> String {
        switch status {
        case .idle: return "—"
        case .analyzing: return L10n.string("Analyzing music…")
        case .failed: return L10n.string("Activity unavailable")
        case .ready:
            guard let selectedPart, let track = result?.tracks[selectedPart], !track.ranges.isEmpty
            else { return L10n.string("No activity detected") }
            guard track.isActive(at: time) else { return L10n.string("Inactive") }
            guard let percent = track.strength(at: time) else { return L10n.string("Active") }
            return L10n.format("Active %d%%", percent)
        }
    }
}

extension InstrumentActivity {
    nonisolated static func analyze(_ url: URL) async throws -> Self {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw MusicUnderstandingError.invalidAsset }
        let session = try await MusicUnderstandingSession(asset: asset)
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await session.analyze(for: [.instrumentActivity])
        } onCancel: {
            Task { await session.cancel() }
        }
        try Task.checkCancellation()
        guard let activity = result.instrumentActivity else { throw MusicUnderstandingError.internalError }
        return try Self(activity, duration: duration)
    }
}
