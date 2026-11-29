import SwiftUI
import Observation
import SidraDesign
import SidraWorkspace
import SidraSSH

// The chat view of a herdr pane (Waseem, 2026-11-29: "turns the full ssh/cli view into a more traditional agentic
// view", "in terms of coloring and looks more claude/chatgpt web view like", "without switching to voice ai").
// The agent in front as a conversation: its own transcript read from the machine, and a field that types into it.
// No model of Sidra's is involved; the terminal stays connected underneath.

// MARK: - Transcript

/// One row of the conversation.
struct ChatItem: Equatable, Identifiable {
    struct Step: Equatable { var name: String; var detail: String }
    enum Body: Equatable {
        case user(String)
        case assistant(String)
        /// Tool calls in a row, folded to one line.
        case steps([Step])
    }
    var id: String
    var body: Body
}

/// Reads the session files that Claude Code and Codex write (JSON lines) into chat rows.
enum AgentTranscript {
    /// The script that prints the end of an agent's transcript. nil for an agent without one, or an id that is not
    /// safe in a shell line.
    static func script(_ a: MuxSnapshot.Agent, bytes: Int = 400_000) -> String? {
        guard let find = find(a) else { return nil }
        return find + #"; [ -n "$f" ] && tail -c "# + String(bytes) + #" "$f" # sidra-chat"#
    }

    /// Sets `f` to the transcript's path on the machine. Shared with the model lookup (MuxMonitor.modelScript).
    static func find(_ a: MuxSnapshot.Agent) -> String? {
        // The id goes into a shell line: letters, digits and dashes only.
        guard let id = a.agent_session?.value, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        switch a.agent {
        case "claude": return #"f=$(ls -t "$HOME"/.claude*/projects/*/"# + id + #".jsonl 2>/dev/null | head -1)"#
        case "codex": return #"f=$(find "$HOME/.codex/sessions" -name '*"# + id + #".jsonl' 2>/dev/null | head -1)"#
        default: return nil
        }
    }

