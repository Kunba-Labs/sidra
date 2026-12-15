import Foundation
import AVFoundation
import os
import SidraDesign

/// OpenAI's Live API over a plain WebSocket (no WebRTC, so no new dependency). One JSON text frame per event.
final class LiveSocket: LiveLink, @unchecked Sendable {
    let events: AsyncStream<LiveEvent>
    private let out: AsyncStream<LiveEvent>.Continuation
    private let task: URLSessionWebSocketTask

    init(key: String) {
        var request = URLRequest(url: LiveCodec.url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        task = URLSession(configuration: .ephemeral).webSocketTask(with: request)
        task.maximumMessageSize = 16 << 20   // a second of speech arrives in one frame
        (events, out) = AsyncStream.makeStream()
        task.resume()
        receive()
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let s)): took(LiveCodec.parse(Data(s.utf8))); receive()
            case .success(.data(let d)): took(LiveCodec.parse(d)); receive()
            case .success: receive()
            case .failure(let error):
                // An error the session lived through is not why it ends now: only one from the last seconds counts.
                let last = said.flatMap { Date().timeIntervalSince($0.at) < 5 ? $0.text : nil }
                out.yield(.closed(Self.endText(status: (task.response as? HTTPURLResponse)?.statusCode, said: last, error: error)))
                out.finish()
            }
        }
    }

    /// The service's last error event: it often comes just before the service closes the socket. Set in the receive callback only.
    private var said: (text: String, at: Date)?
    private func took(_ event: LiveEvent) {
        if case .error(let message) = event { said = (message, Date()) }
        out.yield(event)
    }

    /// Why the socket ended, in words the user can act on. Before (2026-12-15) every cause but a wrong key read
    /// "The socket is not connected": a refused handshake, an empty balance and a dropped network all looked the same.
    static func endText(status: Int?, said: String?, error: Error) -> String {
        if let said { return "OpenAI ended the session: " + said }
        switch status {
        case 401: return "OpenAI refused the key. Check it in Settings › Voice."
        case 403: return "OpenAI does not let this key use the voice model. Check the key's project and permissions."
        case 429: return "OpenAI refused the session: no credit left, or too many requests. Check your balance at platform.openai.com."
        case let s? where s >= 500: return "OpenAI has a problem now (HTTP \(s)). Try again in a minute."
        case let s? where s >= 400: return "OpenAI refused the session (HTTP \(s))."
        default: break
        }
        if let e = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut, .dnsLookupFailed].contains(e.code) {
            return "No connection to OpenAI. Check the internet connection and start the session again."
        }
        return "The connection to OpenAI closed (\(error.localizedDescription)). Start the session again."
    }

    func send(_ json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json), let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    func close() {
        send(LiveCodec.close)
        task.cancel(with: .normalClosure, reason: nil)
        out.finish()
    }
}

/// The session's audio, behind a protocol: the tests pass a fake with no engine, no audio session and no permission prompt.
@MainActor
protocol VoiceAudio: AnyObject {
    var running: Bool { get }
    var onChunk: (@Sendable (Data) -> Void)? { get set }
    var onLevel: (@MainActor (Double) -> Void)? { get set }
    var onBands: (@MainActor (_ mine: Bool, _ bands: [Double]) -> Void)? { get set }
    var onChange: (@MainActor (AssistantAudio.Change) -> Void)? { get set }
    /// Asks for the microphone once; false when the user refused it.
    func allowed() async -> Bool
    func start() throws
    func stop()
    func listen(_ on: Bool)
    func interrupt()
    func play(_ pcm: Data)
    /// After another app took the audio: takes the audio session back and starts the engine again. The user asks for it.
    func resume() throws
}

