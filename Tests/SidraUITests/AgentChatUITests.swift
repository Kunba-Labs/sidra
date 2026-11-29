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

    /// A picture in the chat opens full size, and there it zooms: two taps, a pinch, and back.
    func testAPictureInTheChatZooms() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        let chat = app.buttons["chat-mode"]
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        chat.tap()
        let picture = app.buttons["Picture limit.png. Opens full size."]
        if !picture.waitForExistence(timeout: 8) { app.swipeDown() }
        XCTAssertTrue(picture.waitForExistence(timeout: 6), "the picture the agent named did not load")
        if !picture.isHittable { app.swipeDown() }
        picture.tap()
        let image = app.descendants(matching: .any)["image-zoom"]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        XCTAssertEqual(image.value as? String, "100 percent")
        image.doubleTap()
        XCTAssertEqual(image.value as? String, "250 percent")
        image.pinch(withScale: 1.8, velocity: 1.5)
        let grown = Int((image.value as? String ?? "0").prefix { $0.isNumber }) ?? 0
        XCTAssertGreaterThan(grown, 250, "the pinch did not zoom in")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "zoomed"; shot.lifetime = .keepAlways; add(shot)
        image.doubleTap()
        XCTAssertEqual(image.value as? String, "100 percent", "two taps bring it back")
        image.pinch(withScale: 0.5, velocity: -1.5)
        XCTAssertEqual(image.value as? String, "100 percent", "it does not shrink under full size")
        app.buttons["Close"].tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 3))
    }
}
