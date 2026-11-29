import XCTest

/// HackerTab against the live Hacker News APIs.
final class HackerTabUITests: XCTestCase {
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.noAutoFocus", "-sidra.onboarded", "YES"] + extra
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testKeysInThePane() throws {
        let app = launch(["-sidra.freshWorkspace", "-hackertab.open", "YES", "-hackertab.demo", "discussion"])
        let counter = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Thread '")).firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 40), "the discussion did not load")
        sleep(2)
        func selected(_ pattern: String) -> String? {
            let q = app.buttons.matching(NSPredicate(format: "selected == true AND label MATCHES %@", pattern)).firstMatch
            return q.exists ? q.label : nil
        }
        let comment = { selected(".* ago, .*") }
        let story = { selected("[0-9]{2}, .*") }
        let thread = { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Thread '")).firstMatch.label }
        shot(app, "hackertab-start")

        app.typeKey("j", modifierFlags: []); let first = comment()
        app.typeKey("j", modifierFlags: [])
        XCTAssertNotNil(first, "j did not put the cursor on a comment")
        XCTAssertNotEqual(comment(), first, "the second j did not move the cursor")
        let t0 = thread()
        app.typeKey("n", modifierFlags: [])
        XCTAssertNotEqual(thread(), t0, "n did not go to the next thread")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(comment()?.contains("collapsed") == true, "space did not collapse the comment")
        app.typeKey(" ", modifierFlags: []); app.typeKey("f", modifierFlags: [])
        XCTAssertTrue(app.buttons["all threads"].exists, "f did not focus the thread")
        // f again leaves focus. (Esc does the same, but XCUI's Esc does not reach the app in the Simulator.)
        app.typeKey("f", modifierFlags: [])
        XCTAssertFalse(app.buttons["all threads"].exists, "f did not leave focus")
        shot(app, "hackertab-discussion")

        let before = story()
        XCTAssertNotNil(before, "no story selected")
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertNotEqual(story(), before, "↓ did not select the next story")
        app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(story(), before, "↑ did not go back to the story")

        app.typeKey("/", modifierFlags: [])
        let find = app.textFields["find in thread"]
        XCTAssertTrue(find.waitForExistence(timeout: 5), "/ did not open find")
        app.typeKey("j", modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(find.value as? String, "j", "j did not go into the find field")
        XCTAssertEqual(story(), before, "↓ changed the story while typing in find")
        shot(app, "hackertab-find")
    }


    /// The replies feed against live Hacker News: a name, the replies to its comments, and one opened at the reply.
    func testRepliesToAName() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.noAutoFocus", "-sidra.onboarded", "YES", "-sidra.freshWorkspace", "-hackertab.open", "YES"]
        XCUIDevice.shared.orientation = .portrait   // the keys test leaves the device on its side, and there the keyboard hides the list
        app.launch()
        let tab = app.buttons["hn-feed-replies"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "no replies feed")
        tab.tap()
        let name = app.textFields["hn-user"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        // HN's moderator: many comments, many replies. The field keeps the name of the run before: clear it first.
        name.tap(); name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "dang\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'to you: '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no reply listed for a name that gets many")
        shot(app, "replies")
        row.tap()
        // The story's discussion opens, with the way out to Hacker News itself.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Thread '")).firstMatch.waitForExistence(timeout: 40), "the reply's discussion did not open")
        XCTAssertTrue(app.descendants(matching: .any)["hn-open"].waitForExistence(timeout: 5), "no way to the story's page on Hacker News")
        sleep(2)
        shot(app, "reply-open")
    }
}
