import XCTest
@testable import SidraTerminal

final class TerminalNoteTests: XCTestCase {
    func testHeadsUpNote() throws {
        let rows = ["⏺ Done. Tests pass.", "", "  Heads up · The backend now returns at most 500 pitches per list,", "  and the app doesn't page yet.", "",
                    "  1: Learn more   2: Knew this already   0: Dismiss", "", "──────────", "❯ "]
        let n = try XCTUnwrap(TerminalNote.find(in: rows))
        XCTAssertEqual(n.tag, "Heads up")
        XCTAssertEqual(n.text, "The backend now returns at most 500 pitches per list, and the app doesn't page yet.")
        XCTAssertEqual(n.choices.map(\.key), ["1", "2", "0"])
        XCTAssertEqual(n.choices[1].label, "Knew this already")
    }

    /// As Claude Code drew it on 2026-11-29: a mark before "Heads up", the answer and the "Baked" line above it.
    func testMarkedNoteStopsAtItsFirstLine() throws {
        let rows = ["  saved that as a standing rule.", "", "✻ Baked for 1m 59s · done 11:15 AM [-]", "",
                    "✦ Heads up · Your \"stop TestFlight\" instruction only reaches this session.", "  Another session may keep uploading.", "",
                    "  1: Learn more   2: Knew this already   0: Dismiss", "", "──────────", "❯ "]
        let n = try XCTUnwrap(TerminalNote.find(in: rows))
        XCTAssertEqual(n.tag, "Heads up")
        XCTAssertEqual(n.text, "Your \"stop TestFlight\" instruction only reaches this session. Another session may keep uploading.")
        // No mark on the note: the "Baked" line still ends it.
        XCTAssertEqual(TerminalNote.find(in: ["answer text", "✻ Baked for 2m", "A note.", "1: Bad   0: Dismiss"])?.text, "A note.")
    }

    func testDismissedRow() {
        let row = "✦ Dismissed.   1: That was helpful   2: Not relevant   3: Couldn’t understand   4: Turn off suggestions   0: Dismiss"
        XCTAssertTrue(TerminalNote.dismissedRow(in: ["x", row, "", "❯ "]))
        XCTAssertNil(TerminalNote.find(in: ["x", row, "", "❯ "]))   // no card for it
        XCTAssertFalse(TerminalNote.dismissedRow(in: ["  1: Learn more   2: Knew this already   0: Dismiss"]))
        XCTAssertFalse(TerminalNote.dismissedRow(in: ["Explained.   1: a thing   0: Dismiss"]))
    }

    /// A row with words of its own, other than "Dismissed.", gets a card with the text above it (after Learn more).
    func testRowWithItsOwnWords() throws {
        let n = try XCTUnwrap(TerminalNote.find(in: ["⏺ Done.", "", "  The list stops at 500 because the query has a limit.", "  Paging is not built yet.", "",
                                                      "✦ Was this clear?   1: In simpler words   2: In more detail   0: Dismiss", "", "❯ "]))
        XCTAssertEqual(n.tag, "Was this clear?")
        XCTAssertEqual(n.text, "The list stops at 500 because the query has a limit. Paging is not built yet.")
        XCTAssertEqual(n.choices.map(\.key), ["1", "2", "0"])
    }

    func testOtherRowsAreNotNotes() {
        XCTAssertNil(TerminalNote.find(in: ["1: Yes  2: No"]))                         // no Dismiss
        XCTAssertNil(TerminalNote.find(in: ["see 1: Learn more  0: Dismiss above"]))   // prose, not a row
        XCTAssertNil(TerminalNote.find(in: ["  1: Learn more   0: Dismiss"] + Array(repeating: "x", count: 30)))   // scrolled away
        XCTAssertEqual(TerminalNote.find(in: ["How is Claude doing this session? (optional)", "1: Bad    2: Fine   3: Good   0: Dismiss"])?.choices.count, 4)
    }

