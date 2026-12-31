import AVFoundation
import Foundation
import NowPlaying
import SwiftData

/// A fixed position and wall-clock reference for the system to extrapolate.
struct NowPlayingPosition {
    var elapsed: TimeInterval = 0
    var timestamp = Date()
    var rate: Float?
}

extension PlayerViewModel: MediaSessionRepresentable {
    nonisolated var id: String { "local-playback" }

    var content: (any MediaContentRepresentable)? {
        guard let target = playbackTarget, target.matchesItem else { return nil }
        let item = target.item
        let artist = item.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return GenericContent(
            id: item.id.uuidString, title: item.title,
            subtitle: artist.isEmpty || artist == "Unknown Artist" ? nil : artist,
            type: item.isVideo ? .video : .audio,
            duration: duration.isFinite && duration > 0 ? .finite(duration) : nil,
            artwork: item.artworkID.map { artwork(for: $0, itemID: item.id) }
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        guard playbackTarget?.matchesItem == true else { return nil }
        let position = nowPlayingPosition
        let state: MediaPlaybackSnapshot.PlaybackState
        if interruption != nil {
            state = .interrupted
        } else if isPreparingPlayback || (isPlaying && position.rate == nil) {
            state = .buffering
        } else if isPlaying, let rate = position.rate {
            state = .playing(rate: rate)
        } else {
            state = isPaused ? .paused : .stopped
        }
        return MediaPlaybackSnapshot(
            state: state, defaultPlaybackRate: isVideoMode ? 1 : Float(playbackRate),
            elapsedTime: position.elapsed, timestamp: position.timestamp
        )
    }

    // Keep the UI's 30 Hz clock outside the observation scope of MediaSession.
    func anchorNowPlaying(at elapsed: TimeInterval? = nil) {
        var rate: Float?
        if isPlaying {
            if isVideoMode {
                let player = videoService.player
                if player.currentItem == nil {
                    rate = 1
                } else if player.timeControlStatus == .playing {
                    rate = player.rate
                }
            } else if audioEngine.hasStartedOutput {
                rate = Float(playbackRate)
            }
        }
        nowPlayingPosition = NowPlayingPosition(elapsed: elapsed ?? currentTime, rate: rate)
    }

    func observeVideoOutput() {
        let player = videoService.player
        guard isPlaying, let item = player.currentItem, let identity = playbackIdentity else { return }
        videoOutputObservation = player.observe(\.timeControlStatus, options: .new) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, isPlaying, playbackIdentity == identity, videoService.player === player,
                      player.currentItem === item else { return }
                anchorNowPlaying(at: videoService.currentTime)
            }
        }
    }

    private func artwork(for artworkID: UUID, itemID: UUID) -> Artwork {
        let generation = playbackGeneration
        return Artwork(id: artworkID.uuidString) { [weak self] size in
            guard let self else { throw CancellationError() }
            let side = max(size.width, size.height)
            let image = try await self.nowPlayingArtwork(
                artworkID, itemID: itemID, generation: generation,
                pixels: side.isFinite && side > 0 ? Int(min(side.rounded(.up), 600)) : 600
            )
            switch image {
            case .decoded(let image): return try ArtworkRepresentation(cgImage: image)
            case .transient(let data): return try ArtworkRepresentation(data: data)
            }
        }
    }

    enum NowPlayingArtwork: Sendable {
        case decoded(CGImage)
        case transient(Data)
    }

    func nowPlayingArtwork(
        _ artworkID: UUID, itemID: UUID, generation: UInt64, pixels: Int,
        loader: LibraryArtworkLoader = .shared
    ) async throws -> NowPlayingArtwork {
        func isCurrent() -> Bool {
            !Task.isCancelled && playbackGeneration == generation && playbackTarget?.reference.id == itemID
                && playbackTarget?.matchesItem == true && currentItem?.artworkID == artworkID
        }
        guard isCurrent(), let item = currentItem else { throw CancellationError() }
        if let context = item.modelContext {
            let image = try await loader.image(for: artworkID, in: context, maxPixelSize: pixels)
            guard isCurrent() else { throw CancellationError() }
            if let image { return .decoded(image) }
        } else if let data = item.artworkData {
            // Transient Music selections already hold a thumbnail, with no SwiftData store.
            return .transient(data)
        }
        throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
    }
}
