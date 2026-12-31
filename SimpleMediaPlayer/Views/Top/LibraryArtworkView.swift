import CoreGraphics
import SwiftData
import SwiftUI

struct LibraryItemArtworkView: View {
    let item: MediaItem
    let libraryService: LibraryService

    var body: some View {
        Group {
            if item.needsVideoThumbnail {
                let target = MediaFileTarget(item)
                LibraryVideoThumbnailView(target: target, libraryService: libraryService)
                    .id(target.reference)
            } else {
                LibraryArtworkView(artworkID: item.artworkID, isVideo: item.isVideo, maxPixelSize: 96)
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(.rect(cornerRadius: 3))
    }
}

private struct LibraryVideoThumbnailView: View {
    let target: MediaFileTarget
    let libraryService: LibraryService
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(image, scale: 1, label: Text("Video thumbnail"))
                    .resizable()
                    .scaledToFill()
                    .accessibilityIdentifier("libraryVideoThumbnail")
            } else {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Video")
            }
        }
        .task(priority: .utility) {
            let result = await libraryService.videoThumbnails.image(for: target, in: libraryService)
            guard !Task.isCancelled, target.isCurrent(in: libraryService),
                  target.item.needsVideoThumbnail else { return }
            image = result
        }
        .onDisappear { image = nil }
    }
}

struct LibraryArtworkView: View {
    let artworkID: UUID?
    var isVideo = false
    var maxPixelSize = 600
    var contentMode: ContentMode = .fill

    @Environment(\.modelContext) private var modelContext
    @State private var image: CGImage?
    @State private var loadedRequest: ArtworkRequest?
    @State private var loadRequestID: UUID?

    var body: some View {
        Group {
            if loadedRequest == request, let image {
                Image(image, scale: 1, label: Text("Artwork"))
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .accessibilityIdentifier("libraryArtworkImage")
                    #if DEBUG
                    .preference(key: LibraryArtworkDiagnostics.LoadedCount.self, value: 1)
                    #endif
            } else {
                Image(systemName: isVideo ? "film" : "music.note")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: request) {
            await loadImage()
        }
        .onDisappear {
            loadRequestID = nil
            image = nil
            loadedRequest = nil
        }
    }

    private var request: ArtworkRequest {
        ArtworkRequest(artworkID: artworkID, maxPixelSize: maxPixelSize)
    }

    private func loadImage() async {
        let request = request
        let requestID = UUID()
        loadRequestID = requestID
        image = nil
        loadedRequest = nil
        guard let artworkID = request.artworkID else { return }

        let loadedImage = try? await LibraryArtworkLoader.shared.image(
            for: artworkID,
            in: modelContext,
            maxPixelSize: request.maxPixelSize
        )
        guard Task.isCancelled == false, loadRequestID == requestID else { return }
        image = loadedImage
        loadedRequest = request
    }
}

private struct ArtworkRequest: Equatable {
    let artworkID: UUID?
    let maxPixelSize: Int
}
