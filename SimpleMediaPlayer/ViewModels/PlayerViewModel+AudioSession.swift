import Foundation

extension PlayerViewModel {
    // Pause cancels the start request, but the selected video still loads for a later resume.
    func prepareVideo(url: URL, itemID: UUID) {
        let generation = playbackGeneration
        let videoService = videoService
        let isCurrent = { [weak self] in
            guard let self else { return false }
            return isVideoMode && playbackGeneration == generation && currentItem?.id == itemID
        }
        videoService.onFormatLoaded = { [weak self] info in
            if isCurrent() { self?.formatInfo = info }
        }
        pendingVideoLoad = Task { [weak self] in
            guard isCurrent() else { return }
            await videoService.load(url: url)
            guard let self, isCurrent() else { return }
            if videoService.duration > 0 { duration = videoService.duration }
            pendingVideoLoad = nil
            // The playback clock holds the last seek made while the new item was loading.
            if currentTime > 0 { seek(to: currentTime) }
        }
    }

    func cancelPendingPlaybackStart() {
        pendingPlaybackStart?.cancel()
        pendingPlaybackStart = nil
        isPreparingPlayback = false
    }

    func requestPlaybackStart() {
        cancelPendingPlaybackStart()
        guard let itemID = currentItem?.id else { return }
        if audioSession.isReady, pendingVideoLoad == nil {
            playPreparedMedia()
            return
        }
        let generation = playbackGeneration
        let transport = transportGeneration
        let videoLoad = pendingVideoLoad
        let audioSession = audioSession
        isPreparingPlayback = true
        pendingPlaybackStart = Task { [weak self] in
            do {
                try await audioSession.prepare()
                await videoLoad?.value
                guard !Task.isCancelled, let self,
                      playbackGeneration == generation, transportGeneration == transport,
                      currentItem?.id == itemID else { return }
                pendingPlaybackStart = nil
                isPreparingPlayback = false
                playPreparedMedia()
            } catch {
                guard !Task.isCancelled, let self,
                      playbackGeneration == generation, transportGeneration == transport,
                      currentItem?.id == itemID else { return }
                pendingPlaybackStart = nil
                isPreparingPlayback = false
                errorMessage = error.localizedDescription
                isPlaying = false
            }
        }
    }

    private func playPreparedMedia() {
        if isVideoMode {
            videoService.play()
        } else {
            audioEngine.play()
        }
        isPlaying = true
    }
}
