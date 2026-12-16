import Foundation
import CryptoKit
import SwiftUI
import SidraDesign
import SidraWorkspace
import SidraSSH
import SidraTerminal

/// A terminal multiplexer on another machine (herdr today; rex and others later). The pane runs the
/// multiplexer's own client for the terminal, with its own space list hidden; Sidra draws spaces and
/// agents natively from the snapshot and switches them through the multiplexer's CLI. Every command
/// runs in a shell on that machine, over a second SSH channel.
protocol MultiplexerAdapter: Sendable {
    var name: String { get }
    /// Typed into the pane's login shell; `exec` it, so a detach ends the pane, which then offers Reconnect.
    func attachCommand(session: String?) -> String
    /// Runs over the second channel before the client attaches (herdr writes its attach script); nil when none.
    func prepareCommand() -> String?
    func snapshotCommand(session: String?) -> String
    func parseSnapshot(_ data: Data) throws -> MuxSnapshot
    func focusSpaceCommand(session: String?, space: String) -> String
    func focusAgentCommand(session: String?, pane: String) -> String
    func focusTabCommand(session: String?, tab: String) -> String
    /// Zooms `pane`'s tab to that pane (focusing it), or unzooms the tab.
    func zoomCommand(session: String?, pane: String, on: Bool) -> String
    func newTabCommand(session: String?, space: String) -> String
    /// A new space (herdr workspace) named `label` working in `folder`. Prints JSON with `.result.root_pane.pane_id`.
    func newSpaceCommand(session: String?, label: String, folder: String) -> String
    /// Types `command` into `pane`'s shell and runs it.
    func runInPaneCommand(session: String?, pane: String, command: String) -> String
    /// Moves a pane into a new space of its own.
    func movePaneToNewSpaceCommand(session: String?, pane: String, label: String) -> String
    /// Moves a pane into `tab`, or into a new tab of `space` when `tab` is nil.
    func movePaneCommand(session: String?, pane: String, tab: String?, space: String) -> String
    /// Splits `pane` in two, the new half to its right or below it, and focuses the new half.
    func splitPaneCommand(session: String?, pane: String, down: Bool) -> String
    /// Moves a space to `index` in the multiplexer's own order; nil when it cannot.
    func moveSpaceCommand(session: String?, space: String, index: Int) -> String?
    /// Types `text` into each agent and submits it; prints "FAILED <pane>" for each one that refused.
    func promptAgentsCommand(session: String?, panes: [String], text: String) -> String
    /// Renames a space (`space` true) or a tab.
    func renameCommand(session: String?, space: Bool, id: String, label: String) -> String
    /// Closes a space (`space` true) or a tab, with the shells and agents in it.
    func closeCommand(session: String?, space: Bool, id: String) -> String
    /// Footer hints for the client's own keys.
    var keyHints: [(key: String, label: String)] { get }
    /// Prints what `pane` shows as text: its screen when `visible`, else its last lines (the screen when it has none).
    func readCommand(session: String?, pane: String, visible: Bool) -> String
    /// Presses `keys` in `pane`, in the order given: keys as key presses, text as literal text.
    func keysCommand(session: String?, pane: String, keys: [TerminalNote.PickKey]) -> String
    /// No client to attach in a terminal: Sidra shows one pane at a time over the multiplexer's own stream (Rex).
    var streams: Bool { get }
    /// A pane can move to another tab or space.
    var movesPanes: Bool { get }
}

extension PaneKind {
    /// The adapter, machine and session behind a multiplexer pane.
    var multiplexer: (adapter: any MultiplexerAdapter, target: TerminalTarget, session: String?)? {
        switch self {
        case .herdr(let target, let session): (HerdrAdapter(), target, session)
        case .rex(let target): (RexAdapter(), target, nil)
        default: nil
        }
    }
}

struct HerdrAdapter: MultiplexerAdapter {
    var name: String { "herdr" }

    func attachCommand(session: String?) -> String {
        "exec sh " + Herdr.scriptPath + (session.flatMap { $0.isEmpty || $0 == "default" ? nil : " " + Herdr.shellQuote($0) } ?? "")
    }
    func prepareCommand() -> String? { Herdr.installScript }
    func readCommand(session: String?, pane: String, visible: Bool) -> String {
        // herdr gives the recent lines only for an idle agent (error agent_not_idle, seen 2026-11-29): for one that
        // works or waits, the visible screen.
        let read = "herdr" + Herdr.sessionArg(session) + " agent read " + Herdr.shellQuote(pane), screen = read + " --source visible --format text"
        return visible ? screen : read + " --lines 80 --format text 2>/dev/null || " + screen
    }
    func keysCommand(session: String?, pane: String, keys: [TerminalNote.PickKey]) -> String {
        let herdr = "herdr" + Herdr.sessionArg(session), p = Herdr.shellQuote(pane)
        return keys.map { k -> String in
            switch k {
            case .up: herdr + " agent send-keys " + p + " up"
            case .down: herdr + " agent send-keys " + p + " down"
            case .enter: herdr + " agent send-keys " + p + " enter"
            case .escape: herdr + " agent send-keys " + p + " esc"
            case .text(let t): herdr + " pane send-text " + p + " " + Herdr.shellQuote(t)
            }
        }.joined(separator: " && ")
    }
    var streams: Bool { false }
    var movesPanes: Bool { true }


