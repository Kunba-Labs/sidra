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
}
