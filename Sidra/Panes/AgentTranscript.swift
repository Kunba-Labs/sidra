import Foundation

// What the chat view (AgentChat.swift) shows, read from text: the agent's session file, and an answer's Markdown.
// No views here, so the tests run it as it is.

/// One row of the conversation.
struct ChatItem: Equatable, Identifiable {
    struct Step: Equatable {
        var name: String
        var detail: String
        /// The file a step wrote or changed, when it names one.
        var file: String? = nil
        /// The files a step sent to the user (Claude Code's SendUserFile).
        var sent: [String] = []
    }
    enum Body: Equatable {
        case user(String)
        case assistant(String)
        /// Tool calls in a row, folded to one line.
        case steps([Step])
        /// A picture the user sent to the agent.
        case image(Data)
        /// A picture the user sent, by its path on the machine: its data was too large for the transcript's end.
        case sentPicture(String)
        /// Something that reached the agent and was not typed by the user: a message from another session, a
        /// background task that ended, a stop. Real sessions have more of these than typed prompts.
        case note(title: String, text: String)
    }
    var id: String
    var body: Body

    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
    static func isImage(_ path: String) -> Bool { imageTypes.contains((path as NSString).pathExtension.lowercased()) }

    /// The files this row hands to the user: the ones the agent made (Write) or sent, any picture a step touched,
    /// picture paths an answer names, and a picture the user sent by its path. Edits to source files are not attachments: there are too many.
    var attachments: [String] {
        var out: [String] = []
        func add(_ p: String) { if !out.contains(p) { out.append(p) } }
        switch body {
        case .steps(let steps):
            for s in steps { if let f = s.file, s.name == "Write" || Self.isImage(f) { add(f) }; s.sent.forEach(add) }
        case .sentPicture(let path): add(path)
        case .assistant(let text):
            // An absolute or home path that ends in a picture type, as agents write them in answers.
            for word in text.split(whereSeparator: { " \n\t`\"'()[]<>*,".contains($0) }) {
                let w = String(word).trimmingCharacters(in: CharacterSet(charactersIn: ".:;"))
                if w.hasPrefix("/") || w.hasPrefix("~/"), Self.isImage(w) { add(w) }
            }
        default: break
        }
        return out
    }
}

/// Reads the session files that Claude Code and Codex write (JSON lines) into chat rows.
enum AgentTranscript {
    /// The script that prints the end of an agent's transcript. nil for an agent without one, or an id that is not
    /// safe in a shell line.
    static func script(_ a: MuxSnapshot.Agent, bytes: Int = 400_000) -> String? {
        guard let find = find(a) else { return nil }
        // A session file is mostly tool output and request copies: one screenshot result is larger than a day of
        // talk (seen 2026-11-29: 400 KB of a real file held six rows). So the machine drops those lines first, and
        // Sidra gets the last `bytes` of what is left. A line over 300 KB loses its pictures' data first (2026-11-30: a prompt with a
        // pasted screenshot was dropped whole); the picture then shows from its path. Still over 300 KB: dropped.
        // perl where there is one: it seeks, and macOS's `tail -c` takes 0.6 s for 30 MB where perl takes 0.03 s.
        let perl = "perl -e '" + #"open(F, "<", $ARGV[0]) or exit; if (-s F > 30000000) { seek(F, -30000000, 2); <F> } "#
            + #"while (<F>) { next if m!"# + noise + #"!; "# + stripPictures + #" next if length($_) > 300000; print }"# + #"' "$f""#
        // ponytail: without perl a line with a large picture is still dropped whole
        let plain = #"tail -c 8000000 "$f" | grep -avE '"# + noise + #"' | awk 'length($0) < 300000'"#
        return find + #"; [ -n "$f" ] && { if command -v perl >/dev/null 2>&1; then "# + perl + "; else " + plain + "; fi; } | tail -c " + String(bytes) + " # sidra-chat"
    }

    /// Perl: empties the base64 of the pictures in a line over 300 KB.
    static let stripPictures = #"s/"data":"[A-Za-z0-9+\/=]{20000,}"/"data":""/g if length($_) > 300000;"#

    /// Lines that are never a chat row: Claude Code's request records and file snapshots, and both agents' tool
    /// results. One pattern for perl, grep -E and the tests.
    static let noise = #"^\{"type":"(api-request|file-history)|"type":"(tool_result|custom_tool_call_output|function_call_output)""#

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

