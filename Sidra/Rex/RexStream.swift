import Foundation
import SidraSSH
import SidraTerminal

/// WebSocket frames (RFC 6455), the client's side, over any pipe of bytes. No extensions: Rex works without them.
struct WSFrames {
    struct Message: Equatable { var text: Bool; var data: Data }
    private var buffer = Data()
    private var parts: (text: Bool, data: Data)?
    /// The server closed: its status code (1005 when it gave none).
    private(set) var closed: Int?

    /// One frame from the client: masked, as the RFC wants of a client. 1 text, 2 binary, 8 close, 10 pong.
    static func frame(_ payload: Data, opcode: UInt8) -> Data {
        var out = Data([0x80 | opcode])
        let n = payload.count
        if n < 126 { out.append(0x80 | UInt8(n)) }
        else if n < 65536 { out.append(0x80 | 126); out.append(contentsOf: [UInt8(n >> 8), UInt8(n & 0xff)]) }
        else { out.append(0x80 | 127); out.append(contentsOf: (0..<8).reversed().map { UInt8((UInt64(n) >> (8 * UInt64($0))) & 0xff) }) }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        out.append(contentsOf: mask)
        out.append(contentsOf: payload.enumerated().map { $1 ^ mask[$0 % 4] })
        return out
    }

    /// Takes bytes from the server. Gives the whole messages in them, and the frames to send back (a pong for a ping).
    mutating func feed(_ data: Data) -> (messages: [Message], replies: [Data]) {
        buffer.append(data)
        var messages: [Message] = [], replies: [Data] = []
        while closed == nil {
            let b = [UInt8](buffer.prefix(14))
            guard b.count >= 2 else { break }
            var n = Int(b[1] & 0x7f), head = 2
            if n == 126 { guard b.count >= 4 else { break }; n = Int(b[2]) << 8 | Int(b[3]); head = 4 }
            else if n == 127 { guard b.count >= 10 else { break }; n = b[2..<10].reduce(0) { $0 << 8 | Int($1) }; head = 10 }
            let masked = b[1] & 0x80 != 0   // a server does not mask; read it right all the same
            if masked { head += 4 }
            guard buffer.count >= head + n else { break }
            var payload = Data(buffer.dropFirst(head).prefix(n))
            if masked { let m = [UInt8](b[(head - 4)..<head]); payload = Data(payload.enumerated().map { $1 ^ m[$0 % 4] }) }
            buffer = Data(buffer.dropFirst(head + n))
            let fin = b[0] & 0x80 != 0
            switch b[0] & 0x0f {
            case 0: parts?.data.append(payload)
            case 1: parts = (true, payload)
            case 2: parts = (false, payload)
            case 8: closed = payload.count >= 2 ? Int(payload[payload.startIndex]) << 8 | Int(payload[payload.startIndex + 1]) : 1005; continue
            case 9: replies.append(Self.frame(payload, opcode: 10)); continue
            default: continue
            }
            if fin, let p = parts { messages.append(Message(text: p.text, data: p.data)); parts = nil }
        }
        return (messages, replies)
    }
}

/// Rex's terminal stream as plain terminal bytes. The stream starts with a snapshot in Ghostty's own binary format,
/// which Sidra cannot apply: it is dropped (the screen comes from `terminal.format` instead). Rex's own messages
/// are APC sequences with the channel's nonce, `ESC _ rex1;<nonce>;<json> ESC \`: they come out as events.
struct RexStreamFilter {
    private let mark: Data
    private var held = Data()
    /// The first of Rex's messages comes right after the snapshot: all before it is the snapshot.
    private var started = false

    init(nonce: UInt64) { mark = Data("\u{1b}_rex1;\(nonce);".utf8) }

    mutating func feed(_ data: Data) -> (bytes: Data, events: [[String: Any]]) {
        held.append(data)
        var out = Data(), events: [[String: Any]] = []
        while true {
            guard let at = held.range(of: mark) else {
                // No message in what is held: all of it is output, but for an end that may be a message's start.
                var keep = 0
                for n in stride(from: min(mark.count - 1, held.count), to: 0, by: -1) where mark.prefix(n) == held.suffix(n) { keep = n; break }
                if started { out.append(held.dropLast(keep)) }
                held = Data(held.suffix(keep))
                break
            }
            if started { out.append(held[held.startIndex..<at.lowerBound]) }
            started = true
            guard let end = held.range(of: Data([0x1b, 0x5c]), in: at.upperBound..<held.endIndex) else {
                held = Data(held[at.lowerBound...])   // the message's end is still to come
                break
            }
            if let e = try? JSONSerialization.jsonObject(with: held[at.upperBound..<end.lowerBound]) as? [String: Any] { events.append(e) }
            held = Data(held[end.upperBound...])
        }
        return (out, events)
    }
}

/// A WebSocket's reading side over a pipe of bytes: one task reads it, from the upgrade on.
struct WSReader {
    let channel: any PaneSession
    private var bytes: AsyncStream<Data>.Iterator
    private(set) var frames = WSFrames()
    private var ready: [WSFrames.Message] = []

