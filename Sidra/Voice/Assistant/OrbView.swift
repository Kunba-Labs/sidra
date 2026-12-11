import SwiftUI
import SidraDesign
import SidraWorkspace

/// The voice orb (design/html/15-voice-orb.html, 2026-11-28: "a floating orb with questions hanging out of
/// the orb, more bubbly, reflect my voice as a synth animation"). One body and seven lobes that melt into it:
/// each lobe follows one band of whoever speaks. A loud band throws off droplets. Flat Sidra gradient, no glow.
/// Seven dark bars inside the body show the same bands as a small spectrum (2026-11-29): your microphone while you
/// speak, the voice while Sidra speaks, nothing while it is quiet. A muted orb is grey and still shows the voice.
struct VoiceOrb: View {
    var size: CGFloat
    var bands: [Double]
    var muted = false
    var thinking = false
    /// The session is not up yet: the gradient turns through the orb and the body pulses. Never grey: grey means muted.
    var connecting = false
    @Environment(\.accessibilityReduceMotion) private var still

    /// What one frame carries to the next. A class, so drawing can update it.
    private final class Sim {
        var smooth = [Double](repeating: 0, count: 7)
        /// The bars: real sound only, never the "thinking" or "connecting" motion.
        var bars = [Double](repeating: 0, count: 7)
        var drops: [(angle: Double, distance: Double, radius: Double, speed: Double, life: Double)] = []
    }
    @State private var sim = Sim()

    var body: some View {
        // Reduce Motion: a round orb at rest, no lobes, no droplets; the bars step eight times a second.
        TimelineView(.animation(minimumInterval: still ? 1 / 8 : 1 / 60)) { timeline in
            Canvas { g, canvas in draw(&g, canvas, still ? 0 : timeline.date.timeIntervalSinceReferenceDate) }
        }
        .frame(width: size * 2.3, height: size * 2.3)
        .accessibilityHidden(true)
    }

    /// Sound below this is silence: no bar. The knob against room noise.
    static let barFloor = 0.06

    /// The heights of the bars, 0…1, from the seven bands. Silence gives no bars at all. `steps` (Reduce Motion)
    /// rounds each height to that many levels, so a bar changes in steps and does not glide.
    nonisolated static func bars(_ bands: [Double], floor: Double = barFloor, steps: Int? = nil) -> [Double] {
        (0..<7).map { i in
            let v = i < bands.count ? min(1, bands[i]) : 0
            guard v >= floor else { return 0 }
            guard let steps, steps > 0 else { return v }
            return max(1, (v * Double(steps)).rounded()) / Double(steps)
        }
    }

