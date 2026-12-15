#if os(visionOS)
import SwiftUI
import SidraDesign
import SidraWorkspace
import SidraTerminal
import SidraSSH

/// Apple Vision Pro (2026-11-24): the first window lists the herdr panes running on every machine
/// Sidra knows, by space. A pane opens in a window of its own, so several sit side by side in the room.
/// Each window streams that one pane over its own SSH channel with `herdr terminal session control`
/// (2026-11-25): no herdr client and no shared focus, so windows never move each other.
/// The full Sidra workspace (tabs, settings, connect a machine) stays one window away.
struct VisionScenes: Scene {
    let app: AppModel
    // The size you gave each kind of window (2026-12-05): a window opened again comes back at that size.
    // ponytail: one size per kind, so every pane window opens at the last pane window's size.
    @AppStorage("sidra.vision.size.main") private var mainSize = "560,720"
    @AppStorage("sidra.vision.size.pane") private var paneSize = "1000,680"
    @AppStorage("sidra.vision.size.app") private var appSize = "1100,760"

    var body: some Scene {
        // Single windows (2026-11-26): every pane and workspace window has a Sessions button, and opening
        // a single window brings back the one that was closed instead of stacking a second.
        Window("Sessions", id: "main") {
            VisionSessions().environment(app).visionOpeners(app).remembersSize($mainSize)
        }
        .defaultSize(VisionWindowSize.parse(mainSize))

        WindowGroup(id: "pane", for: VisionPane.self) { $pane in
            if let pane { VisionPaneWindow(pane: pane).environment(app).visionOpeners(app).remembersSize($paneSize) }
        }
        .defaultSize(VisionWindowSize.parse(paneSize))

        // HackerTab, Pipelines, Chess and Substrate: each in a window of its own (2026-11-29), with the same
        // pane it has on iPad. One window per app: picking it again brings that window forward. The iPad workspace
        // window, which held them all in tabs, is gone from Apple Vision Pro.
        WindowGroup(id: "app", for: String.self) { $kind in
            if let kind, let k = NewTabKind(rawValue: kind) { VisionAppWindow(kind: k).environment(app).visionOpeners(app).remembersSize($appSize) }
        }
        .defaultSize(VisionWindowSize.parse(appSize))

        // The voice assistant (spec F22, 2026-11-29): the orb floats in the room with its talk, without a window's glass.
        Window("Voice assistant", id: "assistant") {
            VisionAssistantWindow().environment(app).visionOpeners(app)
        }
        .windowStyle(.plain)
        .defaultSize(width: 520, height: 640)
        .defaultLaunchBehavior(.suppressed)   // restored where it was when it was open; never opened by a launch itself
    }
}

enum VisionWindowSize {
    /// "w,h" as stored; anything else, or a size too small to use, gives a plain default.
    static func parse(_ s: String) -> CGSize {
        let p = s.split(separator: ",").compactMap { Double($0) }
        guard p.count == 2, p[0] >= 300, p[1] >= 300 else { return CGSize(width: 800, height: 600) }
        return CGSize(width: p[0], height: p[1])
    }
}
extension View {
    /// Stores the window's size when you resize it; the scene's default size reads it back.
    func remembersSize(_ stored: Binding<String>) -> some View {
        onGeometryChange(for: CGSize.self) { $0.size } action: { stored.wrappedValue = "\(Int($0.width)),\(Int($0.height))" }
    }
}

/// One herdr pane on one machine: what a pane window streams.
struct VisionPane: Codable, Hashable {
    var host: UUID
    var session: String?
    var pane: String
    var terminal: String
    var space: String
    var label: String
    /// A Rex block (`terminal` is its id, `space` its session); nil for herdr, as windows saved before Rex have it.
    var rex: Bool? = nil
    var target: TerminalTarget { .ssh(hostID: host) }
}

// MARK: - The list

