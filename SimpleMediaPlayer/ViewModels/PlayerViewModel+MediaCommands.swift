import Foundation
import NowPlaying
import SwiftData

struct PlaybackCommands {
    enum Action { case play, pause, toggle, previous, next, seek }

    let identity: PlaybackIdentity
    let actions: Set<Action>
    let previousID: UUID?
    let nextID: UUID?
}

extension PlayerViewModel {
    var availableCommands: PlaybackCommands? {
        guard let identity = playbackIdentity else { return nil }
        var actions: Set<PlaybackCommands.Action> = []
        if canPause { actions.insert(.pause) }
        if canResume, videoResume.prompt == nil { actions.insert(.play) }
        if !actions.isEmpty { actions.insert(.toggle) }
        if duration.isFinite, duration > 0 { actions.insert(.seek) }

        func entryID(_ index: Int?) -> UUID? {
            guard let index else { return nil }
            let entry = playbackQueue.entries[index]
            return entry.item.isDeleted ? nil : entry.id
        }
        let previousID = entryID(playbackQueue.previousIndex)
        let nextID = entryID(playbackQueue.nextIndex)
        if canPlayPrevious, previousID != nil || !canSkipToPrevious { actions.insert(.previous) }
        if nextID != nil { actions.insert(.next) }
        return PlaybackCommands(identity: identity, actions: actions, previousID: previousID, nextID: nextID)
    }

    var commands: [MediaCommand] {
        guard let offered = availableCommands else { return [] }
        let perform: @MainActor (PlaybackCommands.Action, TimeInterval?) throws -> Void = { [weak self] action, time in
            guard let self else { throw MediaSessionError.sessionInvalidated }
            try performCommand(action, offered: offered, time: time)
        }
        var commands: [MediaCommand] = []
        if offered.actions.contains(.play) { commands.append(.play { try perform(.play, nil) }) }
        if offered.actions.contains(.pause) { commands.append(.pause { try perform(.pause, nil) }) }
        if offered.actions.contains(.toggle) { commands.append(.togglePlayPause { try perform(.toggle, nil) }) }
        if offered.actions.contains(.previous) { commands.append(.previous { try perform(.previous, nil) }) }
        if offered.actions.contains(.next) { commands.append(.next { try perform(.next, nil) }) }
        if offered.actions.contains(.seek) { commands.append(.seekToPosition { try perform(.seek, $0) }) }
        return commands
    }

    func performCommand(
        _ action: PlaybackCommands.Action, offered: PlaybackCommands, time: TimeInterval? = nil
    ) throws {
        guard let current = availableCommands, current.identity == offered.identity,
              offered.actions.contains(action), current.actions.contains(action) else {
            throw MediaSessionError.invalidState
        }
        switch action {
        case .play: resume()
        case .pause: pause()
        case .toggle: togglePlayPause()
        case .next:
            guard current.nextID == offered.nextID else { throw MediaSessionError.invalidState }
            next()
        case .previous:
            guard current.previousID == offered.previousID else { throw MediaSessionError.invalidState }
            previous()
        case .seek:
            guard let time, time.isFinite else { throw MediaSessionError.invalidState }
            seek(to: time)
        }
    }
}