    private func draw(_ g: inout GraphicsContext, _ canvas: CGSize, _ t: Double) {
        let c = Double(canvas.width) / 2, S = Double(size), R = S * 0.31
        for i in 0..<7 {
            // Waiting on an answer: the lobes turn over slowly without a voice.
            let idle = connecting ? 0.10 + 0.07 * sin(t * 2.2 + Double(i) * 0.9) : thinking ? 0.22 + 0.16 * sin(t * 3.4 + Double(i) * 1.3) : 0
            // A muted orb still moves with the voice: muting zeroes the microphone's bands, not the playback's.
            let target = still ? 0 : max(i < bands.count ? bands[i] : 0, muted ? 0 : idle)
            sim.smooth[i] += (target - sim.smooth[i]) * (target > sim.smooth[i] ? 0.45 : 0.12)
        }
        let level = sim.smooth.reduce(0, +) / 7
        let pulse = connecting ? 0.07 * sin(t * 2.6) : 0.03 * sin(t * 1.7)
        var balls: [(x: Double, y: Double, r: Double)] = [(0, 0, R * (1 + level * 0.22 + pulse))]
        for i in 0..<7 {
            let k = Double(i), v = sim.smooth[i]
            let a = k / 7 * 2 * .pi + t * (0.35 + 0.07 * k) * (i % 2 == 1 ? 1 : -1) + sin(t * 0.9 + k) * 0.5
            let d = R * (0.42 + 0.95 * v + 0.10 * sin(t * 2.3 + k * 1.9)), r = R * (0.30 + 0.42 * v + 0.04 * sin(t * 3.1 + k))
            balls.append((cos(a) * d, sin(a) * d, r))
            if !still, v > 0.62, sim.drops.count < 14, Double.random(in: 0..<1) < 0.10 {
                sim.drops.append((a, d + r * 0.6, R * Double.random(in: 0.07...0.14), R * Double.random(in: 0.9...1.9), 1))
            }
        }
        func field(_ x: Double, _ y: Double) -> Double {
            var f = 0.0
            for b in balls { let dx = x - b.x, dy = y - b.y; f += b.r * b.r / (dx * dx + dy * dy + 1e-6) }
            return f
        }
        // The outline: along each ray from the centre, the farthest point still inside the melted shape.
        let steps = 132
        let pts: [CGPoint] = (0..<steps).map { k in
            let th = Double(k) / Double(steps) * 2 * .pi, ux = cos(th), uy = sin(th)
            var lo = R * 0.3, hi = S * 1.1
            for _ in 0..<13 { let mid = (lo + hi) / 2; if field(ux * mid, uy * mid) > 1 { lo = mid } else { hi = mid } }
            return CGPoint(x: c + ux * lo, y: c + uy * lo)
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var path = Path()
        path.move(to: mid(pts[0], pts[1]))
        for k in 0..<steps { let q = pts[(k + 1) % steps]; path.addQuadCurve(to: mid(q, pts[(k + 2) % steps]), control: q) }
        path.closeSubpath()
        let turn = connecting ? t * 1.5 : 0   // the gradient's axis goes round while Sidra connects
        let fill: GraphicsContext.Shading = muted ? .color(Color(hex: 0x3a414c))
            : .linearGradient(Gradient(stops: SidraGradient.stops), startPoint: CGPoint(x: c - S * 0.9 * cos(turn), y: c - S * 0.9 * sin(turn)),
                              endPoint: CGPoint(x: c + S * 0.9 * cos(turn), y: c + S * 0.9 * sin(turn)))
        g.fill(path, with: fill)
        // The bars: flat on the body, a dot for a silent band beside a loud one, nothing when all are silent.
        let heights = Self.bars(bands, steps: still ? 4 : nil)
        for i in 0..<7 { sim.bars[i] = still ? heights[i] : sim.bars[i] + (heights[i] - sim.bars[i]) * (heights[i] > sim.bars[i] ? 0.5 : 0.18) }
        if sim.bars.contains(where: { $0 > 0.02 }) {
            let w = R * 0.11, gap = R * 0.075, left = c - (7 * w + 6 * gap) / 2
            // The gradient's own orange, made dark: at least 3.9:1 on every stop of the gradient (white gives 1.8 to 2.8).
            // On the grey muted orb the dark one disappears, so there the gradient's peach: 5.1:1.
            let ink = muted ? Color(hex: 0xf2a487) : Color(hex: 0x6b2708)
            for i in 0..<7 {
                let h = max(w, sim.bars[i] * R * 1.05)
                let bar = CGRect(x: left + Double(i) * (w + gap), y: c - h / 2, width: w, height: h)
                g.fill(Path(roundedRect: bar, cornerRadius: w / 2), with: .color(ink))
            }
        }
        for i in sim.drops.indices.reversed() {
            sim.drops[i].distance += sim.drops[i].speed * 0.016
            sim.drops[i].life -= 0.022
            let p = sim.drops[i]
            if p.life <= 0 { sim.drops.remove(at: i); continue }
            let r = p.radius * p.life
            g.fill(Path(ellipseIn: CGRect(x: c + cos(p.angle) * p.distance - r, y: c + sin(p.angle) * p.distance - r, width: r * 2, height: r * 2)), with: fill)
        }
    }
}

extension AssistantCard {
    /// Lists and findings need the screen: they come up as a sheet. The rest hangs out of the orb.
    /// The space a card asks about, for the project icon on its popup.
    var space: String? { if case .prompt(let space, _) = self { space } else { nil } }
    /// A card that waits for a yes before something changes: a prompt to an agent, a new project.
    var isConfirmation: Bool { switch self { case .prompt, .newProject: true; default: false } }
    var isPopup: Bool {
        switch self {
        case .choice, .question, .turn: false
        default: true
        }
    }
}

/// A bubble's surface: a solid raised shape, or glass on Apple Vision Pro.
private struct BubbleSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        #if os(visionOS)
        content.glassBackgroundEffect(in: shape)
        #else
        content.background(SidraColor.raised, in: shape).overlay(shape.strokeBorder(SidraColor.hairline2)).shadow(color: .black.opacity(0.4), radius: 12, y: 8)
        #endif
    }
}
extension View {
    func bubble(_ radius: CGFloat = 22) -> some View { modifier(BubbleSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous))) }
    fileprivate func pill() -> some View { modifier(BubbleSurface(shape: Capsule())) }
}

