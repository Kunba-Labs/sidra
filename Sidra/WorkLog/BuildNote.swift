import SwiftUI
import CryptoKit
import SidraDesign
import SidraWorkLog

/// The note at the orb's corner when an agent's turn ended with a build or a preview (design: "Sidra: builds and
/// previews in a turn", 2026-12-11). It asks for nothing: a plain icon at the right edge. A tap opens
/// its row, a tap on the text or the icon there installs or opens, and the cross closes the note. The newest turn with news shows; a later one takes its place.
struct BuildNote: View {
    /// `agent`: the agent the note came from (its session id, else its pane), so the note goes with the agent
    /// when the agent moves to another space. Nil in a note saved before 2026-12-11.
    struct Note: Equatable, Codable { let turn: Int; let project: String; let targets: [TurnBuilds.Target]; var agent: String? = nil }

    /// The newest note seen, and the turn of the note the user closed (that one and the older ones stay away),
    /// for each Substrate account and herdr space: turn numbers of one server say nothing about another.
    /// An agent's list entry holds only its last turn, so a later turn without a build would take the note away;
    /// it stays here until a newer build or the cross.
    /// Both are saved, so a note that was not closed is there again after a restart.
    @MainActor @Observable final class Kept {
        static let shared = Kept()
        var notes: [String: Note] = UserDefaults.standard.data(forKey: "sidra.buildNote.kept").flatMap { try? JSONDecoder().decode([String: Note].self, from: $0) } ?? [:] {
            didSet { UserDefaults.standard.set(try? JSONEncoder().encode(notes), forKey: "sidra.buildNote.kept") }
        }
        /// The builds the user closed, by `stamp`: a closed version stays closed after a restart of the app or of
        /// the agent, and when a later turn reports the same build again (2026-12-11).
        /// ponytail: the newest 300 are kept; an older closed build could show once more.
        var closedBuilds: [String] = UserDefaults.standard.stringArray(forKey: "sidra.buildNote.closedBuilds") ?? [] {
            didSet { UserDefaults.standard.set(closedBuilds, forKey: "sidra.buildNote.closedBuilds") }
        }
        var closed: [String: Int] = (UserDefaults.standard.dictionary(forKey: "sidra.buildNote.closed") as? [String: Int]) ?? [:] {
            didSet { UserDefaults.standard.set(closed, forKey: "sidra.buildNote.closed") }
        }
    }
    nonisolated static func keep(_ old: Note?, _ new: Note?) -> Note? { (new?.turn ?? 0) >= (old?.turn ?? 0) ? (new ?? old) : old }

