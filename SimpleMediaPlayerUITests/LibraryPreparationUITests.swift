import XCTest

final class LibraryPreparationUITests: XCTestCase {
    @MainActor
    func testRetryOpensLibraryAfterFirstOpenFails() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-multiple-selection", "--ui-testing-media-count=2", "--ui-testing-fail-open-once",
            "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-mediaListColumnCustomization", "", "-mediaListVisibleColumns", "index,title,artist"
        ]
        app.launch()
        let retry = app.buttons["Retry"].firstMatch
        let track = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "UI Test Track 1", "UI Test Track 1")
        ).firstMatch
        #if os(macOS)
        app.activate()
        if !retry.waitForExistence(timeout: 2) { app.typeKey("n", modifierFlags: .command) }
        #endif
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["addPlaylistButton"].exists)
        XCTAssertFalse(track.exists)
        #if os(macOS)
        retry.click()
        #else
        let songs = app.buttons["All Songs"].firstMatch
        XCTAssertFalse(songs.exists)
        retry.tap()
        // Compact layouts show the library sections before the track list.
        if songs.waitForExistence(timeout: 5) && !track.exists { songs.tap() }
        #endif
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)
    }
}
