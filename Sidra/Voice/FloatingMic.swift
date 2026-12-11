import SwiftUI
import SidraDesign
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The floating green mic at the window's bottom right, on iPad and Mac: hold to talk, release to
/// insert at the terminal's cursor, slide left to cancel. Above it while listening: the words so far
/// over a live spectrogram. Shown while a terminal or herdr pane has focus, and while dictating.
struct FloatingMic: View {
    let showMic: Bool
    /// The chat view is up and has the mic key in its own top corner, clear of the Send button.
    var keyElsewhere = false
    @State private var voice = VoiceInput.shared
    @State private var window: PlatformWindow?
    #if os(iOS) || os(visionOS)
    @State private var kb = FloatingKeyboard.shared
    /// Sidra's keyboard is open in this window: its corner mic takes over.
    private var keysOpen: Bool { kb.visible && window != nil && kb.targetWindow == window.map(ObjectIdentifier.init) }
    /// Collapsed (or a hardware keyboard types): its button sits beside the mic.
    private var keysCollapsed: Bool { kb.showsBubbles && window != nil && kb.targetWindow == window.map(ObjectIdentifier.init) }
    #else
    private let keysOpen = false, keysCollapsed = false
    #endif

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            // Only the window that is dictating shows the card.
            if voice.isActive, window != nil, voice.window === window || voice.window == nil {
                VoiceCard(voice: voice)
                    .frame(maxWidth: 520)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if !keysOpen, !keyElsewhere, showMic || (voice.isActive && voice.window === window) {
                HStack(spacing: 10) {
                    #if os(iOS) || os(visionOS)
                    if keysCollapsed { keyboardKey("Show Sidra keyboard") { kb.expand() } }
                    #endif
                    #if os(iOS)
                    // iPhone: the keyboard comes up from this key only, so a tap on the terminal never moves the screen.
                    if Compose.enabled, showMic { keyboardKey("Show keyboard") { Compose.shared.show() }.accessibilityIdentifier("compose-open") }
                    #endif
                    // Another window is dictating: this one's mic waits, so its release cannot end that recording.
                    let elsewhere = voice.isActive && voice.window != nil && voice.window !== window
                    MicKey(voice: voice, window: window).disabled(elsewhere).opacity(elsewhere ? 0.4 : 1)
                }
            }
        }
        // Terminals underneath ignore touches here: a hold on the mic was also a long press for them.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { FloatingControls.frames["mic"] = $0 }
        .padding(.trailing, 24).padding(.bottom, 24 + SidraSpace.paneFooterHeight).padding(.leading, 16)   // above the pane footer
        .background(VoiceWindowReader(window: $window).frame(width: 0, height: 0))
        .animation(.easeOut(duration: 0.18), value: voice.isActive)
    }
}

private func keyboardKey(_ label: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "keyboard").font(.system(size: 17)).foregroundStyle(SidraColor.text)
            .frame(width: 48, height: 48)
            .background(SidraColor.raised, in: Circle())
            .overlay(Circle().strokeBorder(SidraColor.hairline2))
            .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
    }
    .plainButton(Circle()).accessibilityLabel(label)
}

/// The round green key: hold to talk, release to insert, slide left to cancel.
struct MicKey: View {
    let voice: VoiceInput
    let window: PlatformWindow?
    @State private var holding = false
    /// Resets when the touch ends in any way. A touch the system cancels (the terminal under the mic took it
    /// as a long press) never reaches onEnded, and the card stayed on "release to insert" (2026-11-22).
    @GestureState private var touching = false

    var body: some View {
        let recording = voice.phase == .recording
        // A ZStack, not a Group: a Group hands the gesture to each branch, and the swap to the spinner
        // cancelled the first hold after launch while the finger was still down (2026-12-02).
        ZStack {
            if voice.isBusy { GradientSpinner(size: 16) }
            else { Image(systemName: voice.cancelling ? "xmark" : "mic.fill").font(.system(size: 18)) }
        }
        .foregroundStyle(voice.isBusy ? SidraColor.text : Color(hex: 0x06140e))
        .frame(width: 48, height: 48)
        .background(voice.cancelling ? SidraColor.red : voice.isBusy ? SidraColor.raised : recording ? Color(hex: 0x7ff0bd) : SidraColor.jade,
                    in: Circle())
        .overlay(Circle().strokeBorder(SidraColor.jade.opacity(voice.isBusy ? 0.5 : 0), lineWidth: 1.5))
        .overlay(Circle().strokeBorder(SidraColor.jade.opacity(recording ? 0.35 : 0), lineWidth: 4).padding(-4))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { v in
                if !holding {
                    holding = true
                    if voice.phase == .transcribing { voice.cancel() } else { voice.press(in: window) }
                }
                if voice.phase == .recording { voice.cancelling = v.translation.width < -70 }
            }
            .onEnded { _ in holding = false; voice.release(cancel: voice.cancelling) })
        .onChange(of: touching) { _, now in if !now, holding { holding = false; voice.release(cancel: voice.cancelling) } }
        .accessibilityLabel(recording ? "Stop and insert" : "Hold to talk")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { recording ? voice.release(cancel: false) : voice.press(in: window) }   // VoiceOver: tap to start, tap again to stop
        .help("Hold to talk; release to insert at the cursor, slide left to cancel")
    }
}