    #if os(visionOS)
    /// Apple Vision Pro: the note is in the header of a pane window and is about that window's space
    /// (2026-12-11: "updates are window specific").
    let pane: VisionPane
    #else
    @Environment(AppModel.self) private var app
    #endif
    @State private var store = WorkLogStore.shared
    @State private var kept = Kept.shared
    /// The signed-in Substrate account, as a key: its server and a mark of its token. Nil while signed out.
    private var account: String? { store.activeLive.map { $0.client.base.absoluteString + "#" + SHA256.hash(data: Data(($0.client.token ?? "").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() } }
    /// Target name → the build id its link has now, for the turn in `checked`.
    @State private var now: [String: String] = [:]
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var checked = ""
    @State private var copiedRow: String?
    /// The target whose row is open.
    @State private var open: String?

    /// The newest turn that built something or failed to, unless the user closed it. With `device`, only the
    /// targets for it count: a build for another kind of device is not shown (2026-12-11).
    nonisolated static func pick(_ lasts: [(turn: Int, project: String, text: String)], closed: Int, device: String? = nil) -> Note? {
        lasts.filter { $0.turn > closed }.sorted { $0.turn > $1.turn }.lazy.compactMap { l -> Note? in
            guard let news = TurnBuilds.split(l.text).builds?.news.filter({ t in device.map { shows(t, on: $0) } ?? true }), !news.isEmpty else { return nil }
            return Note(turn: l.turn, project: l.project, targets: news)
        }.first
    }

    /// A preview shows on every device. An app build shows on the device it is for, by the same platform names
    /// as `installAction(on:)` (ios is iPhone and iPad). A build that names no platform shows everywhere.
    nonisolated static func shows(_ t: TurnBuilds.Target, on device: String) -> Bool {
        guard t.kind != "web", let p = t.platform, !p.isEmpty else { return true }
        return p == device
    }

    nonisolated static var device: String {
        #if os(visionOS)
        "visionos"
        #elseif targetEnvironment(macCatalyst) || os(macOS)
        "macos"
        #else
        "ios"
        #endif
    }

    enum Action: Equatable { case install(URL), newer(URL, String), link(URL), preview(URL), copy(URL), failed, none }

    /// What the row's button does. `now`: the build id the link has at this moment, when it was read.
    nonisolated static func action(_ t: TurnBuilds.Target, device: String, now: String?) -> Action {
        if t.status == "failed" { return .failed }
        if t.kind == "web" { return t.previewLink.map(Action.preview) ?? .none }
        guard let link = t.installLink else { return .none }
        guard let open = t.installAction(on: device) else { return .copy(link) }
        if let now, let built = t.build, !built.isEmpty, now != built { return .newer(open, now) }
        return t.isManifest ? .install(open) : .link(open)
    }

    /// One target's state in words, for the icon's label.
    nonisolated static func state(_ t: TurnBuilds.Target, _ act: Action) -> String {
        if act == .failed { return t.kind == "web" ? "preview failed" : "build failed" }
        if case .newer = act { return "newer build" }
        return t.kind == "web" ? "preview ready" : "build ready"
    }

    nonisolated static func head(_ n: Note, newer: Bool) -> (text: String, color: Color) {
        let web = n.targets.allSatisfy { $0.kind == "web" }
        let failed = n.targets.filter { $0.status == "failed" }.count, ready = n.targets.count - failed
        // Some ready and some failed: the line says both, so a failure does not hide the builds you can use.
        if failed > 0, ready > 0 { return ("\(ready) ready, \(failed) failed", SidraColor.yellow) }
        if failed > 0 { return (web ? "Preview failed" : "Build failed", SidraColor.red) }
        if newer { return ("Newer build", SidraColor.gold) }
        return (web ? "Preview ready" : "Build ready", SidraColor.jade)
    }

    /// The herdr space you look at, with its monitor: the note is about that project only (2026-12-11: "only the
    /// builds for the current tab"). Nil on a tab without a herdr space: the note then stays away.
    private var located: (monitor: MuxMonitor, space: MuxSnapshot.Workspace)? {
        #if os(visionOS)
        guard pane.rex != true else { return nil }
        let m = VisionMonitors.shared.monitor(pane)
        return m.snapshot?.workspaces.first { $0.id == pane.space }.map { (m, $0) }
        #else
        let ws = app.workspace
        // The activity board is in front: no tab shows, so no tab's build does. Before (2026-12-16) the note of the
        // tab you came from stayed over the board.
        guard !ws.boardOpen, let tab = ws.tabs.first(where: { $0.id == ws.activeTabID }) else { return nil }
        // The pane with the focus first: a tab can hold more than one herdr pane.
        for pane in tab.panes.sorted(by: { a, _ in a.id == tab.focusedPaneID }) {
            guard let m = MuxMonitors.shared.monitor(for: pane, app: app), let s = m.snapshot, let space = HerdrHost.front(s, shown: nil) else { continue }
            return (m, space)
        }
        return nil
        #endif
    }
    /// A work-log agent is a herdr agent of the space when their session ids are the same. Only while herdr has
    /// no session id for its agent yet, the pane decides: herdr's pane id (the relay reports it unchanged) and the
    /// pane's folder, which must hold the agent's folder or lie in it. The folder keeps a pane with the same id
    /// on another machine apart; the app has no map from Substrate's machine id to a herdr host.
    nonisolated static func sameAgent(pane: String, session: String?, cwd: String?, in space: [(pane: String, session: String?, cwd: String?)]) -> Bool {
        space.contains { h in
            if let s = h.session { return s == session }
            guard h.pane == pane, let a = cwd, let b = h.cwd else { return false }
            return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
        }
    }
    private var liveAgents: [LiveAgent] { store.activeLive?.agents?.agents ?? [] }
    /// The work-log agents in the space in front.
    private var spaceAgents: [LiveAgent] {
        guard let f = located, let snap = f.monitor.snapshot else { return [] }
        let folder = Dictionary((snap.panes ?? []).map { ($0.pane_id, $0.cwd) }, uniquingKeysWith: { a, _ in a })
        let space = snap.agents.filter { $0.workspace_id == f.space.id }.map { (pane: $0.pane_id, session: $0.agent_session?.value, cwd: folder[$0.pane_id] ?? nil) }
        return (store.activeLive?.agents?.agents ?? []).filter { Self.sameAgent(pane: $0.pane_id, session: $0.session_id, cwd: $0.cwd, in: space) }
    }
    /// What a closed build is known by: the account, the target (name, kind, platform) and its build id. A target without
    /// a build id, such as a preview, is known by its turn.
    nonisolated static func stamp(_ t: TurnBuilds.Target, turn: Int, account: String, build: String?? = nil) -> String {
        let build = (build ?? t.build).flatMap { $0.isEmpty ? nil : $0 } ?? "turn \(turn)"
        return [account, t.id, build].joined(separator: "|")   // name, kind and platform: a link or a version text can change, the build id says which build it is
    }
    /// A note without the builds the user closed; nil when none is left.
    nonisolated static func open(_ n: Note, closed: Set<String>, account: String) -> Note? {
        let left = n.targets.filter { !closed.contains(stamp($0, turn: n.turn, account: account)) }
        return left.isEmpty ? nil : Note(turn: n.turn, project: n.project, targets: left, agent: n.agent)
    }
    /// An agent by its session id; without one, by its machine and pane (a pane id alone repeats across machines).
    private func name(_ a: LiveAgent) -> String { a.session_id ?? paneName(a) }
    private func paneName(_ a: LiveAgent) -> String { (a.machine_id ?? "") + "/" + a.pane_id }
    /// A note saved before 2026-12-11 (one for the account, no agent in it), as the note of the agent that has its
    /// project: only the targets for this device. Nil when it is another project's, or nothing is left.
    nonisolated static func moved(_ old: Note, toAgent agent: String, ofProject project: String, device: String) -> Note? {
        let mine = old.targets.filter { shows($0, on: device) }
        return old.project == project && !mine.isEmpty ? Note(turn: old.turn, project: old.project, targets: mine, agent: agent) : nil
    }
    /// Where an agent's kept note and closed turn are saved: the account and the agent. Saved for the agent, not
    /// for the space, so a note goes with its agent when the agent moves to another space.
    private func key(_ agent: String?) -> String? { if let account, let agent { account + "|" + agent } else { nil } }
    /// The build of an agent's last turn, for this device.
    private func seen(_ a: LiveAgent) -> Note? {
        guard let l = a.last, let text = l.text else { return nil }
        var n = Self.pick([(l.turn_id, a.logProject?.name ?? a.title ?? a.agent, text)], closed: 0, device: Self.device)
        n?.agent = name(a)
        return n
    }
    /// The newest note of the agents in the space in front that the user did not close.
    private var note: Note? {
        guard let account else { return nil }
        let shut = Set(kept.closedBuilds)
        return spaceAgents.compactMap { a -> Note? in
            guard let k = key(name(a)) else { return nil }
            // A saved note counts while the agent still works on its project: an agent that went to another
            // project does not bring the old project's build along.
            let old = kept.notes[k].flatMap { $0.project == (a.logProject?.name ?? a.title ?? a.agent) ? $0 : nil }
            return Self.keep(old, seen(a)).flatMap { $0.turn > (kept.closed[k] ?? 0) ? $0 : nil }
        }.compactMap { Self.open($0, closed: shut, account: account) }.max { $0.turn < $1.turn }   // closed builds go first, so an older open note still shows
    }
    /// The system took this build's install link: the build counts as closed, the other targets of the note stay.
    /// `build`: the id that goes to the installer, which for a newer build is not the one the turn made. Both are
    /// closed, so the icon goes now and a later turn that reports the newer build does not bring it back.
    /// A link the system could not open closes nothing: the icon stays for another try.
    private func installed(_ t: TurnBuilds.Target, build: String?) {
        guard let account, let n = note else { return }
        open = nil
        let stamps = Set([t.build, build]).map { Self.stamp(t, turn: n.turn, account: account, build: $0) }
        kept.closedBuilds = Array((kept.closedBuilds + stamps).suffix(300))
    }
    private func close(_ n: Note) {
        guard let account else { return }
        kept.closedBuilds = Array((kept.closedBuilds + n.targets.map { Self.stamp($0, turn: n.turn, account: account) }).suffix(300))
        if let k = key(n.agent) { kept.closed[k] = n.turn }
    }
    private func keepSeen() {
        guard let account else { return }
        // Every agent, not only the ones in view: a build in a space you did not open yet is kept for when you do.
        for a in liveAgents {
            guard let k = key(name(a)) else { continue }
            // An agent that had no session id was saved by its pane: its note and closed turn move to the session.
            if a.session_id != nil, let p = key(paneName(a)), p != k {
                if let n = kept.notes[p] { kept.notes[k] = Self.keep(kept.notes[k], Note(turn: n.turn, project: n.project, targets: n.targets, agent: name(a))) }
                if let c = kept.closed[p] { kept.closed[k] = max(c, kept.closed[k] ?? 0) }
                kept.notes[p] = nil; kept.closed[p] = nil
            }
            let project = a.logProject?.name ?? a.title ?? a.agent
            if let old = kept.notes[account], old.project == project {
                if kept.notes[k] == nil { kept.notes[k] = Self.moved(old, toAgent: name(a), ofProject: project, device: Self.device) }
                if kept.closed[k] == nil, let c = kept.closed[account] { kept.closed[k] = c }
                kept.notes[account] = nil; kept.closed[account] = nil
            }
            if let n = seen(a) { kept.notes[k] = Self.keep(kept.notes[k], n) }
        }
        // ponytail: the notes of agents that are gone are dropped here, so the saved list does not grow for ever.
        if !liveAgents.isEmpty {
            let alive = Set(liveAgents.compactMap { key(name($0)) } + [account])
            for k in kept.notes.keys where k.hasPrefix(account) && !alive.contains(k) { kept.notes[k] = nil; kept.closed[k] = nil }
        }
    }

    var body: some View {
        Group {
            if let n = note {
                let acts = n.targets.map { Self.action($0, device: Self.device, now: now[$0.id]) }
                // Small by default (2026-12-11: "taking too much visual weight"): the app's icon with a dot. A tap
                // opens the row with the name and the action; a tap on the icon then does the action.
                Group {
                    #if os(visionOS)
                    // In the window's header, beside its buttons: the icon, and the row in a popover under it.
                    let icons = HStack(spacing: 8) {
                        ForEach(Array(zip(n.targets, acts)), id: \.0.id) { t, act in
                            dot(t, act, label: "\(t.name), \(n.project): \(Self.state(t, act))")
                                .popover(isPresented: Binding(get: { open == t.id }, set: { if !$0, open == t.id { open = nil } })) {
                                    row(t, act) { close(n) }.padding(14)
                                }
                        }
                    }
                    // Up to four fit a narrow window's header; more scroll sideways in the same space.
                    if n.targets.count > 4 { ScrollView(.horizontal, showsIndicators: false) { icons }.frame(width: 4 * Self.side + 3 * 8) } else { icons }
                    #else
                    VStack(alignment: .trailing, spacing: 8) {
                        ForEach(Array(zip(n.targets, acts)), id: \.0.id) { t, act in
                            if open == t.id { row(t, act) { close(n) } }
                            else { dot(t, act, label: "\(t.name), \(n.project): \(Self.state(t, act))") }
                        }
                    }
                    #endif
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: open)
                .transition(.scale(scale: 0.3, anchor: .trailing).combined(with: .opacity))
                .accessibilityIdentifier("buildnote")
                // A turn number alone repeats across accounts. The phase is in the key so the ids are read again
                // each time the app comes to the front: the link can get a newer build while the note stays.
                .task(id: (key(n.agent) ?? "") + "|\(n.turn)|\(phase == .active)") { if phase == .active { await check(n, key: (key(n.agent) ?? "") + "|\(n.turn)") } }
            }
        }
        .onChange(of: liveAgents.compactMap(seen), initial: true) { keepSeen() }
        .onChange(of: liveAgents.map(name)) { keepSeen() }   // an agent appears with no new build: an older saved note still moves to it
        .onChange(of: account) { keepSeen() }   // the same builds under another account are saved for that one too
        // A later build, or another account, starts as the icon again.
        .onChange(of: (key(note?.agent) ?? "") + "|\(note?.turn ?? 0)", initial: true) {
            open = nil
            #if DEBUG
            // -sidra.buildNoteOpen YES: the first row open, for a screenshot (the simulator takes no taps here).
            if UserDefaults.standard.bool(forKey: "sidra.buildNoteOpen") { open = note?.targets.first?.id }
            #endif
        }
    }

    /// The closed state: the icon alone, with no badge (2026-12-17: "hide the yellow download icon, show that icon
    /// when we tap once"). The open row shows what a tap does. Only a failure keeps its red mark here.
    private func dot(_ t: TurnBuilds.Target, _ act: Action, label: String) -> some View {
        // Round, solid and the size of the microphone and keyboard buttons (2026-12-11).
        return Button { open = t.id } label: {
            icon(t)
                .overlay(alignment: .topTrailing) {
                    if act == .failed {
                        Image(systemName: "exclamationmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(SidraColor.ground)
                            .frame(width: 18, height: 18).background(SidraColor.red, in: Circle()).overlay(Circle().strokeBorder(SidraColor.ground, lineWidth: 2))
                    }
                }
                .shadow(color: .black.opacity(0.45), radius: 12, y: 6).contentShape(Circle())
        }
        .plainButton(Circle()).eyeTarget(Circle())
        .accessibilityLabel(label).accessibilityHint("Shows the build").accessibilityIdentifier("buildnote-icon")
    }

    private func row(_ t: TurnBuilds.Target, _ act: Action, close: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(SidraColor.muted).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .plainButton(Circle()).eyeTarget(Circle()).accessibilityLabel("Close this note").accessibilityIdentifier("buildnote-close")
            // The text does the same as the icon at its right (2026-12-17). A row with nothing to do goes back to the icon.
            Button { if let go = run(t, act) { go() } else { open = nil } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(SidraFont.ui(14, weight: .semibold)).foregroundStyle(SidraColor.textBright).lineLimit(1)
                if copiedRow == t.id {
                    Text("Link copied").font(SidraFont.mono(12)).foregroundStyle(SidraColor.jade).lineLimit(1)
                } else if case .newer(_, let id) = act {
                    Text([t.version, "now " + id].compactMap { $0 }.joined(separator: " · ")).font(SidraFont.mono(12)).foregroundStyle(SidraColor.gold).lineLimit(1)
                } else if !t.meta.isEmpty {
                    Text(t.meta).font(SidraFont.mono(12)).foregroundStyle(SidraColor.muted).lineLimit(1).truncationMode(.middle)
                }
                if act == .failed {
                    // The state in words always; the cause after it when the agent gave one.
                    let why = t.note.flatMap { $0.isEmpty ? nil : $0 }
                    Text((t.kind == "web" ? "Preview failed" : "Build failed") + (why.map { ". " + $0 } ?? ""))
                        .font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.trailing, 6).frame(minHeight: 44).contentShape(Rectangle())
            }
            .plainButton().accessibilityHint(said(t, act) ?? "Closes the row")
            button(t, act)
        }
        .padding(.leading, 2).padding(.trailing, 4).padding(.vertical, 4)
        .bubble(28)
        .frame(maxWidth: 320, alignment: .trailing)
    }

    /// The size of the microphone and keyboard buttons; of a header button on Apple Vision Pro.
    private static var side: CGFloat { device == "visionos" ? 44 : 48 }
    /// The platform's logo, dark on a white circle (2026-12-11: "just show the Apple logo, white background, dark
    /// icon"): an app build is the Apple logo, a preview is a globe. The app's own icon is not shown.
    private func icon(_ t: TurnBuilds.Target) -> some View {
        Image(systemName: t.kind == "web" ? "globe" : "apple.logo")
            .font(.system(size: t.kind == "web" ? 21 : 23, weight: .semibold)).foregroundStyle(SidraColor.ground)
            .offset(y: t.kind == "web" ? 0 : -1)   // the logo's leaf makes it look low
            .frame(width: Self.side, height: Self.side).background(.white, in: Circle())
    }

    /// The one control of a row (2026-12-11: "make the right download icon the app icon"): the app's icon, and on
    /// its corner a small badge whose symbol and colour say what a tap does.
    private func badged(_ t: TurnBuilds.Target, _ symbol: String, fill: Color, dark: Bool = true) -> some View {
        icon(t)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: symbol).font(.system(size: 10, weight: .heavy)).foregroundStyle(dark ? SidraColor.ground : SidraColor.textBright)
                .frame(width: 20, height: 20).background(fill, in: Circle()).overlay(Circle().strokeBorder(SidraColor.raised, lineWidth: 2))
                .offset(x: 1, y: 1)
            }
    }

