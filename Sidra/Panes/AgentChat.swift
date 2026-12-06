import SwiftUI
import QuickLook
import ImageIO
import Observation
import SidraDesign
import SidraWorkspace
import SidraSSH
import SidraTerminal

// The chat view of a herdr pane (2026-11-29: "turns the full ssh/cli view into a more traditional agentic
// view", "without switching to voice ai"; the same day: Sidra's own dark colours, a font made for reading, code
// sections, attachments, downloads and questions). The agent in front as a conversation: its own transcript read
// from the machine (AgentTranscript.swift), and a field that types into it. No model of Sidra's is involved; the
// terminal stays connected underneath.

/// The herdr panes that show the chat in place of the terminal.
@MainActor @Observable
final class AgentChats {
    static let shared = AgentChats()
    private(set) var on: Set<UUID> = []
    func toggle(_ pane: UUID) { if on.contains(pane) { on.remove(pane) } else { on.insert(pane) } }
    func close(_ pane: UUID) { on.remove(pane) }
    /// The same for a Vision Pro window, which shows one herdr pane and has no workspace pane: by machine, session and pane.
    private(set) var streams: Set<String> = []
    func toggle(stream: String) { if streams.contains(stream) { streams.remove(stream) } else { streams.insert(stream) } }
    func close(stream: String) { streams.remove(stream) }
}

