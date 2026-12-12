import SwiftUI

extension MainView {
    func withExportPresentations<Content: View>(_ content: Content) -> some View {
        content
        .modifier(aacLyricsPrompt(onDeck: false))
        .alert(
            exportAlertTitle,
            isPresented: $exportResultPresented
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportResultMessage)
        }
        .alert("Create AAC Version", isPresented: aacResultPresentation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(aacVersionResultMessage)
        }
        #if os(iOS)
        .sheet(item: $phoneExport.sheet, onDismiss: finishExportSheet, content: { sheet in
            switch sheet {
            case let .names(plan):
                exportNamesView(plan)
            case let .share(export):
                IPhoneShareSheet(export: export) { phoneExport.finishSharing($0) }
            }
        })
        #endif
        #if os(macOS)
        .sheet(item: $pendingExportPlan, onDismiss: finishExportSheet, content: { plan in
            exportNamesView(plan)
        })
        #endif
    }

    func aacLyricsPrompt(onDeck: Bool) -> some ViewModifier {
        #if os(iOS)
        let active = isPhoneDeckPresented == onDeck
        #else
        let active = true
        #endif
        return AACLyricsPrompt(pending: $pendingAACLyrics, active: active, export: exportAACVersion)
    }
}

/// The library and the full-screen phone player share the same request, even if playback moves on.
struct AACLyricsPrompt: ViewModifier {
    struct Request {
        let item: MediaItem
        let title: String
        let lyrics: AppOnlyLyrics
    }

    @Binding var pending: Request?
    let active: Bool
    let export: (MediaItem, CopyLyricsPolicy) -> Void

    func body(content: Content) -> some View {
        content.alert("Embed lyrics in the AAC file?", isPresented: Binding(
            get: { active && pending != nil },
            set: { if !$0 && active { pending = nil } }
        ), presenting: pending) { request in
            Button("App Only") { export(request.item, .appOnly) }
            Button("Embed in File") { export(request.item, .embed(request.lyrics)) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(L10n.format(
                "If you share the AAC version of “%@”, recipients can read embedded lyrics.", request.title
            ))
        }
    }
}
