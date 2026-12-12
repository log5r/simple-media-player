import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct MediaImportConsistencyTests {
    @Test func replacementBeforeCopyIsRejectedAndBothTracksCanBeImportedAgain() async throws {
        let recorder = ImportOperationRecorder()
        let fixture = try InspectionFixture(recorder: recorder, copyFile: { source, destination, shouldStop in
            if source.lastPathComponent == "incoming.wav" {
                try replaceSource(source, with: "second.wav")
            }
            try ManagedFileCopier.copy(from: source, to: destination, shouldStop: shouldStop)
        })
        defer { fixture.remove() }
        let tracks = try makeTracks(in: fixture)
        let service = fixture.service
        let failed = await service.importFiles(from: [tracks.incoming], into: fixture.context, existingItems: [])

        #expect(failed.createdCount == 0)
        #expect(failed.duplicateCount == 0)
        let reason = L10n.string("The file changed during import. Try importing it again.")
        #expect(failed.errors == ["incoming.wav: \(reason)"])
        #expect(try fixture.savedItemCount() == 0)
        #expect(try fixture.managedFiles().isEmpty)
        #expect(fixture.pendingRemovals().isEmpty)
        #expect(recorder.calls(.makeBookmark).isEmpty)
        #expect(recorder.removals().map(\.wasJournaled) == [true])

        let retry = await service.importFiles(
            from: [tracks.first, tracks.second, tracks.first, tracks.second], into: fixture.context, existingItems: []
        )
        #expect(retry.createdCount == 2)
        #expect(retry.duplicateCount == 2)
        #expect(retry.errors.isEmpty)
        let reloaded = try ModelContext(fixture.container).fetch(FetchDescriptor<MediaItem>())
        #expect(reloaded.count == 2)
        for item in reloaded {
            let copy = fixture.mediaDirectory.appendingPathComponent(item.fileName)
            let source = item.title == "First" ? tracks.first : tracks.second
            #expect(item.importFingerprint == (try MediaImportFingerprint.read(from: copy).value))
            #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
            #expect(abs(item.duration - (item.title == "First" ? 0.1 : 0.2)) < 0.001)
        }
        #expect(Set(reloaded.map(\.title)) == ["First", "Second"])
    }

    @Test(arguments: [false, true])
    func temporaryReplacementCannotChangeMetadataOrLegacyDuplicateDetection(hasLegacyCopy: Bool) async throws {
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder(), readFingerprint: { url in
            let fingerprint = try MediaImportFingerprint.read(from: url)
            if url.lastPathComponent == "incoming.wav" { try replaceSource(url, with: "second.wav") }
            return fingerprint
        }, copyFile: { source, destination, shouldStop in
            // Both fingerprints see the first track. Any inspection of the source sees the second.
            try replaceSource(source, with: "first.wav")
            try ManagedFileCopier.copy(from: source, to: destination, shouldStop: shouldStop)
            try replaceSource(source, with: "second.wav")
        })
        defer { fixture.remove() }
        let tracks = try makeTracks(in: fixture)
        if hasLegacyCopy {
            let existing = try fixture.insertManagedCopy(of: tracks.first)
            existing.importFingerprint = nil
            try fixture.context.save()
        }
        let summary = await fixture.service.importFiles(
            from: [tracks.incoming], into: fixture.context, existingItems: []
        )

        #expect(summary.errors.isEmpty)
        #expect(try fixture.managedFiles().count == 1)
        let item = try #require(fixture.items().first)
        let copy = fixture.mediaDirectory.appendingPathComponent(item.fileName)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: tracks.first))
        #expect(item.importFingerprint == (try MediaImportFingerprint.read(from: copy).value))
        if hasLegacyCopy {
            #expect(summary.duplicateCount == 1)
            #expect(summary.createdCount == 0)
            return
        }
        #expect(summary.createdCount == 1)
        #expect(item.title == "First")
        #expect(abs(item.duration - 0.1) < 0.001)
    }

    @Test func aCopiedSymbolicLinkCannotRemainDependentOnTheSource() async throws {
        let fixture = try InspectionFixture(recorder: ImportOperationRecorder(), copyFile: { source, destination, _ in
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
        })
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "song.wav")
        let summary = await fixture.service.importFiles(from: [source], into: fixture.context, existingItems: [])

        #expect(summary.errors.count == 1)
        #expect(summary.createdCount == 0)
        #expect(try fixture.savedItemCount() == 0)
        #expect(try fixture.managedFiles().isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    private struct Tracks {
        let first: URL
        let second: URL
        let incoming: URL
    }

    private func makeTracks(in fixture: InspectionFixture) throws -> Tracks {
        let first = try fixture.makeAudio(named: "first.wav")
        let second = try fixture.makeAudio(named: "second.wav", amplitude: 0.2, frameCount: 8_820)
        for (file, title) in [(first, "First"), (second, "Second")] {
            try WAVMetadataWriter.write(
                MediaMetadataEditDraft(title: title, artist: "", album: "", genre: ""), to: file
            )
        }
        let incoming = fixture.directory.appendingPathComponent("incoming.wav")
        try FileManager.default.copyItem(at: first, to: incoming)
        return Tracks(first: first, second: second, incoming: incoming)
    }
}

private nonisolated func replaceSource(_ source: URL, with fileName: String) throws {
    let replacement = source.deletingLastPathComponent().appendingPathComponent(fileName)
    try Data(contentsOf: replacement).write(to: source, options: .atomic)
}