/// Every herdr pane Sidra can reach, by machine and space, with its agent's state. Machines come from
/// the herdr tabs in the saved workspace; connecting one adds such a tab.
struct VisionSessions: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var connecting = false
    @State private var rex = false   // which kind of machine the connect sheet is for
    @State private var settings = false
    @State private var query = ""
    @State private var picking: ActivityBoard.Machine?
    @State private var naming: ActivityBoard.Machine?
    @State private var newName = ""
    @State private var pickedFor: ActivityBoard.Machine?
    @State private var known: Set<String> = []
    @State private var searchFits = true
    /// The window width from which the title, the search field and the three buttons share the bar.
    static let searchInBar: CGFloat = 540

    /// One herdr pane per machine and session, from the saved workspace.
    private var machines: [Pane] {
        var seen = Set<PaneKind>()
        return app.primaryWorkspace.tabs.flatMap(\.panes).filter {
            if $0.kind.multiplexer != nil { return seen.insert($0.kind).inserted }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SidraSpace.gap) {
                    if machines.isEmpty {
                        ContentUnavailableView {
                            Label("No machines", systemImage: "rectangle.stack")
                        } description: {
                            Text("Connect a machine. Its spaces show here, and each one opens in a window of its own.")
                        } actions: {
                            Button("Connect a herdr machine") { connect() }
                            Button("Connect a Rex machine") { connect(rex: true) }
                        }
                    }
                    if !searchFits { BoardSearch(text: $query, prompt: "Search spaces") { openFirst() } }
                    // A voice session holds back what spaces you are not in have for you: here it is, on top.
                    ForEach(Assistant.shared.heldSpaces, id: \.name) { w in
                        Button { Assistant.shared.pick(SpaceRow(name: w.name, status: w.question ? "blocked" : "done", agent: nil)) } label: {
                            Label(w.question ? "\(w.name) has a question" : "\(w.name) finished a turn", systemImage: w.question ? "questionmark.bubble.fill" : "checkmark.circle.fill")
                        }
                        .accessibilityIdentifier("vision-waiting")
                    }
                    // A machine that has no snapshot yet has no squares: say why.
                    ForEach(machines) { pane in
                        if let mux = pane.kind.multiplexer, let m = MuxMonitors.shared.monitor(for: pane, app: app), m.snapshot == nil {
                            if let e = m.error { Label(app.herdrMachineName(mux.target) + ": " + e, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                            else { ProgressView().frame(maxWidth: .infinity) }
                        }
                    }
                    // The iPad's board (2026-12-05): one square per agent, the last turn to end first, then the
                    // spaces with no agent, then New space.
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty, agents.isEmpty, shells.isEmpty {
                        Text("No space matches.").foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                        ForEach(agents) { sq in
                            AgentSquare(square: sq) { open(sq) }
                                .disabled(pane(of: sq) == nil)   // herdr before terminal IDs: nothing to stream
                                .overlay(alignment: .topTrailing) {
                                    if sq.space?.label == Assistant.shared.shownSpace { inFront }
                                }
                        }
                        ForEach(shells) { sh in
                            ShellSquare(shell: sh) { open(sh.monitor, sh.snapshot, sh.space, pane: sh.pane) }
                                .overlay(alignment: .topTrailing) { if sh.space.label == Assistant.shared.shownSpace { inFront } }
                        }
                        newSpaceSquare
                    }
                }
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 20)
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= Self.searchInBar } action: { searchFits = $0 }
            // The model each agent runs, as on the iPad's board: read while the window is open, again when agents come or go.
            .task(id: agents.count) {
                while !Task.isCancelled {
                    for m in ActivityBoard.machines(app: app, store: app.primaryWorkspace) { await m.monitor.loadModels(app) }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            .sheet(item: $picking, onDismiss: { if let m = pickedFor { pickedFor = nil; openNew(m) } }) { m in
                if let s = m.monitor.snapshot { NewSpacePicker(monitor: m.monitor, snapshot: s) { newName = ""; naming = m }.environment(app) }
            }
            .alert("New space", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { m in
                TextField("Name", text: $newName).autocorrectionDisabled()
                Button("Create") {
                    let label = newName.trimmingCharacters(in: .whitespaces)
                    guard !label.isEmpty else { return }
                    Task {
                        if await m.monitor.newSpace(app, label: label, folder: m.monitor.projectRoot + "/" + label) { openNew(m) }
                        else { app.toast("\(m.monitor.adapter.name) did not make the space") }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { m in
                Text("\(m.monitor.adapter.name) makes \(m.monitor.projectRoot)/<name> on \(m.name) and opens a shell there.")
            }
            .navigationTitle(searchFits ? "" : "Sessions")
            // The workspace's other tabs (2026-11-26) float above the window, as the other windows' buttons do:
            // each opens in a window of its own.
            .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
                HStack(spacing: 10) {
                    ForEach(apps) { kind in
                        Button { openApp(kind) } label: {
                            HStack(spacing: 8) { ProcessIcon(kind.icon, size: 24); Text(kind.title) }
                        }
                        .accessibilityIdentifier("vision-app-\(kind.rawValue)")
                    }
                }
                .fixedSize()
                .padding(.horizontal, 14).padding(.vertical, 10)
                .glassBackgroundEffect()
                .padding(.bottom, 8)
            }
            .toolbar {
                // Between the title and the buttons while the window has the width; under the title when it is narrow.
                if searchFits {
                    ToolbarItem(placement: .topBarLeading) {
                        // The bar's own title goes to the middle when an item is before it: the title is drawn here.
                        HStack(spacing: 14) {
                            Text("Sessions").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            BoardSearch(text: $query, prompt: "Search spaces") { openFirst() }.frame(width: 190)
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Voice assistant", systemImage: "waveform") { Assistant.shared.begin(app) }.accessibilityIdentifier("assistant-button")
                    Menu("Connect a machine", systemImage: "plus") {
                        Button("herdr") { connect() }
                        Button("Rex") { connect(rex: true) }
                    }
                    Button("Settings", systemImage: "gearshape") { settings = true }.accessibilityIdentifier("vision-settings")
                }
            }
        }
        .sheet(isPresented: $connecting) { HerdrConnectSheet(rex: rex).environment(app) }
        // Settings here, not in the iPad workspace window: the voice key and the SSH keys are part of the setup.
        .sheet(isPresented: $settings) { SettingsSheet().environment(app).environment(app.primaryWorkspace) }
        #if DEBUG
        .task {
            DemoMode.install(app)
            if CommandLine.arguments.contains("-sidra.visionConnect") { connect() }   // screenshots of the connect sheet
            // -sidra.visionStream <host>,<user>,<session>,<terminal_id>[;<terminal_id>…]: a real machine, trusted on first use, and one
            // pane window streaming that terminal (simulator checks against a scratch herdr session).
            if let a = UserDefaults.standard.string(forKey: "sidra.visionStream")?.split(separator: ",").map(String.init), a.count == 4 {
                let id = UUID(uuidString: "00000000-0000-0000-0000-00000000c0de")!
                app.hosts.upsert(SSHHostProfile(id: id, alias: "check", host: a[0], user: a[1], auth: .key, startupCommand: "", trustOnFirstUse: true))
                for t in a[3].split(separator: ";").map(String.init) {   // several terminal IDs: several windows
                    openWindow(id: "pane", value: VisionPane(host: id, session: a[2], pane: "", terminal: t, space: "", label: "check, " + t))
                }
            }
            // -sidra.assistantDemo <state>: the orb's window with made-up talk. -sidra.assistantSwitch <space>: the
            // assistant's own switch_space after it, which must open that space's window.
            if UserDefaults.standard.string(forKey: "sidra.assistantDemo") != nil {
                openWindow(id: "assistant")
                if let space = UserDefaults.standard.string(forKey: "sidra.assistantSwitch") {
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        let said = await Assistant.shared.run(ToolCall(id: "demo", name: "switch_space", args: ["name": space]))
                        print("assistantSwitch: \(said)")
                    }
                }
            }
            // -sidra.visionApp hackertab,chess: those apps' own windows.
            for k in (UserDefaults.standard.string(forKey: "sidra.visionApp") ?? "").split(separator: ",") { openWindow(id: "app", value: String(k)) }
            // -sidra.visionChat YES: those windows open in the chat view.
            if UserDefaults.standard.bool(forKey: "sidra.visionChat") {
                for id in (UserDefaults.standard.string(forKey: "sidra.visionOpen") ?? "").split(separator: ",") { AgentChats.shared.toggle(stream: "\(DemoMode.hostID)|default|\(id):p1") }
            }
            // -sidra.visionOpen w1,w2 (screenshots): opens those demo spaces' first panes.
            for id in (UserDefaults.standard.string(forKey: "sidra.visionOpen") ?? "").split(separator: ",").map(String.init) {
                openWindow(id: "pane", value: VisionPane(host: DemoMode.hostID, session: nil, pane: id + ":p1", terminal: "term_" + id, space: id, label: id))
            }
        }
        #endif
    }

    private var apps: [NewTabKind] {
        NewTabKind.allCases.filter { ![.herdr, .rex, .ssh].contains($0) }
    }
    private var agents: [ActivityBoard.Square] { ActivityBoard.squares(app: app, store: app.primaryWorkspace).filter { $0.matches(query) } }
    /// The spaces whose shown pane is not an agent's: a plain square each, so every space and its shell can still be opened.
    private var shells: [ShellSquare.Shell] {
        var out: [ShellSquare.Shell] = []
        for m in ActivityBoard.machines(app: app, store: app.primaryWorkspace) {
            guard let s = m.monitor.snapshot else { continue }
            // Also a space with agents, when the pane it shows is a shell: that pane must stay in reach.
            let busy = Set(s.agents.map(\.workspace_id)), agentPanes = Set(s.agents.map(\.pane_id))
            for ws in s.workspaces {
                let shown = s.shownPane(of: ws.id)
                guard !busy.contains(ws.id) || shown.map({ !agentPanes.contains($0.pane_id) }) == true else { continue }
                let sh = ShellSquare.Shell(id: m.id + "|" + ws.id, monitor: m.monitor, snapshot: s, space: ws, machine: m.name, pane: shown)
                if BoardSearch.matches(query, [ws.label, m.name, sh.folder]) { out.append(sh) }
            }
        }
        return out
    }

    private var inFront: some View {
        Text("In front").font(.caption2.weight(.semibold)).foregroundStyle(.tint).padding(10).accessibilityIdentifier("vision-front")
    }

    /// New space as the last square. Several machines: pick one first.
    @ViewBuilder private var newSpaceSquare: some View {
        let all = ActivityBoard.machines(app: app, store: app.primaryWorkspace)
        let label = VStack(spacing: 8) { Image(systemName: "plus").font(.title2); Text("New space").font(.headline) }
            .frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(1, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5])).foregroundStyle(.secondary))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        if all.count == 1 {
            Button { pick(all[0]) } label: { label }.plainButton(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityIdentifier("vision-new-space")
        } else if !all.isEmpty {
            Menu { ForEach(all) { m in Button(m.name) { pick(m) } } } label: { label }.plainButton(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityIdentifier("vision-new-space")
        }
    }

    /// New space for this machine: its spaces now are kept, to tell afterwards which one is new.
    private func pick(_ m: ActivityBoard.Machine) {
        known = Set(m.monitor.snapshot?.workspaces.map(\.id) ?? [])
        pickedFor = m; picking = m
    }
    /// The space made since `pick` opens in its window, as the picker says ("the space opens a shell there").
    private func openNew(_ m: ActivityBoard.Machine) {
        guard let s = m.monitor.snapshot, let ws = s.workspaces.first(where: { !known.contains($0.id) }) else { return }
        known.insert(ws.id)
        open(m.monitor, s, ws, pane: s.shownPane(of: ws.id))
    }

    /// Return in the search field: the first thing shown.
    private func openFirst() {
        // The first one that can open: a square with nothing to stream is skipped.
        if let sq = agents.first(where: { pane(of: $0) != nil }) { open(sq) }
        else if let sh = shells.first(where: { $0.pane?.terminal_id != nil }) { open(sh.monitor, sh.snapshot, sh.space, pane: sh.pane) }
    }
    private func open(_ sq: ActivityBoard.Square) {
        guard let s = sq.monitor.snapshot, let ws = sq.space else { return }
        open(sq.monitor, s, ws, pane: pane(of: sq))
    }
    /// The agent's own pane when it can stream, else the pane its space shows; nil when neither can.
    private func pane(of sq: ActivityBoard.Square) -> MuxSnapshot.PaneInfo? {
        guard let s = sq.monitor.snapshot else { return nil }
        if let p = s.panes.first(where: { $0.pane_id == sq.agent.pane_id }), p.terminal_id != nil { return p }
        return sq.space.flatMap { s.shownPane(of: $0.id) }.flatMap { $0.terminal_id == nil ? nil : $0 }
    }
    private func open(_ m: MuxMonitor, _ s: MuxSnapshot, _ ws: MuxSnapshot.Workspace, pane: MuxSnapshot.PaneInfo?) {
        guard case .ssh(let host) = m.target, let p = pane, let term = p.terminal_id else { return }   // herdr before terminal IDs: nothing to stream
        openWindow(id: "pane", value: VisionPane(host: host, session: m.session, pane: p.pane_id, terminal: term, space: ws.id, label: ws.label, rex: m.adapter.streams ? true : nil))
        Assistant.shared.shownSpace = ws.label   // the space in front, for the grid and for the assistant
    }

    private func openApp(_ kind: NewTabKind) {
        openWindow(id: "app", value: kind.rawValue)
    }

    /// The connect sheet adds its herdr tab to `app.workspace`: point that at the saved workspace first.
    private func connect(rex: Bool = false) {
        self.rex = rex
        app.workspace = app.primaryWorkspace
        connecting = true
    }
}

/// A space with no agent, in the board's square.
private struct ShellSquare: View {
    struct Shell: Identifiable {
        let id: String
        let monitor: MuxMonitor
        let snapshot: MuxSnapshot
        let space: MuxSnapshot.Workspace
        let machine: String
        let pane: MuxSnapshot.PaneInfo?
        var folder: String? { snapshot.folder(of: space.id) }
    }
    let shell: Shell
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HerdrLogoView(name: shell.space.label, image: shell.monitor.logo(for: shell.space), size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shell.space.label).font(SidraFont.ui(14.5, weight: .bold)).foregroundStyle(SidraColor.text).lineLimit(1)
                        Text(shell.machine).font(SidraFont.ui(12)).foregroundStyle(SidraColor.dim).lineLimit(1)
                    }
                }
                Text("Shell").font(SidraFont.ui(11.5)).foregroundStyle(SidraColor.muted)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(SidraColor.tabActive, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(shell.folder ?? "").font(SidraFont.mono(12)).foregroundStyle(SidraColor.muted).lineLimit(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(14)
            .aspectRatio(1, contentMode: .fit)
            .background(SidraColor.raised, in: shape)
            .overlay(shape.strokeBorder(SidraColor.hairline))
            .contentShape(shape)
        }
        .plainButton(shape)
        .disabled(shell.pane?.terminal_id == nil)   // herdr before terminal IDs: nothing to stream
        .accessibilityLabel("\(shell.space.label), \(shell.machine), shell")
    }
}

/// Hands this window's openWindow to the app, so the voice assistant can open a space's window. Every window sets
/// it when it appears: one of them is always up while Sidra shows anything.
private struct VisionOpeners: ViewModifier {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            app.openVisionPane = { [openWindow] pane in openWindow(id: "pane", value: pane) }   // an open one comes forward
            app.openVisionWindow = { [openWindow] id in openWindow(id: id) }
        }
    }
}
extension View {
    func visionOpeners(_ app: AppModel) -> some View { modifier(VisionOpeners(app: app)) }
}

