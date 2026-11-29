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
        XCTAssertTrue(app.staticTexts["Keep it in Redis then."].waitForExistence(timeout: 8), "the conversation did not load")
        XCTAssertTrue(app.textFields["agent-chat-field"].exists || app.textViews["agent-chat-field"].exists)
        XCTAssertFalse(app.buttons["agent-chat-send"].isEnabled, "nothing to send yet")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "agent-chat"; shot.lifetime = .keepAlways; add(shot)
        // The agent's question, with its options as buttons; a tap answers it.
        let option = app.buttons["agent-chat-option-1"]
        XCTAssertTrue(option.waitForExistence(timeout: 8), "the question did not show")
        XCTAssertTrue(app.buttons["agent-chat-option-3"].exists)
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5), "the answered question stayed")
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); after.name = "agent-chat-answered"; after.lifetime = .keepAlways; add(after)
        // Further up: the file the agent made, with its download, and the code section with Copy.
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["rate-limit.md"].waitForExistence(timeout: 4), "the file the agent made is not offered")
        XCTAssertTrue(app.buttons["Download rate-limit.md"].exists)
        XCTAssertTrue(app.buttons["Copy the code"].exists)
        let up = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); up.name = "agent-chat-files"; up.lifetime = .keepAlways; add(up)
        XCTAssertEqual(chat.label, "Show the terminal")
        chat.tap()
        XCTAssertTrue(app.staticTexts["Keep it in Redis then."].waitForNonExistence(timeout: 3))
    }
}