    /// Prints a file as base64 when it exists and is not larger than `limit` bytes.
    static func fileScript(_ path: String, limit: Int) -> String {
        // "~/x" must expand, and a quoted "~" does not: put $HOME in its place.
        let q = path.hasPrefix("~/") ? "\"$HOME\"" + Herdr.shellQuote(String(path.dropFirst(1))) : Herdr.shellQuote(path)
        return "[ -f \(q) ] && [ $(wc -c < \(q)) -le \(limit) ] && base64 < \(q)"
    }

    /// The rows of a transcript's end. A cut first line and anything that is not a message are skipped.
    static func parse(_ text: String) -> [ChatItem] {
        var out: [ChatItem] = []
        func add(_ id: String, _ body: ChatItem.Body) {
            if case .steps(let new) = body, case .steps(let old)? = out.last?.body { out[out.count - 1].body = .steps(old + new); return }
            out.append(ChatItem(id: id, body: body))
        }
        func step(_ name: String, _ input: Any?) -> ChatItem.Step {
            let d = input as? [String: Any]
            return .init(name: name, detail: detail(input), file: (d?["file_path"] ?? d?["notebook_path"]) as? String,
                         sent: name == "SendUserFile" ? d?["files"] as? [String] ?? [] : [])
        }
        /// A text as the user's message, or as a note when it came from a session or a task.
        func said(_ id: String, _ s: String) { if let n = note(s) { add(id, n) } else if let t = userText(s) { add(id, .user(t)) } }
        // Sent while the agent worked and not taken yet: Claude Code keeps these in a queue, outside the messages.
        var queued: [String] = []
        // The last prompt's pictures in order: true for one that came with its data. Claude Code notes each one's
        // path after the prompt, in the same order; a path is shown only for a picture without data.
        var inline: [Bool] = []
        for (n, line) in text.split(separator: "\n").enumerated() {
            guard let d = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            let id = (d["uuid"] as? String) ?? (d["timestamp"] as? String).map { "\($0)-\(d["ordinal"] as? Int ?? n)" } ?? "line-\(n)"
            switch d["type"] as? String {
            case "user", "assistant":   // Claude Code
                // isCompactSummary: the long summary Claude Code writes for itself when a session runs out of room.
                guard d["isSidechain"] as? Bool != true, d["isCompactSummary"] as? Bool != true, let m = d["message"] as? [String: Any] else { continue }
                let isUser = d["type"] as? String == "user", meta = d["isMeta"] as? Bool == true
                if isUser, !meta { inline = [] }
                // A message from another session is filed as the agent's own note (isMeta), and still belongs in the talk.
                func user(_ id: String, _ s: String) { if let n = note(s) { add(id, n) } else if !meta, let t = userText(s) { add(id, .user(t)) } }
                if let s = m["content"] as? String { if isUser { user(id, s) } else if !meta, !s.isEmpty { add(id, .assistant(s)) }; continue }
                for (i, part) in ((m["content"] as? [[String: Any]]) ?? []).enumerated() {
                    if meta, !isUser { continue }
                    switch part["type"] as? String {
                    case "text":
                        guard let s = part["text"] as? String else { continue }
                        if isUser, meta, s.hasPrefix("[Image: source: "), s.hasSuffix("]") {
                            if inline.isEmpty || !inline.removeFirst() { add("\(id)-\(i)", .sentPicture(String(s.dropFirst(16).dropLast()))) }
                        } else if isUser { user("\(id)-\(i)", s) }
                        else if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add("\(id)-\(i)", .assistant(s)) }
                    case "image":
                        if isUser, !meta, let b64 = (part["source"] as? [String: Any])?["data"] as? String, let data = Data(base64Encoded: b64) {
                            inline.append(!data.isEmpty)
                            if !data.isEmpty { add("\(id)-\(i)", .image(data)) }
                        }
                    case "tool_use":
                        add("\(id)-\(i)", .steps([step(part["name"] as? String ?? "Tool", part["input"])]))
                    default: continue   // thinking, tool results
                    }
                }
            case "queue-operation":   // Claude Code: "enqueue" adds one, every other operation takes one out
                guard let c = d["content"] as? String else { continue }
                if d["operation"] as? String == "enqueue" { queued.append(c) } else if let i = queued.firstIndex(of: c) { queued.remove(at: i) }
            case "attachment":   // Claude Code: a queued message the agent took in the middle of a turn has no user line
                guard d["isSidechain"] as? Bool != true, let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command",
                      let prompt = a["prompt"] as? String else { continue }
                said(id, prompt)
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
                    add(id, .steps([step(p["name"] as? String ?? "Tool", p["input"] ?? p["arguments"])]))
                default: continue
                }
            default: continue
            }
        }
        for (i, q) in queued.enumerated() { said("queued-\(i)-\(q.hashValue)", q) }   // still waiting: last in the talk
        return out
    }

    /// The rows to show after a new read. Sidra reads the end of the file, so rows fall out of the top as the
    /// talk goes on; a list that lost its top rows while you read it jumped (2026-11-29: "i cant scroll it
    /// jumps back"). The rows read before stay, and the new read joins at the first row both have.
    static func merge(_ old: [ChatItem], _ new: [ChatItem], limit: Int = 400) -> [ChatItem] {
        let known = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        // No row in common: another session, or a jump further than one read. Start again.
        guard let j = new.firstIndex(where: { known[$0.id] != nil }), let i = known[new[j].id] else { return new }
        let all = Array(old[..<i]) + new[j...]
        // ponytail: past the limit a quarter goes at once, so the top moves once in a long while, not on each row
        return all.count > limit ? Array(all.suffix(limit * 3 / 4)) : all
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

    /// What reached the agent without the user typing it, as a small row: a message from another Claude session,
    /// the end of a background task, a stop.
    static func note(_ raw: String) -> ChatItem.Body? {
        if let from = raw.range(of: "<cross-session-message"), let open = raw.range(of: ">", range: from.upperBound..<raw.endIndex),
           let close = raw.range(of: "</cross-session-message>", range: open.upperBound..<raw.endIndex) {
            let name = between(raw, #"from-name=""#, "\"") ?? "another session"
            return .note(title: "Message from \(name)", text: clip(plain(String(raw[open.upperBound..<close.lowerBound]))))
        }
        if raw.contains("<task-notification>") {
            let status = between(raw, "<status>", "</status>") ?? "ended"
            return .note(title: "Background task \(status)", text: clip(between(raw, "<summary>", "</summary>") ?? ""))
        }
        if raw.hasPrefix("[Request interrupted by user") { return .note(title: "You stopped the agent", text: "") }
        return nil
    }

    /// Tags out (also the escaped ones a relayed message carries), blank runs to one.
    private static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[\\/]*[A-Za-z][^>]*>"#, with: "", options: .regularExpression)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    private static func clip(_ s: String, _ limit: Int = 600) -> String { s.count <= limit ? s : String(s.prefix(limit)) + "…" }

    private static func between(_ s: String, _ a: String, _ b: String) -> String? {
        guard let from = s.range(of: a), let to = s.range(of: b, range: from.upperBound..<s.endIndex) else { return nil }
        return s[from.upperBound..<to.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line that says what a tool call was about: the file, the command, the search.
    static func detail(_ input: Any?) -> String {
        var s = input as? String ?? ""
        if let d = input as? [String: Any] {
            s = ["file_path", "command", "pattern", "description", "query", "url", "path", "skill", "prompt", "to", "message", "summary"].lazy.compactMap { d[$0] as? String }.first ?? ""
        }
        let line = s.split(separator: "\n").first.map(String.init) ?? ""
        return line.count <= 120 ? line : String(line.prefix(120)) + "…"
    }
}

/// An answer's Markdown as blocks the chat lays out one under the other, with room between them.
// ponytail: line by line. No nested lists, no block quotes, tables as plain rows; use a Markdown parser if answers need more.
enum ChatMarkdown {
    enum Block: Equatable {
        case paragraph(String)
        case heading(String)
        /// `mark` is "•" or "3.".
        case item(mark: String, text: String)
        case code(language: String, text: String)
        /// A table's rows of cells, the rule under the header left out.
        case table([[String]])
    }

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = [], para: [String] = [], code: [String]? = nil, language = "", rows: [[String]] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !rows.isEmpty { out.append(.table(rows)); rows = [] }
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw), t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(language: language, text: c.joined(separator: "\n"))); code = nil }
                else { flush(); code = []; language = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
                continue
            }
            if code != nil { code?.append(line); continue }
            if t.isEmpty { flush(); continue }
            if t.hasPrefix("|"), t.hasSuffix("|"), t.count > 1 {
                if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
                let cells = t.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { rows.append(cells) }
                continue
            }
            if t.hasPrefix("#") {
                flush(); out.append(.heading(String(t.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))); continue
            }
            if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") {
                flush(); out.append(.item(mark: "•", text: String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces))); continue
            }
            if let dot = t.firstIndex(of: "."), let n = Int(t[..<dot]), n >= 0, t[t.index(after: dot)...].hasPrefix(" ") {
                flush(); out.append(.item(mark: "\(n).", text: String(t[t.index(dot, offsetBy: 2)...]).trimmingCharacters(in: .whitespaces))); continue
            }
            if !rows.isEmpty { flush() }
            para.append(t)
        }
        if let c = code { out.append(.code(language: language, text: c.joined(separator: "\n"))) }   // a fence still open while the agent writes
        flush()
        return out
    }
}