    @ViewBuilder private func button(_ t: TurnBuilds.Target, _ act: Action) -> some View {
        switch act {
        case .failed: badged(t, "exclamationmark", fill: SidraColor.red).accessibilityElement().accessibilityLabel("\(t.name) failed")
        case .none: icon(t).accessibilityHidden(true)
        // Install works at once. When the link's build id arrives and it is a newer one, the badge turns gold.
        // Installed is done with: the icon of that build goes at once, not at the next start (2026-12-11).
        case .install: tap(badged(t, "arrow.down", fill: SidraColor.jade), said(t, act) ?? "", action: run(t, act) ?? {})
        case .newer: tap(badged(t, "arrow.up", fill: SidraColor.gold), said(t, act) ?? "", action: run(t, act) ?? {})
        case .link: tap(badged(t, "arrow.up.right", fill: SidraColor.tabActive, dark: false), said(t, act) ?? "", action: run(t, act) ?? {})
        case .preview: tap(badged(t, "arrow.up.right", fill: SidraColor.jade), said(t, act) ?? "", action: run(t, act) ?? {})
        case .copy: tap(badged(t, "doc.on.doc.fill", fill: SidraColor.tabActive, dark: false), said(t, act) ?? "", action: run(t, act) ?? {})
        }
    }

    /// What a tap does, in words, for VoiceOver: the icon's label and the text's hint. Nil when the row has nothing to do.
    private func said(_ t: TurnBuilds.Target, _ act: Action) -> String? {
        switch act {
        case .failed, .none: nil
        case .install: "Install \(t.name)"
        case .newer(_, let id): "Install the newer build \(id) of \(t.name)"
        case .link: "Open the install link of \(t.name)"
        case .preview: "Open \(t.name) in the browser"
        case .copy: "Copy the install link of \(t.name)"
        }
    }