    /// Claude Code's AskUserQuestion, as it drew it on 2026-11-28 (captured from a real session).
    func testClaudeQuestion() throws {
        let rows = ["❯ Use the AskUserQuestion tool to ask me", "  one question.", "────────────────────", "←  ☐ Color  ☐ Size  ✔ Submit  →", "",
                    "Which color should the button be?", "",
                    "❯ 1. Blue", "     Calm and familiar; the standard choice for", "     a primary action.",
                    "  2. Green", "     Signals success.", "  3. Type something.", "────────────────────", "  4. Chat about this", "",
                    "Enter to select · Tab/Arrow keys to navigate ·", "Esc to cancel", "──────── Q-test ─"]
        let q = try XCTUnwrap(TerminalNote.find(in: rows))
        XCTAssertTrue(q.isQuestion)
        XCTAssertEqual(q.text, "Which color should the button be?")
        XCTAssertEqual(q.choices.map(\.label), ["Blue", "Green", "Type something.", "Chat about this"])
        XCTAssertEqual(q.choices[0].detail, "Calm and familiar; the standard choice for a primary action.")
        XCTAssertEqual(q.selected, "1")
        XCTAssertTrue(q.choices[2].types)
        XCTAssertFalse(q.choices[1].types)
        XCTAssertEqual(q.step?.index, 1); XCTAssertEqual(q.step?.total, 2)
        var later = rows; later[3] = "←  ☒ Alp…  ☒ Beta  ☐ Gamma  ☐ Del…  ✔ Submit  →"
        XCTAssertEqual(TerminalNote.find(in: later)?.step?.index, 3); XCTAssertEqual(TerminalNote.find(in: later)?.step?.total, 4)
    }

    /// A question with several answers, as Claude Code 2.1 drew it on 2026-12-01 at 47 columns: checkboxes, then
    /// a "Submit" row without a number.
    func testCheckboxQuestionHasSubmit() throws {
        var rows = ["────────────────────", "←  ☐ Shelf  ✔ Submit  →", "", "│ Which of these boxes should go onto", "│ the shelf?", "",
                    "❯ 1. [ ] Alpha"] + Array(repeating: "         A line of the description.", count: 12)
            + ["  2. [✔] Beta"] + Array(repeating: "         A line of the description.", count: 12)
            + ["  3. [ ] Gamma"] + Array(repeating: "         A line of the description.", count: 12)
            + ["  4. [ ] Type something", "     Submit", "────────────────────", "  5. Chat about this", "",
               "Enter to select · ↑/↓ to navigate · Esc to", "cancel"]
        let q = try XCTUnwrap(TerminalNote.find(in: rows))
        XCTAssertEqual(q.text, "Which of these boxes should go onto\nthe shelf?")   // 50 rows above the bottom, not cut
        XCTAssertEqual(q.choices.map(\.key), ["1", "2", "3", "4", TerminalNote.Choice.submit, "5"])
        XCTAssertEqual(q.choices[4].label, "Submit"); XCTAssertNil(q.choices[3].detail)
        XCTAssertTrue(q.choices[1].toggles); XCTAssertFalse(q.choices[3].toggles); XCTAssertFalse(q.choices[4].toggles)
        XCTAssertEqual(q.keys(toPick: TerminalNote.Choice.submit), [.down, .down, .down, .down, .enter])
        XCTAssertEqual(q.keys(toPick: "5"), [.down, .down, .down, .down, .down])
        // The ❯ on the row itself, and "Next" when more questions follow.
        rows[rows.count - 6] = "❯    Next"; rows[6] = "  1. [ ] Alpha"
        let n = try XCTUnwrap(TerminalNote.find(in: rows))
        XCTAssertEqual(n.selected, TerminalNote.Choice.submit); XCTAssertEqual(n.choices[4].label, "Next")
        XCTAssertEqual(n.keys(toPick: "2"), [.up, .up, .up, .enter])
        // A one-answer question keeps its descriptions: "Next" under a plain option is its description.
        let plain = try XCTUnwrap(TerminalNote.find(in: ["Which?", "❯ 1. Red", "     Next", "  2. Blue"]))
        XCTAssertEqual(plain.choices.count, 2); XCTAssertEqual(plain.choices[0].detail, "Next")
    }

    func testPermissionPromptAndReview() throws {
        let perm = ["⏺ Bash(rm -rf build)", "", " Bash command", "   rm -rf build", " Do you want to proceed?",
                    " ❯ 1. Yes", "   2. Yes, and don't ask again for rm commands", "   3. No, and tell Claude what to do differently (esc)"]
        let p = try XCTUnwrap(TerminalNote.find(in: perm))
        XCTAssertEqual(p.choices.count, 3)
        XCTAssertTrue(p.text.hasSuffix("Do you want to proceed?"))
        XCTAssertTrue(p.choices[2].types)
        let review = ["Review your answers", "", " ● Which color?", "   → Green", "", "❯ 1. Submit answers", "  2. Cancel"]
        XCTAssertEqual(try XCTUnwrap(TerminalNote.find(in: review)).choices.map(\.label), ["Submit answers", "Cancel"])
        // A numbered list in Claude's prose has no ❯: not a question.
        XCTAssertNil(TerminalNote.find(in: ["⏺ Steps:", "  1. Build", "  2. Test"]))
    }