    init(_ channel: any PaneSession) { self.channel = channel; bytes = channel.output.makeAsyncIterator() }

    mutating func upgrade(path: String, proto: String) async throws {
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        channel.write(Data("GET \(path) HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: \(proto)\r\n\r\n".utf8))
        var head = Data()
        while true {
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                // A login shell may print before Rex answers: the status line is where "HTTP/" starts.
                let text = String(decoding: head[..<end.lowerBound], as: UTF8.self), first = text.range(of: "HTTP/").map { String(text[$0.lowerBound...]) } ?? text
                guard first.hasPrefix("HTTP/1.1 101") else { throw AppError.message("Rex refused the connection: " + (first.split(separator: "\r\n").first.map(String.init) ?? "")) }
                let rest = head[end.upperBound...]
                if !rest.isEmpty { take(Data(rest)) }
                return
            }
            guard let more = await bytes.next() else {
                // The channel ended before Rex answered: what it printed, if anything, is the shell's own error.
                let said = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw AppError.message(said.isEmpty ? (channel.endReason ?? "Rex did not answer. Is Rex installed on this machine?") : said)
            }
            head.append(more)
        }
    }

    private mutating func take(_ d: Data) {
        let r = frames.feed(d)
        ready.append(contentsOf: r.messages)
        for reply in r.replies { channel.write(reply) }
    }

    mutating func next() async -> WSFrames.Message? {
        while ready.isEmpty {
            guard frames.closed == nil, let more = await bytes.next() else { return nil }
            take(more)
        }
        return ready.removeFirst()
    }
}

/// Rex's control connection (`/api/control`): a request, then its answer. Events between them are skipped.
struct RexControl {
    fileprivate var reader: WSReader
    private var id = 0
    var channel: any PaneSession { reader.channel }

    init(_ channel: any PaneSession) async throws {
        reader = WSReader(channel)
        try await reader.upgrade(path: "/api/control", proto: "rex.control.v1")
        let hello: [String: Any] = ["type": "hello", "api_revision": 31, "client": ["kind": "app", "name": "Sidra", "version": AppBuild.text]]
        channel.write(WSFrames.frame(try JSONSerialization.data(withJSONObject: hello), opcode: 1))
    }

    mutating func call(_ method: String, _ payload: [String: Any]) async throws -> [String: Any] {
        id += 1
        let request: [String: Any] = ["type": "request", "id": "\(id)", "method": method, "payload": payload]
        channel.write(WSFrames.frame(try JSONSerialization.data(withJSONObject: request), opcode: 1))
        while let m = await reader.next() {
            guard let j = try? JSONSerialization.jsonObject(with: m.data) as? [String: Any], j["type"] as? String == "response", j["id"] as? String == "\(id)" else { continue }
            if let e = j["error"] as? [String: Any] { throw AppError.message(e["message"] as? String ?? "Rex refused \(method).") }
            return j["payload"] as? [String: Any] ?? [:]
        }
        throw AppError.message(channel.endReason ?? "Rex closed the connection.")
    }
}

/// One Rex block as a terminal. Rex's API is two WebSockets: a control connection for requests (type, resize) and a
/// data connection that only sends the block's output. Each runs over `rex __internal dial-stdio`, Rex's own bridge
/// from standard input and output to its server, on a plain SSH channel (a local process on the Mac itself).
// ponytail: a control connection per pane, so two channels a pane. One a machine when sshd's ten channels run short.
final class RexPaneStream: PaneSession, @unchecked Sendable {
    let output: AsyncStream<Data>
    let exit: AsyncStream<Int?>
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let exitContinuation: AsyncStream<Int?>.Continuation
    private let control: any PaneSession, data: any PaneSession
    private let session: String, block: String
    private let lock = NSLock()
    private var nextID = 100   // above the ids the opening used
    private var size: (Int, Int)?
    private var reason: String?
    private var done = false
    var endReason: String? { lock.withLock { reason } }

    static let dial = RexAdapter.path + "exec rex __internal dial-stdio 2>/dev/null"

    /// Opens `block` of `session` on `connection`'s machine. Throws with the reason when Rex refuses.
    static func open(_ connection: SSHConnection, session: String, block: String) async throws -> RexPaneStream {
        try await open(session: session, block: block) { try await connection.openShell(cols: 0, rows: 0, command: dial, exec: true) }
    }

