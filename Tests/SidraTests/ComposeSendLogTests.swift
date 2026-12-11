#if os(iOS)
import XCTest
import UIKit
@testable import Sidra

@MainActor
final class ComposeSendLogTests: XCTestCase {
    func testASendIsRecordedWithTheAgeOfTheLastKey() {
        UserDefaults.standard.removeObject(forKey: Compose.logKey)
        let field = UITextView(); field.text = "tests pass when"
        Compose.shared.lastKey = Date().addingTimeInterval(-2)
        Compose.shared.logSend(field)
        let line = UserDefaults.standard.stringArray(forKey: Compose.logKey)?.last ?? ""
        XCTAssertTrue(line.contains("key 2.0"), line)
        XCTAssertTrue(line.contains("len 15 space false first false"), line)
        UserDefaults.standard.removeObject(forKey: Compose.logKey)
    }
}
#endif
