import XCTest

final class QuestionTypeUITests: XCTestCase {
    /// iPhone: "tell Claude what to do" on a question's card opens the compose bar, and the bar stays for the answer.
    func testTheComposeBarStaysForATypedAnswer() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("phone only") }
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES"]
        app.launch()
        let option = app.buttons["terminal-question-3"]
        XCTAssertTrue(option.waitForExistence(timeout: 20))
        option.tap()
        let hide = app.buttons["Hide keyboard"]
        XCTAssertTrue(hide.waitForExistence(timeout: 4), "the compose bar did not open")
        sleep(4)   // the terminal gets smaller and draws again
        XCTAssertTrue(hide.exists, "the compose bar closed again")
        XCTAssertFalse(option.exists, "the card came back over the answer")
    }
}
