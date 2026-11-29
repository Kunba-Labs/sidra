import XCTest

/// The footer's Chat button turns a herdr pane into the agent's conversation, and back.
final class AgentChatUITests: XCTestCase {
    func testTheChatSwitchShowsTheConversationAndTheTerminalAgain() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        let chat = app.buttons["chat-mode"]
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        XCTAssertEqual(chat.label, "Show the agent as a chat")
        chat.tap()
        XCTAssertTrue(app.staticTexts["Add a rate limit to the login route. Five tries a minute."].waitForExistence(timeout: 8), "the conversation did not load")
        XCTAssertTrue(app.textFields["agent-chat-field"].exists || app.textViews["agent-chat-field"].exists)
        XCTAssertFalse(app.buttons["agent-chat-send"].isEnabled, "nothing to send yet")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "agent-chat"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(chat.label, "Show the terminal")
        chat.tap()
        XCTAssertTrue(app.staticTexts["Add a rate limit to the login route. Five tries a minute."].waitForNonExistence(timeout: 3))
    }
}