/// The footer's switch, beside Select: the chat or the terminal.
struct ChatModeButton: View {
    let paneID: UUID
    @State private var chats = AgentChats.shared
    var body: some View {
        let on = chats.on.contains(paneID)
        Button { chats.toggle(paneID) } label: {
            Label(on ? "Terminal" : "Chat", systemImage: on ? "terminal" : "bubble.left.and.bubble.right").labelStyle(.titleAndIcon).font(SidraFont.ui(11.5, weight: .semibold))
                .foregroundStyle(on ? SidraColor.text : SidraColor.muted).padding(.horizontal, 8).frame(height: 20)
                .background(Color(hex: 0x1b2028), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .plainButton()
        .accessibilityLabel(on ? "Show the terminal" : "Show the agent as a chat").accessibilityIdentifier("chat-mode")
    }
}

/// Roboto (SIL Open Font License, Sidra/Resources/Fonts): long answers read better in it than in the UI's Inter.
private enum ChatFont {
    static func text(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .custom("Roboto", size: size * SidraFont.scale).weight(weight) }
}

struct AgentChatView: View {
    /// A herdr tab of the workspace: the chat follows the agent in front there.
    var pane: Pane?
    /// Or one agent and its monitor (a Vision Pro window shows one pane, so the chat stays with it).
    var fixed: (monitor: MuxMonitor, pane: String)?
    /// Back to the terminal.
    var leave: () -> Void

    init(pane: Pane) { self.pane = pane; self.leave = { AgentChats.shared.close(pane.id) } }
    init(monitor: MuxMonitor, agentPane: String, leave: @escaping () -> Void) { self.fixed = (monitor, agentPane); self.leave = leave }
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var items: [ChatItem] = []
    @State private var loaded = false
    @State private var draft = ""
    /// Sent, and not in the transcript yet.
    @State private var pending: String?
    @State private var failed: String?
    @State private var open: Set<String> = []
    /// The question on the agent's screen, and the one just answered (hidden until the screen moves on).
    @State private var question: TerminalNote?
    @State private var answered: TerminalNote?
    /// Kept by the pane's monitor, not by this view: a switch to the terminal and back must not read every picture again.
    private var files: [String: Fetched] {
        get { monitor?.chatFiles ?? [:] }
        nonmutating set { monitor?.chatFiles = newValue }
    }
    @State private var viewing: ViewedImage?
    /// The downloaded file shown in the system's preview (2026-11-30: it opens when the download ends).
    @State private var previewing: URL?
    /// The list follows new rows only while you are at its end; scrolled up, it stays where you read.
    @State private var atEnd = true
    @State private var reading = false
    @State private var place = ScrollPosition(edge: .bottom)
    /// The agent this chat showed last. Kept while herdr's focus is on a pane that is not an agent (a shell beside
    /// it): that must not empty the list. A focus on another agent, or a pick in the header, changes it.
    @State private var pinned: String?
    @FocusState private var typing: Bool

    /// A picture is a small copy for the row plus the file's bytes: six 4K screenshots at full size are 200 MB.
    enum Fetched { case loading, image(PlatformImage, full: Data), file(URL), missing }

    /// The picture at most `side` px on its long edge. Nil for bytes that are not a picture.
    nonisolated static func small(_ data: Data, side: Int = 1280) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    private var monitor: MuxMonitor? { fixed?.monitor ?? pane.flatMap { MuxMonitors.shared.byPane[$0.id] } }
    /// The agent in front: the focused pane's, or the first one of the space in front.
    private var agent: MuxSnapshot.Agent? {
        guard let s = monitor?.snapshot else { return nil }
        return Self.agent(in: s, pinned: pinned, fixed: fixed?.pane)
    }

    /// The agent in the focused pane: a tap on another tab, or a pick in the header, moves the chat to that work
    /// (2026-11-29: "we need have ability to target specific work which sits in a specific pane"). With the
    /// focus on a pane that is no agent, the one shown last while its space is in front, else the space's first.
    nonisolated static func agent(in s: MuxSnapshot, pinned: String?, fixed: String? = nil) -> MuxSnapshot.Agent? {
        if let fixed { return s.agents.first { $0.pane_id == fixed } }   // one pane's window: that pane's agent or none
        if let focused = s.agents.first(where: { $0.pane_id == s.focused_pane_id }) { return focused }
        if let p = s.agents.first(where: { $0.pane_id == pinned }), p.workspace_id == s.focused_workspace_id { return p }
        return s.focused_workspace_id.flatMap { s.agents(in: $0).first }
    }

    /// What an agent works on, for the header and the picker: its tab's title, else its kind.
    nonisolated static func work(_ a: MuxSnapshot.Agent) -> String {
        a.terminal_title_stripped.flatMap { $0.isEmpty ? nil : $0 } ?? (CodingAgent.all.first { $0.id == a.agent }?.name ?? a.agent)
    }

    /// Shows this agent: herdr focuses its pane, so the terminal under the chat and the chat agree.
    private func target(_ a: MuxSnapshot.Agent) {
        guard let m = monitor else { return }
        pinned = a.pane_id
        Task { await m.focusAgent(app, pane: a.pane_id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let agent {
                header(agent)
                thread(agent)
                composer(agent)
            } else {
                Spacer()
                Text(fixed != nil ? "No agent runs in this pane." : "No agent runs in this space.").font(ChatFont.text(15)).foregroundStyle(SidraColor.muted)
                if fixed != nil { Button("Show the terminal", action: leave).buttonStyle(.sidraSecondary).padding(.top, 10).accessibilityIdentifier("chat-back") }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidraColor.pane)
        .task(id: agent?.agent_session?.value ?? agent?.pane_id) {
            items = []; loaded = false; pending = nil; question = nil; answered = nil; atEnd = true
            pinned = agent?.pane_id
            while !Task.isCancelled { await load(); try? await Task.sleep(for: .seconds(3)) }
        }
        // The green mic key sits in the chat's top corner (under it would be Send), and its words go to the reply field.
        .onAppear { VoiceInput.shared.draft = { text in draft += (draft.isEmpty || draft.hasSuffix(" ") ? "" : " ") + text } }
        .onDisappear { VoiceInput.shared.draft = nil }
        .quickLookPreview($previewing)
        .sheet(item: $viewing) { ImageViewer(item: $0, machine: monitor.map { app.herdrMachineName($0.target) } ?? "") }
    }

    // MARK: Loading

    private func herdr(_ m: MuxMonitor, _ rest: String) -> String { "herdr" + Herdr.sessionArg(m.session) + " agent " + rest }

    private func load() async {
        guard let agent, let m = monitor else { loaded = true; return }
        if let script = AgentTranscript.script(agent), let r = try? await app.herdrRun(m.target, script) {
            let new = AgentTranscript.merge(items, AgentTranscript.parse(r.stdoutText))
            if new != items {
                items = new
                if atEnd { place.scrollTo(edge: .bottom) }
            }
            if let p = pending, new.contains(where: { $0.body == .user(p) }) { pending = nil }
        }
        loaded = true
        // A waiting agent has its question on the screen: the same reader as the terminal's own card. The visible
        // screen, not the recent lines: herdr gives those only for an idle agent.
        var found: TerminalNote?
        if agent.agent_status == .blocked, let r = try? await app.herdrRun(m.target, m.adapter.readCommand(session: m.session, pane: agent.pane_id, visible: true)) {
            found = TerminalNote.find(in: r.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }
        if found?.isQuestion != true { found = nil }
        if found != question { question = found }
        if found != answered { answered = nil }
    }

    /// A tap on an option presses its digit in the agent, as the keyboard would.
    private func answer(_ c: TerminalNote.Choice, of q: TerminalNote, in a: MuxSnapshot.Agent) {
        guard let m = monitor else { return }
        answered = q; failed = nil
        if c.types { typing = true }   // "No, tell Claude what to do": the next thing typed is the answer
        Task {
            // The arrows and Enter, not the digit: a digit goes into the text once you have typed an answer of your own.
            let keys = q.keys(toPick: c.key).map { k -> String in
                switch k {
                case .up: "up"
                case .down: "down"
                case .enter: "enter"
                case .text(let t): Herdr.shellQuote(t)
                }
            }
            let r = try? await app.herdrRun(m.target, m.adapter.streams ? m.adapter.keysCommand(session: m.session, pane: a.pane_id, keys: q.keys(toPick: c.key))
                                            : herdr(m, "send-keys " + Herdr.shellQuote(a.pane_id) + " " + keys.joined(separator: " ")))
            if r?.exitCode != 0 { answered = nil; failed = "The agent did not take the answer. Use the terminal." }
            await m.refresh(app); await load()
        }
    }

    private func fetch(_ path: String) async {
        guard let m = monitor, files[path] == nil else { return }
        files[path] = .loading
        // One file at a time: a 25 MB file is 33 MB of text on its way, and four of those at once is too much for a phone.
        // ponytail: a wait in the caller's own task, so a row that goes away (another agent, a closed chat) gives up
        // its turn and its read. A real queue if the order of the pictures ever matters.
        while reading {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { files[path] = nil; return }
        }
        reading = true
        defer { reading = false }
        await read(path, from: m)
        if Task.isCancelled, case .missing? = files[path] { files[path] = nil }   // stopped, not missing: the next look reads it again
    }

    /// A file stays loaded for the whole session, and an agent can write the same path again.
    private func again(_ path: String) -> some View {
        Button { files[path] = nil; Task { await fetch(path) } } label: { Label("Load again", systemImage: "arrow.clockwise") }
    }

    private func read(_ path: String, from m: MuxMonitor) async {
        let image = ChatItem.isImage(path)
        // ponytail: the whole file in one answer, 25 MB at most, and two minutes for a slow link; stream over SFTP for larger ones
        let r = try? await app.herdrRun(m.target, AgentTranscript.fileScript(path, limit: 25_000_000), timeout: .seconds(120))
        let data = r.flatMap { $0.exitCode == 0 ? Data(base64Encoded: $0.stdout, options: .ignoreUnknownCharacters) : nil } ?? Data()
        let cg = image && !data.isEmpty ? await Task.detached(operation: { Self.small(data) }).value : nil
        guard !data.isEmpty else { files[path] = .missing; return }
        if let cg {
            #if canImport(UIKit)
            m.keepPicture(path, .image(UIImage(cgImage: cg), full: data), pinned: recent)
            #else
            m.keepPicture(path, .image(NSImage(cgImage: cg, size: .zero), full: data), pinned: recent)
            #endif
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidra-chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent((path as NSString).lastPathComponent)
        guard (try? data.write(to: url)) != nil else { files[path] = .missing; return }
        files[path] = .file(url)
        previewing = url
    }

    // MARK: Parts

    /// Which work the chat talks to, and the way to another: every agent of this machine, this space's first.
    private func header(_ a: MuxSnapshot.Agent) -> some View {
        let s = monitor?.snapshot
        // A window of one pane offers no other agent: each has its own window.
        let here = fixed != nil ? [a] : s?.agents(in: a.workspace_id) ?? [a]
        let others = fixed != nil ? [] : (s?.workspaces ?? []).filter { $0.id != a.workspace_id && !(s?.agents(in: $0.id).isEmpty ?? true) }
        func row(_ x: MuxSnapshot.Agent) -> some View {
            Button { target(x) } label: {
                Label(Self.work(x) + " · " + HerdrStatusIcon.label(x.agent_status), systemImage: x.pane_id == a.pane_id ? "checkmark" : "circle")
            }
        }
        return HStack(spacing: 8) {
            Menu {
                Section("In this space") { ForEach(here) { row($0) } }
                ForEach(others) { ws in
                    Menu(ws.label) { ForEach(s?.agents(in: ws.id) ?? []) { row($0) } }
                }
            } label: {
                HStack(spacing: 8) {
                    HerdrAgentMark(agent: a.agent, size: 18)
                    Text(Self.work(a)).font(SidraFont.ui(14, weight: .semibold)).foregroundStyle(SidraColor.text).lineLimit(1)
                    if let model = a.agent_session?.value.flatMap({ monitor?.models[$0] }).map(MuxMonitor.modelLabel) {
                        Text(model).font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).lineLimit(1)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(SidraColor.dim)
                }
                .frame(minHeight: 40).contentShape(Rectangle())
            }
            .plainButton()
            .accessibilityLabel("Chat with \(Self.work(a)). \(here.count) agents in this space.").accessibilityHint("Picks another agent")
            .accessibilityIdentifier("agent-chat-target")
            Spacer(minLength: 8)
            HerdrStatusIcon(status: a.agent_status, size: 8)
            Text(HerdrStatusIcon.label(a.agent_status)).font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.muted)
        }
        .padding(.horizontal, 18).frame(height: 40)
        .overlay(alignment: .bottom) { SidraColor.hairline.frame(height: 1) }
    }

    private func thread(_ a: MuxSnapshot.Agent) -> some View {
        ScrollView {
            // Not lazy: a lazy stack under a bottom anchor never settled once rows of unknown height (code, pictures)
            // came into view, and the app hung in layout.
            // ponytail: every row is laid out; AgentTranscript.merge keeps at most 400. Page upward if people read further back.
            VStack(alignment: .leading, spacing: 24) {
                if loaded, items.isEmpty, pending == nil {
                    Text(AgentTranscript.find(a) == nil ? "Sidra cannot read this agent's conversation. Use the terminal." : "No conversation yet. Type below to start.")
                        .font(ChatFont.text(15)).foregroundStyle(SidraColor.muted).frame(maxWidth: .infinity).padding(.top, 60)
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        row(item)
                        if case .sentPicture = item.body {   // yours: on your side
                            ForEach(item.attachments, id: \.self) { attachment($0).frame(maxWidth: .infinity, alignment: .trailing) }
                        } else {
                            ForEach(item.attachments, id: \.self) { attachment($0) }
                        }
                    }
                }
                if let pending { bubble(pending).opacity(0.55) }
                if let q = question, q != answered {
                    questionCard(q, a)
                } else if a.agent_status == .blocked, loaded, answered == nil {
                    // A screen Sidra cannot read as a question: the terminal has it.
                    HStack(spacing: 12) {
                        Text("The agent waits for your answer in the terminal.").font(ChatFont.text(14.5, weight: .medium)).foregroundStyle(SidraColor.text)
                        Spacer(minLength: 0)
                        Button("Open the terminal") { leave() }.buttonStyle(.sidraSecondary)
                    }
                    .padding(14).background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if a.agent_status == .working {
                    HStack(spacing: 8) {
                        Circle().fill(SidraColor.jade).frame(width: 9, height: 9)
                            .phaseAnimator(still ? [1.0] : [1.0, 0.35]) { dot, o in dot.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
                        Text("Working").font(ChatFont.text(14)).foregroundStyle(SidraColor.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let failed { Text(failed).font(ChatFont.text(14)).foregroundStyle(SidraColor.yellow) }
            }
            .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        // At the end when it opens; after that the list moves only when you are at the end (see `load`). An anchor
        // for every size change pulled the list down on each refresh.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($place)
        // [space under the last row, the content's height]. A row that grows after it came (a picture that loads, a
        // question that goes) is not a scroll up: the list stays at the end, and the hint to scroll down stays away.
        .onScrollGeometryChange(for: [CGFloat].self) { g in [g.contentSize.height - g.contentOffset.y - g.containerSize.height, g.contentSize.height] } action: { old, now in
            if atEnd, now[1] != old[1], now[0] > 60 { place.scrollTo(edge: .bottom) } else { atEnd = now[0] <= 60 }
        }
        .overlay(alignment: .bottom) {
            if !atEnd {
                Button { atEnd = true; place.scrollTo(edge: .bottom) } label: {
                    Label("Scroll to bottom", systemImage: "arrow.down").font(ChatFont.text(13, weight: .medium)).foregroundStyle(SidraColor.text)
                        .padding(.horizontal, 12).frame(height: 30).background(SidraColor.raised, in: Capsule())
                        .overlay(Capsule().strokeBorder(SidraColor.hairline2)).frame(minHeight: 44).contentShape(Rectangle())
                }
                .plainButton(Capsule()).accessibilityIdentifier("agent-chat-to-bottom")
            }
        }
        .overlay(alignment: .topTrailing) {
            if fixed == nil, Assistant.shared.phase == .off { MicKey(voice: VoiceInput.shared, window: nil).padding(.top, 10).padding(.trailing, 14).accessibilityLabel("Dictate a reply") }
        }
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)   // not on visionOS: its keyboard floats apart from the window
        // A tap on the talk hides the keyboard as well (2026-11-30: with a short talk there was nothing to drag).
        .simultaneousGesture(TapGesture().onEnded { typing = false })
        #endif
    }

    @ViewBuilder private func row(_ item: ChatItem) -> some View {
        switch item.body {
        case .user(let t): bubble(t)
        case .assistant(let t): ChatAnswer(text: t).frame(maxWidth: .infinity, alignment: .leading)
        case .sentPicture: EmptyView()   // drawn as the row's attachment
        case .image(let data):
            if let img = PlatformImage(data: data) {
                Image(platformImage: img).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel("A picture you sent")
            }
        case .note(let title, let text):
            // Not typed by you: smaller and quieter than a message.
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: title.hasPrefix("Message") ? "arrow.left.arrow.right" : title.hasPrefix("Background") ? "clock" : "stop.fill")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(SidraColor.muted).frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(SidraFont.ui(12.5, weight: .semibold)).foregroundStyle(SidraColor.muted)
                    if !text.isEmpty { Text(text).font(ChatFont.text(14)).lineSpacing(3).foregroundStyle(SidraColor.muted).lineLimit(open.contains(item.id) ? nil : 3).textSelection(.enabled) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SidraColor.hairline))
            .contentShape(Rectangle()).eyeTarget(RoundedRectangle(cornerRadius: SidraRadius.tab, style: .continuous)).onTapGesture { if open.contains(item.id) { open.remove(item.id) } else { open.insert(item.id) } }
            .accessibilityElement(children: .combine).accessibilityHint(text.isEmpty ? "" : "Shows all of it")
        case .steps(let steps):
            let shown = open.contains(item.id)
            VStack(alignment: .leading, spacing: 6) {
                Button { if shown { open.remove(item.id) } else { open.insert(item.id) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver").font(.system(size: 11))
                        Text(steps.count == 1 ? (steps[0].name + (steps[0].detail.isEmpty ? "" : "  " + steps[0].detail)) : "\(steps.count) steps").lineLimit(1)
                        if steps.count > 1 { Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)) }
                    }
                    .font(ChatFont.text(13.5)).foregroundStyle(SidraColor.muted).frame(minHeight: 28).contentShape(Rectangle())
                }
                .plainButton().disabled(steps.count == 1)
                .accessibilityLabel(steps.count == 1 ? "\(steps[0].name) \(steps[0].detail)" : "\(steps.count) steps, \(shown ? "shown" : "hidden")")
                if shown, steps.count > 1 {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                        (Text(s.name + "  ").font(ChatFont.text(13, weight: .semibold)) + Text(s.detail).font(SidraFont.mono(12))).foregroundStyle(SidraColor.muted).lineLimit(2)
                            .padding(.leading, 18)
                    }
                }
            }
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(text).font(ChatFont.text(16)).lineSpacing(5).foregroundStyle(SidraColor.textBright).textSelection(.enabled)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SidraColor.hairline))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
    }

    /// The agent's question with its options as buttons; a digit goes to the agent on a tap.
    private func questionCard(_ q: TerminalNote, _ a: MuxSnapshot.Agent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill").font(.system(size: 12))
                Text(q.step.map { "Question \($0.index) of \($0.total)" } ?? "The agent asks").font(SidraFont.ui(12.5, weight: .semibold))
            }
            .foregroundStyle(SidraColor.gold)
            if !q.text.isEmpty {
                Text(q.text).font(ChatFont.text(16, weight: .semibold)).lineSpacing(4).foregroundStyle(SidraColor.textBright).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(q.choices.enumerated()), id: \.offset) { _, c in
                Button { answer(c, of: q, in: a) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text(c.key).font(SidraFont.ui(12.5, weight: .bold)).foregroundStyle(SidraColor.muted)
                            .frame(width: 24, height: 24).background(Color(hex: 0x232a33), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.label).font(ChatFont.text(15.5, weight: .medium)).foregroundStyle(SidraColor.text).multilineTextAlignment(.leading)
                            if let d = c.detail, !d.isEmpty { Text(d).font(ChatFont.text(13.5)).foregroundStyle(SidraColor.muted).multilineTextAlignment(.leading) }
                        }
                        Spacer(minLength: 0)
                        if c.types { Image(systemName: "keyboard").font(.system(size: 13)).foregroundStyle(SidraColor.dim) }
                    }
                    .padding(12).frame(minHeight: 44).background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .gradientBorder(radius: 13, active: q.selected == c.key)
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .plainButton()
                .accessibilityLabel("Option \(c.key): \(c.label)" + (c.detail.map { ". \($0)" } ?? ""))
                .accessibilityIdentifier("agent-chat-option-\(c.key)")
            }
        }
        .padding(14)
        .background(SidraColor.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SidraColor.hairline2))
    }

    /// The pictures of the last rows: the ones that load without a tap.
    private var recent: Set<String> { Self.recentPictures(items) }
    nonisolated static func recentPictures(_ items: [ChatItem], rows: Int = 8, most: Int = 6) -> Set<String> {
        Set(items.suffix(rows).flatMap(\.attachments).filter(ChatItem.isImage).suffix(most))
    }

    /// A file the agent made: a picture shows inline, another file is fetched on a tap and then saved or shared.
    /// What shows follows what the fetch gave, not the file's name: a picture that does not decode is a file to save.
    @ViewBuilder private func attachment(_ path: String) -> some View {
        let name = (path as NSString).lastPathComponent, picture = ChatItem.isImage(path), symbol = picture ? "photo" : "doc"
        switch files[path] {
        case .image(let img, let full):
            Button { viewing = ViewedImage(path: path, image: PlatformImage(data: full) ?? img) } label: {
                Image(platformImage: img).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SidraColor.hairline2))
                    .frame(maxWidth: 320, maxHeight: 240, alignment: .leading)   // the border on the picture, not on the box
            }
            .plainButton().accessibilityLabel("Picture \(name). Opens full size.")
            .contextMenu { again(path) }
        case .file(let url):
            chip(name, symbol, note: path) { ShareLink(item: url) { Label("Save", systemImage: "square.and.arrow.down").font(SidraFont.ui(13, weight: .semibold)) }.tint(SidraColor.jade) }
                .eyeTarget(RoundedRectangle(cornerRadius: SidraRadius.tab, style: .continuous))
                .onTapGesture { previewing = url }
                .accessibilityAddTraits(.isButton).accessibilityHint("Opens the preview")
                .contextMenu { again(path) }
        case .missing:
            // The answer outlives this view now, so a file that comes later needs a way in.
            chip(name, symbol, note: "Not on the machine, or larger than 25 MB") {
                again(path).labelStyle(.titleAndIcon).font(SidraFont.ui(13, weight: .semibold))
                    .plainButton().foregroundStyle(SidraColor.jade).frame(minHeight: 44).contentShape(Rectangle())
                    .accessibilityLabel("Load \(name) again")
            }
        case .loading: chip(name, symbol, note: path) { ProgressView().controlSize(.small) }
        case nil:
            // Only the newest pictures load by themselves: a long session has dozens, a megabyte each.
            if picture, recent.contains(path) {
                chip(name, symbol, note: path) { ProgressView().controlSize(.small) }.task { await fetch(path) }
            } else if picture {
                chip(name, symbol, note: path) {
                    Button { Task { await fetch(path) } } label: { Label("Show", systemImage: "photo").font(SidraFont.ui(13, weight: .semibold)) }
                        .plainButton().foregroundStyle(SidraColor.jade).frame(minHeight: 44).contentShape(Rectangle())
                        .accessibilityLabel("Show the picture \(name)")
                }
            } else {
                chip(name, symbol, note: path) {
                    Button { Task { await fetch(path) } } label: { Label("Download", systemImage: "arrow.down.circle").font(SidraFont.ui(13, weight: .semibold)) }
                        .plainButton().foregroundStyle(SidraColor.jade).frame(minHeight: 44).contentShape(Rectangle())
                        .accessibilityLabel("Download \(name)")
                }
            }
        }
    }

    private func chip<Trailing: View>(_ name: String, _ symbol: String, note: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(SidraColor.muted)
                .frame(width: 34, height: 34).background(Color(hex: 0x232a33), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(ChatFont.text(14.5, weight: .medium)).foregroundStyle(SidraColor.text).lineLimit(1).truncationMode(.middle)
                Text(note).font(SidraFont.mono(11)).foregroundStyle(SidraColor.dim).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 12).frame(minHeight: 54).frame(maxWidth: 420)
        .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(SidraColor.hairline))
    }

    private func composer(_ a: MuxSnapshot.Agent) -> some View {
        let name = CodingAgent.all.first { $0.id == a.agent }?.name ?? a.agent
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(answered != nil ? "Type your answer" : "Reply to \(name)", text: $draft, axis: .vertical).lineLimit(1...6).textFieldStyle(.plain)
                .font(ChatFont.text(16)).foregroundStyle(SidraColor.textBright).tint(SidraColor.jade).focused($typing)
                .onSubmit { send(a) }.padding(.vertical, 8).accessibilityIdentifier("agent-chat-field")
            #if os(iOS)
            if typing, Platform.isPhone {
                Button { typing = false } label: {
                    Image(systemName: "keyboard.chevron.compact.down").font(.system(size: 16)).foregroundStyle(SidraColor.muted)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .plainButton().padding(.vertical, -5).accessibilityLabel("Hide the keyboard").accessibilityIdentifier("agent-chat-hide-keyboard")
            }
            #endif
            Button { send(a) } label: {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(Color(hex: 0x06140e))
                    .frame(width: 34, height: 34).background(SidraColor.jade.opacity(empty ? 0.35 : 1), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .plainButton(Circle().inset(by: 5)).padding(-5).disabled(empty).accessibilityLabel("Send").accessibilityIdentifier("agent-chat-send")
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 5)
        .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(SidraColor.hairline2))
        .frame(maxWidth: 760).padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
    }

    private func send(_ a: MuxSnapshot.Agent) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let m = monitor else { return }
        draft = ""; pending = text; failed = nil; atEnd = true
        place.scrollTo(edge: .bottom)
        Task {
            // herdr types the text into the agent's own prompt and presses Return: the same as typing in the terminal.
            if await m.broadcast(app, text, to: [a.pane_id])?.isEmpty != true { pending = nil; draft = text; failed = "The agent did not take the text. Try again, or use the terminal." }
            await load()
        }
    }
}

