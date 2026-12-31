#if os(iOS)
import AVFoundation
import CoreImage
import XCTest

/// Select partially folded portrait in Device Hub; synthetic rotation does not change the real Duo display.
final class DuoFullScreenVideoUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testPartiallyFoldedPortraitVideoStaysAboveTheFold() async throws {
        let language = ProcessInfo.processInfo.environment["DUO_FULL_SCREEN_TEST_LANGUAGE"] == "ja" ? "ja" : "en"
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-duo-layout", "--ui-testing-duo-autoplay-probe",
            "-AppleLanguages", "(\(language))", "-AppleLocale", language == "ja" ? "ja_JP" : "en_US"
        ]
        app.launchEnvironment["PHONE_LAYOUT_VIDEO_BASE64"] = try await makeVideo().base64EncodedString()
        app.launch()
        let layout = duoDiagnostic("duoLayoutMetrics", in: app)
        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        let geometry = try metrics(layout)
        try XCTSkipUnless(geometry["portrait"] as? Bool == true && geometry["hasActiveDivision"] as? Bool == true,
                          "Select partially folded portrait in Device Hub.")
        let window = app.windows.firstMatch.frame
        try verifyScreenCoordinates(window, geometry: geometry)
        let playback = duoDiagnostic("duoPlaybackMetrics", in: app)
        await fulfillment(of: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "\"playing\":true"), object: playback
        )], timeout: 10)
        let showVideo = app.buttons["showVideoButton"]
        XCTAssertTrue(showVideo.waitForExistence(timeout: 5))
        showVideo.tap()

        let video = duoDiagnostic("fullScreenVideoMetrics", in: app)
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        let frame = try metrics(video)
        try assertUpperVideoArea(frame, screen: window, geometry: geometry)
        try assertLowerControls(in: app, video: frame, screen: window, geometry: geometry)
        assertTransportAndClosing(in: app, showVideo: showVideo, language: language)
    }

    private func verifyScreenCoordinates(_ screen: CGRect, geometry: [String: Any]) throws {
        let safeArea = try XCTUnwrap(geometry["safeArea"] as? [String: Any])
        let width = try number("width", in: geometry)
            + number("leading", in: safeArea) + number("trailing", in: safeArea)
        let height = try number("height", in: geometry) + number("top", in: safeArea) + number("bottom", in: safeArea)
        try XCTSkipUnless(abs(screen.width - width) < 2 && abs(screen.height - height) < 2,
                          "Root and screen coordinate bounds differ; select the inner Duo display.")
    }

    private func assertUpperVideoArea(_ frame: [String: Any], screen: CGRect, geometry: [String: Any]) throws {
        XCTAssertEqual(try number("x", in: frame), screen.minX, accuracy: 2)
        XCTAssertEqual(try number("y", in: frame), screen.minY, accuracy: 2)
        XCTAssertEqual(try number("width", in: frame), screen.width, accuracy: 2)
        let height = try number("height", in: frame)
        XCTAssertGreaterThan(height, 0)
        XCTAssertLessThan(height, screen.height / 2)
        XCTAssertEqual(height, try activeDivisionFrame(screen: screen, geometry: geometry).minY - screen.minY,
                       accuracy: 2)
    }

    @MainActor private func assertLowerControls(
        in app: XCUIApplication, video: [String: Any], screen: CGRect, geometry: [String: Any]
    ) throws {
        let division = try activeDivisionFrame(screen: screen, geometry: geometry)
        let videoFrame = CGRect(x: try number("x", in: video), y: try number("y", in: video),
                               width: try number("width", in: video), height: try number("height", in: video))
        for identifier in ["videoFullScreenPlayPauseButton", "videoFullScreenCloseButton"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.isHittable, identifier)
            let frame = button.frame
            XCTAssertTrue(screen.contains(frame), identifier)
            XCTAssertGreaterThanOrEqual(frame.minY, division.maxY, identifier)
            XCTAssertGreaterThanOrEqual(frame.width, 44, identifier)
            XCTAssertGreaterThanOrEqual(frame.height, 44, identifier)
            XCTAssertFalse(frame.intersects(videoFrame), identifier)
        }
    }

    private func activeDivisionFrame(screen: CGRect, geometry: [String: Any]) throws -> CGRect {
        let divisions = try XCTUnwrap(geometry["division"] as? [[String: Any]])
        let division = try XCTUnwrap(divisions.first { $0["active"] as? Bool == true })
        let safeArea = try XCTUnwrap(geometry["safeArea"] as? [String: Any])
        return CGRect(
            x: try screen.minX + number("leading", in: safeArea) + number("x", in: division),
            y: try screen.minY + number("top", in: safeArea) + number("y", in: division),
            width: try number("width", in: division), height: try number("height", in: division)
        )
    }

    @MainActor private func assertTransportAndClosing(
        in app: XCUIApplication, showVideo: XCUIElement, language: String
    ) {
        let pauseLabel = language == "ja" ? "一時停止" : "Pause"
        let playLabel = language == "ja" ? "再生" : "Play"
        let playback = app.buttons["videoFullScreenPlayPauseButton"]
        XCTAssertTrue(playback.isHittable)
        XCTAssertTrue(playback.label.contains(pauseLabel))
        playback.tap()
        XCTAssertTrue(playback.label.contains(playLabel))
        playback.tap()
        XCTAssertTrue(playback.label.contains(pauseLabel))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Duo partially folded portrait full-screen video \(language)"
        image.lifetime = .keepAlways
        add(image)
        let close = app.buttons["videoFullScreenCloseButton"]
        XCTAssertTrue(close.label.contains(language == "ja" ? "閉じる" : "Close"))
        close.tap()
        XCTAssertTrue(showVideo.waitForExistence(timeout: 5))
        showVideo.tap()
        let videoSurface = app.buttons[language == "ja" ? "ビデオ" : "Video"]
        XCTAssertTrue(videoSurface.waitForExistence(timeout: 5))
        videoSurface.doubleTap()
        XCTAssertTrue(showVideo.waitForExistence(timeout: 5))
    }

    @MainActor private func metrics(_ element: XCUIElement) throws -> [String: Any] {
        let value = try XCTUnwrap(element.value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }

    private func number(_ key: String, in values: [String: Any]) throws -> Double {
        try XCTUnwrap(values[key] as? Double)
    }

    /// Two red frames spanning a minute keep the fixture small enough for the launch environment.
}

