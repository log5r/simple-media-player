#if os(iOS)
import Darwin
import UIKit
import XCTest

extension XCTestCase {
    /// DUO_INTERACTIVE_ORIENTATION_TESTS=1 leaves rotation to the tester in Device Hub.
    var usesInteractiveDuoOrientation: Bool {
        ProcessInfo.processInfo.environment["DUO_INTERACTIVE_ORIENTATION_TESTS"] == "1"
    }

    /// Requests an XCTest orientation and returns the simulator to portrait when the case ends.
    /// The booted simulator keeps the orientation across cases, and `continueAfterFailure = false` skips the
    /// rest of a failing case, so the restoration runs as a teardown block on every exit path.
    @MainActor func setDeviceOrientation(_ orientation: UIDeviceOrientation) {
        if orientation != .portrait {
            addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        }
        XCUIDevice.shared.orientation = orientation
    }

    /// Requests the orientation unless the tester rotates the Duo in Device Hub.
    @MainActor func setDuoOrientation(_ orientation: UIDeviceOrientation) {
        if !usesInteractiveDuoOrientation { setDeviceOrientation(orientation) }
    }

    /// Xcode 27.1's Duo simulator can report XCTest rotation while its display stays unchanged.
    /// Enable DUO_INTERACTIVE_ORIENTATION_TESTS=1 and rotate in Device Hub when the step is logged.
    @MainActor func rotateDuo(
        to orientation: UIDeviceOrientation, in app: XCUIApplication,
        layoutIdentifier: String = "duoLayoutMetrics", portraitKey: String = "portrait",
        interactiveTimeout: TimeInterval = 45
    ) {
        let interactive = usesInteractiveDuoOrientation
        let posture = orientation.isPortrait ? "Portrait" : "Landscape"
        setDuoOrientation(orientation)
        let layout = duoDiagnostic(layoutIdentifier, in: app)
        XCTAssertTrue(layout.waitForExistence(timeout: 5), layoutIdentifier)
        let expected = "\"\(portraitKey)\":\(orientation.isPortrait)"
        if interactive && (layout.value as? String)?.contains(expected) != true {
            print("DuoOrientationStep \(posture)")
            fflush(nil)
        }
        XCTContext.runActivity(named: "Verify actual Duo \(posture) layout") { _ in
            let expectation = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value CONTAINS %@", expected), object: layout
            )
            wait(for: [expectation], timeout: interactive ? interactiveTimeout : 10)
            let attachment = XCTAttachment(string: layout.value as? String ?? "missing")
            attachment.name = "Duo actual \(posture) layout"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func duoDiagnostic(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", identifier)
        ).firstMatch
    }

    func duoInteractiveCheckpoint(_ step: String, marker: String = "DuoPostureStep") throws {
        print("\(marker) \(step)")
        fflush(nil)
        guard let token = ProcessInfo.processInfo.environment["DUO_INTERACTIVE_GATE_TOKEN"] else { return }
        let safeToken = token.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }
            .joined().prefix(32)
        let readyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("duo-\(safeToken)-\(UUID().uuidString).ready")
        let files = FileManager.default
        if files.fileExists(atPath: readyFile.path) { try files.removeItem(at: readyFile) }
        print("DuoInteractiveGate \(readyFile.path)")
        fflush(nil)
        // This waits in the test runner only. Simulator AX polling resumes after the host finishes its UI actions.
        let deadline = ProcessInfo.processInfo.systemUptime + 600
        while !files.fileExists(atPath: readyFile.path), ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard files.fileExists(atPath: readyFile.path) else {
            throw NSError(domain: "DuoInteractiveGate", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Timed out after 600 seconds waiting for the controller to create "
                    + readyFile.path + " after completing: " + step
            ])
        }
        try files.removeItem(at: readyFile)
    }
}
#endif
