import SwiftUI
import SidraDesign

/// The card over the bottom of a terminal for a `TerminalNote`: its text, and one large button per choice.
/// A question gets the voice assistant's look: a numbered row per option with its description.
struct TerminalNoteCard: View {
    let note: TerminalNote
    let pick: (TerminalNote.Choice) -> Void
    /// Closes the card and types nothing: the way out when Claude Code does not take the digit, and the way to
    /// read the terminal under a question.
    var close: () -> Void = {}
    @State private var copied = false

    var body: some View {
        // All of it when it fits; else it scrolls inside the room the terminal gives it.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollIndicators(.hidden)
        }
        .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SidraColor.gold.opacity(0.5)))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }

    @ViewBuilder private var content: some View {
        if note.isQuestion { question } else { row }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Claude asks", systemImage: "questionmark.bubble").font(SidraFont.ui(12, weight: .bold)).foregroundStyle(SidraColor.gold)
                Spacer()
                // Several questions: which one, of how many (2026-11-29).
                if let s = note.step {
                    HStack(spacing: 4) {
                        ForEach(1...s.total, id: \.self) { i in
                            Capsule().fill(i < s.index ? SidraColor.gold : i == s.index ? SidraColor.text : SidraColor.dim.opacity(0.5)).frame(width: i == s.index ? 14 : 6, height: 6)
                        }
                    }
                    Text("\(s.index) of \(s.total)").font(SidraFont.ui(12, weight: .semibold)).foregroundStyle(SidraColor.muted).monospacedDigit()
                }
                // The card covers the agent's text before the question, most of all on a phone (2026-12-21): this
                // hides the card so that text can be read. The Options pill brings the card back.
                Button(action: close) {
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(SidraColor.muted).frame(width: 44, height: 30).contentShape(Rectangle())
                }
                .plainButton().accessibilityLabel("Hide the question").accessibilityHint("Options shows it again").accessibilityIdentifier("terminal-question-hide")
            }
            if !note.text.isEmpty {
                Text(note.text).font(SidraFont.ui(15, weight: .semibold)).foregroundStyle(SidraColor.text).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(note.choices, id: \.key) { c in
                Button { pick(c) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text(c.key).font(SidraFont.ui(12.5, weight: .bold)).foregroundStyle(SidraColor.muted)
                            .frame(width: 26, height: 26).background(SidraColor.tabActive, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.label).font(SidraFont.ui(15, weight: .semibold)).foregroundStyle(SidraColor.text).multilineTextAlignment(.leading)
                            if let d = c.detail { Text(d).font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).multilineTextAlignment(.leading) }
                        }
                        Spacer(minLength: 0)
                        if c.types { Image(systemName: "keyboard").font(.system(size: 13)).foregroundStyle(SidraColor.dim).padding(.top, 4) }
                    }
                    .padding(12).frame(minHeight: 48)
                    .background(SidraColor.pane, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .gradientBorder(radius: 12, active: c.key == note.selected)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .plainButton()
                .accessibilityIdentifier("terminal-question-\(c.key)")
            }
        }
        .padding(14)
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let tag = note.tag {
                    Label(tag, systemImage: "lightbulb").font(SidraFont.ui(12, weight: .bold)).foregroundStyle(SidraColor.gold)
                }
                Spacer()
                // Copy the note's text (2026-11-29), left of Close.
                if !note.text.isEmpty {
                    Button {
                        Platform.pasteString = note.text; copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12, weight: .bold))
                            .foregroundStyle(copied ? SidraColor.jade : SidraColor.muted).frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .plainButton().accessibilityLabel(copied ? "Copied" : "Copy the note").accessibilityIdentifier("terminal-note-copy")
                }
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(SidraColor.muted).frame(width: 30, height: 30).contentShape(Rectangle()) }
                    .plainButton().accessibilityLabel("Close the card").accessibilityIdentifier("terminal-note-close")
            }
            if !note.text.isEmpty {
                ScrollView { Text(note.text).font(SidraFont.ui(14)).foregroundStyle(SidraColor.text).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
            }
            // Side by side when they fit, else stacked.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .padding(14)
    }

    @ViewBuilder private var buttons: some View {
        ForEach(note.choices, id: \.key) { c in
            Button(c.label) { pick(c) }
                .buttonStyle(SidraButtonStyle(c.key == "1" ? .primary : .secondary))   // the first choice leads
                .frame(minHeight: 44)
                .accessibilityIdentifier("terminal-note-\(c.key)")
        }
    }
}
