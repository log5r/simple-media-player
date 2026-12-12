#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import SimpleMediaPlayer

@MainActor
struct IPhoneShareSheetTests {
    @Test func dismantlingControllerRetainsFilesForTheNextPresentation() async throws {
        let session = try await makeSession()
        let url = try #require(session.urls.first)
        var completedIDs: [UUID] = []
        let coordinator = IPhoneShareSheet.Coordinator(export: session) { completedIDs.append($0) }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in coordinator.complete() }

        IPhoneShareSheet.dismantleUIViewController(controller, coordinator: coordinator)

        #expect(controller.completionWithItemsHandler == nil)
        #expect(await exists(url))
        let replacement = IPhoneShareSheet.Coordinator(export: session) { completedIDs.append($0) }
        coordinator.complete()
        #expect(completedIDs.isEmpty)
        replacement.complete()
        replacement.complete()
        await session.awaitCleanup()
        #expect(completedIDs == [session.id])
        #expect(!(await exists(session.directory)))
    }

    @Test func newExportAfterInterruptedSharingPreparesOnlyTheCurrentList() async throws {
        let fixture = try BookmarkFixture(recorder: BookmarkResolutionRecorder())
        defer { fixture.remove() }
        let source = try fixture.makeAudio(named: "second.wav", frameCount: 4_410)
        let item = try fixture.insertItem(copying: source)
        var presentation = IPhoneExportPresentation()
        let first = try await makeSession()
        presentation.share(first, hasErrors: true)
        let coordinator = IPhoneShareSheet.Coordinator(export: first) { presentation.finishSharing($0) }
        let controller = UIActivityViewController(activityItems: first.urls, applicationActivities: nil)
        IPhoneShareSheet.dismantleUIViewController(controller, coordinator: coordinator)
        presentation.sheet = nil
        let showsInterruptedErrors = presentation.takeDeferredErrors()
        #expect(!showsInterruptedErrors)
        #expect(await exists(first.directory))

        let preparation = presentation.beginExport(for: [item], using: fixture.service)
        await first.awaitCleanup()
        #expect(first.isCompleted)
        #expect(!(await exists(first.directory)))
        #expect(presentation.sheet == nil)
        let showsPreviousErrors = presentation.takeDeferredErrors()
        #expect(!showsPreviousErrors)
        let current = try #require(preparation)
        let plan = try #require(await fixture.service.exportPlan(from: current))
        #expect(plan.files.map(\.id) == [item.id])

        let destination = fixture.directory.appendingPathComponent("Export", isDirectory: true)
        let files = plan.resolvedFiles(nameOverrides: [item.id: "Second"])
        let result = await fixture.service.export(files: files, to: destination)
        try #require(result.exportedCount == 1)
        let second = try #require(await SharedExportSession.collectFiles(inTemporaryDirectory: destination))
        presentation.share(second, hasErrors: false)
        coordinator.complete()
        presentation.finishSharing(first.id)
        guard case let .share(active) = presentation.sheet else {
            Issue.record("The new share sheet was dismissed")
            return
        }
        try #require(active.urls.count == 1)
        let sharedFile = try #require(active.urls.first)
        #expect(!first.urls.contains(sharedFile))
        #expect(try Data(contentsOf: sharedFile) == Data(contentsOf: source))
        second.cancel()
        await second.awaitCleanup()
    }

    @Test func activeSheetBlocksNewExportAndReportsPartialFailureOnceAfterCompletion() async throws {
        var presentation = IPhoneExportPresentation()
        let session = try await makeSession()
        presentation.share(session, hasErrors: true)
        let coordinator = IPhoneShareSheet.Coordinator(export: session) { presentation.finishSharing($0) }

        let blocked = presentation.beginExport(for: [], using: LibraryService())
        #expect(blocked == nil)
        #expect(presentation.sheet?.id == session.id)
        #expect(!session.isCompleted)
        #expect(await exists(session.directory))

        coordinator.complete()
        await session.awaitCleanup()
        #expect(presentation.sheet == nil)
        let showsErrors = presentation.takeDeferredErrors()
        let showsAgain = presentation.takeDeferredErrors()
        #expect(showsErrors)
        #expect(!showsAgain)
    }

    private func makeSession() async throws -> SharedExportSession {
        let directory = try await Task.detached {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("share-controller-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent("export.wav"))
            return directory
        }.value
        return SharedExportSession(directory: directory, urls: [directory.appendingPathComponent("export.wav")])
    }

    private func exists(_ url: URL) async -> Bool {
        await Task.detached { FileManager.default.fileExists(atPath: url.path) }.value
    }
}
#endif