/// The orb in the room: no glass, the orb and its bubbles only. The window stays open when the session ends, with
/// the orb grey (`OrbLayer.parked`): that keeps the place you gave it, in this run and after a restart. The
/// system's close button under it takes it away, and that ends the session (hiding the orb ends the voice, as on iPad).
struct VisionAssistantWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var a = Assistant.shared

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .assistantLayer(app: app)
            // A closed window goes to the background and does not always disappear: both end the session.
            .onChange(of: scenePhase) { _, now in if now == .background { a.windowHidden() } else if now == .active { a.windowShown() } }
            .onDisappear { a.windowHidden() }
    }
}

/// A window's own controls on top of it: its name, what the app adds, Sessions and the voice assistant. No Close:
/// the system's own close button under the window does that (2026-12-03).
private struct WindowHeader<Extra: View>: View {
    let title: String
    @ViewBuilder var extra: () -> Extra
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.headline)
            extra()
            Button("Sessions", systemImage: "list.bullet") { openWindow(id: "main") }.labelStyle(.iconOnly)
            Button("Voice assistant", systemImage: "waveform") { Assistant.shared.begin(app) }.labelStyle(.iconOnly)
        }
        .fixedSize()
        .padding(.horizontal, 18).padding(.vertical, 10)
        .glassBackgroundEffect()
    }
}

