import XCTest
import SidraSSH
import SidraWorkspace
@testable import Sidra

final class RexTests: XCTestCase {
    /// What `RexAdapter.snapshotCommand` prints (Rex 1.0.1), trimmed: two sessions, an agent in the first.
    static let snapshot = #"""
    V rex 1.0.1
    F session:02
    S {"revision":3,"session_id":"session:01","label":"shipyard","active_window_id":"window:1a","windows":[{"window_id":"window:1a","label":"Window 1a","focused_block_id":"block:a2","layers":[{"layer_id":"layer:1","kind":"tiled","blocks":[{"block_id":"block:a1","label":"shell","creator_name":"com.superlogical.terminal"},{"block_id":"block:a2","label":"build","creator_name":"com.superlogical.terminal"},{"block_id":"block:a3","label":"tunnel","creator_name":"com.superlogical.tunnel"}]}]}]}
    B block:a1 pwd {"pwd":"file://host.local/home/dev/shipyard","owner":{"pid":10,"name":"zsh"}}
    B block:a1 title {"title":"Fix the dock","owner":{"pid":11,"name":"claude"}}
    B block:a1 program_status {"records":[{"state":"blocked","kind":"question","owner":{"pid":11,"name":"claude"}}]}
    B block:a1 process {"last_exit":null,"foreground":{"pid":11,"name":"claude","cwd":"/home/dev/shipyard"}}
    B block:a2 process {"last_exit":null,"foreground":{"pid":12,"name":"zsh","cwd":"/home/dev/shipyard/build"}}
    B block:a2 program_status {"records":[]}
    S {"revision":1,"session_id":"session:02","label":"plotter","active_window_id":"window:2a","windows":[{"window_id":"window:2a","focused_block_id":"block:b1","layers":[{"blocks":[{"block_id":"block:b1","label":"shell","creator_name":"com.superlogical.terminal"}]}]}]}
    B block:b1 pwd {"pwd":"file://host.local/home/dev/plotter","owner":null}
    """#

    func testASnapshotBecomesSpacesTabsAndAgents() throws {
        let s = try RexAdapter().parseSnapshot(Data(Self.snapshot.utf8))
        XCTAssertEqual(s.version, "1.0.1")
        XCTAssertEqual(s.workspaces.map(\.label), ["shipyard", "plotter"])
        XCTAssertEqual(s.workspaces.map(\.tab_count), [2, 1], "a block that is not a terminal is no tab")
        XCTAssertEqual(s.focused_workspace_id, "session:02", "the session Sidra put in front, from its own file")
        XCTAssertEqual(s.focused_pane_id, "block:b1")
        XCTAssertEqual(s.tabs?.map(\.label), [nil, "build", nil], "\"shell\" is Rex's name for every new block: no label")
        XCTAssertEqual(s.agents.map(\.agent), ["claude"])
        XCTAssertEqual(s.agents.first?.agent_status, .blocked)
        XCTAssertEqual(s.workspaces.first?.agent_status, .blocked)
        XCTAssertEqual(s.folder(of: "session:01"), "/home/dev/shipyard")
        XCTAssertEqual(s.panes.last?.cwd, "/home/dev/plotter", "no process read: the folder the shell reported")
        XCTAssertEqual(s.shownPane(of: "session:01")?.terminal_id, "block:a2", "the block a Vision Pro window streams")
    }

    func testNoFocusFileShowsTheFirstSessionAndErrorsHaveWords() throws {
        let s = try RexSnapshot.parse(Self.snapshot.replacingOccurrences(of: "F session:02", with: "F "))
        XCTAssertEqual(s.focused_workspace_id, "session:01")
        XCTAssertEqual(s.focused_pane_id, "block:a2")
        XCTAssertThrowsError(try RexSnapshot.parse("NOREX\n")) { XCTAssertEqual(($0 as? HerdrError)?.errorDescription, "Rex is not installed on this machine.") }
        XCTAssertThrowsError(try RexSnapshot.parse("V rex 1.0.1\nE Error: server did not start \n")) { XCTAssertEqual(($0 as? HerdrError)?.message, "Error: server did not start") }
    }

    @MainActor func testCommandsQuoteTheirArgumentsAndBothAdaptersAnswer() {
        let rex = RexAdapter(), herdr = HerdrAdapter()
        XCTAssertTrue(rex.runInPaneCommand(session: nil, pane: "block:a1", command: "echo 'it's'").hasSuffix(#"rex send -b 'block:a1' 'echo '\''it'\''s'\''' && rex send-key -b 'block:a1' enter"#))
        XCTAssertTrue(rex.moveSpaceCommand(session: nil, space: "session:01", index: 0)!.hasSuffix(#"rex session move 'session:01' --index 1 && echo '{"result":{}}'"#), "Rex counts from 1, and answers as herdr does")
        XCTAssertTrue(rex.closeCommand(session: nil, space: true, id: "session:01").hasSuffix("rex kill 'session:01'"))
        XCTAssertTrue(rex.keysCommand(session: nil, pane: "block:a1", keys: [.down, .text("2"), .enter]).hasSuffix("rex send-key -b 'block:a1' down && rex send -b 'block:a1' '2' && rex send-key -b 'block:a1' enter"))
        XCTAssertTrue(rex.streams); XCTAssertFalse(rex.movesPanes)
        // herdr's commands are what they were before the adapter grew.
        XCTAssertEqual(herdr.keysCommand(session: nil, pane: "w1:p1", keys: [.up, .text("y")]), "herdr agent send-keys 'w1:p1' up && herdr pane send-text 'w1:p1' 'y'")
        XCTAssertEqual(herdr.keysCommand(session: nil, pane: "w1:p1", keys: [.escape]), "herdr agent send-keys 'w1:p1' esc")
        XCTAssertEqual(herdr.readCommand(session: "ops", pane: "w1:p1", visible: true), "herdr --session 'ops' agent read 'w1:p1' --source visible --format text")
        XCTAssertFalse(herdr.streams); XCTAssertTrue(herdr.movesPanes)
        let host = UUID()
        XCTAssertEqual(PaneKind.rex(target: .ssh(hostID: host)).multiplexer?.adapter.name, "Rex")
        XCTAssertEqual(PaneKind.herdr(target: .ssh(hostID: host), session: nil).multiplexer?.adapter.name, "herdr")
        XCTAssertNotEqual(MuxMonitor(adapter: rex, target: .ssh(hostID: host), session: nil).key, MuxMonitor(target: .ssh(hostID: host), session: nil).key, "one machine, two multiplexers: two monitors")
    }

    func testWebSocketFramesComeBackWhole() {
        var f = WSFrames()
        // A client's frame is masked; the reader takes masked and plain alike.
        let long = Data((0..<70_000).map { UInt8($0 % 251) })
        var bytes = WSFrames.frame(Data("hello".utf8), opcode: 1) + WSFrames.frame(long, opcode: 2)
        bytes += Data([0x01, 0x02]) + Data("ab".utf8) + Data([0x89, 0x01, 0x07]) + Data([0x80, 0x01]) + Data("c".utf8)   // "ab" + a ping between the parts + "c"
        bytes += Data([0x88, 0x02, 0x0f, 0xa0])   // close 4000
        var got: [WSFrames.Message] = [], replies: [Data] = []
        for chunk in stride(from: 0, to: bytes.count, by: 4093) {   // cut anywhere
            let r = f.feed(bytes.subdata(in: chunk..<min(chunk + 4093, bytes.count)))
            got += r.messages; replies += r.replies
        }
        XCTAssertEqual(got, [.init(text: true, data: Data("hello".utf8)), .init(text: false, data: long), .init(text: true, data: Data("abc".utf8))])
        XCTAssertEqual(f.closed, 4000)
        XCTAssertEqual(replies.count, 1, "a ping gets one pong")
        var back = WSFrames()
        XCTAssertEqual(back.feed(replies[0]).messages, [], "a pong is no message")
        XCTAssertEqual(replies[0].first, 0x8a)
    }

    func testTheStreamFilterDropsTheSnapshotAndTakesRexsMessagesOut() {
        var f = RexStreamFilter(nonce: 77)
        let stream = Data("GHOSTSNP".utf8) + Data([0, 1, 0x1b, 2]) + Data("\u{1b}_rex1;77;{\"type\":\"resize\",\"cols\":100,\"rows\":30}\u{1b}\\".utf8)
            + Data("one\u{1b}_rex1;5;{\"type\":\"child_exited\"}\u{1b}\\two".utf8)   // another nonce: a program printed it
            + Data("\u{1b}_rex1;77;{\"type\":\"child_exited\",\"exit_code\":3}\u{1b}\\three".utf8)
        var out = Data(), events: [[String: Any]] = []
        for b in stream { let r = f.feed(Data([b])); out += r.bytes; events += r.events }   // byte by byte: every cut there is
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "one\u{1b}_rex1;5;{\"type\":\"child_exited\"}\u{1b}\\twothree")
        XCTAssertEqual(events.map { $0["type"] as? String }, ["resize", "child_exited"])
        XCTAssertEqual(events.last?["exit_code"] as? Int, 3)
    }

    /// Against a real Rex on the Mac that runs the simulator: its session named "sidra-test". Skipped without one.
    func testLiveATypedLineComesBackOverTheStream() async throws {
        // The simulator's home is inside the Mac user's: /Users/<name>/Library/Developer/…
        let home = NSHomeDirectory().split(separator: "/").prefix(2).joined(separator: "/")
        let socket = "/" + home + "/Library/Application Support/rex/server.sock"
        guard FileManager.default.fileExists(atPath: socket) else { throw XCTSkip("no Rex server on this machine") }
        var control = try await RexControl(try UnixPipe(socket))
        let sessions = try await control.call("session.list", [:])["sessions"] as? [[String: Any]] ?? []
        guard let session = sessions.first(where: { $0["label"] as? String == "sidra-test" })?["session_id"] as? String else { throw XCTSkip("no Rex session named sidra-test") }
        let view = try await control.call("session.attach", ["session_id": session])["view"] as? [String: Any] ?? [:]
        let block = try XCTUnwrap(((view["windows"] as? [[String: Any]])?.first)?["focused_block_id"] as? String)
        control.channel.close()

        let stream = try await RexPaneStream.open(session: session, block: block) { try UnixPipe(socket) }
        stream.resize(cols: 90, rows: 28)
        stream.write(Data("echo sidra-$((40+2))\n".utf8))
        let seen = Task { () -> String in
            var text = ""
            for await chunk in stream.output { text += String(decoding: chunk, as: UTF8.self); if text.contains("sidra-42") { break } }
            return text
        }
        let timeout = Task { try await Task.sleep(for: .seconds(10)); stream.close() }
        let text = await seen.value
        timeout.cancel()
        XCTAssertTrue(text.hasPrefix("\u{1b}c"), "the screen is painted first, on a reset terminal")
        XCTAssertFalse(text.contains("GHOSTSNP"), "Ghostty's snapshot does not reach the terminal")
        XCTAssertFalse(text.contains("_rex1;"), "nor do Rex's own messages")
        XCTAssertTrue(text.contains("sidra-42"), "the shell ran what was typed")
        stream.close()
        var code: Int?? = nil
        for await c in stream.exit { code = c }
        XCTAssertEqual(code, .some(0), "closed from this side: no connection lost")
    }

    /// The whole SSH path, as the app runs it: a key login, the snapshot script on the command channel, then a block's
    /// stream over two exec channels. SIDRA_REX_SSH=user@host:port|<authorized_keys file of that server>. The key is
    /// made here, lives in this app's Keychain for the test only, and is deleted after; the file is emptied.
    func testLiveRexOverSSHWithAKeyMadeForTheTest() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SIDRA_REX_SSH"] else { throw XCTSkip("SIDRA_REX_SSH is not set") }
        let parts = raw.components(separatedBy: "|"), at = parts[0].components(separatedBy: "@"), addr = at[1].components(separatedBy: ":")
        let key = try SSHKeyManager.generate(name: "rex-live-test")
        let authorized = URL(fileURLWithPath: parts[1])
        // The file may hold keys already: the test adds its own after them and puts the file back as it was.
        let before = try? Data(contentsOf: authorized)
        try ((before ?? Data()) + Data((key.publicKey + "\n").utf8)).write(to: authorized)
        let profile = SSHHostProfile(alias: "rex-test", host: addr[0], port: Int(addr[1]) ?? 22, user: at[0], auth: .key, startupCommand: "", trustOnFirstUse: true, keyID: key.id)
        let c = SSHConnection(profile: profile)
        defer { SSHKeyManager.delete(key.id); if let before { try? before.write(to: authorized) } else { try? FileManager.default.removeItem(at: authorized) } }
        try await c.connect()

        let snap = try await c.run(RexAdapter().snapshotCommand(session: nil))
        let s = try RexSnapshot.parse(snap.stdoutText)
        let space = try XCTUnwrap(s.workspaces.first { $0.label == "sidra-test" }, "the snapshot script ran over SSH and listed the test session")
        let block = try XCTUnwrap(s.shownPane(of: space.id)?.terminal_id)

        let stream = try await RexPaneStream.open(c, session: space.id, block: block)
        stream.resize(cols: 90, rows: 28)
        stream.write(Data("echo ssh-$((50+5))\n".utf8))
        let seen = Task { () -> String in
            var text = ""
            for await chunk in stream.output { text += String(decoding: chunk, as: UTF8.self); if text.contains("ssh-55") { break } }
            return text
        }
        let timeout = Task { try await Task.sleep(for: .seconds(15)); stream.close() }
        let text = await seen.value
        timeout.cancel()
        XCTAssertTrue(text.contains("ssh-55"), "typed over the control channel, read back over the data channel")
        XCTAssertFalse(text.contains("GHOSTSNP"))
        // The adapter's actions on the same connection: rename the block, and the next snapshot has the name.
        let renamed = try await c.run(RexAdapter().renameCommand(session: nil, space: false, id: block, label: "probe"))
        XCTAssertEqual(renamed.exitCode, 0, renamed.stderrText)
        let again = try RexSnapshot.parse(try await c.run(RexAdapter().snapshotCommand(session: nil)).stdoutText)
        XCTAssertEqual(again.tabs?.first { $0.tab_id == block }?.label, "probe")
        stream.close()
        await c.disconnect()
        // The key is gone from the Keychain.
        SSHKeyManager.delete(key.id)
        XCTAssertThrowsError(try SSHKeyManager.privateKey(id: key.id))
    }
}

/// A Unix socket as the pipe Rex's stream runs over, where the app has an SSH channel.
private final class UnixPipe: PaneSession, @unchecked Sendable {
    let output: AsyncStream<Data>
    let exit: AsyncStream<Int?>
    var endReason: String? { nil }
    private let fd: Int32

    init(_ path: String) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8.prefix($0.count - 1))) }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { Darwin.close(fd); throw POSIXError(.ECONNREFUSED) }
        var c: AsyncStream<Data>.Continuation!
        output = AsyncStream { c = $0 }
        exit = AsyncStream { $0.finish() }
        let out = c!
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true { let n = read(fd, &buf, buf.count); if n <= 0 { break }; out.yield(Data(buf[0..<n])) }
            out.finish()
        }
    }
    func write(_ data: Data) { data.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress, $0.count) } }
    func resize(cols: Int, rows: Int) {}
    func close() { shutdown(fd, SHUT_RDWR) }
}
