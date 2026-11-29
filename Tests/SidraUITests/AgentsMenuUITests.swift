import XCTest

/// The title bar's agents dropdown fits a phone: nothing runs under its rounded edge.
final class AgentsMenuUITests: XCTestCase {
    func testTheDropdownFitsThePhonesWidth() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        let pill = app.buttons["mux-agents"]
        XCTAssertTrue(pill.waitForExistence(timeout: 10))
        pill.tap()
        let agents = app.buttons["Agents"]
        XCTAssertTrue(agents.waitForExistence(timeout: 5), "the dropdown has no Agents tab: is a pipeline account connected in demo mode?")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "agents-menu"; shot.lifetime = .keepAlways; add(shot)
        let screen = app.windows.firstMatch.frame.width
        // The tab's border and the rows' right ends were cut on a 402 pt phone by a menu fixed at 420 pt.
        XCTAssertGreaterThanOrEqual(agents.frame.minX, 12, "the Agents tab runs under the left edge")
        let counts = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'agent' OR label ENDSWITH 'agents'")).allElementsBoundByIndex.filter { $0.frame.width > 0 && $0.frame.maxY < 700 }
        XCTAssertFalse(counts.isEmpty)
        for c in counts { XCTAssertLessThanOrEqual(c.frame.maxX, screen - 12, "\"\(c.label)\" runs under the right edge") }
    }
}