/// The orb over the workspace, and the talk that hangs out of it.
struct OrbLayer: View {
    @Environment(AppModel.self) private var app
    @State private var a = Assistant.shared
    private var orbSize: CGFloat { Platform.isPhone ? 84 : 104 }

    var body: some View {
        if a.phase != .off {
            VStack(alignment: .trailing, spacing: 8) {
                project
                bubbles
                HStack(spacing: 8) {
                    #if os(visionOS)
                    // On the headset a look and a pinch need something to land on: the orb is drawn, not a control
                    // you can see the edge of (2026-11-29: "missing ability to mute").
                    if a.phase == .ready, a.voiceOn {
                        if a.paused {
                            // Another app's video took the audio: this is the way back (2026-12-02).
                            round("play.fill", "Resume the voice session") { a.resume() }.accessibilityIdentifier("assistant-resume")
                        } else {
                            round(a.listening ? "mic.fill" : "mic.slash.fill", a.listening ? "Mute the microphone" : "Open the microphone") { a.toggleMic() }
                                .accessibilityIdentifier("assistant-mute")
                        }
                    }
                    #endif
                    round("keyboard", "Text view") { a.showThread = true }.accessibilityIdentifier("assistant-text")
                    round("xmark", "End the voice session") { a.stop() }.accessibilityIdentifier("assistant-end")
                    orb
                }
            }
            .frame(maxWidth: Platform.isPhone ? 330 : 430, alignment: .trailing)
            .padding(.trailing, 6).padding(.bottom, Platform.isPhone ? 58 : 18)
            // On the line's arrival and its end only. On each word (value: a.said) the spring moved every bubble under
            // the line, and the options and their descriptions shook while the voice spoke (2026-12-04).
            .animation(.spring(response: 0.38, dampingFraction: 0.7), value: a.said.isEmpty)
            .animation(.spring(response: 0.38, dampingFraction: 0.7), value: a.card)
            .animation(.easeOut(duration: 0.18), value: micLine)
            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
        } else if Self.parked(a.phase, ownWindow: Self.ownWindow) {
            parked
        }
    }

    /// No session, and the orb has a window of its own (Apple Vision Pro): the orb stays there, grey. visionOS
    /// gives an app no say in where a window opens, so a window that closed with its session came back at
    /// another window. The window that stays open keeps the place you gave it.
    private static var ownWindow: Bool {
        #if os(visionOS)
        true
        #else
        false
        #endif
    }
    nonisolated static func parked(_ phase: Assistant.Phase, ownWindow: Bool) -> Bool { ownWindow && phase == .off }

    /// The grey orb in the live orb's place: a tap starts a session where it is.
    private var parked: some View {
        Color.clear.frame(width: orbSize * 1.25, height: orbSize * 1.25)
            .overlay { VoiceOrb(size: orbSize, bands: [], muted: true).allowsHitTesting(false) }
            .contentShape(Circle())
            .eyeTarget(Circle())
            .onTapGesture { a.begin(app) }
            .accessibilityElement().accessibilityAddTraits(.isButton)
            .accessibilityLabel("Start the voice assistant").accessibilityIdentifier("assistant-parked")
            .padding(.trailing, 6).padding(.bottom, 18)
    }

