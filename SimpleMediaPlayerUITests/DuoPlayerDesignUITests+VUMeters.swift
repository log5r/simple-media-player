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
        func checkReadouts(_ predicate: NSPredicate) {
            let readouts = meters.map { meter in
                XCTNSPredicateExpectation(predicate: predicate, object: meter)
            }
            wait(for: readouts, timeout: 8)
        }
        // The 0.1-amplitude sine at 75% player volume is −25.5 dBFS RMS, on the −7/−8 VU rounding boundary.
        let tone = NSPredicate(format: "value IN %@", ["-8 VU", "-7 VU"])
        let blank = NSPredicate(format: "value == nil OR value == %@", "")
        checkReadouts(tone)
        app.buttons["pauseButton"].tap()
        checkReadouts(blank)
        app.buttons["playButton"].tap()
        checkReadouts(tone)
        app.buttons["stopButton"].tap()
        checkReadouts(blank)
    }
}
#endif
