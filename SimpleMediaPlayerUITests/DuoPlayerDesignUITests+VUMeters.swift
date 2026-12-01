#if os(iOS)
import UIKit
import XCTest

extension DuoPlayerDesignUITests {
    @MainActor func testPortraitVUReadoutsFollowPlaybackPauseAndStop() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "Reduce Motion parks the VU needles.")
        let app = try launch(portrait: true)
        let meters = [("L", "Left level meter"), ("R", "Right level meter")].map { channel, label in
            let matches = app.descendants(matching: .any).matching(identifier: "duoPortraitMeter\(channel)")
            XCTAssertEqual(matches.count, 1)
            let meter = matches.firstMatch
            XCTAssertEqual(meter.label, label)
            return meter
        }
        func checkReadouts(among expected: [String]) {
            let readouts = meters.map { meter in
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "value IN %@", expected), object: meter)
            }
            wait(for: readouts, timeout: 8)
        }
        // The 0.1-amplitude sine at 75% player volume is −25.5 dBFS RMS, on the −7/−8 VU rounding boundary.
        let tone = ["-8 VU", "-7 VU"]
        checkReadouts(among: tone)
        app.buttons["pauseButton"].tap()
        checkReadouts(among: ["-20 VU"])
        app.buttons["playButton"].tap()
        checkReadouts(among: tone)
        app.buttons["stopButton"].tap()
        checkReadouts(among: ["-20 VU"])
    }
}
#endif