final class VideoResumeUITests: XCTestCase {
    @MainActor func testEnglishResumePrompt() async throws { try await verifyResumePrompt(japanese: false) }
    @MainActor func testJapaneseResumePrompt() async throws { try await verifyResumePrompt(japanese: true) }

    @MainActor private func verifyResumePrompt(japanese: Bool) async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing-phone-layout", "--ui-testing-compact-layout",
            "-AppleLanguages", japanese ? "(ja)" : "(en)", "-AppleLocale", japanese ? "ja_JP" : "en_US"
        ]
        app.launchEnvironment["PHONE_LAYOUT_VIDEO_BASE64"] = try await makeVideo().base64EncodedString()
        app.launch()
        app.tabButton(japanese ? "ビデオ" : "Videos").tap()
        let movie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTrack.'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        movie.tap()
        let dock = app.buttons["phoneLEDDock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        dock.tap()
        let playPause = app.buttons["phonePlayPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 10))
        playPause.tap()
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.4)
        let stop = app.buttons["phoneStop"]
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        movie.tap()
        let alert = app.alerts[japanese ? "動画を続きから再生しますか？" : "Resume Video?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let resume = alert.buttons.matching(NSPredicate(
            format: "label CONTAINS %@", japanese ? "から再生" : "Resume from"
        )).firstMatch
        XCTAssertTrue(resume.isHittable)
        let beginning = alert.buttons[japanese ? "先頭から再生" : "Start from Beginning"]
        XCTAssertTrue(beginning.isHittable)
        try withPlaybackVoiceOver {
            try resume.activatePlaybackControl(saying: japanese ? "から再生" : "Resume from")
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }
        dock.tap()
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.sliders.firstMatch.normalizedSliderPosition, 0.25)
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        movie.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        try withPlaybackVoiceOver {
            try beginning.activatePlaybackControl(saying: japanese ? "先頭から再生" : "Start from Beginning")
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }
        dock.tap()
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertLessThan(app.sliders.firstMatch.normalizedSliderPosition, 0.25)
    }
}

private extension XCTestCase {
    @MainActor func makeVideo() async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let frame = try CVMutablePixelBuffer(CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32ARGB),
            size: CVImageSize(width: 320, height: 180), compatibility: .cgImage
        ))
        frame.withUnsafeBuffer { CIContext().render(CIImage(color: .red), to: $0) }
        let pixelBuffer = CVReadOnlyPixelBuffer(frame)
        for second: Int64 in [0, 59] {
            // Suspends until the input is ready for more media data.
            try await receiver.append(pixelBuffer, with: CMTime(value: second, timescale: 1))
        }
        writer.endSession(atSourceTime: CMTime(value: 60, timescale: 1))
        receiver.finish()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return try Data(contentsOf: url)
    }
}
#endif
