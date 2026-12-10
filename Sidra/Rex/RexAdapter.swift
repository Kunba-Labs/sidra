import Foundation
import SidraWorkspace
import SidraTerminal

/// Rex (superlogical.com/rex) on another machine, 1.0.1 and API revision 31, tried 2026-12-05. Rex is the terminal
/// itself: it has no client to run inside a pane. So Sidra reads its sessions with the `rex` CLI over the second SSH
/// channel, as with herdr, and shows one block at a time over Rex's own stream (`RexPaneStream`).
///
/// How Rex's words become Sidra's: a session is a space; each terminal block is a tab with one pane. A window is
/// not shown as such: its blocks are tabs, so every block can be reached from the tab chips.
struct RexAdapter: MultiplexerAdapter {
    var name: String { "Rex" }

    /// The Mac app keeps the CLI inside its bundle and puts it on the PATH of its own terminals only.
    static let path = #"PATH="$PATH:/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS:$HOME/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS"; "#
    /// Rex has no "session in front" on the server: each of its clients has its own. Sidra keeps its own on the
    /// machine, so its devices agree, as they do with herdr.
    // ponytail: a file, read with every snapshot. A Rex client of Sidra's own would hold it once Sidra keeps a control connection open.
    static let focusFile = #""$HOME/.local/state/sidra/rex-focus""#
    private static func q(_ s: String) -> String { Herdr.shellQuote(s) }
    private func rex(_ rest: String) -> String { Self.path + "rex " + rest }

    func attachCommand(session: String?) -> String { "" }   // never typed: a Rex pane streams (see `streams`)
    func prepareCommand() -> String? { nil }

    func snapshotCommand(session: String?) -> String {
        Self.path + #"command -v rex >/dev/null || { echo NOREX; exit 0; }; echo "V $(rex version 2>/dev/null | head -1)"; "#
            + #"L=$(rex ls --json 2>&1) || { echo "E $L" | tr '\n' ' '; exit 0; }; "#
            + #"echo "F $(cat "# + Self.focusFile + #" 2>/dev/null)"; "#
            + #"for s in $(printf %s "$L" | grep -o 'session:[0-9a-f-]*'); do v=$(rex api call -s "$s" session.view 2>/dev/null | tr -d '\n') || continue; [ -n "$v" ] || continue; printf 'S %s\n' "$v"; "#
            + #"for b in $(printf %s "$v" | grep -o '"block_id"[[:space:]]*:[[:space:]]*"block:[0-9a-f-]*"' | grep -o 'block:[0-9a-f-]*' | sort -u); do "#
            + #"for m in pwd title program_status process; do printf 'B %s %s %s\n' "$b" "$m" "$(rex block call -b "$b" "$m" 2>/dev/null | tr -d '\n')"; done; done; done"#
    }
    func parseSnapshot(_ data: Data) throws -> MuxSnapshot { try RexSnapshot.parse(String(decoding: data, as: UTF8.self)) }

