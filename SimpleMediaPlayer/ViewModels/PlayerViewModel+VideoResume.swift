import Foundation

enum VideoResumeState {
    struct Request: Equatable {
        // Cancelling and pressing Play again offers a new choice for the same load.
        let id = UUID()
        let itemID: UUID
        let generation: UInt64
        let title: String
        let time: TimeInterval
    }

    case idle
    case checking
    case offered(Request)
    case active

    var prompt: Request? {
        guard case let .offered(request) = self else { return nil }
        return request
    }

    var shouldCheckOnRetry: Bool {
        switch self {
        case .checking, .offered: true
        case .idle, .active: false
        }
    }
}

extension PlayerViewModel {
    private var libraryVideoID: UUID? {
        // A successful library deletion invalidates the SwiftData model before the player stops.
        guard isVideoMode, let target = playbackTarget, target.matchesItem,
              target.item.isInLibrary, !isPlayingTransientItem else { return nil }
        return target.reference.id
    }

    func beginVideoResumeSession(allowResume: Bool) {
        guard libraryVideoID != nil else { return }
        videoResume = allowResume ? .checking : .active
    }

    /// Read once, after loading the selected movie. Only the loaded duration can validate
    /// a position saved before a file was shortened. A seek during preparation wins, even at zero.
    func offerVideoResume() -> Bool {
        if case .offered = videoResume { return true }
        guard case .checking = videoResume, let id = libraryVideoID else { return false }
        videoResume = .active
        let time = VideoResumePosition.seconds(for: id)
        let length = videoService.duration
        guard length.isFinite, length > 0, time > 0 else { return false }
        guard time < length else {
            VideoResumePosition.remove(for: id)
            return false
        }
        videoResume = .offered(.init(
            itemID: id, generation: playbackGeneration, title: currentItem?.title ?? "", time: time
        ))
        return true
    }

    func chooseVideoStart(_ request: VideoResumeState.Request, fromBeginning: Bool) {
        guard videoResume.prompt == request, request.generation == playbackGeneration,
              request.itemID == libraryVideoID else { return }
        videoResume = .active
        if !fromBeginning, request.time < videoService.duration {
            seek(to: request.time)
        } else {
            VideoResumePosition.remove(for: request.itemID)
        }
        resume()
    }

    func cancelVideoResume(_ request: VideoResumeState.Request) {
        if videoResume.prompt == request { videoResume = .checking }
    }

    func overrideVideoResume() {
        switch videoResume {
        case .checking, .offered: videoResume = .active
        case .active, .idle: break
        }
    }

    func saveVideoPosition() {
        // Pausing while the file is loading or leaving a prompt unanswered must not
        // overwrite a saved position with the initial zero on the playback clock.
        guard case .active = videoResume, let id = libraryVideoID else { return }
        // The last timer sample can precede an end notification that is still awaiting delivery.
        if videoService.hasReachedNaturalEnd { return VideoResumePosition.remove(for: id) }
        guard duration.isFinite, duration > 0 else { return }
        VideoResumePosition.save(currentTime < duration ? currentTime : 0, for: id)
    }

    func failVideoResumeSession() {
        // A failure before the first start must dismiss the old prompt without losing
        // the choice on retry. Once playback began, retry uses the player's current time.
        if videoResume.shouldCheckOnRetry {
            videoResume = .checking
        } else {
            saveVideoPosition()
        }
    }

    func endVideoResumeSession(finished: Bool = false) {
        if case .idle = videoResume { return }
        if finished, let id = libraryVideoID {
            VideoResumePosition.remove(for: id)
        } else {
            saveVideoPosition()
        }
        // The subsequent stop or queue advance must not recreate a completed movie's position.
        videoResume = .idle
    }
}
