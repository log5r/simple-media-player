import SwiftData
import SwiftUI

@MainActor
@Observable
final class LibraryPreparation {
    private let open: @MainActor () async throws -> ModelContainer
    private let migrate: @MainActor (ModelContainer) async throws -> Void
    private let resumeFileRemovals: @MainActor (ModelContainer) -> Void
    @ObservationIgnored private var openedContainer: ModelContainer?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    private(set) var readyContainer: ModelContainer?
    private(set) var errorMessage: String?

    init(
        open: @escaping @MainActor () async throws -> ModelContainer,
        migrate: @escaping @MainActor (ModelContainer) async throws -> Void = LibraryArtworkStorage.migrate,
        resumeFileRemovals: @escaping @MainActor (ModelContainer) -> Void
    ) {
        self.open = open
        self.migrate = migrate
        self.resumeFileRemovals = resumeFileRemovals
    }

    /// Windows share one attempt. Closing a window cannot cancel another window's preparation,
    /// and opening a new window after a failure must not trigger an implicit retry.
    func prepare(retry: Bool = false) async {
        guard readyContainer == nil, errorMessage == nil || retry else { return }
        if let preparation {
            await preparation.value
            return
        }
        errorMessage = nil
        let task = Task {
            defer { preparation = nil }
            do {
                let container = try await openIfNeeded()
                try await migrate(container)
                // An empty UI-test library cannot establish that the user's files are unreferenced.
                if !container.configurations.contains(where: \.isStoredInMemoryOnly) {
                    resumeFileRemovals(container)
                }
                readyContainer = container
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        preparation = task
        await task.value
    }

    private func openIfNeeded() async throws -> ModelContainer {
        // A failed artwork migration can resume on the same open store.
        if let openedContainer { return openedContainer }
        let container = try await open()
        openedContainer = container
        return container
    }
}

/// Do not create queries over legacy inline artwork until its resumable migration has finished.
struct LibraryPreparationView<Content: View>: View {
    let preparation: LibraryPreparation
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if let container = preparation.readyContainer {
                content().modelContainer(container)
            } else if let message = preparation.errorMessage {
                ContentUnavailableView {
                    Label("Could not prepare library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                    Text("Check access to the library and available storage, then try again.")
                } actions: {
                    Button("Retry") {
                        Task { await preparation.prepare(retry: true) }
                    }
                }
            } else {
                ProgressView("Preparing library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await preparation.prepare()
        }
    }
}
