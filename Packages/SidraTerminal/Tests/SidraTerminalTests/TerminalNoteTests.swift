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
}