/// The app window you used last: it shows the app's sheets (a connect form, an edit form). Every app window
/// listens to the same `app.sheet`; without this they would all open it at once.
@MainActor @Observable
final class VisionFront {
    static let shared = VisionFront()
    var window: String?
}

/// One app in a window of its own: the pane it has on iPad, with its footer, and its header controls on top.
struct VisionAppWindow: View {
    let kind: NewTabKind
    @Environment(AppModel.self) private var app
    /// Made once per account, so the pane keeps its state while the window is open.
    @State private var pane: Pane?
    /// Pipelines: the account shown; nil is the first.
    @State private var account: UUID?
    private var store: WorkspaceStore { app.primaryWorkspace }
    private var hub: PipelinesHub { PipelinesHub.shared }
    private var front: Bool { VisionFront.shared.window == kind.rawValue }

    var body: some View {
        @Bindable var app = app
        Group {
            if let pane {
                let body = PaneBodies.body(for: pane)
                VStack(spacing: 0) {
                    body.content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack(spacing: 8) { body.footer }
                        .padding(.horizontal, 12).frame(height: SidraSpace.paneFooterHeight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidraColor.pane)
        .environment(app).environment(store)
        .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
            WindowHeader(title: kind.title) {
                // Several pipeline accounts: which one this window shows.
                if kind == .pipelines, hub.connections.count > 1 {
                    Picker("Account", selection: $account) {
                        ForEach(hub.connections) { c in Text(hub.label(for: c)).tag(Optional(c.id)) }
                    }
                    .pickerStyle(.menu)
                }
            }
            .environment(app).padding(.bottom, 8)
        }
        .sheet(item: Binding(get: { front ? app.sheet : nil }, set: { app.sheet = $0 }), onDismiss: { app.afterSheetDismiss?(); app.afterSheetDismiss = nil }) { sheet in
            AppSheetView(sheet: sheet).environment(app).environment(store)
        }
        .onAppear { VisionFront.shared.window = kind.rawValue; app.workspace = store }
        .simultaneousGesture(TapGesture().onEnded { VisionFront.shared.window = kind.rawValue })
        .task(id: account) {
            if kind == .pipelines, account == nil { account = hub.connections.first?.id }
            // Substrate has one account: the saved one, or a new one that signs in here.
            let substrate = kind == .substrate ? (SubstrateHub.shared.connections.first ?? SubstrateHub.shared.add()).id : nil
            if let k = kind.ownPane(pipelines: account, substrate: substrate) { pane = Pane(kind: k, title: kind.title) }
        }
    }
}

// MARK: - One pane

/// A window streaming one herdr pane. It holds the pane with `--takeover` (herdr allows one writer per pane)
/// and gives it this window's size; closing the window releases it, and the pane keeps running.
struct VisionPaneWindow: View {
    let pane: VisionPane
    @Environment(AppModel.self) private var app
    @State private var stream: (any TerminalIO)?
    @State private var ended: String?
    @State private var attempt = 0
    @State private var focus = 0
    @State private var prompter = HostKeyPrompter.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    /// Only a window that is connecting asks to trust a host key, so open windows do not all show the same prompt.
    @State private var connecting = false

    /// This window's own SSH connection. OpenSSH serves 10 channels per connection (MaxSessions), and Sidra
    /// shares one per machine, so the 11th pane window on a shared one was refused (found 2026-11-25).
    @State private var connection: SSHConnection?
    @State private var windowOpen = false
    private var monitor: MuxMonitor { VisionMonitors.shared.monitor(pane) }
    @State private var voice = VoiceInput.shared
    @State private var window: PlatformWindow?
    /// The window's width, for the header.
    @State private var width: CGFloat = 1000
    /// What the dictation does while its button is a spinner: getting ready (the microphone prompt, a model) or
    /// writing the words out.
    private var dictationStatus: String? {
        switch voice.phase {
        case .preparing(let what): what
        case .transcribing: "Writing the words…"
        default: nil
        }
    }
    /// This window is the one that dictates.
    private var dictating: Bool { voice.isActive && window != nil && voice.window === window }

    var body: some View {
        ZStack {
            Color(red: 0x12 / 255, green: 0x15 / 255, blue: 0x1a / 255)
            if let stream {
                TerminalPaneView(io: stream, engine: app.terminalEngine, focusToken: focus, onOpenLink: { app.openLink($0) })
                    .id("\(attempt)-\(app.terminalEngine.rawValue)")   // a new surface when the engine setting changes
                    // The terminal's black had square corners inside the round window, so the 10 pt rim ran out at each
                    // corner (2026-12-04). ponytail: 46 pt is the system window's corner; read it if Apple changes it.
                    .clipShape(RoundedRectangle(cornerRadius: 46 - 10, style: .continuous))
                    .padding(10)
                    .simultaneousGesture(TapGesture().onEnded { focus += 1 })
            } else if let ended {
                VStack(spacing: 14) {
                    Text(ended).font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).multilineTextAlignment(.center)
                    Button("Reconnect") { attempt += 1 }.buttonStyle(.sidraPrimary)
                }
                .padding(30)
            } else {
                ProgressView()
            }
        }
        .overlay { if chatOn { AgentChatView(monitor: monitor, agentPane: pane.pane) { AgentChats.shared.close(stream: chatKey) }.environment(app) } }
        // The microphone where iPad has it (2026-12-11): the bottom right corner, and the chat's top corner while the
        // chat shows (under it would be Send). The words float over it.
        .overlay(alignment: chatOn ? .topTrailing : .bottomTrailing) {
            VStack(alignment: .trailing, spacing: 10) {
                if chatOn { micKey; dictationLine } else { dictationLine; micKey }
            }
            .padding(.trailing, 30).padding(.bottom, 30).padding(.top, 30 + 40)   // under the chat's 40 pt header
        }
        // A tap anywhere in the window, on the terminal or on the chat, means you are in this space: what waited
        // here is said now (2026-11-29).
        .simultaneousGesture(TapGesture().onEnded { inFront() })
        // Also without a tap in the terminal: the window that has the keyboard (opened, restored at launch or brought
        // forward) is the assistant's space in front (2026-12-11). A window that only appears is not.
        .background(KeyWindowWatch { inFront() })
        .background(VoiceWindowReader(window: $window).frame(width: 0, height: 0))
        // Esc on a keyboard drops the dictation of this window: the header has no cross for it.
        .background { if dictating { Button("Drop the words") { voice.cancel() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true) } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // In front under the name it was opened with (no snapshot yet), or renamed since: the name follows the space.
        .onChange(of: spaceLabel) { old, new in if let new, Assistant.shared.shownSpace == old ?? pane.label { Assistant.shared.shownSpace = new } }
        .onChange(of: isAgent, initial: true) { syncWheel() }
        .onChange(of: stream.map(ObjectIdentifier.init)) { syncWheel() }
        .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) { header.padding(.bottom, 8) }
        // The project's logo on the window's corner, standing off the glass, so a glance across the room says which app it is.
        .ornament(attachmentAnchor: .scene(.topLeading), contentAlignment: .center) { badge }
        .keyUseConfirmation()   // a key marked confirm-on-use asks here, or a reconnect would wait unseen
        // A first or changed host key asks here too, as the connect sheet does.
        .sheet(item: Binding(get: { connecting ? prompter.pending.map { HostKeyBox(prompt: $0) } : nil }, set: { _ in })) { box in
            HostKeySheet(prompt: box.prompt) { prompter.decide($0) }
        }
        .onAppear { prompter.install() }
        .task(id: attempt) { await connect() }
        // Back from the background (headset off, app left): the SSH stream may have died without a word,
        // leaving a frozen screen that takes no input. Take the pane again.
        .onChange(of: scenePhase) { old, new in if old == .background, new == .active { attempt += 1 } }
        .task { await VisionMonitors.shared.watch(pane, app) }   // the header's agent state, one poll per machine
        .onAppear { windowOpen = true }
        .onDisappear {
            windowOpen = false
            drop()
            let c = connection; connection = nil
            Task { try? await Task.sleep(for: .milliseconds(600)); await c?.disconnect() }   // after the release went out
        }
    }

    private var badge: some View {
        let s = monitor.snapshot
        let ws = s?.workspaces.first { $0.id == pane.space }
        let name = ws?.label ?? pane.label.components(separatedBy: ", ").first ?? pane.label
        let image = ws.flatMap { monitor.logo(for: $0) }
        return HerdrLogoView(name: name, image: image, size: 76)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            .offset(z: 24)
            .accessibilityLabel(name)
    }

    private var header: some View {
        let agent = monitor.snapshot?.agents.first { $0.pane_id == pane.pane }
        // A narrow window (it can be 300 pt wide): the name gets short, the terminal's title goes, and Sessions and
        // Chat move into a menu, so the row stays inside the window. The ornament itself proposes no useful width.
        // The full row is at most about 600 pt wide (names 200 and 140, three buttons), so from 720 pt it fits.
        // The build icons join the row from 880 pt (room for three); under that they have a line of their own.
        let narrow = width < 720, buildsInRow = width >= 880
        return VStack(spacing: 6) {
        HStack(spacing: 10) {
            if let agent { HerdrStatusIcon(status: agent.agent_status, size: 10) }
            Text(pane.label).font(.headline).lineLimit(1).frame(maxWidth: narrow ? 70 : 200)
            if !narrow, let t = agent?.terminal_title_stripped, !t.isEmpty { Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 140) }
            // Chat is the same switch as the footer's Chat button on iPad and iPhone: the agent as a conversation, the
            // stream kept under it. Always there (2026-12-02): it showed only once herdr's list named an agent for this
            // pane, so with a slow or missing list the text view could not be reached. Without an agent the chat says so.
            let sessions = Button("Sessions", systemImage: "list.bullet") { openWindow(id: "main") }
            let chat = Button(chatOn ? "Terminal" : "Chat", systemImage: chatOn ? "terminal" : "text.bubble") { inFront(); AgentChats.shared.toggle(stream: chatKey) }
                .accessibilityLabel(chatOn ? "Show the terminal" : "Show the agent as text").accessibilityIdentifier("chat-mode")
            // The header is an ornament, outside the window's own tap: the session starts for this window's space.
            let assistant = Button("Voice assistant", systemImage: "waveform") { inFront(); Assistant.shared.begin(app) }
            if narrow { Menu("More", systemImage: "ellipsis") { sessions; chat; assistant }.labelStyle(.iconOnly) }
            else { sessions.labelStyle(.iconOnly); chat.labelStyle(.iconOnly) }
            if !narrow { assistant.labelStyle(.iconOnly) }
            // A new build or preview of this window's project (2026-12-11: "in the floating header, updates are window specific").
            if buildsInRow { BuildNote(pane: pane) }
        }
        .fixedSize()   // the ornament proposes little width: keep the title whole
        // Narrow: the row holds the name and the menu (under 300 pt).
        if !buildsInRow { BuildNote(pane: pane) }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .glassBackgroundEffect()
    }

    /// Dictation without the voice assistant (2026-12-11): the round green key of iPad. A tap starts it, a tap again
    /// writes the words into this window's terminal, or into the reply field while the chat shows. It is red while
    /// it records. No cross beside it ("we can just tap the microphone again"): a hold drops the words, Esc does too,
    /// and while it is busy (getting ready, writing the words out) a tap stops the dictation.
    private var micKey: some View {
        let recording = dictating && voice.phase == .recording, busy = dictating && voice.isBusy, failed = dictating && !recording && !busy
        let elsewhere = voice.isActive && !dictating   // another window is dictating
        return Button {
            if busy { voice.cancel() } else { inFront(); if !chatOn { focus += 1 }; voice.toggle(in: window) }   // the chat's reply field keeps the keyboard
        } label: {
            ZStack {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: failed ? "arrow.clockwise" : "mic.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(recording ? Color.white : Color(hex: 0x06140e)) }
            }
            .frame(width: 56, height: 56)
            .background(busy ? SidraColor.raised : recording ? SidraColor.red : SidraColor.jade, in: Circle())
            .contentShape(Circle())
        }
        .plainButton(Circle())
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
        // High priority: a hold is a hold only, its release is not also the button's tap.
        .highPriorityGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in if recording { voice.cancel() } })
        .disabled(elsewhere).opacity(elsewhere ? 0.4 : 1)
        .accessibilityLabel(busy ? "Cancel dictation" : recording ? "Insert the words" : failed ? "Try dictation again" : "Dictate")
        .accessibilityValue(dictationStatus ?? "")
        .accessibilityHint(recording ? "Press and hold to drop the words" : "")
        .accessibilityAction(named: "Drop the words") { voice.cancel() }
        .accessibilityIdentifier("vision-dictate")
    }

    /// While this window dictates: the words so far, the status, or the whole error (it names the remedy). Text
    /// over the microphone on a small dark panel that is as wide as its words. Up to
    /// three lines, the newest words last; a longer dictation loses its start to "…".
    @ViewBuilder private var dictationLine: some View {
        let line: (text: String, color: Color, whole: Bool)? =
            if !dictating { nil }
            else if case .failed(let why) = voice.phase { (why, SidraColor.red, true) }
            else if let status = dictationStatus { (status, .white.opacity(0.8), false) }
            else if !voice.partial.isEmpty { (voice.partial, .white, false) }
            else { nil }
        if let line {
            Text(line.text).font(.title3.weight(.medium)).foregroundStyle(line.color).multilineTextAlignment(.trailing)
                .lineLimit(line.whole ? nil : 3).truncationMode(.head)
                .fixedSize(horizontal: false, vertical: true)
                // A dark grey panel, one step lighter than the terminal: the words read as a caption on it (2026-12-15).
                // Before, they had no panel and only a shadow kept them apart from the terminal's own text.
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(SidraColor.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SidraColor.hairline))
                .frame(maxWidth: min(460, max(200, width - 80)), alignment: .trailing)   // no wider than the window
                .allowsHitTesting(false)
        }
    }

    private var chatKey: String { "\(pane.host)|\(pane.session ?? "default")|\(pane.pane)" }
    private var chatOn: Bool { AgentChats.shared.streams.contains(chatKey) }
    /// An agent runs in this pane: its program scrolls itself, so the wheel goes to it.
    private var isAgent: Bool { monitor.snapshot?.agents.contains { $0.pane_id == pane.pane } == true }
    private func syncWheel() {
        guard let s = stream else { return }
        if isAgent { GhosttyTerminalView.wheelToProgram.insert(ObjectIdentifier(s)) } else { GhosttyTerminalView.wheelToProgram.remove(ObjectIdentifier(s)) }
    }

    /// The window you work in is the space in front: "send this to the agent" goes here.
    private func inFront() {
        // Before the first snapshot (a window restored at launch) the name the window was opened with counts.
        if let label = monitor.snapshot == nil ? pane.label : spaceLabel { Assistant.shared.shownSpace = label }
    }
    private var spaceLabel: String? { monitor.snapshot?.workspaces.first { $0.id == pane.space }?.label }

    /// Releases the pane and lets go of the terminal surface built for this stream (TerminalPaneView keeps one per IO).
    private func drop() {
        if let s = stream { GhosttyTerminalView.wheelToProgram.remove(ObjectIdentifier(s)); TerminalPaneView.forget(s); s.close() }
        stream = nil
    }

    private func connect() async {
        drop(); ended = nil
        #if DEBUG
        if DemoMode.isOn, pane.host == DemoMode.hostID { stream = DemoMode.session(herdr: false); return }
        #endif
        guard let profile = app.hosts.host(pane.host) else { ended = "This machine is no longer in Sidra."; return }
        connecting = true
        defer { connecting = false }
        do {
            // --takeover: a window reopened after a dropped network would otherwise find its own old stream still holding the pane.
            let cmd = Herdr.path + "herdr" + Herdr.sessionArg(pane.session) + " terminal session control " + Herdr.shellQuote(pane.terminal) + " --takeover --cols 100 --rows 32"
            // A profile edited since (user, port, key, jump host) needs a new connection; the old one keeps its own copy.
            if let c = connection, c.profile != profile { let old = c; connection = nil; Task { await old.disconnect() } }
            let conn = connection ?? SSHConnection(profile: profile, jump: profile.jumpHostID.flatMap { app.hosts.host($0) })
            connection = conn
            if pane.rex == true {
                let s: RexPaneStream
                do { s = try await RexPaneStream.open(conn, session: pane.space, block: pane.terminal) } catch {
                    if Task.isCancelled { await conn.disconnect() }
                    throw error
                }
                guard !Task.isCancelled else {
                    s.close()
                    if connection !== conn || !windowOpen { Task { try? await Task.sleep(for: .milliseconds(600)); await conn.disconnect() } }
                    return
                }
                stream = s
                Task { @MainActor in
                    var code: Int?
                    for await c in s.exit { code = c }
                    guard let current = stream as? RexPaneStream, current === s else { return }
                    drop()
                    ended = s.endReason ?? (code.map { "The terminal's program ended with status \($0)." } ?? "The terminal's stream ended.")
                }
                focus += 1
                return
            }
            let channel: PTYSession
            do { channel = try await conn.openShell(cols: 0, rows: 0, command: cmd, exec: true) } catch {
                if Task.isCancelled { await conn.disconnect() }   // closed mid-handshake: nothing else would end it
                throw error
            }
            // The window closed (or reconnected) while the channel opened: hand the pane straight back, and if the
            // window is gone, its connection too (onDisappear may have run before the connection existed).
            guard !Task.isCancelled else {
                HerdrPaneStream(channel).close()
                if connection !== conn || !windowOpen { Task { try? await Task.sleep(for: .milliseconds(600)); await conn.disconnect() } }
                return
            }
            let s = HerdrPaneStream(channel)
            stream = s
            s.onEnd { [weak s] reason in Task { @MainActor in
                guard let s, let current = stream as? HerdrPaneStream, current === s else { return }
                drop()
                ended = reason
            } }
            focus += 1
        } catch {
            ended = describeError(error)
        }
    }
}

