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
        let toBottom = app.buttons["agent-chat-to-bottom"]
        XCTAssertFalse(toBottom.exists, "the hint shows at the end of the talk")
        app.swipeDown()
        XCTAssertTrue(toBottom.waitForExistence(timeout: 3), "no way back to the end after a scroll up")
        XCTAssertTrue(app.staticTexts["rate-limit.md"].waitForExistence(timeout: 4), "the file the agent made is not offered")
        XCTAssertTrue(app.buttons["Download rate-limit.md"].exists)
        XCTAssertTrue(app.buttons["Copy the code"].exists)
        // A download opens in the system's preview when it ends (its controls are outside the app's own tree).
        app.buttons["Download rate-limit.md"].tap()
        let covered = expectation(for: NSPredicate(format: "hittable == false"), evaluatedWith: app.buttons["chat-mode"])
        wait(for: [covered], timeout: 8)   // the preview is over the pane
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.097)).tap()   // the preview's close button
        wait(for: [expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.buttons["chat-mode"])], timeout: 5)
        XCTAssertTrue(app.buttons["Save"].exists, "the downloaded file keeps its Save")
        let up = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); up.name = "agent-chat-files"; up.lifetime = .keepAlways; add(up)
        toBottom.tap()
        XCTAssertTrue(toBottom.waitForNonExistence(timeout: 3), "the hint stayed at the end")
        XCTAssertEqual(chat.label, "Show the terminal")
        chat.tap()
        XCTAssertTrue(app.staticTexts["Keep it in Redis then."].waitForNonExistence(timeout: 3))
    }

    /// On a phone the reply field's keyboard hides with its own button, and with a tap on the talk.
    func testTheKeyboardHides() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("phone only") }
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["chat-mode"].waitForExistence(timeout: 10))
        app.buttons["chat-mode"].tap()
        let field = app.descendants(matching: .any)["agent-chat-field"].firstMatch, hide = app.buttons["agent-chat-hide-keyboard"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 4))
        hide.tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 3), "the button did not hide the keyboard")
        field.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 4))
        app.staticTexts["Keep it in Redis then."].tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 3), "a tap on the talk did not hide the keyboard")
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

    /// A session at work adds rows all the time. Scrolled up, the list stays where you read; at the end, it follows.
    func testTheListStaysWhereYouReadWhileTheTalkGrows() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES", "-sidra.chatGrows", "YES"]
        app.launch()
        let chat = app.buttons["chat-mode"]
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        chat.tap()
        // At the end, it follows: each new answer comes into view.
        XCTAssertTrue(app.staticTexts["Step 2 is done. The agent goes on with the next one."].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Step 3 is done. The agent goes on with the next one."].waitForExistence(timeout: 8), "at the end the list did not follow")
        XCTAssertTrue(app.staticTexts["Step 3 is done. The agent goes on with the next one."].isHittable)
        // Scrolled up: a row you read does not move while more arrive.
        app.swipeDown()
        sleep(1)
        let rows = ["Keep it in Redis then.", "Step 1 is done. The agent goes on with the next one.", "That needs a new table for the migration. I will ask before I run it."]
        guard let read = rows.map({ app.staticTexts[$0] }).first(where: { $0.exists && $0.isHittable }) else { return XCTFail("no row to read is on the screen") }
        let before = read.frame.minY
        sleep(8)   // two or three more reads, each with a new row
        XCTAssertEqual(read.frame.minY, before, accuracy: 2, "the list jumped while it was read")
        XCTAssertTrue(read.isHittable)
        // The mic key sits in the chat's top corner, clear of Send.
        let mic = app.descendants(matching: .any)["Dictate a reply"], send = app.buttons["agent-chat-send"]
        XCTAssertTrue(mic.exists && send.exists)
        XCTAssertFalse(mic.frame.intersects(send.frame), "the mic covers Send")
        XCTAssertLessThan(mic.frame.maxY, send.frame.minY)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "chat-growing"; shot.lifetime = .keepAlways; add(shot)
    }

    /// The header names the work the chat talks to, and its menu moves the chat to another agent's pane.
    func testTheHeaderPicksWhichAgentTheChatTalksTo() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        let chat = app.buttons["chat-mode"]
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        chat.tap()
        let target = app.buttons["agent-chat-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        XCTAssertTrue(target.label.contains("Rate limit login"), target.label)
        target.tap()
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fix flaky test'")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 4), "the other agent of this space is not offered")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "chat-target"; shot.lifetime = .keepAlways; add(shot)
        other.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'agent-chat-target' AND label CONTAINS 'Fix flaky test'")).firstMatch.waitForExistence(timeout: 6), "the chat did not move to the picked agent")
        XCTAssertTrue(app.textFields["Reply to Codex"].waitForExistence(timeout: 4) || app.textViews["Reply to Codex"].exists || app.staticTexts["Reply to Codex"].exists, "the reply field still names the first agent")
    }
}