    /// Tried on a real Claude Code pane through herdr (2026-11-29): eight of these moved its view up, and nothing
    /// was typed into its prompt.
    func testAWheelNotchForTheProgram() {
        XCTAssertEqual(String(decoding: GhosttyTerminalView.wheel(up: true, col: 20, row: 10), as: UTF8.self), "\u{1b}[<64;20;10M")
        XCTAssertEqual(String(decoding: GhosttyTerminalView.wheel(up: false, col: 0, row: -3), as: UTF8.self), "\u{1b}[<65;1;1M", "never a cell before the first")
    }

    // MARK: Picking an option after you typed (screens copied from Claude Code 2.1, 2026-11-29)

    private let asked = """
     ☐ Color

    Which color do you want?

    ❯ 1. Red
         Choose red.
      2. Green
         Choose green.
      3. Blue
         Choose blue.
      4. Type something.
    ──────────────────────────────────────────────
      5. Chat about this

    Enter to select · ↑/↓ to navigate · Esc to cancel
    """
    private func note(_ screen: String) -> TerminalNote? { TerminalNote.find(in: screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)) }

    func testAnOptionIsPickedWithTheArrowsAndEnter() throws {
        let fresh = try XCTUnwrap(note(asked))
        XCTAssertEqual(fresh.selected, "1")
        XCTAssertEqual(fresh.keys(toPick: "1"), [.enter])
        XCTAssertEqual(fresh.keys(toPick: "3"), [.down, .down, .enter])
        XCTAssertEqual(fresh.keys(toPick: "4"), [.down, .down, .down], "the option you type into gets the ❯, no Enter")
        // You picked "Type something" and typed "hello": the ❯ is on 4, and its words are yours now.
        let typed = try XCTUnwrap(note(asked.replacingOccurrences(of: "❯ 1. Red", with: "  1. Red").replacingOccurrences(of: "  4. Type something.", with: "❯ 4. hello")))
        XCTAssertEqual(typed.selected, "4")
        XCTAssertEqual(typed.keys(toPick: "2"), [.up, .up, .enter], "a digit here became part of the text: hello2")
        XCTAssertEqual(typed.keys(toPick: "1"), [.up, .up, .up, .enter])
        XCTAssertEqual(typed.keys(toPick: "4"), [.enter], "a tap on your own text sends it")
        XCTAssertTrue(typed.sameQuestion(fresh), "typing does not make it a new question: a closed card stays closed")
        XCTAssertNotEqual(typed, fresh)
        // Another question, a note's choice row, and a menu without a ❯.
        XCTAssertFalse(try XCTUnwrap(note(asked.replacingOccurrences(of: "Which color do you want?", with: "Which size do you want?"))).sameQuestion(fresh))
        let row = try XCTUnwrap(TerminalNote.find(in: ["Heads up · The parser drops long lines.", "", "  1: Learn more   2: Knew this already   0: Dismiss"]))
        XCTAssertEqual(row.keys(toPick: "0"), [.text("0")], "a note's row takes its digit, as before")
        XCTAssertNil(note(asked.replacingOccurrences(of: "❯ 1. Red", with: "  1. Red")), "a list without a ❯ is not a menu")
    }

    /// At an iPhone's width the choice row wraps; the card still comes up.
    func testAChoiceRowThatWrapsOnANarrowScreen() throws {
        let note = ["✦ Heads up · The parser drops long", "  lines.", ""]
        for wrapped in [["  1: Learn more   2: Knew this already   0:", "  Dismiss"],
                        ["  1: Learn more   2: Knew this", "  already   0: Dismiss"],
                        ["  1: Learn more   2: Knew this already", "  0: Dismiss"],
                        ["  1: Learn more", "  2: Knew this already", "  0: Dismiss"]] {
            let n = try XCTUnwrap(TerminalNote.find(in: note + wrapped + ["", "❯ "]), "\(wrapped)")
            XCTAssertEqual(n.tag, "Heads up")
            XCTAssertEqual(n.text, "The parser drops long lines.")
            XCTAssertEqual(n.choices.map(\.label), ["Learn more", "Knew this already", "Dismiss"])
        }
        XCTAssertTrue(TerminalNote.dismissedRow(in: ["✦ Dismissed.   1: That was helpful   2: Not", "  helpful   0: Dismiss"]))
        XCTAssertNil(TerminalNote.find(in: ["  1: Learn more   2: Knew this already", "", "  0: Dismiss"]), "a blank line ends the row")
    }
}
