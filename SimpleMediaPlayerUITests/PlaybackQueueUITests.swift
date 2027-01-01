#if os(iOS)
import UIKit
import XCTest

final class PlaybackQueueUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testEnglishQueue() throws { try verifyQueue(japanese: false) }
    @MainActor func testJapaneseQueue() throws { try verifyQueue(japanese: true) }

    @MainActor func testEnglishAutomaticAdvance() throws { try verifyAdvance(japanese: false) }
    @MainActor func testJapaneseAutomaticAdvance() throws { try verifyAdvance(japanese: true) }

    @MainActor private func verifyAdvance(japanese: Bool) throws {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-gapless",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US",
            "-volumeNormalizationEnabled", "NO"
        ]
        if phone { app.launchArguments.append("--ui-testing-compact-layout") }
        app.launch()
        if phone { app.buttons[japanese ? "すべての曲" : "All Songs"].tap() }
        let tracks = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", phone ? "phoneTrack." : "libraryTrack."
        ))
        XCTAssertTrue(tracks.firstMatch.waitForExistence(timeout: 10))
        tracks.firstMatch.tap()
        openQueue(app, phone: phone, japanese: japanese)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneQueue.'"))
        let first = rows.element(boundBy: 0)
        let second = rows.element(boundBy: 1)
        let playing = japanese ? "再生中" : "Playing"
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertEqual(first.value as? String, playing)
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", playing),
                                                 object: second)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 12), .completed)
        XCTAssertNotEqual(first.value as? String, playing)
        XCTAssertTrue(second.staticTexts["Layout Track 2"].exists)
        try withPlaybackVoiceOver {
            let service = XCUIDevice.shared.voiceOverService
            guard service.isEnabled else { return }
            second.tap()
            let spoken = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let speech = try? service.currentSpeech().utterance else { return false }
                return speech.contains("Layout Track 2") && speech.contains(playing)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [spoken], timeout: 5), .completed)
        }
    }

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
        openQueue(app, phone: phone, japanese: japanese)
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

    @MainActor private func openQueue(_ app: XCUIApplication, phone: Bool, japanese: Bool) {
        if phone {
            app.buttons["phoneLEDDock"].tap()
            app.buttons["phonePage.Up Next"].tap()
        } else {
            let queue = app.buttons["showQueue"]
            if !queue.exists || !queue.isHittable { app.buttons["BottomOverflowBarButtonItem"].tap() }
            app.buttons[japanese ? "次に再生" : "Up Next"].firstMatch.tap()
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