    func focusSpaceCommand(session: String?, space: String) -> String {
        "mkdir -p \"$HOME/.local/state/sidra\" && printf %s " + Self.q(space) + " > " + Self.focusFile
    }
    /// A block's session is not in its id, and the focus file needs it: Rex names it when it describes the block.
    private func front(_ block: String) -> String {
        #"s=$(rex block inspect "# + Self.q(block) + #" --json 2>/dev/null | grep -o 'session:[0-9a-f-]*' | head -1); [ -n "$s" ] && mkdir -p "$HOME/.local/state/sidra" && printf %s "$s" > "# + Self.focusFile
    }
    func focusAgentCommand(session: String?, pane: String) -> String { rex("block focus " + Self.q(pane)) + " && { " + front(pane) + "; :; }" }
    func focusTabCommand(session: String?, tab: String) -> String { focusAgentCommand(session: session, pane: tab) }
    func zoomCommand(session: String?, pane: String, on: Bool) -> String { ":" }   // one block at a time already
    func newTabCommand(session: String?, space: String) -> String { rex("window new -s " + Self.q(space)) }
    func newSpaceCommand(session: String?, label: String, folder: String) -> String {
        let dir = folder.hasPrefix("~/") ? "\"$HOME\"/" + Self.q(String(folder.dropFirst(2))) : Self.q(folder)
        // herdr's shape, so one reader finds the new pane: {"result":{"root_pane":{"pane_id":…}}}
        return Self.path + "mkdir -p " + dir + " && j=$(rex new " + Self.q(label) + " --cwd " + dir + " --json) && "
            + #"s=$(printf %s "$j" | grep -o 'session:[0-9a-f-]*' | head -1) && b=$(printf %s "$j" | grep -o 'block:[0-9a-f-]*' | head -1) && "#
            + #"mkdir -p "$HOME/.local/state/sidra" && printf %s "$s" > "# + Self.focusFile + #" && printf '{"result":{"root_pane":{"pane_id":"%s"}}}\n' "$b""#
    }
    func runInPaneCommand(session: String?, pane: String, command: String) -> String {
        rex("send -b " + Self.q(pane) + " " + Self.q(command)) + " && rex send-key -b " + Self.q(pane) + " enter"
    }
    func movePaneToNewSpaceCommand(session: String?, pane: String, label: String) -> String { "exit 9" }   // Rex cannot: see `movesPanes`
    func movePaneCommand(session: String?, pane: String, tab: String?, space: String) -> String { "exit 9" }
    func splitPaneCommand(session: String?, pane: String, down: Bool) -> String {
        rex("split -b " + Self.q(pane) + " --split=" + (down ? "below" : "right"))
    }
    func moveSpaceCommand(session: String?, space: String, index: Int) -> String? {
        rex("session move " + Self.q(space) + " --index \(max(0, index) + 1)") + #" && echo '{"result":{}}'"#   // Rex counts from 1, and prints nothing: herdr's answer for the one reader
    }
    func promptAgentsCommand(session: String?, panes: [String], text: String) -> String {
        let t = Self.q(text)
        return Self.path + panes.map { p in
            "{ rex send -b " + Self.q(p) + " " + t + " && rex send-key -b " + Self.q(p) + " enter; } >/dev/null 2>&1 || echo FAILED " + Self.q(p)
        }.joined(separator: "; ")
    }
    func renameCommand(session: String?, space: Bool, id: String, label: String) -> String {
        rex((space ? "session rename " : "block rename ") + Self.q(id) + " " + Self.q(label))
    }
    func closeCommand(session: String?, space: Bool, id: String) -> String { rex((space ? "kill " : "block close ") + Self.q(id)) }
    var keyHints: [(key: String, label: String)] { [] }

    func readCommand(session: String?, pane: String, visible: Bool) -> String {
        rex("capture -b " + Self.q(pane) + " --trim | tail -n 80")   // Rex prints the scrollback too: the end is what is on the screen
    }
    func keysCommand(session: String?, pane: String, keys: [TerminalNote.PickKey]) -> String {
        let p = Self.q(pane)
        return Self.path + keys.map { k -> String in
            switch k {
            case .up: "rex send-key -b " + p + " up"
            case .down: "rex send-key -b " + p + " down"
            case .enter: "rex send-key -b " + p + " enter"
            case .escape: "rex send-key -b " + p + " escape"
            case .text(let t): "rex send -b " + p + " " + Self.q(t)
            }
        }.joined(separator: " && ")
    }
    var streams: Bool { true }
    var movesPanes: Bool { false }
}

