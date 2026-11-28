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
