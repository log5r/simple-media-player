import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct InterruptedMetadataRewriteTests {
    @Test(arguments: [false, true])
    func launchReclaimsOnlyTheInterruptedOutput(complete: Bool) throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.url)
        let workspace = try interruptRewrite(of: fixture, complete: complete)
        let output = workspace.appendingPathComponent("replacement")
        #expect(try Data(contentsOf: output) == (complete ? original : original.prefix(4)))

        MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)
        MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)

        #expect(try fixture.temporaryLeftovers().isEmpty)
        #expect(try Data(contentsOf: fixture.url) == original)
    }

    @Test func failedReplacementLeavesTheRecoveryOriginalIntactAcrossLaunches() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.url)
        let fail: @Sendable (URL, URL) throws -> Void = { source, replacement in
            let directory = replacement.deletingLastPathComponent()
            let manager = FileManager.default
            #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["replacement"])
            try manager.removeItem(at: replacement)
            try manager.moveItem(at: source, to: replacement)
            throw CocoaError(.fileWriteUnknown, userInfo: [
                "NSFileOriginalItemLocationKey": replacement.resolvingSymlinksInPath()
            ])
        }
        #expect(throws: CocoaError.self) {
            try MediaFileRewriter.$replaceItem.withValue(fail) {
                try MediaFileRewriter.rewrite(at: fixture.url) { _, output, _ in
                    try output.write(contentsOf: Data("new".utf8))
                }
            }
        }
        let name = try #require(try fixture.temporaryLeftovers().first)
        let recovery = fixture.directory.appendingPathComponent(name).appendingPathComponent("replacement")

        MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)

        #expect(try Data(contentsOf: recovery) == original)
    }

    @Test func staleMarkerCannotAuthorizeRemovalOfAnotherFile() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let workspace = try interruptRewrite(of: fixture)
        let output = workspace.appendingPathComponent("replacement")
        let other = workspace.appendingPathComponent("other")
        try FileManager.default.moveItem(at: output, to: other)
        let recovered = Data("recovered original".utf8)
        try recovered.write(to: output)

        MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)

        #expect(try Data(contentsOf: output) == recovered)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test(arguments: [false, true])
    func cleanupDoesNotFollowSymbolicLinks(directoryLink: Bool) throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let workspace = try interruptRewrite(of: fixture)
        let output = workspace.appendingPathComponent("replacement")
        let original = try Data(contentsOf: output)
        let link = directoryLink ? workspace : output
        let target = fixture.directory.appendingPathComponent("unrelated")
        try FileManager.default.moveItem(at: link, to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)

        #expect(try Data(contentsOf: output) == original)
    }

    private func makeFixture() throws -> InPlaceFixture {
        try InPlaceFixture(copying: InPlaceFixture.resource("untagged-mp3", "mp3"))
    }

    /// Move the live workspace out of reach of the writer's defer, then let its descriptors
    /// close as on process exit. Both the marker and the file identity survive the move.
    private func interruptRewrite(of fixture: InPlaceFixture, complete: Bool = true) throws -> URL {
        let abandoned = fixture.directory.appendingPathComponent(".metadata-\(UUID().uuidString)", isDirectory: true)
        do {
            try MediaFileRewriter.rewrite(at: fixture.url) { source, output, size in
                try MediaFileRewriter.copy(from: source, range: 0..<(complete ? size : 4), to: output)
                try output.synchronize()
                let name = try #require(try fixture.temporaryLeftovers().first)
                let active = fixture.directory.appendingPathComponent(name, isDirectory: true)
                // A cleanup that overlaps a new save must leave that writer's files alone.
                MediaFileRewriter.removeInterruptedRewrites(in: fixture.directory)
                try FileManager.default.moveItem(at: active, to: abandoned)
                throw InjectedWriteError()
            }
            Issue.record("Rewrite should have stopped before replacement")
        } catch is InjectedWriteError {}
        return abandoned
    }
}
