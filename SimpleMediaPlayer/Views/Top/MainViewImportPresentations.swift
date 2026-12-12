import SwiftUI
import UniformTypeIdentifiers

extension MainView {
    func withImportPresentations<Content: View>(_ content: Content) -> some View {
        content
        .fileImporter(
            isPresented: $isImporterPresented, allowedContentTypes: [.movie, .data], allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                startImport(urls)
            case let .failure(error):
                pendingImportErrors.append(error.localizedDescription)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            startImport(urls, retainingSecurityScopedAccess: true)
            return true
        }
        // Another drop can finish while the previous result is still on screen.
        .onChange(of: importErrorMessage == nil && !pendingImportErrors.isEmpty, initial: true) { _, ready in
            guard ready, importErrorMessage == nil, !pendingImportErrors.isEmpty else { return }
            importErrorMessage = pendingImportErrors.removeFirst()
        }
        .alert("Import Error", isPresented: Binding(
            get: { importErrorMessage != nil }, set: { if !$0 { importErrorMessage = nil } }
        ), presenting: importErrorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
    }
}
