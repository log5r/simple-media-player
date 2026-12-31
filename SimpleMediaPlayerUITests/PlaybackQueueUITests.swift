#if os(iOS)
import UIKit
import XCTest

final class PlaybackQueueUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testEnglishQueue() throws { try verifyQueue(japanese: false) }
    @MainActor func testJapaneseQueue() throws { try verifyQueue(japanese: true) }

    @MainActor private func verifyQueue(japanese: Bool) throws {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-duo-long-playback",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US",
            "-volumeNormalizationEnabled", "NO", "-sectionNavigationEnabled", "NO"
        ]
        if phone { app.launchArguments.append("--ui-testing-compact-layout") }
        app.launch()
        if phone { app.buttons[japanese ? "すべての曲" : "All Songs"].tap() }
        let tracks = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", phone ? "phoneTrack." : "libraryTrack."
        ))
        let first = tracks.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        first.press(forDuration: 1)
        app.buttons[japanese ? "次に再生" : "Play Next"].firstMatch.tap()
        if phone {
            app.buttons["phoneLEDDock"].tap()
            app.buttons["phonePage.Up Next"].tap()
        } else {
            let queue = app.buttons["showQueue"]
            if !queue.exists || !queue.isHittable { app.buttons["BottomOverflowBarButtonItem"].tap() }
            app.buttons[japanese ? "次に再生" : "Up Next"].firstMatch.tap()
        }
        let queued = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneQueue.'"))
        XCTAssertTrue(queued.element(boundBy: 3).waitForExistence(timeout: 5))
        let current = queued.element(boundBy: 0)
        let duplicate = queued.element(boundBy: 1)
        XCTAssertNotEqual(current.identifier, duplicate.identifier)
        XCTAssertTrue(current.staticTexts["Layout Track 1"].exists)
        XCTAssertTrue(duplicate.staticTexts["Layout Track 1"].exists)
        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queueOptions.'"))
        let id = duplicate.identifier
        options.firstMatch.tap()
        app.buttons[japanese ? "下へ移動" : "Move Down"].tap()
        XCTAssertEqual(queued.element(boundBy: 2).identifier, id)
        options.element(boundBy: 1).tap()
        app.buttons[japanese ? "キューから取り除く" : "Remove from Queue"].tap()
        XCTAssertTrue(app.buttons[id].waitForNonExistence(timeout: 5))
        XCTAssertEqual(queued.count, 3)
        try withPlaybackVoiceOver {
            try checkPlaybackModes(app, japanese: japanese)
            let clear = app.buttons["clearQueue"]
            try clear.activatePlaybackControl(saying: clear.label)
            XCTAssertTrue(current.waitForNonExistence(timeout: 5))
        }
    }

    @MainActor private func checkPlaybackModes(_ app: XCUIApplication, japanese: Bool) throws {
        let shuffle = app.buttons["queueShuffle"]
        let loop = app.buttons["queueRepeat"]
        XCTAssertEqual(shuffle.label, japanese ? "シャッフルオフ" : "Shuffle Off")
        XCTAssertEqual(loop.label, japanese ? "リピートオフ" : "Repeat Off")
        try shuffle.activatePlaybackControl(saying: shuffle.label)
        XCTAssertTrue(shuffle.wait(for: \.label, toEqual: japanese ? "シャッフルオン" : "Shuffle On", timeout: 5))
        try shuffle.activatePlaybackControl(saying: shuffle.label)
        XCTAssertTrue(shuffle.wait(for: \.label, toEqual: japanese ? "シャッフルオフ" : "Shuffle Off", timeout: 5))
        for value in japanese ? ["全曲リピート", "1曲リピート", "リピートオフ"] : ["Repeat All", "Repeat One", "Repeat Off"] {
            try loop.activatePlaybackControl(saying: loop.label)
            XCTAssertTrue(loop.wait(for: \.label, toEqual: value, timeout: 5))
        }
    }
}
#elseif os(macOS)
import XCTest

final class PlaybackQueueUITests: XCTestCase {
    @MainActor func testPlaybackQueueToolbarShowsModesAndDismisses() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-multiple-selection", "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        app.activate()
        if !app.buttons["addPlaylistButton"].waitForExistence(timeout: 3) {
            app.typeKey("n", modifierFlags: .command)
        }
        let showQueue = app.buttons["showQueue"]
        XCTAssertTrue(showQueue.waitForExistence(timeout: 10))
        showQueue.click()
        let loop = app.buttons["queueRepeat"]
        XCTAssertTrue(loop.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["clearQueue"].isEnabled)
        XCTAssertTrue(app.buttons["queueShuffle"].isEnabled)
        for mode in ["Repeat All", "Repeat One", "Repeat Off"] {
            loop.click()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", mode), object: loop)
            wait(for: [changed], timeout: 5)
        }
        app.buttons["Done"].firstMatch.click()
        XCTAssertTrue(loop.waitForNonExistence(timeout: 5))
    }
}
#endif
