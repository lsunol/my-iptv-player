import XCTest

/// Fullscreen on a real channel, driven like a user. The list is the public
/// `samples/demo.m3u` (AGENTS.md: samples use public streams only), seeded by
/// the debug-only `-uiTestList` launch argument. Playback needs the network.
final class FullscreenUITests: XCTestCase {
    private let demoList = "https://raw.githubusercontent.com/lsunol/my-iptv-player/main/samples/demo.m3u"
    private let channelName = "Mux Test Stream (HLS)"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func openFirstChannel() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestList", demoList]
        app.launch()
        let channel = app.staticTexts[channelName].firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 30), "the demo list did not load")
        channel.tap()
        return app
    }

    /// Polls the window shape: rotation is asynchronous, and the device's own
    /// orientation value does not follow the app's geometry requests.
    private func waitForOrientation(_ app: XCUIApplication, landscape: Bool, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let frame = app.windows.firstMatch.frame
            if (frame.width > frame.height) == landscape { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    @MainActor
    func testFullscreenRotatesAndAVKitButtonReturnsToPortrait() throws {
        let app = openFirstChannel()
        let enter = app.buttons["player.fullscreen"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20))
        enter.tap()
        XCTAssertTrue(waitForOrientation(app, landscape: true), "fullscreen did not rotate to landscape")

        // AVKit's own full-screen button (routed to the app's toggle): a tap
        // on the picture shows the controls, then the button leaves fullscreen.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let avkitButton = app.buttons["Fullscreen Button"]
        XCTAssertTrue(avkitButton.waitForExistence(timeout: 5), "AVKit's full-screen button is missing")
        avkitButton.tap()
        XCTAssertTrue(waitForOrientation(app, landscape: false), "the button did not return to portrait")
    }

    @MainActor
    func testFullscreenHasNoPermanentAppButtons() throws {
        let app = openFirstChannel()
        let enter = app.buttons["player.fullscreen"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20))
        enter.tap()
        XCTAssertTrue(waitForOrientation(app, landscape: true))

        // The native player brings its own controls: the app's own exit button
        // (VLC-only) must not be drawn on top of the picture.
        XCTAssertFalse(app.buttons["player.exitFullscreen"].waitForExistence(timeout: 2))
    }
}
