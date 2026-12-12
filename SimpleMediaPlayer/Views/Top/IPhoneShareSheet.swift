#if os(iOS)
import SwiftUI
import UIKit

enum IPhoneExportSheet: Identifiable {
    case names(MediaExportPlan)
    case share(IPhoneSharedExport)

    var id: UUID {
        switch self {
        case let .names(plan): plan.id
        case let .share(export): export.id
        }
    }
}

typealias IPhoneSharedExport = SharedExportSession

@MainActor
struct IPhoneExportPresentation {
    var sheet: IPhoneExportSheet?
    private var session: SharedExportSession?
    private var hasDeferredErrors = false

    mutating func beginExport(for items: [MediaItem], using service: LibraryService) -> ExportPlanPreparation? {
        guard sheet == nil else { return nil }
        // Rebuilding the same sheet keeps its files. An explicit Export starts a new selection,
        // even if the system dismissed the previous sheet without a completion callback.
        session?.cancel()
        session = nil
        hasDeferredErrors = false
        return service.beginExportPlanPreparation(for: items)
    }

    mutating func share(_ export: SharedExportSession, hasErrors: Bool) {
        session = export
        hasDeferredErrors = hasErrors
        sheet = .share(export)
    }

    mutating func finishSharing(_ id: UUID) {
        guard session?.id == id else { return }
        session = nil
        sheet = nil
    }

    mutating func takeDeferredErrors() -> Bool {
        guard session == nil, hasDeferredErrors else { return false }
        hasDeferredErrors = false
        return true
    }
}

struct IPhoneShareSheet: UIViewControllerRepresentable {
    let export: IPhoneSharedExport
    var onCompletion: (UUID) -> Void = { _ in }

    final class Coordinator {
        let export: IPhoneSharedExport
        let presentationID: UUID?
        private let onCompletion: (UUID) -> Void

        init(export: IPhoneSharedExport, onCompletion: @escaping (UUID) -> Void = { _ in }) {
            self.export = export
            self.onCompletion = onCompletion
            presentationID = export.beginPresentation()
        }

        func detach() {
            guard let presentationID else { return }
            export.detachPresentation(presentationID)
        }

        func complete() {
            guard let presentationID, export.completePresentation(presentationID) else { return }
            onCompletion(export.id)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(export: export, onCompletion: onCompletion) }

    static func dismantleUIViewController(_ uiViewController: UIActivityViewController, coordinator: Coordinator) {
        uiViewController.completionWithItemsHandler = nil
        coordinator.detach()
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: export.urls, applicationActivities: nil)
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { _, _, _, _ in coordinator.complete() }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
