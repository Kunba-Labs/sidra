import XCTest
import SwiftUI
import UIKit
import SidraSSH
@testable import Sidra

final class HerdrTests: XCTestCase {
    /// The shape `herdr api snapshot` prints (protocol 22), trimmed.
    static let snapshot = #"""
    {"id":"cli:api:snapshot","result":{"snapshot":{"version":"0.9.1","protocol":22,"focused_workspace_id":"w4D","focused_pane_id":"w4D:pQ","focused_tab_id":"w4D:t1",
     "workspaces":[{"workspace_id":"w3W","label":"📊 status","number":1,"agent_status":"unknown","tab_count":1,"pane_count":2,"focused":false,"active_tab_id":"w3W:t1"},
                   {"workspace_id":"w4D","label":"webapp","number":2,"agent_status":"blocked","tab_count":2,"pane_count":2,"focused":true,"active_tab_id":"w4D:t1"}],
     "agents":[{"agent":"claude","agent_status":"blocked","pane_id":"w4D:pQ","workspace_id":"w4D","tab_id":"w4D:t1","terminal_title_stripped":"Webapp","cwd":"/p"},
               {"agent":"claude","agent_status":"working","pane_id":"w4D:pZ","workspace_id":"w4D","tab_id":"w4D:tB","terminal_title_stripped":"Jobs","cwd":"/p"},
               {"agent":"newagent","agent_status":"sleeping","pane_id":"w4D:pX","workspace_id":"w4D","tab_id":"w4D:tB"}],
     "panes":[{"pane_id":"w3W:p1","workspace_id":"w3W","cwd":"/home/dev/tools"},{"pane_id":"w4D:pQ","workspace_id":"w4D","cwd":"/home/dev/webapp"}],
     "tabs":[],"layouts":[]}}}
    """#

    func testParsesASnapshot() throws {
        let s = try MuxSnapshot.parse(Data(Self.snapshot.utf8))
        XCTAssertEqual(s.workspaces.map(\.label), ["📊 status", "webapp"])
        XCTAssertEqual(s.focused_workspace_id, "w4D")
        XCTAssertEqual(s.folder(of: "w4D"), "/home/dev/webapp")
        XCTAssertEqual(s.agents(in: "w4D").count, 3)
        XCTAssertEqual(s.agents.last?.agent_status, .unknown, "a status from a newer herdr reads as unknown, not a parse failure")
        XCTAssertEqual(s.count(.blocked), 1)
        XCTAssertEqual(s.count(.working), 1)
    }

    /// Settings › Spaces: herdr's order, by name, or the space whose agent changed last first.
    func testSpacesInTheChosenOrder() throws {
        func ws(_ id: String, _ label: String) -> String { #"{"workspace_id":"\#(id)","label":"\#(label)","number":1,"agent_status":"idle","tab_count":1,"focused":false}"# }
        func agent(_ ws: String, _ seq: Int) -> String { #"{"agent":"claude","agent_status":"idle","pane_id":"\#(ws):p\#(seq)","workspace_id":"\#(ws)","state_change_seq":\#(seq)}"# }
        let json = #"{"result":{"snapshot":{"workspaces":["# + [ws("a", "shipyard"), ws("b", "Atlas"), ws("c", "orchard 10"), ws("d", "orchard 2")].joined(separator: ",")
            + #"],"agents":["# + [agent("a", 4), agent("d", 9), agent("d", 2), agent("b", 7)].joined(separator: ",") + #"],"panes":[]}}}"#
        let s = try MuxSnapshot.parse(Data(json.utf8))
        XCTAssertEqual(s.spaces(.herdr).map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(s.spaces(.name).map(\.id), ["b", "d", "c", "a"], "case does not count, and 2 comes before 10")
        XCTAssertEqual(s.spaces(.recent).map(\.id), ["d", "b", "a", "c"], "a space's newest agent counts; a space without an agent is last")
        // No agent reports a count of state changes (Rex): the spaces keep their own order.
        let plain = try MuxSnapshot.parse(Data(json.replacingOccurrences(of: #""state_change_seq":"#, with: #""other":"#).utf8))
        XCTAssertEqual(plain.order(.recent), .herdr)
        XCTAssertEqual(plain.spaces(.recent).map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(plain.order(.name), .name)
    }

    /// Same name and folder share a chip; same name elsewhere, or no folder known, does not.
    func testSameProjectSpacesShareAChip() throws {
        let json = #"""
        {"result":{"snapshot":{"workspaces":[{"workspace_id":"a","label":"Atlas","number":1,"agent_status":"idle","tab_count":1,"focused":false},{"workspace_id":"b","label":"ledger","number":1,"agent_status":"idle","tab_count":1,"focused":false},{"workspace_id":"c","label":"Atlas","number":1,"agent_status":"idle","tab_count":1,"focused":false},{"workspace_id":"d","label":"Atlas","number":1,"agent_status":"idle","tab_count":1,"focused":false},{"workspace_id":"e","label":"x","number":1,"agent_status":"idle","tab_count":1,"focused":false},{"workspace_id":"f","label":"x","number":1,"agent_status":"idle","tab_count":1,"focused":false}],"agents":[],"panes":[{"pane_id":"1","workspace_id":"a","cwd":"/T"},{"pane_id":"2","workspace_id":"c","cwd":"/T"},{"pane_id":"3","workspace_id":"d","cwd":"/other"}],"focused_pane_id":null,"focused_workspace_id":"c","version":null}}}
        """#
        let s = try MuxSnapshot.parse(Data(json.utf8))
        XCTAssertEqual(s.chips(s.workspaces).map { $0.map(\.id) }, [["a", "c"], ["b"], ["d"], ["e"], ["f"]])
    }

    func testServerNotRunningIsExplained() {
        let reply = #"{"id":"x","error":{"code":"server_not_running","message":"no herdr server is running"}}"#
        XCTAssertThrowsError(try MuxSnapshot.parse(Data(reply.utf8))) { e in
            XCTAssertEqual((e as? HerdrError)?.code, "server_not_running")
            XCTAssertTrue(describeError(e).contains("not running"))
        }
    }

    func testWorstStatusLeads() {
        XCTAssertEqual(MuxStatus.worst([.idle, .working, .done]), .working)
        XCTAssertEqual(MuxStatus.worst([.working, .blocked]), .blocked)
        XCTAssertEqual(MuxStatus.worst([]), .unknown)
    }

    func testSessionArgumentIsQuoted() {
        XCTAssertEqual(Herdr.sessionArg(nil), "")
        XCTAssertEqual(Herdr.sessionArg("default"), "")
        XCTAssertEqual(Herdr.sessionArg("it's"), #" --session 'it'\''s'"#)
        XCTAssertEqual(Herdr.attachCommand(session: "work"), "exec sh ~/.local/share/sidra/herdr-attach.sh 'work'")
        XCTAssertEqual(Herdr.attachCommand(session: "default"), "exec sh ~/.local/share/sidra/herdr-attach.sh")
        XCTAssertEqual(HerdrAdapter().splitPaneCommand(session: nil, pane: "p_1", down: true), "herdr pane split 'p_1' --direction down --focus")
        XCTAssertTrue(Herdr.attachScript.contains("HERDR_CONFIG_PATH"), "Sidra's client reads its own config copy")
        XCTAssertTrue(Herdr.installScript.hasSuffix("\nSIDRA_EOF\n"))
    }

    /// The new-space picker's projects folder: where the spaces sit wins, then common names, then ~.
    func testProjectRootsRanking() {
        let home = "/home/ann"
        XCTAssertEqual(MuxMonitor.rankRoots(home: home, spaceFolders: ["/home/ann/src/a", "/home/ann/src/b", "/srv/x/y", "/home/ann"], existing: ["~/src", "~/code"]),
                       ["~/src", "/srv/x", "~/code", "~"])
        XCTAssertEqual(MuxMonitor.rankRoots(home: home, spaceFolders: [], existing: []), ["~"])
    }

    /// The board's model names: labels, and only safe session ids reach the shell line.
    func testModels() throws {
        XCTAssertEqual(MuxMonitor.modelLabel("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(MuxMonitor.modelLabel("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(MuxMonitor.modelLabel("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(MuxMonitor.modelLabel("gpt-6.1-sol"), "GPT-6.1 Sol")
        XCTAssertEqual(MuxMonitor.modelLabel("o4-mini"), "o4-mini")
        let json = #"""
        {"result":{"snapshot":{"workspaces":[],"panes":[],"focused_pane_id":null,"focused_workspace_id":null,"version":null,"agents":[
          {"agent":"claude","agent_status":"idle","pane_id":"1","workspace_id":"w","agent_session":{"value":"abc-1"}},
          {"agent":"codex","agent_status":"done","pane_id":"2","workspace_id":"w","agent_session":{"value":"def-2"}},
          {"agent":"claude","agent_status":"idle","pane_id":"3","workspace_id":"w","agent_session":{"value":"x; rm -rf ~"}},
          {"agent":"pi","agent_status":"idle","pane_id":"4","workspace_id":"w","agent_session":{"value":"ghi"}}]}}}
        """#
        let s = try MuxSnapshot.parse(Data(json.utf8))
        let script = try XCTUnwrap(MuxMonitor.modelScript(s.agents))
        XCTAssertTrue(script.contains(".claude*/projects/*/abc-1.jsonl"))
        XCTAssertTrue(script.contains("-name '*def-2.jsonl'"))
        XCTAssertFalse(script.contains("rm -rf"))
        XCTAssertFalse(script.contains("ghi"))
    }

    func testClaudeNotesQuestionOnlyWhenThePluginIsListedAndOff() {
        func list(_ rows: String) -> Data { Data("[\(rows)]".utf8) }
        let other = #"{"id":"figma@claude-plugins-official","version":"2.2.211","scope":"user","enabled":true}"#
        XCTAssertTrue(ClaudeNotes.isOff(list(other + #",{"id":"cc-plugin-you-should-know@builtin","version":"unknown","scope":"user","enabled":false}"#)))
        XCTAssertFalse(ClaudeNotes.isOff(list(other + #",{"id":"cc-plugin-you-should-know@builtin","version":"unknown","scope":"user","enabled":true}"#)))
        XCTAssertFalse(ClaudeNotes.isOff(list(other)))                       // a Claude Code without the plugin
        XCTAssertFalse(ClaudeNotes.isOff(Data("claude: command not found".utf8)))
    }

    // MARK: Apple Vision Pro: the window a space opens, and the space in front

    func testASpaceOpensThePaneItShowsAndTheLastShownSpaceIsInFront() throws {
        let s = try MuxSnapshot.parse(Data(DemoMode.snapshot().utf8))
        let api = try XCTUnwrap(s.workspaces.first { $0.label == "api" })
        let pane = try XCTUnwrap(s.shownPane(of: api.id))
        XCTAssertEqual(pane.workspace_id, api.id); XCTAssertNotNil(pane.terminal_id, "a window can only stream a pane with a terminal id")
        XCTAssertNil(s.shownPane(of: "no-such-space"))
        // herdr's own focus until the assistant has shown a space in a window of its own; a space that is gone falls back.
        let focused = s.workspaces.first { $0.id == s.focused_workspace_id }?.label
        XCTAssertEqual(HerdrHost.front(s, shown: nil)?.label, focused)
        XCTAssertEqual(HerdrHost.front(s, shown: "api")?.label, "api")
        XCTAssertEqual(HerdrHost.front(s, shown: "closed-since")?.label, focused)
    }

    // MARK: Commands that must end on the machine

    /// Run by hand on the Mac in sh, zsh and bash (2026-11-29): a command that ends keeps its exit code and leaves
    /// nothing behind, one that hangs is ended with what it started. Here: the shape that makes that true.
    func testEveryCommandCarriesItsOwnTimeLimit() {
        let g = Herdr.guarded("herdr api snapshot", seconds: 25)
        XCTAssertTrue(g.hasSuffix("; herdr api snapshot"), "the command itself is unchanged, and last")
        XCTAssertTrue(g.contains("sleep 25; kill -9 -- -$$"), "the watchdog ends the command's whole process group")
        XCTAssertTrue(g.contains("trap 'kill $__w 2>/dev/null' EXIT"), "a command that ends in time ends its watchdog: a process id used again is never hit")
        XCTAssertTrue(g.contains("</dev/null >/dev/null 2>&1 &"), "the watchdog holds none of the channel's pipes, so sshd closes the channel at once")
    }

    func testAProjectIconIsKeptOnDiskPerMachineAndFolder() throws {
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }.pngData())
        HerdrLogo.keep(png, "test-machine", "/w/shipyard")
        XCTAssertNotNil(HerdrLogo.cached("test-machine", "/w/shipyard"), "a new run reads the icon from disk")
        XCTAssertNil(HerdrLogo.cached("other-machine", "/w/shipyard"))
        XCTAssertNil(HerdrLogo.cached("test-machine", "/w/orchard"))
        HerdrLogo.keep(nil, "test-machine", "/w/shipyard")
        XCTAssertNil(HerdrLogo.cached("test-machine", "/w/shipyard"), "a project without an icon loses the kept one")
    }

    func testTheLogoSearchLeavesTheHomeFolderAlone() {
        let s = HerdrLogo.script(folder: "/Users/someone")
        XCTAssertTrue(s.contains(#"[ "$(pwd -P)" = "$(cd "$HOME" 2>/dev/null && pwd -P)" ] && exit 1"#))
        // Before the first pattern is tried: the patterns are what reached into Documents and Library.
        XCTAssertLessThan(s.range(of: "pwd -P")!.lowerBound, s.range(of: "for f in")!.lowerBound)
    }

    // MARK: Apple Vision Pro: each app in a window of its own

    func testEachAppHasAPaneOfItsOwnAndTheTerminalsDoNot() {
        let account = UUID()
        XCTAssertEqual(NewTabKind.hackertab.ownPane(), .hackertab)
        XCTAssertEqual(NewTabKind.chess.ownPane(), .chess)
        XCTAssertEqual(NewTabKind.pipelines.ownPane(), .pipelines(connection: nil), "no account picked: the first one")
        XCTAssertEqual(NewTabKind.pipelines.ownPane(pipelines: account), .pipelines(connection: account))
        XCTAssertEqual(NewTabKind.substrate.ownPane(substrate: account), .substrate(connection: account))
        XCTAssertNil(NewTabKind.substrate.ownPane(), "Substrate needs its account")
        XCTAssertNil(NewTabKind.herdr.ownPane()); XCTAssertNil(NewTabKind.rex.ownPane()); XCTAssertNil(NewTabKind.ssh.ownPane())
        // Every app in the Sessions list's Apps section has a window, and a body to show in it.
        for kind in NewTabKind.allCases where ![.herdr, .rex, .ssh].contains(kind) {
            XCTAssertNotNil(kind.ownPane(pipelines: account, substrate: account), "\(kind.rawValue) has no window")
        }
    }

    /// 2026-12-04: with a long project name the phone header divided its row again at each new tab title. The
    /// project's part of the row must draw the same for any tab title.
    @MainActor func testTheProjectNameKeepsItsPlaceWhenTheTabTitleChanges() throws {
        // The logo and the whole name, as wide as they draw with no tab beside them.
        let alone = ImageRenderer(content: MuxCompactTitle(space: "shipyard-storefront-v3", logo: nil, tab: nil).frame(height: 36)); alone.scale = 2
        let name = try XCTUnwrap(alone.cgImage).width
        func left(_ tab: String) throws -> Data {
            // 60 pt more than the name: room for the start of a tab title, not for all of it.
            let row = MuxCompactTitle(space: "shipyard-storefront-v3", logo: nil, tab: tab).frame(width: CGFloat(name) / 2 + 60, height: 36, alignment: .leading).background(Color.black)
            let r = ImageRenderer(content: row); r.scale = 2
            let image = try XCTUnwrap(r.cgImage)
            XCTAssertEqual(image.width, name + 120, "the title is not wider than its row")
            return try XCTUnwrap(UIImage(cgImage: XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: name, height: 72)))).pngData())
        }
        let short = try left("Fix"), long = try left("Deploy the release to the test machine"), other = try left("* Deploy the release")
        XCTAssertEqual(short, long, "a longer tab title moved or shrank the project name")
        XCTAssertEqual(short, other)
    }
}