/// While listening: the words so far over a spectrogram. Before that, getting ready; after a failure, why.
struct VoiceCard: View {
    let voice: VoiceInput
    @State private var mics: [MicInputs.Device] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if voice.phase != .idle, !isFailed { controls }
            switch voice.phase {
            case .preparing(let s):
                HStack(spacing: 10) {
                    GradientSpinner(size: 14)
                    Text(s).font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.muted)
                }
            case .failed(let why):
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 15)).foregroundStyle(SidraColor.yellow)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Voice input stopped").font(SidraFont.ui(14, weight: .bold)).foregroundStyle(SidraColor.text)
                        Text(why).font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.muted).fixedSize(horizontal: false, vertical: true)
                        Button("Close") { voice.dismissMessage() }.buttonStyle(.sidraSecondary)
                    }
                }
            default:
                Text(voice.partial.isEmpty ? "Listening…" : voice.partial)
                    .font(SidraFont.mono(14)).foregroundStyle(voice.partial.isEmpty ? SidraColor.muted : SidraColor.text)
                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).frame(height: 60, alignment: .topLeading)
                Spectrogram(columns: voice.columns).frame(height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SidraColor.hairline))
                HStack {
                    Text(voice.phase == .transcribing ? "writing it out"
                         : voice.hasTarget ? "release to insert" : "release to copy (no terminal has focus)").foregroundStyle(SidraColor.muted)
                    Spacer()
                    Text("slide left to cancel").foregroundStyle(SidraColor.dim)
                }
                .font(SidraFont.ui(11))
            }
        }
        .padding(14)
        .task { mics = MicInputs.all() }
        .background(SidraColor.popup, in: RoundedRectangle(cornerRadius: SidraRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SidraRadius.card, style: .continuous).strokeBorder(SidraColor.hairline2))
        .shadow(color: .black.opacity(0.55), radius: 30, y: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dictation")
    }
}

extension VoiceCard {
    private var isFailed: Bool { if case .failed = voice.phase { true } else { false } }

    /// Top right: which microphone listens (remembered; the system default when the chosen one is gone),
    /// and a close button that drops the recording at any stage.
    private var controls: some View {
        let chosen = mics.first { $0.id == MicInputs.chosen }
        return HStack(spacing: 8) {
            Spacer()
            if mics.count > 1 {
                SidraMenu([SidraMenuSection("Microphone", [SidraMenuItem("System default", systemImage: chosen == nil ? "checkmark" : nil) { voice.useMic(nil) }]
                                            + mics.map { m in SidraMenuItem(m.name, systemImage: m.id == chosen?.id ? "checkmark" : nil) { voice.useMic(m.id) } })]) {
                    HStack(spacing: 5) {
                        Image(systemName: "mic").font(.system(size: 11))
                        Text(chosen?.name ?? "System default").font(SidraFont.ui(11.5)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(SidraColor.muted).padding(.horizontal, 8).frame(height: 24)
                    .background(SidraColor.raised, in: Capsule())
                }
                .accessibilityLabel("Microphone, \(chosen?.name ?? "system default")")
            }
            Button { voice.cancel() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(SidraColor.muted)
                    .frame(width: 24, height: 24).background(SidraColor.raised, in: Circle())
            }
            .plainButton(Circle()).accessibilityLabel("Cancel dictation").help("Cancel (Esc)")
        }
    }
}

/// Time runs right to left like a tape: the newest sound enters at the right edge.
struct Spectrogram: View {
    let columns: [[Float]]
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x0f1216)))
            let n = VoiceInput.maxColumns, bins = VoiceInput.bins
            let cw = size.width / CGFloat(n), rh = size.height / CGFloat(bins)
            let start = n - columns.count
            for (i, col) in columns.enumerated() {
                let x = CGFloat(start + i) * cw
                for (b, v) in col.enumerated() where v > 0.04 {
                    let a = Double(pow(v, 0.8))
                    let c = Color(red: (15 + a * 112) / 255, green: (18 + a * 222) / 255, blue: (22 + a * 167) / 255)
                    ctx.fill(Path(CGRect(x: x, y: size.height - CGFloat(b + 1) * rh, width: cw + 0.5, height: rh + 0.5)), with: .color(c))
                }
            }
            ctx.fill(Path(CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)), with: .color(SidraColor.jade.opacity(0.5)))
        }
        .accessibilityHidden(true)
    }
}

/// The window a SwiftUI view sits in.
struct VoiceWindowReader: PlatformViewRepresentable {
    @Binding var window: PlatformWindow?
    #if os(macOS)
    func makeNSView(context: Context) -> NSView { Probe(window: $window) }
    func updateNSView(_ v: NSView, context: Context) {}
    #else
    func makeUIView(context: Context) -> UIView { Probe(window: $window) }
    func updateUIView(_ v: UIView, context: Context) {}
    #endif
    final class Probe: PlatformView {
        @Binding var found: PlatformWindow?
        init(window: Binding<PlatformWindow?>) { _found = window; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        #if os(macOS)
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); let w = window; DispatchQueue.main.async { self.found = w } }
        #else
        override func didMoveToWindow() { super.didMoveToWindow(); let w = window; DispatchQueue.main.async { self.found = w } }
        #endif
    }
}