/// Links in an answer's flowing text (2026-12-06: hard to hit on Apple Vision Pro, and a bare address was no link at all).
enum ChatLinks {
    private static let bare = try! NSRegularExpression(pattern: #"https?://[^\s<>"`]+"#)

    /// Markdown makes a link only of "[text](url)"; an agent mostly writes the bare address. Every link is underlined.
    static func marked(_ text: AttributedString) -> AttributedString {
        var a = text
        let s = String(a.characters)
        for m in bare.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s) else { continue }
            // Trailing punctuation is not part of the link; a ")" only when it has no "(" to close. As in the terminal.
            var t = s[r]
            while let last = t.last, ".,;:!?]>'\")*_".contains(last),
                  last != ")" || t.filter({ $0 == ")" }).count > t.filter({ $0 == "(" }).count { t.removeLast() }
            guard let url = URL(string: String(t)), let at = Range<AttributedString.Index>(t.startIndex..<t.endIndex, in: a),
                  a[at].runs.allSatisfy({ $0.link == nil }) else { continue }
            a[at].link = url
        }
        for r in a.runs.filter({ $0.link != nil }).map(\.range) { a[r].underlineStyle = .single }
        return a
    }

    /// Where each link was laid out, with room around its letters: one rectangle per line it runs over.
    static func spots(_ layouts: Text.LayoutKey.Value, in geo: GeometryProxy) -> [(url: URL, rect: CGRect)] {
        layouts.flatMap { l in
            let o = geo[l.origin]
            return l.layout.flatMap { $0 }.compactMap { run in
                run[Target.self].map { ($0.url, run.typographicBounds.rect.offsetBy(dx: o.x, dy: o.y).insetBy(dx: -4, dy: -3)) }
            }
        }
    }

    struct Target: TextAttribute { let url: URL }
}

