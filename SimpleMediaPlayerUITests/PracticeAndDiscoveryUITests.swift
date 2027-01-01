#if os(iOS)
import XCTest

final class PracticeAndDiscoveryUITests: XCTestCase {
    @MainActor func testEnglishPracticeAndDiscovery() throws { try verify(japanese: false) }
    @MainActor func testJapanesePracticeAndDiscovery() throws { try verify(japanese: true) }

    @MainActor private func launch(japanese: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-compact-layout", "--ui-testing-muted-video",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US",
            "-volumeNormalizationEnabled", "NO"
        ]
        app.launch()
        return app
    }

    @MainActor private func verify(japanese: Bool) throws {
        let app = launch(japanese: japanese)
        let songs = app.buttons[japanese ? "すべての曲" : "All Songs"]
        XCTAssertTrue(songs.waitForExistence(timeout: 10))
        songs.tap()
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'")).firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        track.tap()
        app.buttons["phoneLEDDock"].tap()
        app.buttons["phonePlayPause"].tap()
        let analysis = app.buttons[japanese ? "音楽解析" : "Music analysis"].firstMatch
        XCTAssertTrue(analysis.waitForExistence(timeout: 5))
        try withPlaybackVoiceOver {
            try analysis.activatePlaybackControl(saying: japanese ? "音楽解析" : "Music analysis")
        }
        let vocal = app.descendants(matching: .any)[japanese ? "ボーカル" : "Vocals"].firstMatch
        XCTAssertTrue(vocal.waitForExistence(timeout: 5))
        vocal.tap()
        app.buttons["phonePage.Up Next"].tap()
        let smart = app.buttons["smartShuffle"]
        XCTAssertTrue(smart.waitForExistence(timeout: 5))
        try withPlaybackVoiceOver {
            try smart.activatePlaybackControl(saying: japanese ? "スマートシャッフル" : "Smart Shuffle")
            XCTAssertTrue(app.buttons["queueShuffle"].wait(
                for: \.label, toEqual: japanese ? "スマートシャッフルオン" : "Smart Shuffle On", timeout: 5
            ))
            try app.buttons["similarSongs"].activatePlaybackControl(saying: japanese ? "似ている曲" : "Similar Songs")
        }
        let close = app.buttons["closeSimilarSongs"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let practice = app.buttons["practiceButton"]
        XCTAssertTrue(practice.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        try withPlaybackVoiceOver {
            try practice.activatePlaybackControl(saying: japanese ? "練習" : "Practice")
            let start = app.buttons["practiceSetA"]
            XCTAssertTrue(start.waitForExistence(timeout: 5))
            try start.activatePlaybackControl(saying: japanese ? "A点を設定" : "Set A")
        }
        XCTAssertEqual(app.buttons["practiceSetB"].label, japanese ? "B点を設定" : "Set B")
        let add = app.buttons["addCuePoint"]
        for _ in 0..<3 where !add.isHittable { app.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        try withPlaybackVoiceOver {
            try add.activatePlaybackControl(saying: japanese ? "キューポイントを追加" : "Add Cue Point")
        }
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
    }
}
#endif
