#if os(iOS)
import XCTest

final class VideoControlsUITests: XCTestCase {
    @MainActor func testEnglishVideoControls() throws { try verifyControls(japanese: false) }
    @MainActor func testJapaneseVideoControls() throws { try verifyControls(japanese: true) }

    @MainActor private func verifyControls(japanese: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-compact-layout", "--ui-testing-muted-video",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US"
        ]
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "language-options", withExtension: "mp4"))
        app.launchEnvironment["PHONE_LAYOUT_VIDEO_BASE64"] = try Data(contentsOf: url).base64EncodedString()
        app.launch()
        // The iPad floating tab bar exposes cells even in the compact test layout.
        let videos = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", japanese ? "ビデオ" : "Videos")).firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 10))
        videos.tap()
        let movie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        movie.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        let pause = app.buttons["phonePlayPause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        let slider = app.sliders[japanese ? "再生位置" : "Playback Position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let target = slider.normalizedSliderPosition < 0.5 ? 0.75 : 0.25
        slider.adjust(toNormalizedSliderPosition: target)
        let position = slider.normalizedSliderPosition
        XCTAssertEqual(position, target, accuracy: 0.1)

        let name = japanese ? "音声と字幕" : "Audio and Subtitles"
        let menu = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        let start = japanese ? "ピクチャ・イン・ピクチャを開始" : "Start Picture in Picture"
        if !japanese {
            verifyPictureInPictureIfAvailable(app, start: start, stop: "Stop Picture in Picture", fullScreen: false)
        }
        XCTAssertEqual(slider.normalizedSliderPosition, position, accuracy: 0.02)
        app.buttons[japanese ? "フルスクリーン" : "Full Screen"].tap()
        XCTAssertTrue(app.buttons["videoFullScreenCloseButton"].waitForExistence(timeout: 5))
        let picture = app.buttons["videoFullScreenPictureInPictureButton"]
        if picture.exists { XCTAssertTrue(picture.label.contains(start)) }
        if japanese {
            verifyPictureInPictureIfAvailable(app, start: start, stop: "ピクチャ・イン・ピクチャを終了", fullScreen: true)
        }
        XCTAssertEqual(app.buttons["videoFullScreenPlayPauseButton"].label, japanese ? "再生" : "Play")
        try withPlaybackVoiceOver {
            try app.buttons["videoFullScreenTracksMenu"].activatePlaybackControl(saying: name)
            let off = app.descendants(matching: .any)[japanese ? "オフ" : "Off"]
            XCTAssertTrue(off.waitForExistence(timeout: 5))
        }
    }

    @MainActor private func verifyPictureInPictureIfAvailable(
        _ app: XCUIApplication, start: String, stop: String, fullScreen: Bool
    ) {
        func control(_ label: String) -> XCUIElement {
            // The covered deck can still be in the hierarchy behind the full-screen view.
            let predicate = fullScreen
                ? NSPredicate(format: "label == %@ AND identifier == 'videoFullScreenPictureInPictureButton'", label)
                : NSPredicate(format: "label == %@", label)
            return app.buttons.matching(predicate).firstMatch
        }
        let enter = control(start)
        guard enter.exists, enter.isEnabled else { return }
        enter.tap()
        let exit = control(stop)
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        if fullScreen {
            // The system window can cover the full-screen controls in the top right.
            let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.10))
            corner.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)))
        }
        exit.tap()
        XCTAssertTrue(enter.waitForExistence(timeout: 8))
    }
}
#endif