    /// `dial` gives a new pipe to Rex's server each time.
    static func open(session: String, block: String, dial: () async throws -> any PaneSession) async throws -> RexPaneStream {
        let control = try await dial()
        var dataChannel: (any PaneSession)?
        do {
            var ctl = try await RexControl(control)
            let at: [String: Any] = ["session_id": session, "block_id": block]
            _ = try await ctl.call("session.attach", ["session_id": session])
            // The block's size follows its owner: Sidra takes it, so the terminal has this device's size.
            _ = try? await ctl.call("session.own_block", ["session_id": session, "block_ids": [block], "mode": "take"])
            let ticket = try await ctl.call("data.connect", at.merging(["data_ref_id": "terminal", "subprotocol": "rex.data.terminal.v1"]) { a, _ in a })
            let b64 = (ticket["ticket"] as? String ?? "").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            guard let raw = Data(base64Encoded: b64 + String(repeating: "=", count: (4 - b64.count % 4) % 4)), raw.count == 16 else { throw AppError.message("Rex gave no ticket for the terminal.") }

            let data = try await dial()
            dataChannel = data
            var stream = WSReader(data)
            try await stream.upgrade(path: "/api/data", proto: "rex.data.terminal.v1")
            data.write(WSFrames.frame(Data([0x01]) + raw, opcode: 2))
            guard let welcome = await stream.next()?.data, welcome.count == 32, welcome.first == 0x81 else { throw AppError.message("Rex refused the terminal's stream.") }
            let nonce = welcome.suffix(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }   // little-endian

            let s = RexPaneStream(control: control, data: data, session: session, block: block)
            // The screen as it is now, as escape sequences. Output from here on is in the stream.
            // ponytail: what a program prints between the stream's start and this call shows twice, until its next redraw.
            let screen = try? await ctl.call("com.superlogical.terminal.format", at.merging(["args": ["format": "vt", "extra_cursor": true, "extra_modes": true, "extra_style": true]]) { a, _ in a })
            s.outputContinuation.yield(Data("\u{1b}c".utf8) + Data((screen?["content"] as? String ?? "").utf8))
            s.read(ctl.reader, stream, RexStreamFilter(nonce: nonce))
            return s
        } catch {
            control.close(); dataChannel?.close()
            throw error
        }
    }

    private init(control: any PaneSession, data: any PaneSession, session: String, block: String) {
        self.control = control; self.data = data; self.session = session; self.block = block
        var o: AsyncStream<Data>.Continuation!, e: AsyncStream<Int?>.Continuation!
        output = AsyncStream(bufferingPolicy: .unbounded) { o = $0 }
        exit = AsyncStream(bufferingPolicy: .unbounded) { e = $0 }
        outputContinuation = o; exitContinuation = e
    }

    private func read(_ ctl: WSReader, _ stream: WSReader, _ filter: RexStreamFilter) {
        Task { [weak self] in
            var ctl = ctl
            while await ctl.next() != nil {}   // events and answers: read, so Rex does not close a connection that fell behind
            self?.finish(nil, ctl.channel.endReason ?? "Rex closed the connection.")
        }
        Task { [weak self] in
            var stream = stream, filter = filter
            while let m = await stream.next() {
                let r = filter.feed(m.data)
                if !r.bytes.isEmpty { self?.outputContinuation.yield(r.bytes) }
                for e in r.events where e["type"] as? String == "child_exited" { self?.finish(e["exit_code"] as? Int ?? 0, nil) }
            }
            // 4000: the block closed. 1001: the control connection went.
            self?.finish(nil, stream.frames.closed == 4000 ? "The terminal is gone. It was closed on the machine." : stream.channel.endReason ?? "Rex ended the terminal's stream.")
        }
    }

    private func finish(_ code: Int?, _ why: String?) {
        let first: Bool = lock.withLock { defer { done = true }; if !done { reason = why }; return !done }
        guard first else { return }
        outputContinuation.finish()
        exitContinuation.yield(code); exitContinuation.finish()
        control.close(); data.close()
    }

    private func request(_ method: String, _ args: [String: Any]) {
        let id: Int = lock.withLock { nextID += 1; return nextID }
        let body: [String: Any] = ["type": "request", "id": "\(id)", "method": method, "payload": ["session_id": session, "block_id": block, "args": args]]
        if let d = try? JSONSerialization.data(withJSONObject: body) { control.write(WSFrames.frame(d, opcode: 1)) }
    }

    private var unsent = Data()
    /// Rex's write takes text (a JSON string), not bytes. A character cut between two writes waits for its rest.
    // ponytail: bytes that are not UTF-8 at all become U+FFFD: Rex's API has no way to carry them (X10 mouse reports past column 95).
    func write(_ data: Data) {
        let text: String = lock.withLock {
            unsent.append(data)
            for cut in 0...min(3, unsent.count) {
                if let t = String(data: unsent.dropLast(cut), encoding: .utf8) { unsent = Data(unsent.suffix(cut)); return t }
            }
            defer { unsent = Data() }
            return String(decoding: unsent, as: UTF8.self)
        }
        if !text.isEmpty { request("com.superlogical.terminal.write", ["data": text]) }
    }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        let changed: Bool = lock.withLock { if let s = size, s == (cols, rows) { return false }; size = (cols, rows); return true }
        if changed { request("com.superlogical.terminal.resize", ["columns": cols, "rows": rows]) }
    }

    /// Ends the two connections. The block runs on in Rex, and its size goes back to Rex's other clients.
    func close() { finish(0, nil) }
}