/// The microphone in, the voice out: both 24 kHz mono 16-bit, the Live API's default.
@MainActor
final class AssistantAudio: VoiceAudio {
    private var engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: LiveCodec.rate, channels: 1, interleaved: false)!
    /// Read on the audio thread: only while it is true do microphone frames leave the device.
    private let capturing = OSAllocatedUnfairLock(initialState: false)
    private(set) var running = false
    /// Another app holds the audio (its video plays, a call): nothing here starts the engine again until the system
    /// hands the audio back or the user resumes. Before (2026-12-02) the engine's configuration change, which comes
    /// with the interruption, started it at once: Sidra then took the audio from the video, or failed and ended the session.
    private var interrupted = false

    func allowed() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    /// Microphone frames as 16-bit PCM, on the audio thread.
    var onChunk: (@Sendable (Data) -> Void)?
    /// Loudness 0…1 of what plays or what is said.
    var onLevel: (@MainActor (Double) -> Void)?
    /// Seven bands of the voice, low to high, each 0…1: the microphone's (`mine` true) or what plays now. The orb's lobes follow them.
    var onBands: (@MainActor (_ mine: Bool, _ bands: [Double]) -> Void)?

    /// The system took the microphone (a call, Siri), gave it back, or Sidra could not start it again.
    enum Change { case paused, resumed, failed }
    var onChange: (@MainActor (Change) -> Void)?

    /// The system stops the engine when the audio route or format changes, and the first session's switch to the
    /// voice-chat category is such a change: the microphone then went silent while the screen still said it listened.
    /// A phone call or another app's audio does the same. Start again each time.
    init() {
        let restart: @Sendable (Notification) -> Void = { [weak self] _ in Task { @MainActor in self?.restart() } }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main, using: restart)
        #if os(iOS) || os(visionOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            let mayResume = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0).contains(.shouldResume)
            Task { @MainActor in self?.interrupted(began: began, mayResume: mayResume) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main, using: restart)
        #endif
    }

    enum AfterInterruption: Equatable { case restart, wait, end }
    /// What an interruption's end does. In front the user sees the result, so start again. Away from the screen only
    /// when the system says the microphone is free. Else the headset waits for the user's tap: another app's video
    /// ends its interruption without that word while its window is in front. A phone or iPad ends the session, as before:
    /// a session that iOS did not hand back does not start itself again.
    nonisolated static func afterInterruption(mayResume: Bool, appActive: Bool, headset: Bool) -> AfterInterruption {
        if mayResume || appActive { return .restart }
        return headset ? .wait : .end
    }

    private func interrupted(began: Bool, mayResume: Bool) {
        guard running else { return }
        if began { interrupted = true; onChange?(.paused); return }
        #if os(visionOS)
        let headset = true
        #else
        let headset = false
        #endif
        switch Self.afterInterruption(mayResume: mayResume, appActive: Platform.isAppActive, headset: headset) {
        case .wait: return   // still paused: resume() starts it
        case .end: fail()
        case .restart:
            interrupted = false
            restart()
            if running { onChange?(.resumed) }
        }
    }

    /// The user's tap after an interruption. Throws when the system does not give the audio back; a later tap may.
    func resume() throws {
        if running { halt() }
        interrupted = false
        try start()   // sets the category and activates the session again; the assistant then opens or mutes the microphone
    }

    private func restart() {
        guard running, !interrupted, !engine.isRunning else { return }   // a change that left the engine up needs nothing, and this cannot loop
        let open = capturing.withLock { $0 }
        halt()
        // ponytail: one try. A failed start ends the session with a message; retry on a timer if routes prove slow.
        do { try start(); listen(open) } catch { fail() }
    }

    private func fail() {
        if running { halt() }
        release()
        onChange?(.failed)
    }

    private func halt() {
        running = false
        engine.inputNode.removeTap(onBus: 0); engine.mainMixerNode.removeTap(onBus: 0)
        engine.stop()
        if player.engine != nil { player.stop(); engine.detach(player) }   // a start that failed early never attached it
    }

    /// Without this the orange microphone dot stays and iOS keeps Sidra awake in the background.
    private func release() {
        capturing.withLock { $0 = false }
        #if os(iOS) || os(visionOS)
        guard sessionUp else { return }   // a text-only session never took the audio session: leave it to who has it
        sessionUp = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
    /// This object activated the audio session and has not given it back.
    private var sessionUp = false

    /// A start that throws half way (the session is active, a tap is in, the engine did not start) leaves nothing
    /// behind: the next try, the user's tap to resume, begins clean, and the audio session is given back.
    func start() throws {
        guard !running else { return }
        do { try bringUp() } catch { halt(); release(); throw error }
    }

    private func bringUp() throws {
        #if os(iOS) || os(visionOS)
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        try s.setActive(true)
        sessionUp = true
        #endif
        #if os(macOS)
        engine = AVAudioEngine()
        #endif
        MicInputs.apply(to: engine)
        let input = engine.inputNode
        // The microphone stays open while the voice speaks: the system's echo canceller keeps the voice out of it.
        try? input.setVoiceProcessingEnabled(true)
        let format = input.inputFormat(forBus: 0)
        guard let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: LiveCodec.rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: wire) else { throw VoiceInput.VoiceError.audioFormat }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        let capturing = capturing, onChunk = onChunk
        input.installTap(onBus: 0, bufferSize: 2400, format: format) { [weak self] buffer, _ in
            guard capturing.withLock({ $0 }), let out = VoiceInput.convertBuffer(buffer, with: converter, to: wire), let p = out.int16ChannelData?[0] else { return }
            let n = Int(out.frameLength)
            onChunk?(Data(bytes: p, count: n * 2))
            let s = UnsafeBufferPointer(start: p, count: n)
            let level = Self.level(s), bands = Self.bands(s.suffix(VoiceInput.fftSize).map { Float($0) / 32768 }, gate: Self.micGate)
            Task { @MainActor in self?.onLevel?(level); self?.onBands?(true, bands) }
        }
        // What plays now, not what arrived: the service sends speech faster than it sounds.
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let ch = buffer.floatChannelData?[0] else { return }
            let bands = Self.bands(Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)).suffix(VoiceInput.fftSize)))
            Task { @MainActor in self?.onBands?(false, bands) }
        }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
    }

    func stop() {
        interrupted = false
        if running { halt() }
        release()   // also after a resume that failed: the session may still be held
    }

    func listen(_ on: Bool) { capturing.withLock { $0 = on } }

    /// Talking over the voice stops it: what it still had queued is dropped.
    func interrupt() { if running { player.stop(); player.play() } }

    func play(_ pcm: Data) {
        guard running, let buffer = Self.buffer(pcm, format: playFormat) else { return }
        onLevel?(pcm.withUnsafeBytes { Self.level($0.bindMemory(to: Int16.self)) })
        player.scheduleBuffer(buffer)
    }

    nonisolated static func buffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = pcm.count / 2
        guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let out = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(n)
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<n { out[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        return buffer
    }

    /// A quiet room through the echo canceller stays under this; speech at arm's length passes it.
    // ponytail: one fixed gate; follow the noise floor if a loud room moves the orb
    nonisolated static let micGate: Float = 0.012

    /// Seven bands from dictation's 48-bin spectrum (80 Hz to 8 kHz, log spaced). Silence reads as zeros.
    /// `gate`: the loudest sample must pass it. The microphone's is higher than the playback's, against room noise.
    nonisolated static func bands(_ frame: [Float], gate: Float = 0.004) -> [Double] {
        guard frame.count == VoiceInput.fftSize, frame.contains(where: { abs($0) > gate }) else { return [Double](repeating: 0, count: 7) }
        let bins = VoiceInput.spectrum(frame)
        return (0..<7).map { b in
            let part = bins[(b * bins.count / 7)..<((b + 1) * bins.count / 7)]
            return Double(part.reduce(0, +)) / Double(max(1, part.count))
        }
    }

    /// Root mean square on a scale where speech sits around 0.3 to 0.8.
    nonisolated static func level(_ s: UnsafeBufferPointer<Int16>) -> Double {
        guard !s.isEmpty else { return 0 }
        var sum = 0.0
        for v in s { let f = Double(v) / 32768; sum += f * f }
        return min(1, (sum / Double(s.count)).squareRoot() * 5)
    }
}
