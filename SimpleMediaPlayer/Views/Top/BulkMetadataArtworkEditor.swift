import SwiftUI

struct BulkMetadataArtworkEditor: View {
    @Binding var appliesArtwork: Bool
    let artworkData: Data?
    let loadError: String?
    let selectArtwork: () -> Void
    let removeArtwork: () -> Void

    var body: some View {
        let artwork = ArtworkView(data: artworkData, isVideo: false, size: 88)
        HStack(alignment: .top, spacing: 14) {
            Toggle(L10n.string("Artwork"), isOn: $appliesArtwork)
                .labelsHidden()
            Text("Artwork")
                .foregroundStyle(.secondary)
                .frame(width: 130, alignment: .trailing)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    artwork
                    actions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 12) {
                    artwork
                    actions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(L10n.string(artworkData == nil ? "Add Image…" : "Replace Image…"), action: selectArtwork)
            Button("Remove", role: .destructive, action: removeArtwork)
            if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}