/// Calls `onKey` when the window this view is in takes the keyboard, and at once when it already has it.
private struct KeyWindowWatch: UIViewRepresentable {
    let onKey: () -> Void
    func makeUIView(context: Context) -> Probe { Probe(onKey: onKey) }
    func updateUIView(_ v: Probe, context: Context) { v.onKey = onKey }
    final class Probe: UIView {
        var onKey: () -> Void
        private var watches: [NSObjectProtocol] = []
        init(onKey: @escaping () -> Void) { self.onKey = onKey; super.init(frame: .zero); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        deinit { watches.forEach(NotificationCenter.default.removeObserver) }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            watches.forEach(NotificationCenter.default.removeObserver); watches = []
            guard let window else { return }
            let said: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.onKey() } }
            // Not the scene's activation: with Sidra back on the screen every window activates, in no order.
            watches = [NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: window, queue: .main, using: said)]
            // Key before this view was in it: the notification is over. Next turn of the run loop, outside the view update.
            if window.isKeyWindow { DispatchQueue.main.async { [weak self] in if self?.window?.isKeyWindow == true { self?.onKey() } } }
        }
    }
}

/// One snapshot poll per machine for every open pane window's header, running while any window needs it.
@MainActor final class VisionMonitors {
    static let shared = VisionMonitors()
    private var monitors: [String: MuxMonitor] = [:]
    private var users: [String: Int] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    private func key(_ p: VisionPane) -> String { (p.rex == true ? "rex|" : "") + "\(p.host)|\(p.session ?? "default")" }