    /// A tap mutes or opens the microphone, or resumes a session another app paused. Touch and hold for the modes and the end.
    private var orb: some View {
        Color.clear.frame(width: orbSize * 1.25, height: orbSize * 1.25)
            .overlay {
                VoiceOrb(size: orbSize, bands: a.bands, muted: Self.orbMuted(a.phase, voiceOn: a.voiceOn, listening: a.listening), thinking: a.thinking,
                         connecting: a.phase == .connecting).allowsHitTesting(false)
            }
            .contentShape(Circle())
            .eyeTarget(Circle())
            .onTapGesture { a.toggleMic() }
            .contextMenu {
                Button("Plan mode", systemImage: a.mode == .plan ? "checkmark" : "list.bullet") { a.setMode(.plan) }
                Button("Code mode", systemImage: a.mode == .code ? "checkmark" : "chevron.left.forwardslash.chevron.right") { a.setMode(.code) }
                Button("Text view", systemImage: "keyboard") { a.showThread = true }
                Divider()
                Button("End the session", systemImage: "xmark") { a.stop() }
                Button("End and forget", systemImage: "trash", role: .destructive) { a.stop(forget: true) }
            }
            .accessibilityElement()
            .accessibilityLabel(Self.orbLabel(a.phase, voiceOn: a.voiceOn, listening: a.listening, paused: a.paused))
            .accessibilityAddTraits(.isButton).accessibilityIdentifier("assistant-orb")
    }

    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        // A plain button answers only where its label draws. The 40 pt circle was drawn behind the button, so only
        // the glyph took a touch. Now the circle is the label, and the touch area is 44 pt around it (Apple's
        // minimum); the negative padding keeps the layout at 40.
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(SidraColor.muted).frame(width: 40, height: 40)
                .pill().frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .plainButton(Circle().inset(by: 2)).padding(-2).accessibilityLabel(label)
    }

    // MARK: Bubbles

    @ViewBuilder private var bubbles: some View {
        switch a.phase {
        case .off: EmptyView()
        case .connecting: line("Connecting…")
        case .failed(let message):
            line(message)
            HStack(spacing: 8) {
                chip("Settings") { a.stop(); app.sheet = .settings }
                chip("Close") { a.stop() }
            }
        case .ready:
            switch a.card {
            case .choice(let question, let options, let recommended):
                line(a.said.isEmpty ? question : a.said, from: a.said.isEmpty ? nil : otherSpace, steps: planSteps, live: !a.said.isEmpty)
                ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                    option(i + 1, o.title, recommended: recommended == i + 1) { a.send("Option \(i + 1): \(o.title)") }.padding(.trailing, CGFloat(i) * 14)
                }
                chip(Assistant.explainLabel) { a.explainOptions() }.accessibilityIdentifier("assistant-explain")
            case .question(let space, let question, let options, let menu, let send, let details):
                VStack(alignment: .leading, spacing: 5) {
                    Label("The agent in \(space) waits for you", systemImage: "exclamationmark.triangle.fill").font(SidraFont.ui(12.5, weight: .semibold)).foregroundStyle(SidraColor.gold)
                    Text(question).font(SidraFont.ui(17, weight: .bold)).foregroundStyle(SidraColor.textBright).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 15).padding(.vertical, 12).bubble()
                ForEach(Array(options.enumerated()), id: \.offset) { i, o in option(i + 1, o, detail: i < details.count ? details[i] : nil, recommended: false) { a.send(Assistant.tap(i, of: options, menu: menu)) }.padding(.trailing, CGFloat(i) * 14) }
                if let send { Button(send) { a.send(Assistant.sendTicked) }.buttonStyle(.sidraPrimary) }
                chip(Assistant.explainLabel) { a.explainOptions() }.accessibilityIdentifier("assistant-explain")
            case .turn(let space, let summary, let verdict, let hint):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Circle().fill(verdict == "broken" ? SidraColor.red : verdict == "watch" ? SidraColor.yellow : SidraColor.jade).frame(width: 8, height: 8)
                        Text(space + " · " + (verdict == "broken" ? "Broken" : verdict == "watch" ? "Check this" : "Clean")).font(SidraFont.ui(12.5, weight: .semibold)).foregroundStyle(SidraColor.muted)
                    }
                    Text(summary).font(SidraFont.ui(16, weight: .semibold)).foregroundStyle(SidraColor.textBright).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 15).padding(.vertical, 12).bubble()
                if let hint {
                    (Text("Did you know? ").font(SidraFont.ui(14.5, weight: .bold)).foregroundStyle(SidraColor.gold) + Text(hint).font(SidraFont.ui(14.5, weight: .medium)).foregroundStyle(SidraColor.text))
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 15).padding(.vertical, 11).bubble().padding(.trailing, 16)
                    chip("Tell the agent") { a.send("Tell the agent: \(hint)") }.padding(.trailing, 30)
                }
            default:
                if !a.said.isEmpty { line(a.said, from: otherSpace, live: true) }
            }
            if a.offerSummary { chip("Give me a summary") { a.summarize() }.accessibilityIdentifier("assistant-summary") }
            tail
            heard
        }
    }

    /// The space the line was said in, when another space is in front now (2026-12-03: after a manual switch the
    /// line read as if it was about the new project).
    nonisolated static func otherSpace(said: String?, front: String?) -> String? { front == nil || said == front ? nil : said }
    private var otherSpace: String? { Self.otherSpace(said: a.saidSpace, front: HerdrHost.make(app: app).frontSpace()) }

    private var planSteps: (at: Int, of: Int)? { a.mode == .plan ? a.steps : nil }

    /// The lines of spoken text the bubble shows: the newest ones.
    nonisolated static let saidLines = 3
    /// The height of that window. Inter's line is 1.21 times its size.
    nonisolated static func saidWindow(fontSize: CGFloat) -> CGFloat { (fontSize * 1.21 * CGFloat(saidLines)).rounded(.up) }
    @ScaledMetric(relativeTo: .body) private var saidSize: CGFloat = 18 * SidraFont.scale

    /// `live`: spoken text, which grows word by word. The bubble then keeps the newest lines and the older ones
    /// leave at the top. Its identity does not depend on the text: with `.id(text)` each word made a new bubble
    /// that scaled in while the old one faded out (2026-12-04: the preview flickered while the voice spoke).
    private func line(_ text: String, from: String? = nil, steps: (at: Int, of: Int)? = nil, live: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let s = steps {
                // The questions before the build: done, this one, still to come (2026-12-03).
                HStack(spacing: 4) {
                    ForEach(1...s.of, id: \.self) { i in
                        Capsule().fill(i < s.at ? SidraColor.jade : i == s.at ? SidraColor.textBright : SidraColor.dim.opacity(0.5)).frame(width: i == s.at ? 18 : 10, height: 4)
                    }
                    Text("\(s.at) of \(s.of)").font(SidraFont.ui(11.5, weight: .semibold)).foregroundStyle(SidraColor.muted).padding(.leading, 4)
                }
                .accessibilityElement().accessibilityLabel("Question \(s.at) of \(s.of)").accessibilityIdentifier("assistant-steps")
            }
            if let from {
                HStack(spacing: 6) {
                    HerdrLogoView(name: from, image: HerdrHost.make(app: app).mark(from).flatMap { $0.monitor.logo(for: $0.space) }, size: 18)
                    Text(from).font(SidraFont.ui(12.5, weight: .semibold)).foregroundStyle(SidraColor.muted).lineLimit(1)
                }
                .accessibilityElement().accessibilityLabel("Said in " + from).accessibilityIdentifier("assistant-said-space")
            }
            Text(text).font(SidraFont.ui(18, weight: .bold)).foregroundStyle(SidraColor.textBright).lineLimit(live ? nil : 5).minimumScaleFactor(live ? 1 : 0.8)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                // The outer fixedSize: without it the frame takes the whole window for one line of text.
                .frame(maxHeight: live ? Self.saidWindow(fontSize: saidSize) : nil, alignment: .bottomLeading).fixedSize(horizontal: false, vertical: true).clipped()
                .accessibilityIdentifier("assistant-said")
        }
        .padding(.horizontal, 15).padding(.vertical, 12).bubble(24)
        .transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
    }

    private func option(_ n: Int, _ title: String, detail: String? = nil, recommended: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("\(n)").font(SidraFont.ui(12.5, weight: .bold)).foregroundStyle(SidraColor.muted).frame(width: 26, height: 26).background(Color(hex: 0x232a33), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(SidraFont.ui(14.5, weight: .semibold)).foregroundStyle(SidraColor.text).lineLimit(2).multilineTextAlignment(.leading)
                    if let detail, !detail.isEmpty { Text(detail).font(SidraFont.ui(12)).foregroundStyle(SidraColor.muted).lineLimit(3).multilineTextAlignment(.leading) }
                }
                if recommended {
                    Text("Recommended").font(SidraFont.ui(10, weight: .bold)).foregroundStyle(Color(hex: 0x06140e))
                        .padding(.horizontal, 7).padding(.vertical, 2).background(SidraColor.jade, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.leading, 9).padding(.trailing, 14).padding(.vertical, 9).contentShape(Capsule())
        }
        .buttonStyle(.plain).pill().eyeTarget(Capsule())
        .overlay { if recommended { Capsule().strokeBorder(SidraGradient.horizontal, lineWidth: 1.5) } }
        .accessibilityIdentifier("assistant-option-\(n)")
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(SidraFont.ui(14, weight: .semibold)).foregroundStyle(SidraColor.text).padding(.horizontal, 16).padding(.vertical, 10).contentShape(Capsule()) }
            .buttonStyle(.plain).pill().eyeTarget(Capsule())
    }

    /// Two small bubbles that lead from the talk down to the orb.
    private var tail: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Circle().frame(width: 10, height: 10)
            Circle().frame(width: 6, height: 6).padding(.trailing, 10)
        }
        .foregroundStyle(SidraColor.raised).padding(.trailing, 26).accessibilityHidden(true)
    }

    // MARK: Microphone state

    /// Under the talk: the words Sidra hears now, or the state of the microphone.
    enum MicLine: Equatable {
        case caption(String)
        case status(String, live: Bool)
    }

    /// A muted, paused or switched-off microphone always shows its state, also with words left from before:
    /// a caption on the screen means the microphone is open.
    nonisolated static func micLine(voiceOn: Bool, listening: Bool, paused: Bool, resumeFailed: Bool = false, thinking: Bool, heard: String) -> MicLine {
        let words = SpokenText.settled(heard)   // the start of a marker does not flash in the caption
        if !voiceOn { return .status("Voice is off. Tap Aa to type.", live: false) }
        if paused { return .status(resumeFailed ? "Could not resume. Tap the orb again." : "Paused by another app. Tap the orb to resume.", live: false) }
        if !listening { return .status("Muted. Tap the orb.", live: false) }
        if !words.isEmpty { return .caption(words) }
        return .status(thinking ? "Working" : "Listening", live: true)
    }

    /// The end of what was said, cut at a word: about two lines of the caption. SwiftUI's own truncation keeps the
    /// first line and cuts the last, and a subtitle needs the newest words.
    // ponytail: counts characters, not points; measure the text if two lines prove too many or too few
    nonisolated static func captionTail(_ words: String, limit: Int) -> String {
        guard words.count > limit else { return words }
        let cut = words.suffix(limit)
        let rest = cut.firstIndex(of: " ").map { cut[cut.index(after: $0)...] } ?? cut
        return "…" + rest
    }

    /// Grey means muted and nothing else: while Sidra connects the microphone is not muted, it is not on yet.
    nonisolated static func orbMuted(_ phase: Assistant.Phase, voiceOn: Bool, listening: Bool) -> Bool {
        phase != .connecting && voiceOn && !listening
    }

    nonisolated static func orbLabel(_ phase: Assistant.Phase, voiceOn: Bool, listening: Bool, paused: Bool) -> String {
        switch phase {
        case .connecting: return "Voice orb, connecting."
        case .failed: return "Voice orb, the session ended."
        default: break
        }
        if !voiceOn { return "Voice orb. Voice is off." }
        if paused { return "Voice orb, paused by another app. Activate to resume." }
        return listening ? "Voice orb, listening. Activate to mute." : "Voice orb, muted. Activate to listen."
    }

    private var micLine: MicLine { Self.micLine(voiceOn: a.voiceOn, listening: a.listening, paused: a.paused, resumeFailed: a.resumeFailed, thinking: a.thinking, heard: a.heard) }

    @ViewBuilder private var heard: some View {
        switch micLine {
        case .caption(let words):
            // Your words as you say them: no card, the last two lines, like a subtitle. Sidra's own lines stay in bubbles.
            Text(Self.captionTail(words, limit: Platform.isPhone ? 60 : 84)).font(SidraFont.ui(16, weight: .semibold)).italic().foregroundStyle(SidraColor.textBright)
                .lineLimit(2).truncationMode(.head).multilineTextAlignment(.trailing)
                // No card: three dark shadows keep the words readable over a terminal.
                .shadow(color: .black, radius: 1).shadow(color: .black, radius: 4).shadow(color: .black.opacity(0.9), radius: 10)
                .padding(.trailing, 6)
                .accessibilityLabel("You said: " + words).accessibilityIdentifier("assistant-caption")
        case .status(let text, let live):
            HStack(spacing: 8) {
                if live { Circle().fill(SidraColor.jade).frame(width: 7, height: 7) }
                else { Image(systemName: "mic.slash.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(SidraColor.muted) }
                Text(text).font(SidraFont.ui(13.5, weight: .medium)).foregroundStyle(Color(hex: 0xaab2bd)).lineLimit(2)
            }
            .padding(.horizontal, 13).padding(.vertical, 8).pill()
            .accessibilityElement(children: .combine).accessibilityIdentifier("assistant-mic-status")
        }
    }

    // MARK: Project

    /// The herdr space in front, over the talk: the project's logo and its name, so it is clear where a prompt goes.
    @ViewBuilder private var project: some View {
        // On top: the spaces that wait for you, with a question or a finished turn. A tap goes there, and you hear it.
        let waits = a.heldSpaces
        ForEach(waits.prefix(3), id: \.name) { w in
            Button { a.pick(SpaceRow(name: w.name, status: w.question ? "blocked" : "done", agent: nil)) } label: {
                Label(w.question ? "\(w.name) waits for you" : "\(w.name) finished a turn", systemImage: w.question ? "questionmark.bubble.fill" : "checkmark.circle.fill")
                    .font(SidraFont.ui(13, weight: .bold)).foregroundStyle(w.question ? SidraColor.gold : SidraColor.text)
                    .lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44).contentShape(Capsule())
            }
            .buttonStyle(.plain).pill().eyeTarget(Capsule())
            .accessibilityLabel((w.question ? "\(w.name) has a question for you." : "\(w.name) finished a turn.") + " Goes to that space.").accessibilityIdentifier("assistant-waiting")
        }
        if waits.count > 3 { Text("and \(waits.count - 3) more").font(SidraFont.ui(12, weight: .semibold)).foregroundStyle(SidraColor.muted) }
        if let front = HerdrHost.make(app: app).front {
            HStack(spacing: 8) {
                Text(front.space.label).font(SidraFont.ui(13, weight: .bold)).foregroundStyle(SidraColor.textBright).lineLimit(1)
                    .shadow(color: .black.opacity(0.95), radius: 1.5).shadow(color: .black.opacity(0.8), radius: 5, y: 1)
                HerdrLogoView(name: front.space.label, image: front.monitor.logo(for: front.space), size: 34)
                    .overlay(RoundedRectangle(cornerRadius: 34 * 0.24, style: .continuous).strokeBorder(SidraColor.hairline2))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            }
            .padding(.trailing, 4)
            .accessibilityElement().accessibilityLabel("Project in front: " + front.space.label).accessibilityIdentifier("assistant-project")
        }
    }
}

