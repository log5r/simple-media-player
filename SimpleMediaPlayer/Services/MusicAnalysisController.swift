import Foundation
import Observation

@MainActor
@Observable
final class MusicAnalysisController {
    let instruments: InstrumentActivityController

    enum Status {
        case idle, analyzing, ready, failed
    }

    private(set) var result: MusicAnalysis? {
        didSet { sectionBoundaries = result?.sectionBoundaries() ?? []; onSectionBoundariesChange?() }
    }
    /// `result.sectionBoundaries()`, kept so that transport availability does not recompute it on every clock tick.
    private(set) var sectionBoundaries: [Double] = []
    @ObservationIgnored var onSectionBoundariesChange: (@MainActor () -> Void)?
    private(set) var paceLevels: [Double?] = []
    private(set) var tempoByBeat: [Double?] = []
    private(set) var status: Status = .idle
    private(set) var failureReason: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let analyze: @Sendable (
        URL, @Sendable (MusicAnalysis) async -> Void
    ) async throws -> MusicAnalysis

    init(
        instruments: InstrumentActivityController = InstrumentActivityController(),
        analyzeWithProgress: @escaping @Sendable (
            URL, @Sendable (MusicAnalysis) async -> Void
        ) async throws -> MusicAnalysis = { url, progress in
            try await MusicAnalysisService.shared.analyze(url: url, onProgress: progress)
        }
    ) {
        self.instruments = instruments
        self.analyze = analyzeWithProgress
    }

    convenience init(analyze: @escaping @Sendable (URL) async throws -> MusicAnalysis) {
        self.init(analyzeWithProgress: { url, _ in try await analyze(url) })
    }

    /// Returns the cancelled standard analysis. Optional requests are tracked separately via instruments.onStart.
    @discardableResult
    func reset() -> Task<Void, Never>? {
        let cancelled = task
        cancelled?.cancel()
        task = nil
        generation = UUID()
        instruments.reset()
        result = nil
        paceLevels = []
        tempoByBeat = []
        status = .idle
        failureReason = nil
        return cancelled
    }

    @discardableResult
    func load(url: URL, target: MediaFileTarget? = nil) -> Task<Void, Never>? {
        reset()
        status = .analyzing
        let generation = generation
        let analyze = analyze
        task = Task(priority: .utility) { [weak self] in
            let index = await TrackAnalysisIndex.begin(for: target, url: url)
            guard !Task.isCancelled, self?.generation == generation else { return }
            let request = Request(generation: generation, url: url, target: target, index: index)
            self?.instruments.load(url: url, target: target, index: index)
            do {
                let result = try await analyze(url) { [weak self] partial in
                    await self?.accept(partial, request: request, final: false)
                }
                await self?.accept(result, request: request, final: true)
            } catch {
                guard let self, await validate(request) else { return }
                index?.publish(TrackAnalysisSummary(bpm: nil, tonic: nil, isMinor: nil, failed: true))
                failureReason = error.localizedDescription
                status = .failed
            }
        }
        return task
    }

    @MainActor
    private struct Request {
        let generation: UUID
        let url: URL
        let target: MediaFileTarget?
        let index: TrackAnalysisIndex?
    }

    private func validate(_ request: Request) async -> Bool {
        guard !Task.isCancelled, generation == request.generation, status == .analyzing else { return false }
        let valid = await request.index?.isCurrent(request.url)
        guard !Task.isCancelled, generation == request.generation, status == .analyzing else { return false }
        guard valid != false, request.target?.matchesItem != false else {
            // A source replacement during local refinement invalidates earlier partials as well.
            reset()
            return false
        }
        return true
    }

    private func accept(_ analysis: MusicAnalysis, request: Request, final: Bool) async {
        guard !Task.isCancelled, generation == request.generation else { return }
        let display = await MusicAnalysisService.shared.displayData(for: analysis)
        let summary = final && request.index != nil ? await MusicAnalysisService.shared.summary(for: analysis) : nil
        guard await validate(request) else { return }
        result = analysis
        paceLevels = display.pace
        tempoByBeat = display.tempo
        guard final else { return }
        status = .ready
        guard let index = request.index, let summary else { return }
        var completed = summary
        completed.activity = instruments.fractions
        index.publish(completed)
        // The activity controller validates both source and generation before this synchronous callback.
        instruments.onResult = { [weak self] activity in
            guard self?.generation == request.generation else { return }
            var updated = summary
            updated.activity = activity.fractions
            index.publish(updated)
        }
    }

    deinit { task?.cancel() }
}