extension Text {
    /// The text with each link as its own piece, marked so that `linkTargets` finds where it was laid out.
    init(links a: AttributedString) {
        self = a.runs.reduce(Text(verbatim: "")) { t, run in
            let piece = Text(AttributedString(a[run.range]))
            return t + (run.link.map { piece.customAttribute(ChatLinks.Target(url: $0)) } ?? piece)
        }
    }
}

extension View {
    /// A clear button over every link of a `Text(links:)`, larger than the letters. On Apple Vision Pro it lights up
    /// under the eyes, so you can tell that a pinch opens the link.
    func linkTargets() -> some View {
        overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            GeometryReader { geo in
                ForEach(Array(ChatLinks.spots(layouts, in: geo).enumerated()), id: \.offset) { _, s in
                    LinkSpot(url: s.url).frame(width: s.rect.width, height: s.rect.height).position(x: s.rect.midX, y: s.rect.midY)
                }
            }
        }
    }
}

private struct LinkSpot: View {
    let url: URL
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button { openURL(url) } label: { Color.clear.contentShape(Rectangle()) }
            .plainButton(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)   // the text's own link is the one VoiceOver reads
    }
}

/// An answer laid out block by block: room between paragraphs, hanging list marks, code with its language and Copy.
private struct ChatAnswer: View {
    let text: String