    func snapshotCommand(session: String?) -> String { "herdr" + Herdr.sessionArg(session) + " api snapshot" }
    func parseSnapshot(_ data: Data) throws -> MuxSnapshot { try MuxSnapshot.parse(data) }
    func focusSpaceCommand(session: String?, space: String) -> String { "herdr" + Herdr.sessionArg(session) + " workspace focus " + Herdr.shellQuote(space) }
    func focusAgentCommand(session: String?, pane: String) -> String { "herdr" + Herdr.sessionArg(session) + " agent focus " + Herdr.shellQuote(pane) }
    func focusTabCommand(session: String?, tab: String) -> String { "herdr" + Herdr.sessionArg(session) + " tab focus " + Herdr.shellQuote(tab) }
    func zoomCommand(session: String?, pane: String, on: Bool) -> String { "herdr" + Herdr.sessionArg(session) + " pane zoom " + Herdr.shellQuote(pane) + (on ? " --on" : " --off") }
    func newTabCommand(session: String?, space: String) -> String { "herdr" + Herdr.sessionArg(session) + " tab create --focus --workspace " + Herdr.shellQuote(space) }
    func newSpaceCommand(session: String?, label: String, folder: String) -> String {
        // The folder may start with ~, which only the shell expands; quote the rest.
        let dir = folder.hasPrefix("~/") ? "\"$HOME\"/" + Herdr.shellQuote(String(folder.dropFirst(2))) : Herdr.shellQuote(folder)
        return "mkdir -p " + dir + " && herdr" + Herdr.sessionArg(session) + " workspace create --focus --label " + Herdr.shellQuote(label) + " --cwd " + dir
    }
    func runInPaneCommand(session: String?, pane: String, command: String) -> String {
        "herdr" + Herdr.sessionArg(session) + " pane run " + Herdr.shellQuote(pane) + " " + Herdr.shellQuote(command)
    }
    func movePaneToNewSpaceCommand(session: String?, pane: String, label: String) -> String {
        "herdr" + Herdr.sessionArg(session) + " pane move " + Herdr.shellQuote(pane) + " --new-workspace --focus --label " + Herdr.shellQuote(label)
    }
    func splitPaneCommand(session: String?, pane: String, down: Bool) -> String {
        "herdr" + Herdr.sessionArg(session) + " pane split " + Herdr.shellQuote(pane) + " --direction " + (down ? "down" : "right") + " --focus"
    }
    func movePaneCommand(session: String?, pane: String, tab: String?, space: String) -> String {
        "herdr" + Herdr.sessionArg(session) + " pane move " + Herdr.shellQuote(pane) + " --focus "
            + (tab.map { "--tab " + Herdr.shellQuote($0) + " --split right" } ?? "--new-tab --workspace " + Herdr.shellQuote(space))
    }
    func renameCommand(session: String?, space: Bool, id: String, label: String) -> String {
        "herdr" + Herdr.sessionArg(session) + (space ? " workspace" : " tab") + " rename " + Herdr.shellQuote(id) + " " + Herdr.shellQuote(label)
    }
    func closeCommand(session: String?, space: Bool, id: String) -> String {
        "herdr" + Herdr.sessionArg(session) + (space ? " workspace" : " tab") + " close " + Herdr.shellQuote(id)
    }
    var keyHints: [(key: String, label: String)] { [("^b", "prefix"), ("^b w", "spaces"), ("^b q", "detach")] }

    func promptAgentsCommand(session: String?, panes: [String], text: String) -> String {
        let t = Herdr.shellQuote(text)
        return panes.map { p in
            "herdr" + Herdr.sessionArg(session) + " agent prompt " + Herdr.shellQuote(p) + " " + t + " >/dev/null 2>&1 || echo FAILED " + Herdr.shellQuote(p)
        }.joined(separator: "; ")
    }

    /// herdr's CLI has no move (0.9.5), so this sends `workspace.move` to its socket with whatever the
    /// machine has: nc, python3 or socat. Prints herdr's JSON reply.
    func moveSpaceCommand(session: String?, space: String, index: Int) -> String? {
        guard !space.isEmpty, space.allSatisfy({ $0.isLetter || $0.isNumber || ":_-".contains($0) }) else { return nil }
        let dir = session.map { $0.isEmpty || $0 == "default" ? "" : "/sessions/" + $0 } ?? ""
        let msg = #"{"id":"sidra-move","method":"workspace.move","params":{"workspace_id":"\#(space)","insert_index":\#(max(0, index))}}"#
        return "s=" + Herdr.shellQuote("/.config/herdr" + dir + "/herdr.sock") + "; s=\"$HOME$s\"; m=" + Herdr.shellQuote(msg) + "; "
            + #"if command -v nc >/dev/null; then printf '%s\n' "$m" | nc -U -w 3 "$s"; "#
            + #"elif command -v python3 >/dev/null; then python3 -c 'import socket,sys; c=socket.socket(socket.AF_UNIX); c.connect(sys.argv[1]); c.sendall(sys.argv[2].encode()+b"\n"); print(c.recv(65536).decode())' "$s" "$m"; "#
            + #"elif command -v socat >/dev/null; then printf '%s\n' "$m" | socat -t 3 - UNIX-CONNECT:"$s"; "#
            + #"else echo 'moving a space needs nc, python3 or socat on this machine' >&2; exit 3; fi"#
    }
}

/// herdr on another machine: Sidra runs herdr's own client in a terminal pane and reads its
/// socket API over a second SSH channel for the spaces bar, status counts and project logos.
enum Herdr {
    /// Non-interactive SSH commands skip the login profile, so add herdr's usual install paths.
    static let path = #"export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.nix-profile/bin:$PATH"; "#

    /// A command with a time limit on the machine itself. Sidra stops waiting after 20 s, and that alone leaves the
    /// command running there: sshd keeps its channel until the process ends, and it has 10 per connection. A logo
    /// search that hung in the home folder was started again every 20 s, and after ten of them every terminal on
    /// the connection failed with "channelCreationFailed" (found on the Mac, 2026-11-29). So a watchdog ends the
    /// command and what it started; a command that ends in time ends its watchdog, so a process id used again
    /// later is never hit.
    static func guarded(_ command: String, seconds: Int = 25) -> String {
        "( sleep \(seconds); kill -9 -- -$$ 2>/dev/null || kill -9 $$ ) </dev/null >/dev/null 2>&1 & __w=$!; trap 'kill $__w 2>/dev/null' EXIT; " + command
    }

    static func sessionArg(_ session: String?) -> String {
        guard let s = session, !s.isEmpty, s != "default" else { return "" }
        return " --session " + shellQuote(s)
    }

    /// Typed into the pane's login shell. `exec` makes a detach end the pane, which then offers Reconnect.
    static func attachCommand(session: String?) -> String { HerdrAdapter().attachCommand(session: session) }

    /// Where the attach script lives on the machine; `~` so any login shell (sh, zsh, fish) expands it.
    static let scriptPath = "~/.local/share/sidra/herdr-attach.sh"

    /// The pane's startup script (Resources/Scripts/herdr-attach.sh): checks herdr is there, points
    /// Sidra's client at its own config copy, then execs herdr.
    static let attachScript: String = {
        guard let url = Bundle.main.url(forResource: "herdr-attach", withExtension: "sh"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { fatalError("herdr-attach.sh is missing from the app bundle") }
        return s
    }()

    /// Writes the attach script before every attach (temp file, then rename), so the machine always runs
    /// this build's version. A quoted heredoc keeps the script byte for byte.
    static var installScript: String {
        #"f="$HOME/.local/share/sidra/herdr-attach.sh"; mkdir -p "${f%/*}" && cat > "$f.$$" <<'SIDRA_EOF' && mv -f "$f.$$" "$f""#
            + "\n" + attachScript + (attachScript.hasSuffix("\n") ? "" : "\n") + "SIDRA_EOF\n"
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
}

/// Lets `limit` pieces of work run at once; the rest wait their turn, first come first served.
actor ExecGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }

    /// One gate per machine. Four commands leave six channels for terminals on the same connection.
    @MainActor private static var gates: [UUID: ExecGate] = [:]
    @MainActor static func of(_ host: UUID) -> ExecGate {
        if let g = gates[host] { return g }
        let g = ExecGate(limit: 4); gates[host] = g
        return g
    }

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        if running < limit { running += 1 } else { await withCheckedContinuation { waiting.append($0) } }   // a waiter takes over the slot of the one that left
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        return try await work()
    }
}

// MARK: - Socket API shapes (`herdr api snapshot`, protocol 22)

enum MuxStatus: String, Decodable, Sendable {
    case idle, working, blocked, done, unknown
    init(from decoder: Decoder) throws { self = MuxStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown }

    /// The status a space shows: the most urgent of its agents.
    static func worst(_ all: [MuxStatus]) -> MuxStatus {
        for s in [MuxStatus.blocked, .working, .done, .idle] where all.contains(s) { return s }
        return .unknown
    }
}

struct MuxSnapshot: Decodable, Sendable {
    struct Workspace: Decodable, Sendable, Identifiable {
        let workspace_id: String
        let label: String
        let number: Int
        let agent_status: MuxStatus
        let tab_count: Int
        let focused: Bool
        var id: String { workspace_id }
    }
    struct Agent: Decodable, Sendable, Identifiable {
        let agent: String
        let agent_status: MuxStatus
        let pane_id: String
        let workspace_id: String
        let terminal_title_stripped: String?
        /// herdr's count of state changes, rising: a later change has a higher number (one server's agents only).
        var state_change_seq: Int? = nil
        /// The agent's own session id (Claude Code's or Codex's), once it has one.
        struct Session: Decodable, Sendable { let value: String? }
        var agent_session: Session? = nil
        var id: String { pane_id }
    }
    struct PaneInfo: Decodable, Sendable, Identifiable {
        let pane_id: String
        let workspace_id: String
        let cwd: String?
        /// What `terminal session control` attaches to (Vision Pro's pane windows). Optional for older herdr.
        let terminal_id: String?
        let tab_id: String?
        let terminal_title_stripped: String?
        var id: String { pane_id }
    }
    struct Tab: Decodable, Sendable, Identifiable {
        let tab_id: String
        let workspace_id: String
        let label: String?
        let number: Int
        let focused: Bool
        let agent_status: MuxStatus
        var id: String { tab_id }
    }
    let workspaces: [Workspace]
    let agents: [Agent]
    /// Optional so a multiplexer without tabs (or an older herdr) still parses.
    let tabs: [Tab]?
    let focused_pane_id: String?
    let panes: [PaneInfo]
    /// Each tab's split: its panes and whether it is zoomed to one. Optional for older herdr.
    struct Layout: Decodable, Sendable {
        struct Cell: Decodable, Sendable { let pane_id: String }
        let tab_id: String
        let focused_pane_id: String?
        let panes: [Cell]
        let zoomed: Bool?
    }
    let layouts: [Layout]?
    let focused_tab_id: String?
    /// The split of the tab herdr shows.
    var focusedLayout: Layout? { layouts?.first { $0.tab_id == focused_tab_id } }
    let focused_workspace_id: String?
    let version: String?

    static func parse(_ data: Data) throws -> MuxSnapshot {
        struct Envelope: Decodable {
            struct R: Decodable { let snapshot: MuxSnapshot }
            struct E: Decodable { let code: String; let message: String }
            let result: R?
            let error: E?
        }
        let env = try JSONDecoder().decode(Envelope.self, from: data)
        if let e = env.error { throw HerdrError(code: e.code, message: e.message) }
        guard let s = env.result?.snapshot else { throw HerdrError(code: "bad_reply", message: "herdr sent no snapshot") }
        return s
    }

    func agents(in ws: String) -> [Agent] { agents.filter { $0.workspace_id == ws } }
    /// The pane a space shows: its focused tab's focused pane, or its first pane that can stream. What a Vision Pro
    /// window opens for the space, from the Sessions list and from the voice assistant.
    func shownPane(of ws: String) -> PaneInfo? {
        let tab = tabs(in: ws).first { $0.focused } ?? tabs(in: ws).first
        let focused = tab.flatMap { t in layouts?.first { $0.tab_id == t.tab_id }?.focused_pane_id }
        let streamable = panes.filter { $0.workspace_id == ws && $0.terminal_id != nil }
        return streamable.first { $0.pane_id == focused } ?? streamable.first
    }
    func tabs(in ws: String) -> [Tab] { (tabs ?? []).filter { $0.workspace_id == ws }.sorted { $0.number < $1.number } }
    /// The folder a space works in: its first pane's directory.
    func folder(of ws: String) -> String? { panes.first { $0.workspace_id == ws }?.cwd }
    func count(_ status: MuxStatus) -> Int { agents.filter { $0.agent_status == status }.count }

    /// Spaces with the same name and folder share one chip in the bar, their tabs in one dropdown, so a
    /// duplicate space (a second "Atlas" in ~/Development/Atlas) reads as one project (2026-11-19).
    /// Keeps `list`'s order; each group sits where its first space is.
    func chips(_ list: [Workspace]) -> [[Workspace]] {
        var groups: [[Workspace]] = [], at: [String: Int] = [:]
        for ws in list {
            let key = ws.label + "\u{0}" + (folder(of: ws.id) ?? ws.id)   // no folder known: never merged
            if let i = at[key] { groups[i].append(ws) } else { at[key] = groups.count; groups.append([ws]) }
        }
        return groups
    }

    /// The order in use. "Last change first" needs herdr's count of state changes: Rex reports none, so its
    /// spaces keep their own order, and a drag still moves them.
    func order(_ chosen: SpaceOrder) -> SpaceOrder {
        chosen == .recent && !agents.contains { $0.state_change_seq != nil } ? .herdr : chosen
    }

