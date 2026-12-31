import Foundation
import SwiftData

extension PlayerViewModel {
    func isTransientItem(_ item: MediaItem) -> Bool {
        transientSession?.contains(item.id) == true
    }

    var isPlayingTransientItem: Bool {
        currentItem.map(isTransientItem) == true
    }

    func enqueue(_ item: MediaItem, at placement: PlaybackQueue.Placement) {
        guard !item.isDeleted else { return }
        playbackQueue.insert(item, at: placement)
        // Make an idle queue available in the dock without starting playback.
        if currentItem == nil { loadCurrentEntry(startImmediately: false) }
    }

    func removeDeletedItems(_ ids: Set<UUID>) {
        listeningHistory.remove(ids)
        similarityRevision &+= 1
        if let currentID = playbackTarget?.reference.id, ids.contains(currentID) {
            clearCurrentItem()
        } else {
            playbackQueue.removeDeletedItems(ids)
        }
    }

    func playQueueEntry(_ id: UUID) {
        guard let index = playbackQueue.entries.firstIndex(where: { $0.id == id }) else { return }
        playQueueIndex(index)
    }

    func next() {
        guard let index = playbackQueue.nextIndex else { return stop() }
        playQueueIndex(index)
    }

    func previous() {
        guard currentTime < 3, let index = playbackQueue.previousIndex else { return seek(to: 0) }
        playQueueIndex(index)
    }

    private func playQueueIndex(_ index: Int, allowResume: Bool = true) {
        let preload = preloadForSelection(at: index)
        playbackQueue.select(index)
        loadCurrentEntry(allowResume: allowResume, preload: preload)
    }

    /// The engines also check their own segment/seek IDs. Bind each callback to the particular
    /// start so a delayed finish cannot restart a paused, reloaded or replaced occurrence.
    func observePlaybackFinish() {
        let generation = playbackGeneration
        let transport = transportGeneration
        let video = isVideoMode
        let finish = { @MainActor [weak self] in
            guard let self, self.isPlaying, self.isVideoMode == video, self.practice.active == nil,
                  self.playbackGeneration == generation, self.transportGeneration == transport else { return }
            if video { self.endVideoResumeSession(finished: true) }
            guard let index = self.playbackQueue.automaticNextIndex else { return self.stop() }
            let restarting = index == self.playbackQueue.currentIndex
            self.playQueueIndex(index, allowResume: !restarting)
        }
        if video {
            videoService.onFinished = finish
        } else {
            audioEngine.onFinished = finish
        }
    }
}