/// The lines of `RexAdapter.snapshotCommand` as Sidra's snapshot.
enum RexSnapshot {
    static func parse(_ text: String) throws -> MuxSnapshot {
        var version: String?, focus: String?
        var views: [[String: Any]] = [], facts: [String: [String: [String: Any]]] = [:]
        func json(_ s: Substring) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
        for line in text.split(separator: "\n") {
            if line == "NOREX" { throw HerdrError(code: "not_installed", message: "Rex is not installed on this machine.") }
            let rest = line.dropFirst(2)
            switch line.prefix(2) {
            case "V ": version = rest.replacingOccurrences(of: "rex ", with: "")
            case "E ": throw HerdrError(code: "rex", message: rest.trimmingCharacters(in: .whitespaces))
            case "F ": focus = rest.trimmingCharacters(in: .whitespaces)
            case "S ": if let v = json(rest) { views.append(v) }
            case "B ":
                let p = rest.split(separator: " ", maxSplits: 2)
                if p.count == 3, let v = json(p[2]) { facts[String(p[0]), default: [:]][String(p[1])] = v }
            default: break
            }
        }
        guard version != nil else { throw HerdrError(code: "bad_reply", message: "Rex sent no snapshot") }
        var spaces: [MuxSnapshot.Workspace] = [], tabs: [MuxSnapshot.Tab] = [], panes: [MuxSnapshot.PaneInfo] = []
        var agents: [MuxSnapshot.Agent] = [], layouts: [MuxSnapshot.Layout] = []
        let front = views.contains { $0["session_id"] as? String == focus } ? focus : views.first?["session_id"] as? String
        var frontBlock: String?
        for (i, view) in views.enumerated() {
            guard let sid = view["session_id"] as? String else { continue }
            var statuses: [MuxStatus] = [], count = 0
            for w in view["windows"] as? [[String: Any]] ?? [] {
                let shown = w["window_id"] as? String == view["active_window_id"] as? String
                for layer in w["layers"] as? [[String: Any]] ?? [] {
                    for b in layer["blocks"] as? [[String: Any]] ?? [] {
                        guard let id = b["block_id"] as? String, b["creator_name"] as? String == "com.superlogical.terminal" else { continue }
                        count += 1
                        let f = facts[id] ?? [:]
                        let process = f["process"]?["foreground"] as? [String: Any]
                        let title = f["title"]?["title"] as? String
                        let record = (f["program_status"]?["records"] as? [[String: Any]])?.last
                        let status = Self.status(record?["state"] as? String)
                        let agent = Self.agent(process?["name"] as? String, (record?["owner"] as? [String: Any])?["name"] as? String)
                        let focused = shown && w["focused_block_id"] as? String == id
                        if focused, sid == front { frontBlock = id }
                        let label = (b["label"] as? String).flatMap { $0 == "shell" || $0.isEmpty ? nil : $0 }   // "shell" is Rex's own name for every new block
                        tabs.append(.init(tab_id: id, workspace_id: sid, label: label, number: count, focused: focused, agent_status: agent == nil ? .unknown : status))
                        panes.append(.init(pane_id: id, workspace_id: sid, cwd: process?["cwd"] as? String ?? Self.folder(f["pwd"]?["pwd"] as? String),
                                           terminal_id: id, tab_id: id, terminal_title_stripped: title))
                        layouts.append(.init(tab_id: id, focused_pane_id: id, panes: [.init(pane_id: id)], zoomed: false))
                        if let agent {
                            agents.append(.init(agent: agent, agent_status: status, pane_id: id, workspace_id: sid, terminal_title_stripped: title))
                            statuses.append(status)
                        }
                    }
                }
            }
            spaces.append(.init(workspace_id: sid, label: view["label"] as? String ?? "", number: i + 1, agent_status: MuxStatus.worst(statuses),
                                tab_count: count, focused: sid == front))
        }
        frontBlock = frontBlock ?? tabs.first { $0.workspace_id == front }?.tab_id   // a window in front with no terminal in it
        return MuxSnapshot(workspaces: spaces, agents: agents, tabs: tabs, focused_pane_id: frontBlock, panes: panes, layouts: layouts,
                           focused_tab_id: frontBlock, focused_workspace_id: front, version: version)
    }

    /// Rex's five states as Sidra's four: an error needs you, as a question does.
    static func status(_ state: String?) -> MuxStatus {
        switch state {
        case "working": .working
        case "blocked", "error": .blocked
        case "done": .done
        default: .idle
        }
    }

    /// A block is an agent when a coding agent runs in front in it, or reported a status from it.
    static func agent(_ names: String?...) -> String? {
        for case let n? in names { if let known = CodingAgent.all.first(where: { n.lowercased().hasPrefix($0.id) }) { return known.id } }
        return nil
    }

    /// "file://host/path" as "/path".
    static func folder(_ pwd: String?) -> String? { pwd.flatMap { URL(string: $0)?.path }.flatMap { $0.isEmpty ? nil : $0 } }
}
