import Foundation

extension PlayerViewModel {
    func configurePlaybackCallbacks() {
        musicAnalysis.instruments.onStart = { [weak self] in self?.trackTransientAnalysis($0) }
        audioEngine.onOutputStarted = { [weak self] in
            guard let self, isPlaying, !isVideoMode, pendingMediaLoad == nil else { return }
            listeningHistory.observe(playbackTarget, output: true)
            anchorNowPlaying(at: audioEngine.currentTime)
            prepareGaplessPlayback()
        }
        audioEngine.onError = { [weak self] failure in
            guard let self, !isVideoMode, pendingMediaLoad == nil, !needsReload else { return }
            switch failure {
            case .preparation(let message): playbackFailed(message, needsReload: true)
            case .playback(let message): playbackFailed(message, needsReload: false)
            }
        }
        audioEngine.onFormatLoaded = { [weak self] duration, formatInfo in
            guard let self, !isVideoMode, pendingMediaLoad == nil, !needsReload else { return }
            self.duration = duration
            self.formatInfo = formatInfo
        }
    }

    // Pause cancels only the start. The selected file can finish loading and receive the latest seek.
    func prepareMedia(for target: MediaFileTarget, preload: AudioPreload?) {
        let generation = playbackGeneration
        let title = target.item.title
        let isCurrent: @MainActor () -> Bool = { [weak self, weak item = target.item] in
            guard let self, let item else { return false }
            return playbackGeneration == generation && currentItem === item
        }
        pendingMediaLoad = Task { [weak self, libraryService] in
            guard isCurrent() else { return }
            let url: URL
            do {
                url = try await libraryService.playbackURL(for: target, preload: preload)
            } catch {
                guard let self, isCurrent() else { return }
                clearCurrentItem()
                if !(error is CancellationError) { errorMessage = L10n.format("Could not open file: %@", title) }
                return
            }
            guard let self, isCurrent(), !Task.isCancelled else { return }
            if isVideoMode {
                await loadVideo(url, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                guard target.matchesItem else {
                    clearCurrentItem()
                    return
                }
                duration = videoService.duration > 0 ? videoService.duration : duration
            } else {
                loadAudio(url, preload: preload?.url == url ? preload : nil)
            }
            pendingMediaLoad = nil
            if currentTime > 0 { seek(to: currentTime) }
        }
    }

    private func loadAudio(_ url: URL, preload: AudioPreload?) {
        trackTransientAnalysis(musicAnalysis.load(url: url, target: playbackTarget))
        audioEngine.load(url: url, preload: preload)
    }

    func trackTransientAnalysis(_ analysis: Task<Void, Never>?) {
        guard isPlayingTransientItem, let analysis else { return }
        // A queued library track may outlive cancelled Music cache writes, including optional analyses.
        let previous = transientAnalysis
        transientAnalysis = Task {
            await previous?.value
            await analysis.value
        }
    }

    private func loadVideo(_ url: URL, isCurrent: @escaping @MainActor () -> Bool) async {
        videoService.onError = { [weak self] message in
            if isCurrent() { self?.playbackFailed(message, needsReload: true) }
        }
        videoService.onFormatLoaded = { [weak self] info in
            if isCurrent() { self?.formatInfo = info }
        }
        await videoService.load(url: url)
    }

    func cancelPendingPlaybackStart() {
        pendingPlaybackStart?.cancel()
        pendingPlaybackStart = nil
        isPreparingPlayback = false
    }

    func requestPlaybackStart() {
        cancelPendingPlaybackStart()
        guard let target = playbackTarget else { return }
        if audioSession.isReady, pendingMediaLoad == nil {
            playPreparedMedia()
            return
        }
        let generation = playbackGeneration
        let transport = transportGeneration
        let mediaLoad = pendingMediaLoad
        let audioSession = audioSession
        isPreparingPlayback = true
        pendingPlaybackStart = Task { [weak self] in
            let failure: Error?
            do {
                try await audioSession.prepare()
                guard !Task.isCancelled, self?.playbackGeneration == generation,
                      self?.transportGeneration == transport, self?.currentItem === target.item else { return }
                if let self { nowPlayingPublisher?.publish(self) }
                await mediaLoad?.value
                failure = nil
            } catch {
                failure = error
            }
            guard !Task.isCancelled, let self,
                  playbackGeneration == generation, transportGeneration == transport,
                  currentItem === target.item else { return }
            pendingPlaybackStart = nil
            isPreparingPlayback = false
            if let failure {
                errorMessage = failure.localizedDescription
                isPlaying = false
            } else {
                playPreparedMedia()
            }
        }
    }

    private func playPreparedMedia() {
        // The file may have changed while waiting for session activation or paused at the ready state.
        guard playbackTarget?.matchesItem == true else {
            clearCurrentItem()
            return
        }
        guard !offerVideoResume() else { return }
        observePlaybackFinish()
        // A synchronous playback error must be able to clear the playing state.
        isPlaying = true
        if isVideoMode {
            videoService.play()
            observeVideoOutput()
        } else {
            audioEngine.play()
        }
        anchorNowPlaying()
        if isPlaying { nowPlayingPublisher?.publish(self) }
    }
}
