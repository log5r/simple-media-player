import Foundation

extension PlayerViewModel {
    func configurePlaybackCallbacks() {
        audioEngine.onFinished = { [weak self] in
            // 停止・一時停止の直前に終端へ達した曲の通知では次の曲へ進まない
            guard let self, self.isPlaying, !self.isVideoMode else { return }
            self.next()
        }
        videoService.onFinished = { [weak self] in
            guard let self, isPlaying, isVideoMode else { return }
            next()
        }
        audioEngine.onError = { [weak self] failure in
            guard let self, !isVideoMode else { return }
            switch failure {
            case .preparation(let message): playbackFailed(message, needsReload: true)
            case .playback(let message): playbackFailed(message, needsReload: false)
            }
        }
        audioEngine.onFormatLoaded = { [weak self] duration, formatInfo in
            self?.duration = duration
            self?.formatInfo = formatInfo
        }
    }

    // Pause cancels the start request, but the selected video still loads for a later resume.
    func prepareVideo(url: URL, itemID: UUID) {
        let generation = playbackGeneration
        let videoService = videoService
        let isCurrent = { [weak self] in
            guard let self else { return false }
            return isVideoMode && playbackGeneration == generation && currentItem?.id == itemID
        }
        videoService.onError = { [weak self] message in
            if isCurrent() { self?.playbackFailed(message, needsReload: true) }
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
        // A synchronous playback error must be able to clear the playing state.
        isPlaying = true
        if isVideoMode {
            videoService.play()
        } else {
            audioEngine.play()
        }
    }
}
