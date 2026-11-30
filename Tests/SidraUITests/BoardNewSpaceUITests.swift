import XCTest

final class BoardNewSpaceUITests: XCTestCase {
    /// The activity board's New space opens the herdr bar's folder picker.
    func testNewSpaceOnTheBoardOpensTheFolderPicker() {
        let app = XCUIApplication()
        app.launchArguments = ["-sidra.demo", "-sidra.freshWorkspace", "-sidra.noAutoFocus", "-sidra.onboarded", "YES", "-sidra.boardOpen", "YES"]
        app.launch()
        let button = app.buttons["board-new-space"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        button.tap()
        XCTAssertTrue(app.textFields["new-space-search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["new-space-new-folder"].exists)
    }
}