    func monitor(_ p: VisionPane) -> MuxMonitor {
        if let m = monitors[key(p)] { return m }
        let m = MuxMonitor(adapter: p.rex == true ? RexAdapter() : HerdrAdapter(), target: p.target, session: p.session)
        monitors[key(p)] = m
        return m
    }

    /// Polls while the calling view's task lives; the last window to go stops it.
    func watch(_ p: VisionPane, _ app: AppModel) async {
        let k = key(p), m = monitor(p)
        users[k, default: 0] += 1
        if tasks[k] == nil { tasks[k] = Task { await m.watch(app) } }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }   // sleep wakes when the view's task is cancelled
        users[k, default: 1] -= 1
        if users[k] == 0 { tasks.removeValue(forKey: k)?.cancel(); monitors[k] = nil; users[k] = nil }
    }
}

private struct HostKeyBox: Identifiable { let prompt: HostKeyPrompt; var id: String { "\(prompt.host):\(prompt.port)" } }

/// One herdr pane as a terminal: `terminal session control` on a plain SSH channel. Its stdout is
/// newline-delimited JSON (`terminal.frame` with base64 ANSI that herdr redraws from its own screen,
/// `terminal.closed` with a reason); stdin takes `terminal.input`, `terminal.resize` and `terminal.release`.
final class HerdrPaneStream: TerminalIO, @unchecked Sendable {
    let output: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let channel: PTYSession
    private let lock = NSLock()
    private var size: (Int, Int)?
    private var reason: String?
    /// The last line that was not herdr's JSON: the remote shell's own error ("herdr: command not found").
    private var diagnostic: String?
    private var endHandler: ((String) -> Void)?
    private var finalReason: String?

