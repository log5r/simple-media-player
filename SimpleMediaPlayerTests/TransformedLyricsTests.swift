import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct TransformedLyricsTests {
    @Test(arguments: [false, true], ["Private notes", ""])
    func lyricsSurviveReloadAndConversionWithoutChangingTheirVisibility(
        embedInFile: Bool, lyrics: String
    ) async throws {
        let fixture = try TransformedExportFixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.sourceURL)
        _ = try writeAudio(named: fixture.sourceURL.lastPathComponent, in: fixture.mediaDirectory,
                           formatID: kAudioFormatLinearPCM)
        try await fixture.service.saveLyrics(
            lyrics, for: fixture.source, embedInFile: embedInFile, in: fixture.context
        )
        let displayed = lyrics.isEmpty ? nil : lyrics
        let embedded = embedInFile ? displayed : nil
        #expect(try AdditionalAudioMetadata.read(from: fixture.sourceURL).lyrics == embedded)

        let context = ModelContext(fixture.container)
        let source = try #require(context.fetch(FetchDescriptor<MediaItem>()).first)
        let exporter = TransformedTrackExporter(temporaryDirectory: fixture.renderDirectory)
        let aac = try await exporter.export(
            item: source, title: "AAC", format: .aac, pitchSemitones: 0, rate: 1,
            libraryService: fixture.service, context: context
        )
        let aacFile = fixture.mediaDirectory.appendingPathComponent(aac.fileName)
        let tags = try #require(try MP4MetadataReader.read(from: aacFile))
        #expect(tags.values.title == "AAC")
        #expect(tags.lyrics == embedded)

        let reopened = ModelContext(fixture.container)
        let copy = try #require(reopened.fetch(FetchDescriptor<MediaItem>()).first { $0.id == aac.id })
        #expect(copy.lyricsRaw == displayed)
        #expect(copy.hasEditedLyrics)
        #expect(copy.lyricsEmbeddedInFile == embedInFile)
        let adjusted = try await exporter.export(
            item: copy, title: "Adjusted", format: .wav, pitchSemitones: 1, rate: 1.1,
            libraryService: fixture.service, context: reopened
        )
        let adjustedFile = fixture.mediaDirectory.appendingPathComponent(adjusted.fileName)
        let adjustedTags = try AdditionalAudioMetadata.read(from: adjustedFile)
        #expect(adjustedTags.values.title == "Adjusted")
        #expect(adjustedTags.lyrics == embedded)
        #expect(adjusted.lyricsRaw == displayed)
        #expect(adjusted.hasEditedLyrics)
        #expect(adjusted.lyricsEmbeddedInFile == embedInFile)
    }

    @Test func approvalIsLimitedToOneCopyOfTheSelectedLyrics() async throws {
        let fixture = try TransformedExportFixture()
        defer { fixture.remove() }
        let source = fixture.source
        let service = fixture.service
        let context = fixture.context
        try await service.saveLyrics("First draft", for: source, embedInFile: false, in: context)
        let approval = try #require(AppOnlyLyrics(item: source))
        let exporter = TransformedTrackExporter(
            renderer: ControlledExportRenderer(behavior: .finishImmediately),
            temporaryDirectory: fixture.renderDirectory
        )
        let approved = try await exporter.export(
            item: source, title: "Share", format: .wav, pitchSemitones: 1, rate: 1,
            lyricsPolicy: .embed(approval), libraryService: service, context: context
        )
        let approvedURL = fixture.mediaDirectory.appendingPathComponent(approved.fileName)
        #expect(try AdditionalAudioMetadata.read(from: approvedURL).lyrics == "First draft")
        #expect(approved.lyricsEmbeddedInFile)
        #expect(!source.lyricsEmbeddedInFile)
        let next = try await fixture.export(using: exporter)
        let nextURL = fixture.mediaDirectory.appendingPathComponent(next.fileName)
        #expect(try AdditionalAudioMetadata.read(from: nextURL).lyrics == nil)
        #expect(next.lyricsRaw == "First draft")
        #expect(!TransformedTrackSourceSnapshot(item: next, lyricsPolicy: .embed(approval)).lyricsEmbeddedInFile)

        try await service.saveLyrics("Different draft", for: source, embedInFile: false, in: context)
        let changed = try await exporter.export(
            item: source, title: "Changed", format: .aac, pitchSemitones: 0, rate: 1,
            lyricsPolicy: .embed(approval), libraryService: service, context: context
        )
        let changedURL = fixture.mediaDirectory.appendingPathComponent(changed.fileName)
        let tags = try #require(try MP4MetadataReader.read(from: changedURL))
        #expect(tags.lyrics == nil)
        #expect(changed.lyricsRaw == "Different draft")
        #expect(!changed.lyricsEmbeddedInFile)
    }

    @Test func failedSaveRestoresThePreviousLyricsAndLocation() async throws {
        let fixture = try TransformedExportFixture()
        defer { fixture.remove() }
        let item = fixture.source
        try await fixture.service.saveLyrics("Private", for: item, embedInFile: false, in: fixture.context)
        let service = LibraryService(
            mediaDirectoryURL: fixture.mediaDirectory,
            editabilityChecker: EmbeddedMetadataEditabilityChecker(canWrite: { _ in true }),
            saveContext: { _ in throw CocoaError(.fileWriteOutOfSpace) },
            metadataWriter: { _, _ in }
        )
        await #expect(throws: CocoaError.self) {
            try await service.saveLyrics("Public", for: item, embedInFile: true, in: fixture.context)
        }
        #expect(item.lyricsRaw == "Private")
        #expect(item.hasEditedLyrics)
        #expect(!item.lyricsEmbeddedInFile)
    }

    @Test func changingTheSourceToEmbeddedDoesNotOverrideTheChoiceForThisCopy() throws {
        let fixture = try TransformedExportFixture()
        defer { fixture.remove() }
        let item = fixture.source
        item.setEditedLyrics("Notes", embeddedInFile: false)
        let approval = try #require(AppOnlyLyrics(item: item))
        item.setEditedLyrics("New text", embeddedInFile: true)

        #expect(TransformedTrackSourceSnapshot(item: item).lyricsEmbeddedInFile)
        #expect(!TransformedTrackSourceSnapshot(item: item, lyricsPolicy: .appOnly).lyricsEmbeddedInFile)
        #expect(!TransformedTrackSourceSnapshot(item: item, lyricsPolicy: .embed(approval)).lyricsEmbeddedInFile)
    }
}
