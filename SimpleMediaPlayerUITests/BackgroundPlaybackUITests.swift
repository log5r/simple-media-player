#if os(iOS)
import XCTest

final class BackgroundPlaybackUITests: XCTestCase {
    @MainActor func testQueueAdvancesOnceWhileOnHomeScreen() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-compact-layout",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-volumeNormalizationEnabled", "NO"
        ]
        app.launch()
        let songs = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'All Songs'")).firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 10))
        songs.tap()
        let tracks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'"))
        XCTAssertTrue(tracks.element(boundBy: 1).waitForExistence(timeout: 10))
        let next = tracks.element(boundBy: 1).identifier
        tracks.firstMatch.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        let slider = app.sliders["Playback Position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let toggle = app.buttons["phonePlayPause"]
        XCTAssertEqual(toggle.label, "Pause")
        toggle.tap()
        slider.adjust(toNormalizedSliderPosition: 0.90)
        XCTAssertEqual(slider.normalizedSliderPosition, 0.9, accuracy: 0.04)
        toggle.tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 3))
        // Each fixture lasts 60 seconds. Allow the remaining 4–9 seconds to play in the background.
        try await Task.sleep(for: .seconds(10))
        app.activate()
        XCTAssertEqual(toggle.label, "Pause")
        XCTAssertLessThan(slider.normalizedSliderPosition, 0.5)
        app.buttons["phoneDeckClose"].tap()
        XCTAssertTrue(app.buttons[next].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons[next].value as? String, "Playing")
    }
}
#endif
