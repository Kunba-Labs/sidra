import XCTest
import SidraTerminal

/// On Apple Vision Pro a button that draws itself shows nothing under the eyes unless it asks for a hover effect.
/// Every such button goes through `plainButton()` or names its shape with `eyeTarget` (2026-12-02).
final class EyeTargetTests: XCTestCase {
    /// On the headset a pinch-drag over a terminal scrolls; a pointer's drag on iPad still selects.
    func testAPinchDragScrollsTheTerminalOnTheHeadset() {
        XCTAssertTrue(GhosttyTerminalView.dragScrolls(direct: true, headset: false), "a finger scrolls")
        XCTAssertFalse(GhosttyTerminalView.dragScrolls(direct: false, headset: false), "a trackpad drag on iPad selects")
        XCTAssertTrue(GhosttyTerminalView.dragScrolls(direct: false, headset: true), "a look and a pinch selected text when it should scroll")
        XCTAssertTrue(GhosttyTerminalView.dragScrolls(direct: true, headset: true))
        XCTAssertGreaterThan(GhosttyTerminalView.dragGain(headset: true), GhosttyTerminalView.dragGain(headset: false))
        XCTAssertEqual(GhosttyTerminalView.dragGain(headset: false), 1, "nothing changes off the headset")
    }

    func testNoPlainButtonWithoutAnEyeTarget() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var bare: [String] = [], seen = 0
        for dir in ["Sidra", "Packages"] {
            guard let files = FileManager.default.enumerator(at: repo.appendingPathComponent(dir), includingPropertiesForKeys: nil) else { continue }
            for case let f as URL in files where f.pathExtension == "swift" && !f.path.contains("/.build/") {
                let text = try String(contentsOf: f, encoding: .utf8)
                seen += 1
                for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where line.contains(".buttonStyle(.plain)") && !line.contains(".eyeTarget(") && !line.contains("func plainButton") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    // plainButton()'s own two lines are the only plain style without a shape.
                    if f.lastPathComponent == "Components.swift", line.contains("hoverEffect(.highlight)") || line.trimmingCharacters(in: .whitespaces) == "buttonStyle(.plain)" { continue }
                    bare.append("\(f.lastPathComponent):\(i + 1)")
                }
            }
        }
        XCTAssertGreaterThan(seen, 50, "the sources were not found")
        XCTAssertEqual(bare, [], "use .plainButton(), or .buttonStyle(.plain) with .eyeTarget(shape) on the same line")
    }
}
