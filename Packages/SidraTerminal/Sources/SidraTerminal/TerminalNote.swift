import Foundation

/// A choice row a TUI draws as "1: Learn more   2: Knew this already   0: Dismiss": Claude Code's "You should know"
/// notes (Heads up), and its session rating. Sidra shows it as a card with real buttons (2026-11-28: the
/// digits were hard to hit on a phone). A button types its digit, as the keyboard would; nothing else changes.
public struct TerminalNote: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let key: String; public let label: String
        public var detail: String? = nil
        /// A choice after which you type (Claude Code's "Type something.", "No, and tell Claude what to do…").
        public var types: Bool { ["Type something", "Chat about this", "tell Claude"].contains { label.contains($0) } }
        /// A checkbox of a question with several answers ("[ ] Blue"): a pick ticks it and the question stays.
        public var toggles: Bool { label.hasPrefix("[") && !types }
        /// The key of the row that sends the ticked answers. Claude Code draws it without a number.
        public static let submit = "↵"
    }
    /// A numbered menu (Claude Code's questions and permission prompts) rather than a choice row.
    public var isQuestion = false
    /// The choice the menu's ❯ points at.
    public var selected: String? = nil
    /// Several questions at once: which one this is (1-based), of how many, by the tabs row
    /// "←  ☒ Color  ☐ Size  ✔ Submit  →" (☒ answered). The current one is the first not answered.
    public var step: (index: Int, total: Int)? = nil
    public static func == (a: TerminalNote, b: TerminalNote) -> Bool {
        a.tag == b.tag && a.text == b.text && a.choices == b.choices && a.isQuestion == b.isQuestion && a.selected == b.selected
            && a.step?.index == b.step?.index && a.step?.total == b.step?.total
    }
    /// A key press that picks an option.
    public enum PickKey: Equatable, Sendable { case up, down, enter, escape, text(String) }

    /// The keys that pick the option `key`. In a question's menu: the arrows from the option the ❯ is on, then
    /// Enter. Not the digit: once you have typed into "Type something", Claude Code puts a digit into that text
    /// ("hello" became "hello2", tried against Claude Code 2.1, 2026-11-29), and the options could not be picked.
    /// The arrows leave the text field. An option you type into gets the ❯ and no Enter. Without a ❯, and for a
    /// note's choice row, the digit as before.
    public func keys(toPick key: String) -> [PickKey] {
        guard isQuestion, let from = choices.firstIndex(where: { $0.key == selected }), let to = choices.firstIndex(where: { $0.key == key }) else { return [.text(key)] }
        return [PickKey](repeating: to > from ? .down : .up, count: abs(to - from)) + (choices[to].types ? [] : [.enter])
    }

    /// The same question still on the screen: its text and its number of options. The options' own words are left
    /// out, because the one you type into shows what you typed, letter by letter.
    public func sameQuestion(_ o: TerminalNote) -> Bool {
        isQuestion && o.isQuestion ? text == o.text && choices.count == o.choices.count && step?.index == o.step?.index : self == o
    }

    /// "Heads up", "You should know", or nil for another row (the rating).
    public let tag: String?
    /// The note's text above the choices, wrapped lines joined.
    public let text: String
    public let choices: [Choice]

    /// The lowest choice row on screen that has a "0: Dismiss", searched in the last 24 rows only (the note sits
    /// above the prompt; older output in the scrollback must not raise a card).
    public static func find(in rows: [String]) -> TerminalNote? { question(in: rows) ?? row(in: rows) }

    /// Claude Code's numbered menu: a question (or "Do you want to proceed?") above "❯ 1. Blue" / "  2. Green",
    /// each option perhaps with indented description lines. A digit picks an option (2026-11-28: questions
    /// were hard to answer on a phone with the keyboard up).
    static func question(in rows: [String]) -> TerminalNote? {
        // 60 rows: four options with long descriptions take 40 on a phone, and the question was cut (2026-12-01).
        let start = max(0, rows.count - 60)
        // Box borders off, so a boxed prompt reads like a plain one.
        // Indentation kept: it tells an option's description from the next thing.
        let lines = rows[start...].map { r -> String in
            let l = r.replacingOccurrences(of: "│", with: " ")
            return String(l[..<(l.lastIndex { $0 != " " }.map { l.index(after: $0) } ?? l.startIndex)])
        }
        func option(_ l: String) -> (n: Int, label: String, selected: Bool)? {
            var t = l.trimmingCharacters(in: .whitespaces), sel = false
            if t.hasPrefix("❯") || t.hasPrefix(">") { sel = true; t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard let dot = t.firstIndex(of: "."), let n = Int(t[..<dot]), n > 0, n < 20,
                  t[t.index(after: dot)...].hasPrefix(" ") else { return nil }
            return (n, String(t[t.index(dot, offsetBy: 2)...]).trimmingCharacters(in: .whitespaces), sel)
        }
        func submit(_ l: String) -> (label: String, selected: Bool)? {
            let t = l.trimmingCharacters(in: .whitespaces), sel = t.hasPrefix("❯") || t.hasPrefix(">")
            let w = (sel ? String(t.dropFirst()) : t).trimmingCharacters(in: .whitespaces)
            return ["Submit", "Next"].contains(w) ? (w, sel) : nil
        }
        // The lowest option 1 that starts a run 1, 2, 3… with one ❯ among them.
        for first in lines.indices.reversed() {
            guard let o1 = option(lines[first]), o1.n == 1 else { continue }
            var choices: [Choice] = [], selected: String?, i = first, next = 1
            let indent = lines[first].prefix { $0 == " " }.count
            while i < lines.count {
                let l = lines[i]
                if let o = option(l), o.n == next {
                    choices.append(Choice(key: "\(o.n)", label: o.label)); if o.selected { selected = "\(o.n)" }; next += 1
                } else if choices.last?.label.hasPrefix("[") == true, let s = submit(l) {
                    // Checkboxes end with a row that has no number: "Submit", or "Next" when more questions follow.
                    // Without it the card had no way to send the answers (2026-12-01).
                    choices.append(Choice(key: Choice.submit, label: s.label)); if s.selected { selected = Choice.submit }
                } else if l.trimmingCharacters(in: .whitespaces).hasPrefix("─") || l.trimmingCharacters(in: .whitespaces).isEmpty {
                    // a rule between options, or the gap before the hints
                } else if l.prefix(while: { $0 == " " }).count > indent + 2, !choices.isEmpty {
                    let d = l.trimmingCharacters(in: .whitespaces), c = choices.removeLast()
                    choices.append(Choice(key: c.key, label: c.label, detail: c.detail.map { $0 + " " + d } ?? d))
                } else { break }
                i += 1
            }
            guard choices.count >= 2, selected != nil else { continue }
            // The question: lines above, up to a rule, the tabs row, the prompt, or two blank lines.
            var text: [String] = [], blanks = 0
            for j in stride(from: first - 1, through: max(0, first - 14), by: -1) {
                let l = lines[j].trimmingCharacters(in: .whitespaces)
                if ["─", "━", "←", "╭", "╰", "❯", "⏺", "⎿"].contains(where: { l.hasPrefix($0) }) { break }
                if l.isEmpty { blanks += 1; if blanks == 2, !text.isEmpty { break }; if !text.isEmpty { text.insert("", at: 0) }; continue }
                blanks = 0
                text.insert(l, at: 0)
            }
            let body = text.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            var n = TerminalNote(tag: nil, text: body, choices: choices)
            n.isQuestion = true; n.selected = selected
            if let tabs = lines[max(0, first - 14)..<first].last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("←") }) {
                let marks = tabs.filter { $0 == "☐" || $0 == "☒" }
                if marks.count > 1 { n.step = ((marks.firstIndex(of: "☐").map { marks.distance(from: marks.startIndex, to: $0) } ?? marks.count - 1) + 1, marks.count) }
            }
            return n
        }
        return nil
    }

    /// A "1: Learn more   0: Dismiss" row and the note above it.
    static func row(in rows: [String]) -> TerminalNote? {
        let start = max(0, rows.count - 24)
        guard var at = rows.indices.reversed().first(where: { $0 >= start && parse(rows, at: $0) != nil }), var found = parse(rows, at: at) else { return nil }
        // A row wrapped to a line per choice: the lines above that add a choice belong to it.
        while at > start, let above = parse(rows, at: at - 1), above.choices.count > found.choices.count { at -= 1; found = above }
        // The row after a dismissed note gets no card: Sidra clears it (see `dismissedRow`).
        guard found.lead != "Dismissed." else { return nil }
        let picks = found.choices
        // The text: lines above the choices, up to a rule, two blank lines, or 40 lines (an explanation after
        // Learn more runs to 160 words, which is some 30 rows on a phone).
        var lines: [String] = [], blanks = 0
        for i in stride(from: at - 1, through: max(0, at - 40), by: -1) {
            var l = rows[i].trimmingCharacters(in: .whitespaces)
            // Claude Code now draws a mark before the note ("✦ Heads up · …"): without it the first line reads as before.
            let bare = String(l.drop { !$0.isLetter && !$0.isNumber })
            let first = bare.hasPrefix("Heads up") || bare.hasPrefix("You should know")
            if first { l = bare }
            // A rule, Claude Code's own transcript marks, or its "✻ Baked for 2m" line end the note.
            else if ["─", "━", "╭", "╰", "⏺", "❯", "⎿", "✻", "✽", "✢", "✳", "✶", "●"].contains(where: { l.hasPrefix($0) }) { break }
            if l.isEmpty { blanks += 1; if blanks == 2, !lines.isEmpty { break }; continue }
            blanks = 0
            lines.insert(l, at: 0)
            if first { break }
        }
        var text = lines.joined(separator: " ")
        var tag: String?
        for t in ["Heads up", "You should know"] {
            if text.hasPrefix(t), let r = text.range(of: t + " · ") ?? text.range(of: t + " ") {
                tag = t; text = String(text[r.upperBound...]); break
            }
        }
        // A row with its own words and no Heads up above it: the words are the card's label.
        if tag == nil, let lead = found.lead { tag = lead.trimmingCharacters(in: CharacterSet(charactersIn: ".:… ")) }
        return TerminalNote(tag: tag, text: text.trimmingCharacters(in: .whitespaces), choices: picks)
    }

    /// The row Claude Code leaves after a note is dismissed: "✦ Dismissed.   1: That was helpful   …   0: Dismiss".
    /// It gets no card; after a Dismiss on Sidra's card, Sidra dismisses it too.
    public static func dismissedRow(in rows: [String]) -> Bool {
        let tail = Array(rows.suffix(24))
        return tail.indices.contains { parse(tail, at: $0)?.lead == "Dismissed." }
    }

    /// The choice row that starts at `at`. On a narrow screen the row wraps (2026-11-30: an iPhone has some 47
    /// columns and the row is 51, so "Dismiss" went to the next line and no card came up): the next one or two
    /// lines are read with it.
    static func parse(_ rows: [String], at: Int) -> (lead: String?, choices: [Choice])? {
        var row = rows[at]
        for more in 0...2 {
            if more > 0 {
                guard at + more < rows.count else { return nil }
                let next = rows[at + more].trimmingCharacters(in: .whitespaces)
                guard !next.isEmpty else { return nil }
                // A line that starts a choice ("0: Dismiss") is apart from the last one; another line goes on in it.
                let startsChoice = next.first?.isNumber == true && next.dropFirst().hasPrefix(": ")
                row = row.trimmingCharacters(in: .whitespaces) + (startsChoice ? "   " : " ") + next
            }
            if let found = parse(row) { return found }
        }
        return nil
    }

    /// "1: Learn more   2: Knew this already   0: Dismiss" → three choices; nil unless it has 0: Dismiss and two or more.
    static func choices(_ row: String) -> [Choice]? { parse(row).flatMap { $0.lead == nil ? $0.choices : nil } }

    /// The same, and a row may open with a few words of its own: "✦ Dismissed.   1: That was helpful   …   0: Dismiss",
    /// as Claude Code draws the rows that follow a note (after Dismiss, after Learn more). `lead` is those words.
    static func parse(_ row: String) -> (lead: String?, choices: [Choice])? {
        var parts = row.trimmingCharacters(in: .whitespaces).components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var lead: String?
        if let first = parts.first, !(first.first?.isNumber == true && first.dropFirst().hasPrefix(": ")) {
            let words = String(first.drop { !$0.isLetter && !$0.isNumber })
            // Words of the row itself, not prose that happens to hold a choice ("see 1: Learn more").
            guard !words.isEmpty, words.count <= 48, !words.contains(":") else { return nil }
            lead = words; parts.removeFirst()
        }
        var out: [Choice] = []
        for p in parts {
            guard p.count > 3, let d = p.first, d.isNumber, p.dropFirst().hasPrefix(": ") else { return nil }
            out.append(Choice(key: String(d), label: String(p.dropFirst(3))))
        }
        guard out.count >= 2, out.contains(where: { $0.key == "0" && $0.label == "Dismiss" }) else { return nil }
        return (lead, out)
    }
}
