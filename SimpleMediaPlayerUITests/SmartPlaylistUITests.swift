#if os(iOS)
import UIKit
import XCTest

final class SmartPlaylistUITests: XCTestCase {
    @MainActor private func launch(japanese: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US",
            "-volumeNormalizationEnabled", "NO"
        ]
        if UIDevice.current.userInterfaceIdiom == .phone { app.launchArguments.append("--ui-testing-compact-layout") }
        app.launch()
        return app
    }

    @MainActor func testEnglishSmartPlaylist() throws { try checkSearch(japanese: false) }
    @MainActor func testJapaneseSmartPlaylist() throws { try checkSearch(japanese: true) }

    @MainActor private func checkSearch(japanese: Bool) throws {
        let app = launch(japanese: japanese)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let search = app.tabButton(japanese ? "検索" : "Search")
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            search.tap()
        }
        let filter = app.buttons["advancedSearchButton"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        let bpm = app.textFields["minimumBPM"]
        for _ in 0..<3 where !bpm.isHittable { app.swipeUp() }
        XCTAssertTrue(bpm.waitForExistence(timeout: 5))
        try withPlaybackVoiceOver {
            try bpm.activatePlaybackControl(saying: japanese ? "BPMの下限" : "Minimum BPM")
        }
        bpm.typeText("115")
        let name = app.textFields["smartPlaylistName"]
        for _ in 0..<3 where !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Tempo 115")
        let save = app.buttons["saveSmartPlaylist"]
        try withPlaybackVoiceOver {
            try save.activatePlaybackControl(saying: japanese ? "スマートプレイリストとして保存" : "Save as Smart Playlist")
        }
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }
}
#endif