    /// What a tap on the row does: the icon and the text share it. Nil when the row has nothing to do.
    private func run(_ t: TurnBuilds.Target, _ act: Action) -> (() -> Void)? {
        switch act {
        case .failed, .none: return nil
        case .install(let u): return { openURL(u) { if $0 { installed(t, build: t.build) } } }
        case .newer(let u, let id): return { openURL(u) { if $0 { installed(t, build: id) } } }
        case .link(let u), .preview(let u): return { openURL(u) }
        case .copy(let u): return { Platform.pasteString = u.absoluteString; copied(t.id) }
        }
    }

    /// The confirmation shows on the row itself for two seconds: the note can be on screen where no toast is.
    private func copied(_ id: String) {
        copiedRow = id
        Task { try? await Task.sleep(for: .seconds(2)); if copiedRow == id { copiedRow = nil } }
    }

    private func tap(_ label: some View, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { label.contentShape(Circle()) }.plainButton(Circle()).eyeTarget(Circle()).accessibilityLabel(name)
    }

    /// Where a target gives a build address, read the id its link has now. No address, or no answer: the plain link stays.
    private func check(_ n: Note, key: String) async {
        if key != checked { now = [:]; checked = key }   // another note: its ids start empty; the same note: the old ids stay until the new ones come
        let asks = n.targets.compactMap { t in t.status == "built" ? t.buildLink.map { (t.id, $0) } : nil }
        for (id, url) in asks {
            if let body = await Self.head(of: url, limit: 256), let build = TurnBuilds.buildID(body) { now[id] = build }
        }
    }

    /// The answer of an address when it is at most `limit` bytes. The read stops at the limit: the address comes
    /// from an agent's reply, and its answer can be any size.
    nonisolated static func head(of url: URL, limit: Int) async -> String? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.httpShouldHandleCookies = false
        guard let (bytes, resp) = try? await URLSession.shared.bytes(for: req, delegate: NoRedirect()), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var data = Data()
        do { for try await b in bytes { data.append(b); if data.count > limit { bytes.task.cancel(); return nil } } } catch { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The build address is checked against the install link's host. A redirect would leave that host, so none is followed.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
