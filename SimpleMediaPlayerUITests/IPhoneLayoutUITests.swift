#if os(iOS)
import UIKit
import XCTest

final class IPhoneLayoutUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "This suite verifies the phone layout.")
    }

    @MainActor func testEnglishDarkDeck() {
        verifyDeck(language: "en", appearance: "dark", style: "dark")
    }

    @MainActor func testJapaneseLightBacklitDeck() {
        verifyDeck(language: "ja", appearance: "light", style: "backlit")
    }

    @MainActor func testEnglishLightDeck() {
        verifyDeck(language: "en", appearance: "light", style: "dark")
    }

    @MainActor func testJapaneseDarkBacklitDeck() {
        verifyDeck(language: "ja", appearance: "dark", style: "backlit")
    }

    @MainActor func testFirstTrackRestartAvailabilityFollowsSeekingAndPlayback() {
        let app = launch(language: "en", appearance: "dark", style: "dark")
        XCTAssertTrue(app.buttons["All Songs"].waitForExistence(timeout: 10))
        app.buttons["All Songs"].tap()
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'")).firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        dock.tap()
        let playPause = app.buttons["phonePlayPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")
        let position = app.sliders["Playback Position"]
        let previous = app.buttons["phonePrevious"]
        position.adjust(toNormalizedSliderPosition: 0)
        // Drag past the endpoint to make the below-three-second position deterministic.
        position.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: position.coordinate(withNormalizedOffset: CGVector(dx: -0.1, dy: 0.5)))
        XCTAssertFalse(previous.isEnabled, "Position: \(position.value ?? "nil"), track: \(dock.value ?? "nil")")
        position.adjust(toNormalizedSliderPosition: 0.15)
        XCTAssertTrue(previous.isEnabled)
        previous.tap()
        XCTAssertFalse(previous.isEnabled)
        XCTAssertEqual(playPause.label, "Play")

        playPause.tap()
        let threshold = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: previous)
        wait(for: [threshold], timeout: 10)
        previous.tap()
        XCTAssertFalse(previous.isEnabled)
        XCTAssertEqual(playPause.label, "Pause")
    }

    @MainActor func testEnglishDockWithLongTitleAndLargeText() {
        verifyLargeTextDock(language: "en", appearance: "light")
    }

    @MainActor func testJapaneseDockWithLongTitleAndLargeText() {
        verifyLargeTextDock(language: "ja", appearance: "dark")
    }

    @MainActor func testEnglishDockWithLongTitleAndExtraLargeText() {
        verifyLargeTextDock(language: "en", appearance: "light", textArgument: "--ui-testing-phone-extra-large-text")
    }

    @MainActor private func launch(
        language: String, appearance: String, style: String, extraArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-compact-layout",
            "-AppleLanguages", "(\(language))", "-AppleLocale", language,
            "-appearanceMode", appearance, "-ledDisplayStyle", style,
            "-volumeNormalizationEnabled", "NO"
        ]
        app.launchArguments += extraArguments
        app.launch()
        return app
    }

    @MainActor private func verifyLargeTextDock(
        language: String, appearance: String, textArgument: String = "--ui-testing-phone-large-text"
    ) {
        let app = launch(language: language, appearance: appearance, style: "dark", extraArguments: [
            "--ui-testing-phone-long-title", textArgument
        ])
        let allSongs = app.buttons[language == "ja" ? "すべての曲" : "All Songs"]
        XCTAssertTrue(allSongs.waitForExistence(timeout: 10))
        allSongs.tap()
        let title = "とても長い曲名の表示確認 — A Very Long Track Name for Checking the Compact Playback Panel"
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'"))
            .containing(.staticText, identifier: title).firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        XCTAssertTrue((dock.value as? String)?.contains(title) == true, "VoiceOver needs the complete track title")
        verifyDock(in: app, name: "Dock long title \(textArgument) \(language)")
        let play = app.buttons["phoneDockPlayPause"]
        play.tap()
        XCTAssertEqual(play.label, language == "ja" ? "再生" : "Play")
        play.tap()
        XCTAssertEqual(play.label, language == "ja" ? "一時停止" : "Pause")
        let next = app.buttons["phoneDockNext"]
        next.tap()
        let advanced = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "Layout Track 2"), object: dock
        )
        wait(for: [advanced], timeout: 5)
        next.tap()
        let reachedEnd = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "Layout Track 3"), object: dock
        )
        wait(for: [reachedEnd], timeout: 5)
        XCTAssertFalse(next.isEnabled, "Next must be disabled at the end of the queue")
        dock.tap()
        XCTAssertTrue(app.buttons["phoneDeckClose"].waitForExistence(timeout: 5))
    }

    @MainActor private func verifyDeck(language: String, appearance: String, style: String) {
        let app = launch(language: language, appearance: appearance, style: style)
        let allSongs = language == "ja" ? "すべての曲" : "All Songs"
        XCTAssertTrue(app.buttons[allSongs].waitForExistence(timeout: 10))
        app.buttons[allSongs].tap()
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'")).firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        verifyDock(in: app, name: "Dock \(language) \(appearance) \(style)")
        dock.tap()
        XCTAssertTrue(app.buttons["phoneDeckClose"].waitForExistence(timeout: 5))
        attachScreenshot(in: app, name: "Deck \(language) \(appearance) \(style)")
        for id in ["phonePlayPause", "phonePrevious", "phoneNext", "phoneStop", "phoneLamp.KEY"] {
            assertTouchTarget(app.buttons[id], in: app)
        }
        let mute = app.buttons["phoneMute"]
        if !mute.isHittable { app.swipeUp() }
        assertTouchTarget(mute, in: app)
        XCTAssertEqual(mute.label, language == "ja" ? "ミュート" : "Mute")
        mute.tap()
        XCTAssertEqual(mute.label, language == "ja" ? "ミュート解除" : "Unmute")
        mute.tap()
        XCTAssertEqual(mute.label, language == "ja" ? "ミュート" : "Mute")
        app.buttons["phoneLamp.KEY"].tap()
        let close = app.buttons["phoneAdjustmentClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        app.buttons["phonePage.Lyrics"].tap()
        XCTAssertTrue(app.buttons["First lyric"].waitForExistence(timeout: 5))
        attachScreenshot(in: app, name: "Lyrics strip \(language) \(appearance) \(style)")
        app.buttons["phonePage.Info"].tap()
        verifyInformationPage(in: app, language: language)
        app.buttons["phonePage.Up Next"].tap()
        XCTAssertTrue(app.staticTexts["Layout Track 3"].waitForExistence(timeout: 5))
        let queuedTrack = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneQueue.'"))
            .containing(.staticText, identifier: "Layout Track 3").firstMatch
        queuedTrack.tap()
        XCTAssertEqual(queuedTrack.value as? String, language == "ja" ? "再生中" : "Playing")
        app.buttons["phonePlayPause"].tap()
        XCTAssertEqual(queuedTrack.value as? String, language == "ja" ? "一時停止中" : "Paused")
        app.buttons["phoneStop"].tap()
        XCTAssertEqual(queuedTrack.value as? String, language == "ja" ? "停止中" : "Stopped")
        app.buttons["phoneDeckClose"].tap()
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        verifyTrackAccessibility(in: app, language: language)
    }

    /// The Info page shows the metadata card without a bottom edit bar; the deck's More menu edits it.
    @MainActor private func verifyInformationPage(in app: XCUIApplication, language: String) {
        let artwork = language == "ja" ? "アートワークがありません" : "No artwork available"
        XCTAssertTrue(app.staticTexts[artwork].waitForExistence(timeout: 5), "The Info page must show the metadata")
        let editInformation = language == "ja" ? "情報を編集…" : "Edit Information…"
        XCTAssertFalse(app.buttons[editInformation].exists, "The Info page must not repeat the More menu's edit action")
        app.openToolbarOverflowMenu(item: editInformation).tap()
        let close = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", language == "ja" ? "閉じる" : "Close", "phoneDeckClose"
        )).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "Edit Information must open from the More menu")
        close.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        wait(for: [dismissed], timeout: 10)
        XCTAssertTrue(app.buttons["phonePage.Up Next"].waitForExistence(timeout: 5))
    }

    @MainActor private func verifyTrackAccessibility(in app: XCUIApplication, language: String) {
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'"))
            .containing(.staticText, identifier: "Layout Track 3").firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        XCTAssertTrue(track.label.contains("Layout Track 3"), "VoiceOver needs the complete track title")
        XCTAssertTrue(track.label.contains("Layout Artist"), "VoiceOver needs the artist")
        XCTAssertEqual(track.value as? String, language == "ja" ? "停止中" : "Stopped")
        let play = app.buttons["phoneDockPlayPause"]
        play.tap()
        XCTAssertEqual(track.value as? String, language == "ja" ? "再生中" : "Playing")
        play.tap()
        XCTAssertEqual(track.value as? String, language == "ja" ? "一時停止中" : "Paused")
    }

    @MainActor private func assertTouchTarget(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.exists)
        XCTAssertGreaterThanOrEqual(element.frame.width, 44)
        XCTAssertGreaterThanOrEqual(element.frame.height, 44)
        XCTAssertTrue(app.frame.contains(element.frame), "Control extends beyond the screen: \(element.identifier)")
    }

    @MainActor private func verifyDock(in app: XCUIApplication, name: String) {
        let dock = app.buttons["phoneLEDDock"]
        let play = app.buttons["phoneDockPlayPause"]
        let next = app.buttons["phoneDockNext"]
        attachScreenshot(in: app, name: name)
        for button in [dock, play, next] { assertTouchTarget(button, in: app) }
        XCTAssertGreaterThanOrEqual(play.frame.minX - dock.frame.maxX, 8, "Track and play controls need separation")
        XCTAssertGreaterThanOrEqual(next.frame.minX - play.frame.maxX, 8, "Playback controls need separation")
        XCTAssertEqual(play.frame.midY, next.frame.midY, accuracy: 1)
    }

    @MainActor private func attachScreenshot(in app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

extension IPhoneLayoutUITests {
    @MainActor func testSyncedLyricsFollowPlaybackBackwardSeekingAndTrackChanges() {
        setDeviceOrientation(.portrait)
        let app = launch(language: "en", appearance: "dark", style: "dark", extraArguments: [
            "--ui-testing-synced-lyrics"
        ])
        XCTAssertTrue(app.buttons["All Songs"].waitForExistence(timeout: 10))
        app.buttons["All Songs"].tap()
        let track = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'"))
            .containing(.staticText, identifier: "Layout Track 1").firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        dock.tap()

        let playPause = app.buttons["phonePlayPause"]
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Pause'"), object: playPause)
        wait(for: [playing], timeout: 5)
        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")
        let lyricsPage = app.buttons["phonePage.Lyrics"]
        XCTAssertTrue(lyricsPage.waitForExistence(timeout: 5))
        lyricsPage.tap()

        let opening = app.buttons["Opening lyric"]
        let later = app.buttons["Later lyric"]
        let position = app.sliders["Playback Position"]
        position.adjust(toNormalizedSliderPosition: 0.25)
        assertSelectedLyric("Opening lyric", in: app)
        XCTAssertFalse(later.exists && later.isHittable)
        playPause.tap()
        assertSelectedLyric("Later lyric", in: app, timeout: 20)
        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")
        position.adjust(toNormalizedSliderPosition: 0.1)
        assertSelectedLyric("Opening lyric", in: app)
        XCTAssertFalse(later.exists && later.isHittable)
        opening.tap()
        XCTAssertEqual(playPause.label, "Play")
        XCTAssertEqual(app.staticTexts["seekElapsedTime"].label, "00:00")
        verifyManualLyricsScroll(in: app)

        // Leave the selected row offscreen so a retained scroll offset cannot satisfy the track switch check.
        scrollAwayFromOpening(in: app)
        app.buttons["phoneNext"].tap()
        assertSelectedLyric("Next track lyric", in: app)
        XCTAssertFalse(opening.exists)
    }

    @MainActor private func scrollAwayFromOpening(in app: XCUIApplication) {
        let opening = app.buttons["Opening lyric"]
        let viewport = app.scrollViews["lyricsScrollView"]
        for _ in 0..<3 where opening.exists && viewport.frame.intersects(opening.frame) {
            viewport.swipeUp()
        }
        XCTAssertFalse(opening.exists && viewport.frame.intersects(opening.frame))
    }

    @MainActor private func verifyManualLyricsScroll(in app: XCUIApplication) {
        scrollAwayFromOpening(in: app)
        let follow = app.buttons["Follow Current Line"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        let position = app.sliders["Playback Position"]
        position.adjust(toNormalizedSliderPosition: 0.75)
        position.adjust(toNormalizedSliderPosition: 0.1)
        let opening = app.buttons["Opening lyric"]
        XCTAssertFalse(opening.exists && opening.isHittable)
        follow.tap()
        assertSelectedLyric("Opening lyric", in: app)
    }

    @MainActor private func assertSelectedLyric(
        _ text: String, in app: XCUIApplication, timeout: TimeInterval = 5,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let viewport = app.scrollViews["lyricsScrollView"]
        let lyric = viewport.buttons[text]
        let selectedAndVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            lyric.exists && lyric.isSelected && lyric.isHittable
                && viewport.frame.insetBy(dx: -1, dy: -1).contains(lyric.frame)
        }, object: nil)
        guard XCTWaiter.wait(for: [selectedAndVisible], timeout: timeout) != .completed else { return }
        attachScreenshot(in: app, name: "Expected selected lyric \(text)")
        let state = lyric.exists
            ? "selected \(lyric.isSelected), hittable \(lyric.isHittable), frame \(lyric.frame)"
            : "lyric missing"
        let selected = viewport.buttons.matching(NSPredicate(format: "selected == true")).allElementsBoundByIndex
        let position = app.sliders["Playback Position"].value as? String ?? "unavailable"
        XCTFail(
            "Expected \(text) selected and visible (\(state)). Viewport \(viewport.frame), "
                + "selected text \(selected.map(\.label)), playback position \(position)",
            file: file, line: line
        )
    }
}
#endif