    /// The spaces in the order the user chose (Settings › Spaces). Equal names and spaces without an agent keep herdr's order.
    func spaces(_ order: SpaceOrder) -> [Workspace] {
        func sorted(_ before: (Workspace, Workspace) -> Bool?) -> [Workspace] {
            workspaces.enumerated().sorted { a, b in before(a.element, b.element) ?? (a.offset < b.offset) }.map(\.element)
        }
        switch self.order(order) {
        case .herdr: return workspaces
        case .name:
            return sorted { a, b in
                let c = a.label.localizedStandardCompare(b.label)
                return c == .orderedSame ? nil : c == .orderedAscending
            }
        case .recent:
            // herdr counts every state change of an agent: the space whose agent changed last goes first.
            let last = Dictionary(agents.map { ($0.workspace_id, $0.state_change_seq ?? 0) }, uniquingKeysWith: max)
            return sorted { a, b in
                let x = last[a.id] ?? -1, y = last[b.id] ?? -1
                return x == y ? nil : x > y
            }
        }
    }
}

/// The order of a multiplexer's spaces in the bar, the drawer and the keys that pick them.
enum SpaceOrder: String, CaseIterable {
    /// herdr's own order: a drag in the bar changes it.
    case herdr
    case name
    /// The space whose agent changed state last is first, so the spaces move when an agent starts, stops or asks.
    case recent
    static let key = "sidra.spaceOrder"
    static var current: SpaceOrder { UserDefaults.standard.string(forKey: key).flatMap(SpaceOrder.init) ?? .herdr }
}

struct HerdrError: Error, LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? {
        switch code {
        case "server_not_running": "herdr is installed but not running. Opening the pane starts it."
        case "not_installed": message.hasPrefix("Rex") ? message : "herdr is not installed on this machine."
        default: message
        }
    }
}

// MARK: - Talking to the machine

extension AppModel {
    /// Runs a command on the machine a herdr pane points at.
    func herdrRun(_ target: TerminalTarget, _ command: String, timeout: Duration = .seconds(20)) async throws -> CommandResult {
        let full = Herdr.guarded(Herdr.path + command, seconds: Int(timeout.components.seconds) + 5)   // the machine ends it just after Sidra stops waiting
        #if DEBUG
        if DemoMode.isOn, target == .ssh(hostID: DemoMode.hostID) { return DemoMode.run(command) }
        #endif
        switch target {
        case .ssh(let id):
            guard let profile = hosts.host(id) else { throw AppError.message("No host profile") }
            // Every command of a machine shares one SSH connection, and sshd serves 10 channels on it (MaxSessions).
            // The chat view asked for twenty pictures at once and the terminal on the same connection got
            // "channelCreationFailed" (2026-11-29). So at most four commands run at a time; the rest wait.
            let conn = connection(for: profile)
            return try await ExecGate.of(id).run { try await conn.run(full, timeout: timeout) }
        }
    }

