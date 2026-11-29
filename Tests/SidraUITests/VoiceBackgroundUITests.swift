import XCTest

/// The voice assistant's consent sheet, and a real session that leaves the screen (spec F22).
final class VoiceBackgroundUITests: XCTestCase {
    private func launch(consented: Bool, key: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES",
                               "-sidra.assistant.consent", consented ? "YES" : "NO", "-sidra.assistant.voice", "YES", "-sidra.assistant.background", "YES"]
        if let key { app.launchEnvironment["OPENAI_API_KEY"] = key }
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testNoSessionStartsBeforeConsent() {
        let app = launch(consented: false)
        app.buttons["assistant-button"].tap()
        XCTAssertTrue(app.staticTexts["Your speech goes to OpenAI"].waitForExistence(timeout: 5))
        shot("consent")
        XCTAssertFalse(app.otherElements["assistant-orb"].exists, "no session behind the sheet")
        app.buttons["voice-consent-decline"].tap()
        XCTAssertFalse(app.staticTexts["Your speech goes to OpenAI"].waitForExistence(timeout: 1.5))
        XCTAssertFalse(app.otherElements["assistant-orb"].exists)
    }

    /// Against the real service, with the Mac's microphone muted at once: `TEST_RUNNER_OPENAI_API_KEY=… xcodebuild test`.
    func testASessionLivesThroughTheBackground() throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OpenAI key in the environment") }
        addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow", "OK", "Continue"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        let app = launch(consented: true, key: key)
        app.buttons["assistant-button"].tap()
        let orb = app.descendants(matching: .any)["assistant-orb"]
        XCTAssertTrue(orb.waitForExistence(timeout: 10))
        let listening = NSPredicate(format: "label CONTAINS 'listening'"), muted = NSPredicate(format: "label CONTAINS 'muted'")
        wait(for: [expectation(for: listening, evaluatedWith: orb)], timeout: 30)
        orb.tap()   // mute: no room audio leaves the Mac, and the engine keeps running
        wait(for: [expectation(for: muted, evaluatedWith: orb)], timeout: 5)

        XCUIDevice.shared.press(.home)
        sleep(3); shot("home-with-session")
        sleep(40)   // longer than iOS lets a silent app run
        app.activate()
        XCTAssertTrue(orb.waitForExistence(timeout: 5), "the session ended in the background")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'connection was lost' OR label CONTAINS 'left the screen'")).firstMatch.exists)
        orb.tap()
        wait(for: [expectation(for: listening, evaluatedWith: orb)], timeout: 5)
        shot("back-in-front")
        app.buttons["assistant-end"].tap()
        XCTAssertTrue(orb.waitForNonExistence(timeout: 5))
    }
}
