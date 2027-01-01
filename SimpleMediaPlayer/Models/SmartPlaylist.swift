import CoreData
import Foundation
import SwiftData

extension Playlist {
    var isSmart: Bool { smartRulesData != nil }

    var smartRules: LibraryListRequest? {
        guard let smartRulesData else { return nil }
        return try? JSONDecoder().decode(LibraryListRequest.self, from: smartRulesData)
    }

    var icon: String { isSmart ? "gearshape.2" : "music.note.list" }
}

/// Keep the editor detached until Save. A failed save rolls back only this operation,
/// including inserted/deleted models, and the projection observes the restored rules.
@MainActor
struct SmartPlaylistStore {
    let context: ModelContext
    var save: (ModelContext) throws -> Void = { try $0.save() }

    @discardableResult
    func store(name: String, rules: LibraryListRequest, editing target: Playlist? = nil) throws -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, rules.searchFilter.bpmRange != nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        if let target { try validate(target) }
        let data = try JSONEncoder().encode(rules)
        let playlist = target ?? Playlist(name: trimmed)
        try commit {
            playlist.name = trimmed
            playlist.smartRulesData = data
            if target == nil { context.insert(playlist) }
        }
        return playlist
    }

    func delete(_ playlist: Playlist) throws {
        try validate(playlist)
        try commit { context.delete(playlist) }
    }

    private func validate(_ playlist: Playlist) throws {
        guard playlist.modelContext === context, !playlist.isDeleted, playlist.isSmart else {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    private func commit(_ change: () -> Void) throws {
        if context.hasChanges { try context.save() }
        change()
        do {
            try save(context)
        } catch {
            context.processPendingChanges()
            context.rollback()
            throw error
        }
    }
}