    /// Runs an adapter's prepare command; a failure says what the machine answered.
    func herdrPrepare(_ target: TerminalTarget, _ command: String) async throws {
        let r = try await herdrRun(target, command)
        guard r.exitCode == 0 else {
            throw AppError.message("Could not write herdr's attach script: " + String(decoding: r.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func herdrMachineName(_ target: TerminalTarget) -> String {
        switch target {
        case .ssh(let id): hosts.host(id)?.alias ?? "host"
        }
    }
}

/// What the connect sheet finds on a machine.
struct HerdrProbe: Sendable {
    var version: String?
    var running = false
    var sessions: [String] = []
    var snapshot: MuxSnapshot?

    /// Rex: its snapshot says all of it. Rex starts its own server, so found is running.
    static func rex(_ app: AppModel, _ target: TerminalTarget) async throws -> HerdrProbe {
        let r = try await app.herdrRun(target, RexAdapter().snapshotCommand(session: nil))
        do {
            let s = try RexSnapshot.parse(r.stdoutText)
            return HerdrProbe(version: s.version, running: true, snapshot: s)
        } catch let e as HerdrError where e.code == "not_installed" { return HerdrProbe() }
    }

    static func run(_ app: AppModel, _ target: TerminalTarget) async throws -> HerdrProbe {
        let r = try await app.herdrRun(target, "command -v herdr >/dev/null || { echo NOHERDR; exit 0; }; herdr --version; herdr session list --json 2>/dev/null; echo; echo SNAP; herdr api snapshot 2>/dev/null")
        let out = r.stdoutText
        if out.contains("NOHERDR") { return HerdrProbe() }
        var p = HerdrProbe()
        let lines = out.components(separatedBy: "\n")
        p.version = lines.first { $0.hasPrefix("herdr ") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        // Any line that is a JSON object with a sessions list, whatever its key order.
        if let list = lines.lazy.compactMap({ (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] })
            .compactMap({ $0["sessions"] as? [[String: Any]] }).first {
            p.sessions = list.compactMap { $0["name"] as? String }
            p.running = list.contains { ($0["default"] as? Bool) == true && ($0["running"] as? Bool) == true }
        }
        if let range = out.range(of: "SNAP\n") {
            p.snapshot = try? MuxSnapshot.parse(Data(out[range.upperBound...].utf8))
            if p.snapshot != nil { p.running = true }
        }
        return p
    }
}

// MARK: - Live state for one herdr pane

/// One monitor per herdr pane; the title bar adds up their counts.
@MainActor
@Observable
final class MuxMonitors {
    static let shared = MuxMonitors()
    private(set) var byPane: [UUID: MuxMonitor] = [:]

    private var watchers: [UUID: Task<Void, Never>] = [:]

    /// The pane's monitor, polling from first sight until the pane closes, so a hidden tab's counts stay current.
    func monitor(for pane: Pane, app: AppModel) -> MuxMonitor? {
        guard let mux = pane.kind.multiplexer else { return nil }
        if let m = byPane[pane.id] { return m }
        let m = MuxMonitor(adapter: mux.adapter, target: mux.target, session: mux.session)
        byPane[pane.id] = m
        watchers[pane.id] = Task { await m.watch(app) }
        return m
    }

    func remove(_ id: UUID) { byPane[id] = nil; watchers.removeValue(forKey: id)?.cancel() }

    /// Drops monitors of panes closed anywhere, including in tabs that were not on screen.
    func prune(live: Set<UUID>) { for id in byPane.keys where !live.contains(id) { remove(id) } }

    /// `live` is every pane still open in any window; a closed pane's monitor no longer counts.
    // ponytail: called from a view body, so it skips stale monitors instead of mutating; they are tiny and stop polling with their view
    func count(_ status: MuxStatus, live: Set<UUID>) -> Int {
        // Two panes on the same machine and session see the same agents; count each once.
        var seen = Set<String>()
        var n = 0
        for (id, m) in byPane where live.contains(id) {
            guard let s = m.snapshot else { continue }
            for a in s.agents where a.agent_status == status && seen.insert("\(m.key)|\(a.pane_id)").inserted { n += 1 }
        }
        return n
    }
}

@MainActor
@Observable
final class MuxMonitor {
    let adapter: any MultiplexerAdapter
    let target: TerminalTarget
    let session: String?
    private(set) var snapshot: MuxSnapshot?
    private(set) var error: String?
    private(set) var logos: [String: PlatformImage] = [:]   // by folder
    /// The files the text view has read from this machine, by path. Not by agent: a path on one machine is one
    /// file, whichever agent names it. "Load again" on a row reads a file that changed.
    var chatFiles: [String: AgentChatView.Fetched] = [:]
    private var chatPictures: [String] = []
    /// ponytail: eight pictures stay, and the oldest one past that goes back to its "Show" button. Never one of
    /// `pinned`, the pictures that load by themselves: a dropped one would load again, and drop the next.
    func keepPicture(_ path: String, _ picture: AgentChatView.Fetched, pinned: Set<String>) {
        chatFiles[path] = picture
        chatPictures.removeAll { $0 == path }   // loaded again: one place in the line, the newest
        chatPictures.append(path)
        if chatPictures.count > 8, let old = chatPictures.firstIndex(where: { $0 != path && !pinned.contains($0) }) {
            chatFiles[chatPictures.remove(at: old)] = nil
        }
    }
    private var chatReads: Task<Void, Never>?
    /// Reads a file for the text view and keeps what it gave: a picture as a small copy plus its bytes, another
    /// file as a saved copy, nothing as missing. The read is the monitor's own task. It was the row's: the row is
    /// drawn again when its state turns to loading, that cancelled its read, and the spinner stayed (2026-12-06).
    /// One file at a time, in the order asked: a 25 MB file is 33 MB of text on its way.
    func loadChatFile(_ path: String, pinned: Set<String>, read: @escaping @Sendable () async -> Data?,
                      done: @escaping @MainActor (AgentChatView.Fetched) -> Void = { _ in }) {
        guard chatFiles[path] == nil else { return }
        chatFiles[path] = .loading
        chatReads = Task { [last = chatReads] in
            await last?.value
            let data = await read() ?? Data()
            let cg = ChatItem.isImage(path) && !data.isEmpty ? await Task.detached(operation: { AgentChatView.small(data) }).value : nil
            if let cg {
                #if canImport(UIKit)
                keepPicture(path, .image(UIImage(cgImage: cg), full: data), pinned: pinned)
                #else
                keepPicture(path, .image(NSImage(cgImage: cg, size: .zero), full: data), pinned: pinned)
                #endif
            } else if data.isEmpty {
                chatFiles[path] = .missing
            } else {
                // A folder per source path: two files with one name in different folders must not share a copy.
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidra-chat", isDirectory: true)
                    .appendingPathComponent(String(path.utf8.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) }, radix: 36), isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent((path as NSString).lastPathComponent)
                chatFiles[path] = (try? data.write(to: url)) != nil ? .file(url) : .missing
            }
            if let got = chatFiles[path] { done(got) }
        }
    }
    /// For tests: the reads asked so far have ended.
    func chatReadsEnded() async { await chatReads?.value }
    private var logoTried: Set<String> = []
    private var logoFailed: [String: Int] = [:]
    private var loadingLogos = false
    /// Where this machine keeps its projects, for the new-space picker: the folder most of herdr's spaces
    /// sit in, then common names that exist (~/Development, ~/src, ~/code…), then ~. The pick is remembered per machine.
    private(set) var projectRoots: [String] = []
    var projectRoot: String { didSet { UserDefaults.standard.set(projectRoot, forKey: "sidra.projectRoot.\(target)") } }
    private var rootChosen: Bool
    private(set) var folderLogos: [String: [String: PlatformImage]] = [:]   // by root, then folder name

    /// herdr's key is as it was; another multiplexer on the same machine gets its own.
    var key: String { (adapter.streams ? adapter.name + "|" : "") + "\(target)|\(session ?? "default")" }

    init(adapter: any MultiplexerAdapter = HerdrAdapter(), target: TerminalTarget, session: String?) {
        self.adapter = adapter
        self.target = target
        self.session = session
        let saved = UserDefaults.standard.string(forKey: "sidra.projectRoot.\(target)")
        projectRoot = saved ?? "~"
        rootChosen = saved != nil
    }

    /// Polls the snapshot from first sight until the pane closes.
    // ponytail: polls every 2 s (a space switched inside herdr shows in the bar that late); stream `herdr api events.subscribe` if it lags
    func watch(_ app: AppModel) async {
        while !Task.isCancelled {
            await refresh(app)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func refresh(_ app: AppModel) async {
        do {
            let r = try await app.herdrRun(target, adapter.snapshotCommand(session: session))
            let s = try adapter.parseSnapshot(r.stdout)
            AgentActivity.shared.note(key, old: snapshot, new: s)
            snapshot = s
            error = nil
            if s.agents.contains(where: { $0.agent == "claude" }) { Task { await ClaudeNotes.shared.check(app, target) } }
            if !loadingLogos { Task { await loadLogos(app) } }
        } catch {
            // Stale counts from a machine we can no longer reach would mislead the title bar.
            snapshot = nil
            self.error = describeError(error)
        }
    }

    /// The model each agent runs now, by session id ("claude-opus-5-5", "gpt-6.1-sol"): the last one named in its
    /// transcript on the machine (Claude Code: ~/.claude*/projects, Codex: ~/.codex/sessions). herdr does not report it.
    private(set) var models: [String: String] = [:]

    func loadModels(_ app: AppModel) async {
        guard let s = snapshot, let script = Self.modelScript(s.agents) else { return }
        guard let r = try? await app.herdrRun(target, script) else { return }
        for line in r.stdoutText.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { models[String(parts[0])] = String(parts[1]) }
        }
    }

    nonisolated static func modelScript(_ agents: [MuxSnapshot.Agent]) -> String? {
        let lines: [String] = agents.compactMap { a in
            guard let find = AgentTranscript.find(a), let id = a.agent_session?.value else { return nil }
            // <synthetic> (Claude Code's own error lines) is not a model.
            return find + #"; [ -n "$f" ] && m=$(tail -c 400000 "$f" | grep -o '"model":"[^"<]*"' | tail -1 | cut -d'"' -f4) && [ -n "$m" ] && printf '%s\t%s\n' "# + id + #" "$m""#
        }
        return lines.isEmpty ? nil : lines.joined(separator: "; ") + "; true"
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5", "gpt-6.1-sol" → "GPT-6.1 Sol".
    nonisolated static func modelLabel(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init).filter { !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
        if parts.first == "claude", parts.count >= 2 {
            parts.removeFirst()
            let family = parts.removeFirst().capitalized
            return parts.isEmpty ? family : family + " " + parts.joined(separator: ".")
        }
        if parts.first == "gpt", parts.count >= 2 {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        return id
    }

    /// A switch through the API is not this client's own act: say that this terminal is the one in front, so
    /// the tab takes this screen's size and not that of the client that used it last.
    private func claimSize() {
        #if os(iOS) || os(visionOS)
        for (id, m) in MuxMonitors.shared.byPane where m === self {
            // Only a terminal on the screen: one in a hidden tab or a scene behind must not take the size.
            if let io = TerminalLink.of(id).session, let v = TerminalPaneView.ghostty(for: io),
               v.window?.windowScene?.activationState == .foregroundActive { v.claimFocus() }
        }
        #else
        // The Mac too (2026-12-15: a tab kept the phone's size until a click). The view itself declines when it is
        // hidden or its window does not have the keyboard.
        for (id, m) in MuxMonitors.shared.byPane where m === self {
            if let io = TerminalLink.of(id).session { TerminalPaneView.ghostty(for: io)?.claimFocus() }
        }
        #endif
    }

    func focus(_ app: AppModel, _ ws: MuxSnapshot.Workspace) async {
        _ = try? await app.herdrRun(target, adapter.focusSpaceCommand(session: session, space: ws.id))
        claimSize()
        await refresh(app)
    }

    /// Moves a space in the multiplexer's order; false when it refused or cannot.
    @discardableResult
    func moveSpace(_ app: AppModel, _ id: String, to index: Int) async -> Bool {
        guard let cmd = adapter.moveSpaceCommand(session: session, space: id, index: index),
              let r = try? await app.herdrRun(target, cmd) else { return false }
        await refresh(app)
        return r.exitCode == 0 && r.stdoutText.contains("\"result\"")
    }

    /// The split tab Sidra zoomed for a phone-width pane, so it can unzoom it when the phone leaves (2026-11-22).
    /// herdr's zoom is shared by every client: the Mac shows the tab zoomed while the phone does.
    private(set) var phoneZoomedTab: String?

    /// Phone width: a split tab shows one pane (herdr's zoom on its focused pane). Not phone width, or a
    /// different tab up: the tab Sidra zoomed is unzoomed, and herdr stays on the tab it was showing.
    func fitPhone(_ app: AppModel, compact: Bool) async {
        guard let s = snapshot else { return }
        let up = s.focusedLayout
        if let z = phoneZoomedTab, !compact || up?.tab_id != z {
            phoneZoomedTab = nil
            if let pane = s.layouts?.first(where: { $0.tab_id == z })?.focused_pane_id {
                var cmd = adapter.zoomCommand(session: session, pane: pane, on: false)
                // --off focuses that pane's tab: go back to the tab that was up.
                if let current = up?.tab_id, current != z { cmd += " && " + adapter.focusTabCommand(session: session, tab: current) }
                _ = await run(app, cmd)
            }
        }
        if compact, let l = up, l.panes.count > 1, l.zoomed != true, let pane = l.focused_pane_id {
            phoneZoomedTab = l.tab_id
            _ = await run(app, adapter.zoomCommand(session: session, pane: pane, on: true))
        }
    }

    /// Phone width: shows another pane of the zoomed split tab.
    func showPane(_ app: AppModel, _ pane: String) async {
        _ = await run(app, adapter.zoomCommand(session: session, pane: pane, on: true))
    }

    func focusTab(_ app: AppModel, _ tab: String) async {
        _ = try? await app.herdrRun(target, adapter.focusTabCommand(session: session, tab: tab))
        claimSize()
        await refresh(app)
    }

    func newTab(_ app: AppModel, in space: String) async {
        _ = try? await app.herdrRun(target, adapter.newTabCommand(session: session, space: space))
        await refresh(app)
    }

    /// Broadcast: one command to many agents in one round trip. Returns the panes that did not take it
    /// (nil when the machine could not be reached).
    func broadcast(_ app: AppModel, _ text: String, to panes: [String]) async -> [String]? {
        guard !panes.isEmpty, let r = try? await app.herdrRun(target, adapter.promptAgentsCommand(session: session, panes: panes, text: text)) else { return nil }
        await refresh(app)
        let failed = r.stdoutText.split(separator: "\n").compactMap { $0.hasPrefix("FAILED ") ? String($0.dropFirst(7)) : nil }
        // The shell itself failed (no herdr, a syntax error): no pane can be counted as sent.
        return failed.isEmpty && r.exitCode != 0 ? panes : failed
    }

    @discardableResult
    func newSpace(_ app: AppModel, label: String, folder: String, agent: String? = CodingAgent.startOnNewSpace) async -> Bool {
        guard let r = try? await app.herdrRun(target, adapter.newSpaceCommand(session: session, label: label, folder: folder)), r.exitCode == 0 else {
            await refresh(app); return false
        }
        // The space is made; a failed agent start is its own message, so nobody retries into a second space.
        if let agent {
            struct Reply: Decodable { struct R: Decodable { struct P: Decodable { let pane_id: String }; let root_pane: P }; let result: R }
            var ran: CommandResult?
            if let pane = try? JSONDecoder().decode(Reply.self, from: r.stdout).result.root_pane.pane_id {
                ran = try? await app.herdrRun(target, adapter.runInPaneCommand(session: session, pane: pane, command: agent))
            }
            if ran?.exitCode != 0 { app.toast("The space is made, but herdr did not start \(agent)") }
        }
        await refresh(app)
        return true
    }

    static let commonRoots = ["Development", "Developer", "dev", "src", "code", "Code", "projects", "Projects", "repos", "git", "workspace", "work"]

    /// Fills `projectRoots`, and `projectRoot` when nothing was picked yet.
    func findProjectRoots(_ app: AppModel) async {
        let script = #"echo "$HOME"; for d in "# + Self.commonRoots.joined(separator: " ") + #"; do [ -d "$HOME/$d" ] && echo "~/$d"; done; true"#
        guard let r = try? await app.herdrRun(target, script) else { return }
        var lines = r.stdoutText.split(separator: "\n").map(String.init)
        guard !lines.isEmpty else { return }
        let home = lines.removeFirst()
        projectRoots = Self.rankRoots(home: home, spaceFolders: snapshot.map { s in s.workspaces.compactMap { s.folder(of: $0.id) } } ?? [], existing: lines)
        if !rootChosen || !projectRoots.contains(projectRoot) { projectRoot = projectRoots[0]; rootChosen = true }   // first look, or that folder is gone
    }

    /// The spaces' parent folders, most used first, then the common folders that exist, then ~.
    nonisolated static func rankRoots(home: String, spaceFolders: [String], existing: [String]) -> [String] {
        let parents = spaceFolders.map { ($0 as NSString).deletingLastPathComponent }
            .filter { !$0.isEmpty && $0 != home && !home.hasPrefix($0 + "/") }   // a space at ~ itself must not suggest /home
            .map { $0.hasPrefix(home + "/") ? "~/" + $0.dropFirst(home.count + 1) : $0 }
        let counts = Dictionary(parents.map { ($0, 1) }, uniquingKeysWith: +)
        let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var seen = Set<String>()
        return (ranked + existing + ["~"]).filter { seen.insert($0).inserted }
    }

    /// `root` as a shell word, with ~ expanded on the machine.
    private static func dir(_ root: String) -> String {
        root == "~" ? "\"$HOME\"" : root.hasPrefix("~/") ? "\"$HOME\"/" + Herdr.shellQuote(String(root.dropFirst(2))) : Herdr.shellQuote(root)
    }

    /// Each folder's own logo under `root`, in one command; folders without one are left out. Kept per root.
    func loadFolderLogos(_ app: AppModel, under root: String) async {
        guard folderLogos[root] == nil else { return }
        folderLogos[root] = [:]
        let script = "for d in " + Self.dir(root) + #"/*/; do [ -d "$d" ] || continue; b=$("# + HerdrLogo.script(folder: nil)
            + #" "$d") && printf '%s\t%s\n' "$(basename "$d")" "$b"; done; true"#
        guard let r = try? await app.herdrRun(target, script) else { folderLogos[root] = nil; return }
        var found: [String: PlatformImage] = [:]
        for line in r.stdoutText.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let data = Data(base64Encoded: String(parts[1])), let image = HerdrLogo.image(data) { found[String(parts[0])] = image }
        }
        folderLogos[root] = found
    }

    /// The folders directly under `root` on that machine, sorted, hidden ones left out.
    func folders(_ app: AppModel, under root: String) async -> [String] {
        guard let r = try? await app.herdrRun(target, "for d in " + Self.dir(root) + "/*/; do [ -d \"$d\" ] && basename \"$d\"; done") else { return [] }
        return r.stdoutText.split(separator: "\n").map(String.init).filter { !$0.isEmpty && $0 != "*" }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    @discardableResult
    func moveFocusedPaneToNewSpace(_ app: AppModel, label: String) async -> Bool {
        guard let pane = snapshot?.focused_pane_id,
              let r = try? await app.herdrRun(target, adapter.movePaneToNewSpaceCommand(session: session, pane: pane, label: label)) else { return false }
        await refresh(app)
        return r.exitCode == 0
    }

    /// Rename or close a space or a tab; false when herdr refused.
    @discardableResult
    func rename(_ app: AppModel, space: Bool, id: String, to label: String) async -> Bool {
        await run(app, adapter.renameCommand(session: session, space: space, id: id, label: label))
    }
    @discardableResult
    func close(_ app: AppModel, space: Bool, id: String) async -> Bool {
        await run(app, adapter.closeCommand(session: session, space: space, id: id))
    }
    private func run(_ app: AppModel, _ command: String) async -> Bool {
        guard let r = try? await app.herdrRun(target, command) else { return false }
        await refresh(app)
        return r.exitCode == 0
    }

    /// Splits the pane herdr has focused.
    @discardableResult
    func splitFocusedPane(_ app: AppModel, down: Bool) async -> Bool {
        guard let pane = snapshot?.focused_pane_id,
              let r = try? await app.herdrRun(target, adapter.splitPaneCommand(session: session, pane: pane, down: down)) else { return false }
        await refresh(app)
        return r.exitCode == 0
    }

    /// Moves the pane herdr has focused into `tab`, or into a new tab of its space.
    @discardableResult
    func moveFocusedPane(_ app: AppModel, to tab: String?) async -> Bool {
        guard let s = snapshot, let pane = s.focused_pane_id, let space = s.focused_workspace_id,
              let r = try? await app.herdrRun(target, adapter.movePaneCommand(session: session, pane: pane, tab: tab, space: space)) else { return false }
        await refresh(app)
        return r.exitCode == 0
    }

    /// Shows the agent's pane in the multiplexer (its space and tab).
    func focusAgent(_ app: AppModel, pane: String) async {
        _ = try? await app.herdrRun(target, adapter.focusAgentCommand(session: session, pane: pane))
        claimSize()
        await refresh(app)
    }

    func logo(for ws: MuxSnapshot.Workspace) -> PlatformImage? {
        snapshot?.folder(of: ws.id).flatMap { logos[$0] }
    }

    /// One folder at a time: sshd allows 10 sessions per connection (MaxSessions), so ten spaces
    /// fetched at once beside the snapshot poll lost the last one's logo. A fetch the connection
    /// refused is tried once more on a later poll; a folder without a logo is not, and neither is one whose
    /// search failed twice (a search that never ends was started again on every poll, for ever).
    private func loadLogos(_ app: AppModel) async {
        loadingLogos = true
        defer { loadingLogos = false }
        let folders = snapshot?.workspaces.compactMap { snapshot?.folder(of: $0.id) } ?? []
        // The icons kept from the last run show at once (2026-11-30); each is still read again from the machine.
        for folder in folders where logos[folder] == nil && !logoTried.contains(folder) {
            if let image = HerdrLogo.cached("\(target)", folder) { logos[folder] = image }
        }
        for folder in folders where !logoTried.contains(folder) {
            guard let r = try? await app.herdrRun(target, HerdrLogo.script(folder: folder)) else {
                logoFailed[folder, default: 0] += 1
                if logoFailed[folder, default: 0] >= 2 { logoTried.insert(folder) }
                continue
            }
            logoTried.insert(folder)
            if r.exitCode == 0, let data = Data(base64Encoded: r.stdoutText.filter { !$0.isWhitespace }), let image = HerdrLogo.image(data) {
                logos[folder] = image
                HerdrLogo.keep(data, "\(target)", folder)
            } else if r.exitCode == 1 {   // the search ran and found none: the project lost its icon
                logos[folder] = nil
                HerdrLogo.keep(nil, "\(target)", folder)
            }
        }
    }
}

/// Finds a project's own logo in its folder: app icon, touch icon, a desktop app icon, then a favicon.
enum HerdrLogo {
    static let candidates = [
        "design/icon/icon-1024.png", "design/icon/icon-512.png", "design/icon/icon.png", "*/Assets.xcassets/AppIcon.appiconset/*1024*.png", "*/*/Assets.xcassets/AppIcon.appiconset/*1024*.png",
        "apple-touch-icon.png", "public/apple-touch-icon.png", "*/public/apple-touch-icon.png", "*/*/public/apple-touch-icon.png",
        "public/icon-512.png", "*/public/icon-512.png",
        "src-tauri/icons/icon.png", "*/src-tauri/icons/icon.png", "*/*/src-tauri/icons/icon.png",
        // mobile and game app icons (Flutter, Expo, Godot)
        "assets/brand/app_icon.png", "*/*/assets/brand/app_icon.png", "assets/icon/app_icon.png", "*/*/assets/icon/app_icon.png",
        "assets/icon.png", "*/assets/icon.png", "*/*/assets/icon.png",
        "public/favicon.png", "*/public/favicon.png", "public/icon.png", "*/public/icon.png",
        "public/favicon.ico", "*/public/favicon.ico",
        "public/favicon.svg", "*/public/favicon.svg", "*/*/public/favicon.svg",
    ]

    /// Prints the first good logo as base64 PNG, or exits 1. Shrinks it to 128 px where the machine
    /// can (sips on a Mac) and rasterises an SVG with rsvg-convert or Quick Look; a machine with neither
    /// skips SVGs. Stays under 512 KB. Skips the Rails starter icon (a red circle, recognisable by the
    /// tiny icon.svg next to it). Runs under sh: zsh, the macOS login shell, aborts on a glob that matches nothing.
    /// With no folder: the command without its folder argument, for a loop to append one.
    static func script(folder: String?) -> String {
        // Not in the home folder: a space opened there has no project, and the patterns below reach into
        // Documents, Desktop and Library, where macOS holds an SSH command until someone answers a privacy prompt.
        let inner = #"cd "$1" 2>/dev/null || exit 1; cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; [ "$(pwd -P)" = "$(cd "$HOME" 2>/dev/null && pwd -P)" ] && exit 1; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; "#
            + "for f in \(candidates.joined(separator: " ")); do "
            + #"[ -s "$f" ] || continue; "#
            + #"v="${f%.png}.svg"; [ -f "$v" ] && [ "$(wc -c < "$v")" -lt 200 ] && grep -q 'fill="red"' "$v" && continue; "#
            + #"rm -f "$t"/*; case "$f" in "#
            + #"*.svg) if command -v rsvg-convert >/dev/null; then rsvg-convert -w 128 -h 128 "$f" > "$t/l.png" 2>/dev/null; "#
            + #"elif command -v qlmanage >/dev/null; then qlmanage -t -s 128 -o "$t" "$f" >/dev/null 2>&1 && mv "$t"/*.png "$t/l.png" 2>/dev/null; fi;; "#
            + #"*) if command -v sips >/dev/null; then sips -Z 128 -s format png "$f" --out "$t/l.png" >/dev/null 2>&1; fi; [ -s "$t/l.png" ] || cp "$f" "$t/l.png";; esac; "#
            + #"[ -s "$t/l.png" ] && [ "$(wc -c < "$t/l.png")" -lt 524288 ] || continue; "#
            + #"base64 < "$t/l.png" | tr -d '\n'; exit 0; done; exit 1"#
        return "sh -c " + Herdr.shellQuote(inner) + " sh" + (folder.map { " " + Herdr.shellQuote($0) } ?? "")
    }

    /// PNG, JPEG and ICO decode with PlatformImage; SVGs arrive rasterised by the script.
    static func image(_ data: Data) -> PlatformImage? { PlatformImage(data: data) }

    /// The icons on disk, in the caches folder, so a restart shows them before the machine answers. One file per
    /// machine and folder, named by a hash. The system may empty the folder; the icons then come from the machine.
    static func cacheFile(_ machine: String, _ folder: String) -> URL {
        let name = SHA256.hash(data: Data((machine + "|" + folder).utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("project-icons", isDirectory: true).appendingPathComponent(name + ".png")
    }
    static func cached(_ machine: String, _ folder: String) -> PlatformImage? {
        (try? Data(contentsOf: cacheFile(machine, folder))).flatMap(image)
    }
    /// nil removes the icon.
    static func keep(_ data: Data?, _ machine: String, _ folder: String) {
        let file = cacheFile(machine, folder)
        guard let data else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Claude Code's "Heads up" notes come from a plugin that ships with it, switched off by default. On a machine where
/// Claude Code runs and the plugin is off, Sidra asks once whether to turn it on (2026-11-29: a new user
/// would never see the notes). The answer is kept per machine.
@MainActor @Observable
final class ClaudeNotes {
    static let shared = ClaudeNotes()
    static let plugin = "cc-plugin-you-should-know@builtin"

    enum State: Equatable { case ask(TerminalTarget), working, on, failed }
    private(set) var state: State?
    private var checked = Set<TerminalTarget>()

    private static func askedKey(_ t: TerminalTarget) -> String { "sidra.claudeNotes.asked.\(t)" }

    func check(_ app: AppModel, _ target: TerminalTarget) async {
        guard state == nil, checked.insert(target).inserted, !UserDefaults.standard.bool(forKey: Self.askedKey(target)) else { return }
        guard let r = try? await app.herdrRun(target, "claude plugin list --json 2>/dev/null"), Self.isOff(r.stdout), state == nil else { return }
        state = .ask(target)
    }

    /// True only when Claude Code lists the plugin and says it is off. A Claude Code without it lists nothing: no question.
    nonisolated static func isOff(_ list: Data) -> Bool {
        struct Row: Decodable { let id: String; let enabled: Bool }
        return (try? JSONDecoder().decode([Row].self, from: list))?.contains { $0.id == plugin && !$0.enabled } == true
    }

    func answer(_ app: AppModel, turnOn: Bool) async {
        guard case .ask(let target) = state else { state = nil; return }
        UserDefaults.standard.set(true, forKey: Self.askedKey(target))
        guard turnOn else { state = nil; return }
        state = .working
        let r = try? await app.herdrRun(target, "claude plugin enable --scope user " + Herdr.shellQuote(Self.plugin))
        state = r?.exitCode == 0 ? .on : .failed
        try? await Task.sleep(for: .seconds(5))
        state = nil
    }
}
