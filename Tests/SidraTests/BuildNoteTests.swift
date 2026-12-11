import XCTest
import SidraWorkLog
@testable import Sidra

final class BuildNoteTests: XCTestCase {
    private func reply(_ targets: String) -> String { "Done.\n```substrate-builds\n{\"v\":1,\"targets\":[\(targets)]}\n```" }
    private let phone = #"{"name":"Orchard for iPhone","kind":"app","platform":"ios","status":"built","version":"1.4.0","build":"4c2922b","install":"https://builds.example/ios/manifest.plist"}"#
    private let site = #"{"name":"Site","kind":"web","status":"built","url":"https://orchard.test"}"#

    func testTheNewestTurnWithNewsShowsUntilItIsClosed() {
        let lasts = [(turn: 7, project: "orchard", text: reply(phone)), (turn: 9, project: "shipyard", text: "No block here."),
                     (turn: 8, project: "orchard", text: reply(#"{"name":"Site","kind":"web","status":"unchanged","url":"https://orchard.test"}"#))]
        XCTAssertEqual(BuildNote.pick(lasts, closed: 0)?.turn, 7, "a turn that rebuilt nothing makes no note")
        XCTAssertNil(BuildNote.pick(lasts, closed: 7))
        // The agent's next turn has no build: the note that was seen stays, and a newer build takes its place.
        let seen = BuildNote.pick(lasts, closed: 0)
        XCTAssertEqual(BuildNote.keep(seen, BuildNote.pick([(turn: 10, project: "orchard", text: "No build.")], closed: 0))?.turn, 7)
        XCTAssertEqual(BuildNote.keep(seen, BuildNote.pick([(turn: 12, project: "orchard", text: reply(site))], closed: 0))?.turn, 12)
        XCTAssertEqual(BuildNote.pick(lasts + [(turn: 12, project: "orchard", text: reply(site))], closed: 7)?.turn, 12, "a later build shows again")
    }

    func testTheButtonFollowsTheStateOfTheTarget() throws {
        let note = try XCTUnwrap(BuildNote.pick([(turn: 1, project: "orchard", text: reply(phone + "," + site))], closed: 0))
        let app = note.targets[0], web = note.targets[1]
        guard case .install(let u) = BuildNote.action(app, device: "ios", now: nil) else { return XCTFail("a manifest installs") }
        XCTAssertEqual(u.scheme, "itms-services")
        XCTAssertEqual(BuildNote.action(app, device: "ios", now: "4c2922b"), .install(u), "the link has this build")
        XCTAssertEqual(BuildNote.action(app, device: "ios", now: "9f1e2aa"), .newer(u, "9f1e2aa"))
        XCTAssertEqual(BuildNote.action(app, device: "macos", now: nil), .copy(URL(string: "https://builds.example/ios/manifest.plist")!))
        XCTAssertEqual(BuildNote.action(web, device: "ios", now: nil), .preview(URL(string: "https://orchard.test")!))
        XCTAssertEqual(BuildNote.head(note, newer: false).text, "Build ready")
        XCTAssertEqual(BuildNote.state(app, .newer(u, "9f1e2aa")), "newer build")
        XCTAssertEqual(BuildNote.state(web, .failed), "preview failed", "each icon says its own state")
        XCTAssertEqual(BuildNote.head(note, newer: true).text, "Newer build")
        let failed = try XCTUnwrap(BuildNote.pick([(turn: 2, project: "orchard", text: reply(#"{"name":"Site","kind":"web","status":"failed","url":"https://orchard.test","note":"Port 5180 is in use."}"#))], closed: 0))
        XCTAssertEqual(BuildNote.action(failed.targets[0], device: "ios", now: nil), .failed)
        XCTAssertEqual(BuildNote.head(failed, newer: false).text, "Preview failed")
        let mixed = try XCTUnwrap(BuildNote.pick([(turn: 3, project: "orchard", text: reply(phone + #","# + #"{"name":"Site","kind":"web","status":"failed","url":"https://orchard.test"}"#))], closed: 0))
        XCTAssertEqual(BuildNote.head(mixed, newer: false).text, "1 ready, 1 failed", "a failure does not hide the build that is ready")
    }
}