/// The text view: the same session as a thread, with typed input, the plan and the mode.
struct AssistantThread: View {
    @State private var a = Assistant.shared
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(AssistantMode.allCases, id: \.self) { m in
                        Button { a.setMode(m) } label: {
                            Text(m == .plan ? "Plan" : "Code").font(SidraFont.ui(13, weight: .semibold)).foregroundStyle(a.mode == m ? SidraColor.text : SidraColor.muted)
                                .padding(.horizontal, 13).frame(height: 28)
                                .background(a.mode == m ? Color(hex: 0x1d222a) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .gradientBorder(radius: 8, active: a.mode == m, inactive: .clear)
                        }
                        .plainButton().accessibilityIdentifier("assistant-mode-\(m.rawValue)")
                    }
                }
                .padding(3).background(SidraColor.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(SidraColor.hairline))
                Spacer()
                #if os(visionOS)
                // On the headset: the system's own buttons, which the eyes can hold, and room between the two so a
                // look at Done is not a look at Forget (2026-11-29: Done beside Forget could not be picked).
                Button("Forget", role: .destructive) { a.stop(forget: true); a.showThread = false }.buttonStyle(.bordered).accessibilityIdentifier("assistant-thread-forget")
                Button("Done") { a.showThread = false }.buttonStyle(.borderedProminent).controlSize(.large).padding(.leading, 18)
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("assistant-thread-done")
                #else
                Button("Forget") { a.stop(forget: true); a.showThread = false }.buttonStyle(.sidraSecondary).accessibilityIdentifier("assistant-thread-forget")
                Button("Done") { a.showThread = false }.buttonStyle(.sidraSecondary).accessibilityIdentifier("assistant-thread-done")
                #endif
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !a.plan.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                CardLabel("Plan so far")
                                ForEach(Array(a.plan.enumerated()), id: \.offset) { _, l in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(l.text).font(SidraFont.ui(14)).foregroundStyle(SidraColor.text)
                                        Text(l.label).font(SidraFont.ui(11.5)).foregroundStyle(SidraColor.dim)
                                    }
                                }
                            }
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(SidraColor.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SidraColor.hairline))
                        }
                        ForEach(a.thread) { item in
                            switch item.body {
                            case .user(let t):
                                Text(t).font(SidraFont.ui(15, weight: .medium)).foregroundStyle(SidraColor.text).padding(.horizontal, 14).padding(.vertical, 10)
                                    .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(SidraColor.hairline))
                                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 50)
                            case .assistant(let t):
                                Text((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
                                    .font(SidraFont.ui(15, weight: .medium)).foregroundStyle(SidraColor.text).textSelection(.enabled)
                            case .card(let c):
                                AssistantCardView(card: c, current: item.id == openCardItem).disabled(a.waits(item.id)).padding(14).background(SidraColor.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SidraColor.hairline))
                            }
                        }
                        if a.offerSummary {
                            Button("Give me a summary") { a.summarize() }.buttonStyle(.sidraSecondary).accessibilityIdentifier("assistant-thread-summary")
                        }
                        if a.thinking { GradientSpinner(size: 14) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16).padding(.top, 4)
                }
                .onChange(of: a.thread.count, initial: true) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            .accessibilityIdentifier("assistant-thread")
            HStack(spacing: 10) {
                TextField(a.mode == .plan ? "Message Sidra" : "Tell the agent", text: $draft, axis: .vertical).lineLimit(1...4)
                    .font(SidraFont.ui(15)).foregroundStyle(SidraColor.text).padding(.horizontal, 14).padding(.vertical, 11)
                    .background(SidraColor.panel, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(SidraColor.hairline))
                    .onSubmit(sendDraft).accessibilityIdentifier("assistant-field")
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(Color(hex: 0x06140e))
                        .frame(width: 40, height: 40).background(SidraColor.jade, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .plainButton().accessibilityLabel("Send").accessibilityIdentifier("assistant-send")
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !a.active)   // while it connects, a task queues
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .background(SidraColor.ground.ignoresSafeArea())
    }

    private func sendDraft() { a.send(draft); draft = "" }

    /// The thread item of the card that is open now. An older item with the same question (the agent asked it
    /// twice) is not it.
    private var openCardItem: UUID? {
        // The newest item that holds the open card. Not "the last card": a report that waits behind a confirmation is
        // later in the thread, and the confirmation must keep its buttons (2026-12-04).
        guard let open = a.card else { return nil }
        if let id = a.cardItem, a.thread.contains(where: { $0.id == id }) { return id }
        return a.thread.last { $0.body == .card(open) }?.id   // a card set without an item (demo mode)
    }
}

