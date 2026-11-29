import XCTest

/// The round buttons beside the voice orb answer on their whole circle, not only on the glyph.
final class VoiceOrbButtonsUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES", "-sidra.assistantDemo", "plan"]
        app.launch()
        return app
    }

    /// Near the rim on four sides, well away from the X itself: each tap ends the session.
    func testTheCloseButtonAnswersNearItsRim() {
        for (dx, dy) in [(0.12, 0.5), (0.88, 0.5), (0.5, 0.12), (0.5, 0.88)] {
            let app = launch()
            let close = app.buttons["assistant-end"], orb = app.descendants(matching: .any)["assistant-orb"]
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(close.frame.width, 40); XCTAssertGreaterThanOrEqual(close.frame.height, 40)
            close.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
            XCTAssertTrue(orb.waitForNonExistence(timeout: 3), "a tap at (\(dx), \(dy)) of the close button did nothing")
            app.terminate()
        }
    }

    func testTheCloseButtonAnswersInItsMiddleAndToVoiceOver() {
        let app = launch()
        let close = app.buttons["assistant-end"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertEqual(close.label, "End the voice session")
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant-orb"].waitForNonExistence(timeout: 3))
    }

    /// The text view button is the same control: its rim opens the thread.
    func testTheTextButtonAnswersNearItsRim() {
        let app = launch()
        let text = app.buttons["assistant-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["assistant-send"].waitForExistence(timeout: 3), "the thread did not open")
    }

    /// The text view closes from anywhere on its Done button, also on the padding around the word. Done has no
    /// fill, and a button without one took a touch only on its letters and its outline: on Apple Vision Pro a
    /// look and a pinch missed it (2026-11-29).
    func testTheTextViewsDoneAnswersOnItsWholeButton() {
        for (dx, dy) in [(0.08, 0.5), (0.92, 0.5), (0.5, 0.2), (0.5, 0.8), (0.5, 0.5)] {
            let app = launch()
            let text = app.buttons["assistant-text"]
            XCTAssertTrue(text.waitForExistence(timeout: 10))
            text.tap()
            let done = app.buttons["assistant-thread-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 4), "the text view did not open")
            XCTAssertGreaterThanOrEqual(done.frame.height, 30)
            done.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 3), "a tap at (\(dx), \(dy)) of Done did not close the text view")
            XCTAssertTrue(app.descendants(matching: .any)["assistant-orb"].exists, "closing the text view must leave the session and its orb")
            app.terminate()
        }
    }
}
