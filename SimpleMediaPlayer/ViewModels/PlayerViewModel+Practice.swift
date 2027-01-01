import Foundation

extension PlayerViewModel {
    var canPractice: Bool {
        !isVideoMode && !needsReload && formatInfo.sampleRateHz != nil && duration.isFinite && duration > 0
            && playbackTarget?.matchesItem == true
    }

    func seek(to time: TimeInterval) {
        guard time.isFinite else { return }
        let target = max(0, min(duration, time))
        overrideVideoResume()
        sectionSeek = nil
        currentTime = target
        if let loop = practice.active, !loop.contains(target) { practice.active = nil }
        anchorNowPlaying()
        guard !needsReload, pendingMediaLoad == nil else { return }
        if isVideoMode {
            videoService.seek(to: target)
        } else {
            listeningHistory.pause(playbackTarget)
            audioEngine.seek(to: target, autoPlay: isPlaying, loop: practice.active)
            // Re-arm on output start. Scrubbing can reuse an open which has not yet
            // been handed to the player node.
            nextAudio?.reservation?.cancel()
            nextAudio?.reservation = nil
            if nextAudio?.audio?.wasConsumed == true {
                nextAudio = nil
                updateAudioPreload()
            }
        }
        // Invalidate chunks scheduled for the position before this seek.
        resetVisualizationInput()
    }

    func markPracticePoint(_ point: PracticeLoop.Endpoint) {
        guard canPractice else { return }
        let wasLooping = practice.active != nil
        practice.set(point, at: currentTime, analysis: musicAnalysis.result)
        if wasLooping { seek(to: currentTime) }
    }

    func startPracticeLoop(_ selection: PracticeLoop.Selection? = nil) {
        guard canPractice else { return }
        if let selection {
            // Take a snapshot on the button press. Later analysis cannot change a manual edit.
            guard let bounds = musicAnalysis.result?.practiceRange(selection, at: currentTime),
                  bounds.upperBound <= duration else { return }
            practice.start = bounds.lowerBound
            practice.end = bounds.upperBound
            practice.selection = selection
        }
        guard let range = practice.range(duration: duration) else { return }
        practice.active = range
        seek(to: range.lowerBound)
    }

    func endPracticeLoop(clear: Bool = false) {
        let wasLooping = practice.active != nil
        practice.active = nil
        if clear {
            practice.start = nil
            practice.end = nil
            practice.selection = nil
        }
        if wasLooping { seek(to: currentTime) }
    }
}