/// The popup of a card. A card for a space carries that project's icon, half over the popup's top edge (2026-12-03):
/// the sheet itself is clear, and the panel starts half an icon lower.
private struct CardPopup: View {
    @Environment(AppModel.self) private var app
    let card: AssistantCard
    private let icon: CGFloat = 64

    var body: some View {
        let host = HerdrHost.make(app: app)
        let mark = card.space.flatMap { $0 == Assistant.inFront ? host.front : host.mark($0) }   // an unknown name gets no icon, never another project's
        ScrollView { AssistantCardView(card: card).padding(18).padding(.top, mark == nil ? 0 : icon / 2 - 4) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { UnevenRoundedRectangle(topLeadingRadius: mark == nil ? 0 : SidraRadius.sheet, topTrailingRadius: mark == nil ? 0 : SidraRadius.sheet, style: .continuous).fill(SidraColor.panel).ignoresSafeArea(edges: .bottom) }
            .padding(.top, mark == nil ? 0 : icon / 2)
            .overlay(alignment: .top) {
                if let mark {
                    HerdrLogoView(name: mark.space.label, image: mark.monitor.logo(for: mark.space), size: icon)
                        .overlay(RoundedRectangle(cornerRadius: icon * 0.24, style: .continuous).strokeBorder(SidraColor.hairline2))
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                        .accessibilityLabel("Project: " + mark.space.label).accessibilityIdentifier("assistant-popup-project")
                }
            }
            .padding(.top, mark == nil ? 0 : 16)   // the drag indicator stays: it is the popup's way out
            .presentationDragIndicator(.visible)
            .presentationBackground(mark == nil ? AnyShapeStyle(SidraColor.panel) : AnyShapeStyle(.clear))
    }
}

extension View {
    /// The assistant over a window: the orb with its bubbles, the popup for a tool that needs the screen,
    /// and the text view.
    func assistantLayer(app: AppModel) -> some View {
        let a = Assistant.shared
        return overlay(alignment: .bottomTrailing) { OrbLayer().environment(app) }
            #if !os(visionOS)   // Apple Vision Pro: the note is in each pane window's header
            // The build note: at the right edge, a fifth of the way down, clear of the orb, the microphone and the
            // keyboard (2026-12-11: "it's overlaying our microphone and keyboard"). The reader takes no touches itself.
            .overlay { GeometryReader { g in BuildNote().environment(app).frame(maxWidth: .infinity, alignment: .trailing).padding(.top, g.size.height * 0.2).padding(.trailing, 8) } }
            #endif
            .sheet(isPresented: Binding(get: { a.card?.isPopup == true && !a.showThread }, set: { if !$0 { a.dismissCard() } })) {
                if let card = a.card { CardPopup(card: card).environment(app).presentationDetents([.medium, .large]).frame(minWidth: 380, minHeight: 320) }
            }
            .sheet(isPresented: Binding(get: { a.showThread }, set: { a.showThread = $0 })) {
                AssistantThread().environment(app).presentationBackground(SidraColor.ground).frame(minWidth: 420, minHeight: 560)
            }
            .sheet(isPresented: Binding(get: { a.askConsent }, set: { if !$0, a.askConsent { a.consent(false) } })) { VoiceConsent() }
            .onAppear {
                #if DEBUG
                if let d = UserDefaults.standard.string(forKey: "sidra.assistantDemo") { a.demo(d, host: HerdrHost.make(app: app)) }
                #endif
            }
    }
}