    /// Inline Markdown, with `code` in the mono font on a darker ground.
    private func inline(_ s: String) -> AttributedString {
        var a = ChatLinks.marked(inlineMD(s))
        let code = a.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for r in code {
            a[r].font = SidraFont.mono(14)
            a[r].backgroundColor = Color(hex: 0x232a33)
            a[r].foregroundColor = SidraColor.textBright
        }
        return a
    }

    private func words(_ s: String) -> some View {
        Text(links: inline(s)).font(ChatFont.text(16)).lineSpacing(6).foregroundStyle(SidraColor.text).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).linkTargets()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(ChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let t): words(t)
                case .heading(let t):
                    Text(links: inline(t)).font(ChatFont.text(19, weight: .bold)).foregroundStyle(SidraColor.textBright)
                        .fixedSize(horizontal: false, vertical: true).linkTargets().padding(.top, 6).accessibilityAddTraits(.isHeader)
                case .item(let mark, let t):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(mark).font(ChatFont.text(16, weight: .medium)).foregroundStyle(SidraColor.muted).frame(minWidth: 18, alignment: .trailing)
                        words(t)
                    }
                    .padding(.top, -6)   // items of one list sit closer than paragraphs
                case .code(let language, let code): CodeBlock(language: language, code: code)
                case .table(let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { r, cells in
                                GridRow {
                                    ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                        Text(links: inline(cell)).font(ChatFont.text(14.5, weight: r == 0 ? .bold : .regular)).foregroundStyle(r == 0 ? SidraColor.textBright : SidraColor.text).linkTargets()
                                    }
                                }
                                if r == 0 { Divider().overlay(SidraColor.hairline2) }
                            }
                        }
                        .padding(12)
                    }
                    .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }
}

/// A code section: its language, Copy, and the code in the terminal's font. Long lines scroll sideways.
private struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(SidraFont.mono(11.5)).foregroundStyle(SidraColor.muted)
                Spacer()
                Button {
                    Platform.pasteString = code; copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(SidraFont.ui(12, weight: .semibold))
                        .foregroundStyle(copied ? SidraColor.jade : SidraColor.muted).frame(minWidth: 44, minHeight: 32, alignment: .trailing).contentShape(Rectangle())
                }
                .plainButton().accessibilityLabel(copied ? "Copied" : "Copy the code")
            }
            .padding(.leading, 14).padding(.trailing, 10)
            .background(SidraColor.raised)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(SidraFont.mono(13)).lineSpacing(4).foregroundStyle(SidraColor.terminalText).textSelection(.enabled).padding(14)
            }
        }
        .background(SidraColor.ground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SidraColor.hairline2))
    }
}
