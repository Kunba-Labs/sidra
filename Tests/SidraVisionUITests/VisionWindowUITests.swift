import XCTest

/// Apple Vision Pro: a pane window's header buttons take a tap, and the window has no Close of its own.
final class VisionWindowUITests: XCTestCase {
    func testTheHeaderButtonsWork() throws {
        #if os(visionOS)
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.visionOpen", "w1"]
        app.launch()
        let chat = app.buttons["chat-mode"]
        XCTAssertTrue(chat.waitForExistence(timeout: 15))
        XCTAssertEqual(chat.label, "Show the agent as text")
        XCTAssertFalse(app.buttons["vision-close"].exists, "the system closes a window; the header has no Close")
        chat.tap()
        wait(for: [expectation(for: NSPredicate(format: "label == %@", "Show the terminal"), evaluatedWith: chat)], timeout: 5)
        chat.tap()
        wait(for: [expectation(for: NSPredicate(format: "label == %@", "Show the agent as text"), evaluatedWith: chat)], timeout: 5)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "vision-window"; shot.lifetime = .keepAlways; add(shot)
        #else
        throw XCTSkip("Apple Vision Pro only")
        #endif
    }
}
