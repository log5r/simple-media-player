import AVFoundation
import Foundation

/// One instance per AVPlayerItem. Menu actions can outlive the view that presented them.
@MainActor
@Observable
final class VideoTrackSelection {
    struct Groups {
        let audio: AVMediaSelectionGroup?
        let subtitles: AVMediaSelectionGroup?
    }

    struct Choices {
        let group: AVMediaSelectionGroup
        let options: [AVMediaSelectionOption]
        let selected: AVMediaSelectionOption?
        let canDisable: Bool

        init?(item: AVPlayerItem, group: AVMediaSelectionGroup?, subtitles: Bool) {
            guard let group else { return nil }
            options = item.selectableMediaSelectionOptions(in: group).filter(\.isPlayable)
            canDisable = subtitles && group.allowsEmptySelection
            guard options.count > (canDisable ? 0 : 1) else { return nil }
            self.group = group
            selected = item.currentMediaSelection.selectedMediaOption(in: group)
        }
    }

    typealias Loader = @MainActor (AVAsset) async -> Groups

    static func loadGroups(for asset: AVAsset) async -> Groups {
        let audio = try? await asset.loadMediaSelectionGroup(for: .audible)
        let subtitles = try? await asset.loadMediaSelectionGroup(for: .legible)
        return Groups(audio: audio, subtitles: subtitles)
    }

    private(set) var audio: Choices?
    private(set) var subtitles: Choices?
    private weak var item: AVPlayerItem?
    private var groups: Groups?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(item: AVPlayerItem, loader: @escaping Loader) {
        self.item = item
        task = Task { [weak self] in
            let groups = await loader(item.asset)
            guard !Task.isCancelled, self?.item === item else { return }
            let changes = NotificationCenter.default.notifications(
                named: AVPlayerItem.mediaSelectionDidChangeNotification, object: item
            ).map { _ in () }
            self?.groups = groups
            self?.refresh()
            for await _ in changes {
                guard !Task.isCancelled, self?.item === item else { return }
                self?.refresh()
            }
        }
    }

    deinit { task?.cancel() }

    func invalidate() {
        task?.cancel()
        item = nil
        groups = nil
        audio = nil
        subtitles = nil
    }

    func select(_ option: AVMediaSelectionOption?, in choices: Choices) {
        guard let item, choices.group === groups?.audio || choices.group === groups?.subtitles else { return }
        if let option {
            guard option.isPlayable, item.selectableMediaSelectionOptions(in: choices.group).contains(option)
            else { return }
        } else if !choices.canDisable {
            return
        }
        item.select(option, in: choices.group)
        refresh()
    }

    private func refresh() {
        guard let item, let groups else { return }
        audio = Choices(item: item, group: groups.audio, subtitles: false)
        subtitles = Choices(item: item, group: groups.subtitles, subtitles: true)
    }
}
