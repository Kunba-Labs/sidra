import XCTest

/// App Store screenshots from the demo mode (`-sidra.demo`, Debug only): no real machine, server or account.
/// Writes PNGs to SIDRA_SHOT_DIR; tools/store-shots.sh runs it on an iPad and an iPhone simulator.
final class StoreScreenshotsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var phone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// The site's hero clip: the demo agent types a turn (-sidra.demoTyping) while tools/site-clips.sh records the simulator.
    /// The turn plays again and again. The first pass ends on the agent's question with the keyboard down; in the
    /// second pass Sidra's keyboard is up. The script cuts the clip from both: keyboard up while the turn arrives,
    /// down at the question.
    func testAgentTurnClip() throws {
        guard ProcessInfo.processInfo.environment["SIDRA_CLIP"] != nil else { throw XCTSkip("the site's clips run from tools/site-clips.sh") }
        app = XCUIApplication()
        // No -sidra.noAutoFocus here: the keyboard and its button exist only while the terminal has the focus.
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.demoTyping"]
        app.launch()
        XCUIDevice.shared.orientation = phone ? .portrait : .landscapeLeft
        let hide = app.buttons["Hide keyboard"].firstMatch
        if hide.waitForExistence(timeout: 8) { hide.tap() }   // the first pass has the keyboard down
        let question = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Run database migration'")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 40))   // the first pass ends
        wait(for: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: question)], timeout: 30)   // the second starts
        app.buttons["Show Sidra keyboard"].firstMatch.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 40))
        // ponytail: a tap on "Hide keyboard" from XCUITest does not close the panel here, so the script takes the
        // question with the keyboard down from the first pass. Close it in the test when that tap works.
        sleep(9)   // the question stays for the rest of the pass
    }

    func testStoreScreenshots() throws {
        guard ProcessInfo.processInfo.environment["SIDRA_SHOT_DIR"] != nil else { throw XCTSkip("store screenshots run from tools/store-shots.sh") }
        app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-chess.reset", "YES"]
        app.launch()
        XCUIDevice.shared.orientation = phone ? .portrait : .landscapeLeft
        sleep(6)
        shot("01-herdr")

        app.buttons["substrate-pill"].firstMatch.tap()
        sleep(3)
        shot("02-substrate")
        dismissPopover()

        tab(3)   // Pipelines
        let failed = app.buttons["pipeline-9103"].firstMatch
        if failed.waitForExistence(timeout: 10) { failed.tap() }
        sleep(2)
        let unit = app.buttons["unit, failed"].firstMatch
        if unit.waitForExistence(timeout: 5) { unit.tap() }
        sleep(3)
        shot("03-pipelines")

        tab(2)   // the devbox shell
        sleep(2)
        shot("04-ssh")

        app.buttons["New tab"].firstMatch.tap()
        sleep(2)
        shot("05-new-tab")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)

        tab(4)   // Chess
        let start = app.buttons["Start round 1"]
        if start.waitForExistence(timeout: 5) {
            app.buttons["White"].tap()
            start.tap()
            for (from, to) in [("e2", "e4"), ("g1", "f3")] {
                app.descendants(matching: .any)["square-\(from)"].tap()
                app.descendants(matching: .any)["square-\(to)"].tap()
                sleep(6)   // the engine answers after its pause
            }
        }
        shot("06-chess")
    }

    private func tab(_ n: Int) {
        app.typeKey(Character("\(n)").description, modifierFlags: .command)
        sleep(2)
    }

    private func dismissPopover() {
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        sleep(1)
        if app.buttons["substrate-pill"].firstMatch.isHittable == false { app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.98)).tap() }
        sleep(1)
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SIDRA_SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
