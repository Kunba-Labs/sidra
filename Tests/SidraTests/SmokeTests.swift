import XCTest
@testable import Sidra
import SidraWorkspace
import SidraSSH
import SidraDesign

final class SmokeTests: XCTestCase {
    /// Every kind on the new-tab sheet maps to its own pane icon, and the six are the baseline's whole set.
    func testNewTabKindsCoverTheBaseline() {
        XCTAssertEqual(NewTabKind.allCases.map(\.rawValue), ["herdr", "ssh", "pipelines", "substrate", "hackertab", "chess"])
        XCTAssertEqual(Set(NewTabKind.allCases.map(\.icon)).count, 6)
    }

    /// HackerTab and Chess open once; a second request selects the open tab.
    @MainActor func testSingleTabsOpenOnce() {
        let app = AppModel()
        app.workspace = WorkspaceStore(state: WorkspaceState(), storageURL: nil)
        app.openSingle(.chess)
        app.openSingle(.hackertab)
        app.openSingle(.chess)
        XCTAssertEqual(app.workspace.tabs.map(\.icon), [.chess, .hackertab])
        XCTAssertEqual(app.workspace.activeTab?.icon, .chess)
    }

    /// herdr runs on several machines at once, next to plain SSH tabs: each tab keeps its own host.
    @MainActor func testHerdrOnSeveralHostsNextToSSH() {
        let app = AppModel(hosts: HostStore(url: nil))
        app.workspace = WorkspaceStore(state: WorkspaceState(), storageURL: nil)
        let a = SSHHostProfile(alias: "devbox", host: "devbox.example", user: "dev")
        let b = SSHHostProfile(alias: "buildbox", host: "buildbox.example", user: "dev")
        app.hosts.upsert(a); app.hosts.upsert(b)

        app.openTab(kind: .herdr(target: .ssh(hostID: a.id), session: nil))
        app.openTab(kind: .herdr(target: .ssh(hostID: b.id), session: "ops"))
        app.openTab(kind: .terminal(.ssh(hostID: a.id)))

        let panes = app.workspace.tabs.flatMap(\.panes)
        XCTAssertEqual(panes.map(\.project), ["devbox", "buildbox, session ops", "dev@devbox.example"])
        XCTAssertEqual(panes.map(\.kind), [.herdr(target: .ssh(hostID: a.id), session: nil),
                                          .herdr(target: .ssh(hostID: b.id), session: "ops"),
                                          .terminal(.ssh(hostID: a.id))])
    }
}

@MainActor final class SwipedWordTests: XCTestCase {
    func testTheSwipedWordShowsUntilItIsReplacedOrCleared() {
        let kb = FloatingKeyboard.shared
        kb.swipe(["hello", "hallo"])
        XCTAssertEqual(kb.swipedWord, "hello")
        XCTAssertEqual(kb.alternatives, ["hallo"])
        kb.replaceSwipe(with: "hallo")   // no target here: the row clears
        XCTAssertNil(kb.swipedWord)
    }
}

final class SavedWorkspaceTests: XCTestCase {
    /// A tab of a pane kind that this version no longer has is left out; the other tabs load.
    func testATabOfARemovedKindDoesNotLoseTheOtherTabs() throws {
        let keep = WorkspaceTab(title: "news", icon: .hackertab, root: .leaf(Pane(kind: .hackertab, title: "HackerTab")))
        let gone = WorkspaceTab(title: "old", icon: .chess, root: .leaf(Pane(kind: .chess, title: "Chess")))
        let chat = Pane(kind: .pipelines(connection: nil), title: "CI")
        var mixed = WorkspaceTab(title: "mixed", icon: .chess, root: .split(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(Pane(kind: .chess, title: "Chess")), second: .leaf(chat)))
        mixed.focusedPaneID = mixed.panes.first?.id; mixed.maximizedPaneID = mixed.panes.first?.id   // both on the pane that goes
        let json = String(decoding: try JSONEncoder().encode(WorkspaceState(tabs: [gone, keep, mixed], activeTabID: gone.id)), as: UTF8.self)
            .replacingOccurrences(of: "\"chess\"", with: "\"removedKind\"")
        let back = try JSONDecoder().decode(WorkspaceState.self, from: Data(json.utf8))
        XCTAssertEqual(back.tabs.map(\.id), [keep.id, mixed.id])
        XCTAssertEqual(back.tabs.last?.root, .leaf(chat))   // the split is now its surviving pane
        XCTAssertEqual(back.tabs.last?.icon, chat.kind.icon)
        XCTAssertEqual(back.tabs.last?.focusedPaneID, chat.id)
        XCTAssertNil(back.tabs.last?.maximizedPaneID)
    }
}