    /// The rows of a transcript's end. A cut first line and anything that is not a message are skipped.
    static func parse(_ text: String) -> [ChatItem] {
        var out: [ChatItem] = []
        func add(_ id: String, _ body: ChatItem.Body) {
            if case .steps(let new) = body, case .steps(let old)? = out.last?.body { out[out.count - 1].body = .steps(old + new); return }
            out.append(ChatItem(id: id, body: body))
        }
        for (n, line) in text.split(separator: "\n").enumerated() {
            guard let d = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            let id = (d["uuid"] as? String) ?? (d["timestamp"] as? String).map { "\($0)-\(d["ordinal"] as? Int ?? n)" } ?? "line-\(n)"
            switch d["type"] as? String {
            case "user", "assistant":   // Claude Code
                guard d["isSidechain"] as? Bool != true, d["isMeta"] as? Bool != true, let m = d["message"] as? [String: Any] else { continue }
                let isUser = d["type"] as? String == "user"
                if let s = m["content"] as? String { if isUser, let t = userText(s) { add(id, .user(t)) } else if !isUser, !s.isEmpty { add(id, .assistant(s)) }; continue }
                for (i, part) in ((m["content"] as? [[String: Any]]) ?? []).enumerated() {
                    switch part["type"] as? String {
                    case "text":
                        guard let s = part["text"] as? String else { continue }
                        if isUser { if let t = userText(s) { add("\(id)-\(i)", .user(t)) } }
                        else if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add("\(id)-\(i)", .assistant(s)) }
                    case "tool_use":
                        add("\(id)-\(i)", .steps([.init(name: part["name"] as? String ?? "Tool", detail: detail(part["input"]))]))
                    default: continue   // thinking, tool results, images
                    }
                }
            case "response_item":   // Codex
                guard let p = d["payload"] as? [String: Any] else { continue }
                switch p["type"] as? String {
                case "message":
                    let role = p["role"] as? String
                    guard role == "user" || role == "assistant" else { continue }
                    let s = ((p["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                    if role == "user" { if let t = userText(s) { add(id, .user(t)) } }
                    else if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add(id, .assistant(s)) }
                case "custom_tool_call", "function_call", "local_shell_call":
                    add(id, .steps([.init(name: p["name"] as? String ?? "Tool", detail: detail(p["input"] ?? p["arguments"]))]))
                default: continue
                }
            default: continue
            }
        }
        return out
    }

    /// What the user typed. The agents also file their own notes as user messages (reminders, command output,
    /// environment facts): those open with a tag and are not shown. A slash command shows as the user typed it.
    static func userText(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let name = between(s, "<command-name>", "</command-name>") {
            let args = between(s, "<command-args>", "</command-args>") ?? ""
            return args.isEmpty ? name : name + " " + args
        }
        return s.hasPrefix("<") || s.hasPrefix("Caveat:") ? nil : s
    }

    private static func between(_ s: String, _ a: String, _ b: String) -> String? {
        guard let from = s.range(of: a), let to = s.range(of: b, range: from.upperBound..<s.endIndex) else { return nil }
        return s[from.upperBound..<to.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line that says what a tool call was about: the file, the command, the search.
    static func detail(_ input: Any?) -> String {
        var s = input as? String ?? ""
        if let d = input as? [String: Any] {
            s = ["file_path", "command", "pattern", "description", "query", "url", "path", "skill", "prompt"].lazy.compactMap { d[$0] as? String }.first ?? ""
        }
        let line = s.split(separator: "\n").first.map(String.init) ?? ""
        return line.count <= 120 ? line : String(line.prefix(120)) + "…"
    }
}

// MARK: - State

/// The herdr panes that show the chat in place of the terminal.
@MainActor @Observable
final class AgentChats {
    static let shared = AgentChats()
    private(set) var on: Set<UUID> = []
    func toggle(_ pane: UUID) { if on.contains(pane) { on.remove(pane) } else { on.insert(pane) } }
    func close(_ pane: UUID) { on.remove(pane) }
}

/// The footer's switch, beside Select: the chat or the terminal.
struct ChatModeButton: View {
    let paneID: UUID
    @State private var chats = AgentChats.shared
    var body: some View {
        let on = chats.on.contains(paneID)
        Button { chats.toggle(paneID) } label: {
            Label(on ? "Terminal" : "Chat", systemImage: on ? "terminal" : "bubble.left.and.bubble.right").labelStyle(.titleAndIcon).font(SidraFont.ui(11.5, weight: .semibold))
                .foregroundStyle(on ? SidraColor.text : SidraColor.muted).padding(.horizontal, 8).frame(height: 20)
                .background(Color(hex: 0x1b2028), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Show the terminal" : "Show the agent as a chat").accessibilityIdentifier("chat-mode")
    }
}

// MARK: - View

/// The chat's own colours: the warm dark greys of the chat sites, not the terminal's blue-black.
private enum ChatColor {
    static let ground = Color(hex: 0x262624), bubble = Color(hex: 0x141413), field = Color(hex: 0x30302e), line = Color(hex: 0x3e3d3a)
    static let text = Color(hex: 0xf0eee6), soft = Color(hex: 0xc2c0b6), dim = Color(hex: 0x9c9a92), code = Color(hex: 0x1a1a18)
    static func accent(_ agent: String) -> Color { agent == "claude" ? Color(hex: 0xd97757) : Color(hex: 0xf0eee6) }
}

struct AgentChatView: View {
    let pane: Pane
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var items: [ChatItem] = []
    @State private var loaded = false
    @State private var draft = ""
    /// Sent, and not in the transcript yet.
    @State private var pending: String?
    @State private var failed: String?
    @State private var open: Set<String> = []
    @FocusState private var typing: Bool

    private var monitor: MuxMonitor? { MuxMonitors.shared.byPane[pane.id] }
    /// The agent in front: the focused pane's, or the first one of the space in front.
    private var agent: MuxSnapshot.Agent? {
        guard let s = monitor?.snapshot else { return nil }
        return s.agents.first { $0.pane_id == s.focused_pane_id } ?? s.focused_workspace_id.flatMap { s.agents(in: $0).first }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let agent {
                header(agent)
                thread(agent)
                composer(agent)
            } else {
                Spacer()
                Text("No agent runs in this space.").font(SidraFont.ui(15)).foregroundStyle(ChatColor.dim)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ChatColor.ground)
        .task(id: agent?.agent_session?.value ?? agent?.pane_id) {
            items = []; loaded = false; pending = nil
            while !Task.isCancelled { await load(); try? await Task.sleep(for: .seconds(3)) }
        }
    }

    private func load() async {
        guard let agent, let m = monitor, let script = AgentTranscript.script(agent) else { loaded = true; return }
        guard let r = try? await app.herdrRun(m.target, script) else { return }
        let new = AgentTranscript.parse(r.stdoutText)
        if new != items { items = new }
        if let p = pending, new.contains(where: { $0.body == .user(p) }) { pending = nil }
        loaded = true
    }

    private func header(_ a: MuxSnapshot.Agent) -> some View {
        HStack(spacing: 8) {
            HerdrAgentMark(agent: a.agent, size: 18)
            Text(CodingAgent.all.first { $0.id == a.agent }?.name ?? a.agent).font(SidraFont.ui(14, weight: .semibold)).foregroundStyle(ChatColor.text)
            if let model = a.agent_session?.value.flatMap({ monitor?.models[$0] }).map(MuxMonitor.modelLabel) {
                Text(model).font(SidraFont.ui(13)).foregroundStyle(ChatColor.dim)
            }
            Spacer()
            HerdrStatusIcon(status: a.agent_status, size: 8)
            Text(HerdrStatusIcon.label(a.agent_status)).font(SidraFont.ui(12.5)).foregroundStyle(ChatColor.dim)
        }
        .padding(.horizontal, 18).frame(height: 40)
        .accessibilityElement(children: .combine)
    }

    private func thread(_ a: MuxSnapshot.Agent) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if loaded, items.isEmpty, pending == nil {
                    Text(AgentTranscript.find(a) == nil ? "Sidra cannot read this agent's conversation. Use the terminal." : "No conversation yet. Type below to start.")
                        .font(SidraFont.ui(15)).foregroundStyle(ChatColor.dim).frame(maxWidth: .infinity).padding(.top, 60)
                }
                ForEach(items) { row($0) }
                if let pending { bubble(pending).opacity(0.55) }
                if a.agent_status == .blocked {
                    HStack(spacing: 12) {
                        Text("The agent waits for your answer in the terminal.").font(SidraFont.ui(14.5, weight: .medium)).foregroundStyle(ChatColor.text)
                        Spacer(minLength: 0)
                        Button("Open the terminal") { AgentChats.shared.close(pane.id) }.buttonStyle(.sidraSecondary)
                    }
                    .padding(14).background(ChatColor.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if a.agent_status == .working {
                    HStack(spacing: 8) {
                        Circle().fill(ChatColor.accent(a.agent)).frame(width: 9, height: 9)
                            .phaseAnimator(still ? [1.0] : [1.0, 0.35]) { dot, o in dot.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
                        Text("Working").font(SidraFont.ui(14)).foregroundStyle(ChatColor.dim)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let failed { Text(failed).font(SidraFont.ui(14)).foregroundStyle(SidraColor.yellow) }
            }
            .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private func row(_ item: ChatItem) -> some View {
        switch item.body {
        case .user(let t): bubble(t)
        case .assistant(let t): ChatMarkdown(text: t).frame(maxWidth: .infinity, alignment: .leading)
        case .steps(let steps):
            let shown = open.contains(item.id)
            VStack(alignment: .leading, spacing: 6) {
                Button { if shown { open.remove(item.id) } else { open.insert(item.id) } } label: {
                    HStack(spacing: 6) {
                        Text(steps.count == 1 ? (steps[0].name + (steps[0].detail.isEmpty ? "" : "  " + steps[0].detail)) : "\(steps.count) steps").lineLimit(1)
                        if steps.count > 1 { Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)) }
                    }
                    .font(SidraFont.ui(13.5)).foregroundStyle(ChatColor.dim).frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(steps.count == 1)
                .accessibilityLabel(steps.count == 1 ? "\(steps[0].name) \(steps[0].detail)" : "\(steps.count) steps, \(shown ? "shown" : "hidden")")
                if shown, steps.count > 1 {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                        (Text(s.name + "  ").font(SidraFont.ui(13, weight: .semibold)) + Text(s.detail).font(SidraFont.mono(12))).foregroundStyle(ChatColor.dim).lineLimit(2)
                    }
                }
            }
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(text).font(SidraFont.ui(15.5)).lineSpacing(4).foregroundStyle(ChatColor.text).textSelection(.enabled)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(ChatColor.bubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
    }

    private func composer(_ a: MuxSnapshot.Agent) -> some View {
        let name = CodingAgent.all.first { $0.id == a.agent }?.name ?? a.agent
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("Reply to \(name)", text: $draft, axis: .vertical).lineLimit(1...6).textFieldStyle(.plain)
                .font(SidraFont.ui(15.5)).foregroundStyle(ChatColor.text).tint(ChatColor.accent(a.agent)).focused($typing)
                .onSubmit { send(a) }.padding(.vertical, 8).accessibilityIdentifier("agent-chat-field")
            Button { send(a) } label: {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(ChatColor.bubble)
                    .frame(width: 34, height: 34).background(ChatColor.accent(a.agent).opacity(empty ? 0.35 : 1), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(-5).disabled(empty).accessibilityLabel("Send").accessibilityIdentifier("agent-chat-send")
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 5)
        .background(ChatColor.field, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ChatColor.line))
        .frame(maxWidth: 760).padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
    }

    private func send(_ a: MuxSnapshot.Agent) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let m = monitor else { return }
        draft = ""; pending = text; failed = nil
        Task {
            // herdr types the text into the agent's own prompt and presses Return: the same as typing in the terminal.
            if await m.broadcast(app, text, to: [a.pane_id])?.isEmpty != true { pending = nil; draft = text; failed = "The agent did not take the text. Try again, or use the terminal." }
            await load()
        }
    }
}

/// An answer's text: paragraphs, headings, lists and code blocks.
// ponytail: line by line, no tables or nested lists; use a Markdown renderer if answers need them
private struct ChatMarkdown: View {
    let text: String

    enum Block: Equatable { case text(String), code(String) }
    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = [], inCode = false, buf: [Substring] = []
        func flush() {
            let s = buf.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !s.isEmpty { out.append(inCode ? .code(s) : .text(s)) }
            buf = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { flush(); inCode.toggle() } else { buf.append(line) }
        }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .code(let c):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(c).font(SidraFont.mono(13)).foregroundStyle(ChatColor.soft).textSelection(.enabled).padding(12)
                    }
                    .background(ChatColor.code, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .text(let t):
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(t.split(separator: "\n", omittingEmptySubsequences: true).enumerated()), id: \.offset) { _, line in
                            let l = String(line), head = l.hasPrefix("#")
                            Text(inlineMD(head ? String(l.drop { $0 == "#" || $0 == " " }) : l))
                                .font(SidraFont.ui(head ? 17 : 15.5, weight: head ? .bold : .regular)).lineSpacing(5)
                                .foregroundStyle(ChatColor.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}