    /// Called once with why the stream ended (herdr's reason, or what the channel said); right away when it
    /// already has, so a channel that fails before the window registers still shows its error and Reconnect.
    func onEnd(_ handler: @escaping (String) -> Void) {
        let done: String? = lock.withLock {
            if let r = finalReason { return r }
            endHandler = handler; return nil
        }
        if let done { handler(done) }
    }

    init(_ channel: PTYSession) {
        self.channel = channel
        var c: AsyncStream<Data>.Continuation!
        output = AsyncStream(bufferingPolicy: .unbounded) { c = $0 }
        continuation = c
        Task { [weak self] in
            var buffer = Data()
            for await chunk in channel.output {
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    self?.handle(line)
                }
            }
            guard let self else { return }
            self.continuation.finish()
            let text = String(decoding: buffer, as: UTF8.self).replacingOccurrences(of: #"\x{1b}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let (said, diag) = self.lock.withLock { (self.reason, self.diagnostic) }
            let message = Self.describe(said) ?? (!text.isEmpty ? text : diag ?? channel.endReason ?? "The pane's stream ended.")
            let end = self.lock.withLock { () -> ((String) -> Void)? in
                self.finalReason = message
                let cb = self.endHandler; self.endHandler = nil; return cb
            }
            end?(message)
        }
    }

    private func handle(_ line: Data) {
        guard let rec = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = rec["type"] as? String else {
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let plain = text.replacingOccurrences(of: #"\x{1b}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
            if !plain.isEmpty { lock.withLock { diagnostic = plain } }
            return
        }
        switch type {
        case "terminal.frame":
            if let b = rec["bytes"] as? String, let d = Data(base64Encoded: b) { continuation.yield(d) }
        case "terminal.closed":
            lock.withLock { reason = rec["reason"] as? String ?? "closed" }
        default: break
        }
    }

    /// herdr's close reasons in words.
    static func describe(_ reason: String?) -> String? {
        guard let reason else { return nil }
        if reason == "terminal attach taken over" { return "Another window or client took this pane." }
        if reason == "detached" { return "Disconnected from the pane. It is still running." }
        if reason.contains("unknown") || reason.contains("not found") { return "The pane is gone. It was closed on the machine." }
        return reason
    }

    func write(_ data: Data) { send(["type": "terminal.input", "bytes": data.base64EncodedString()]) }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        let changed: Bool = lock.withLock {
            if let s = size, s == (cols, rows) { return false }
            size = (cols, rows); return true
        }
        if changed { send(["type": "terminal.resize", "cols": cols, "rows": rows]) }
    }

    /// Hands the pane back (its size returns to herdr's own clients), then closes the channel.
    func close() {
        send(["type": "terminal.release"])
        let channel = channel
        Task { try? await Task.sleep(for: .milliseconds(300)); channel.close() }
    }

    private func send(_ object: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: object) else { return }
        d.append(10)
        channel.write(d)
    }
}
#endif
