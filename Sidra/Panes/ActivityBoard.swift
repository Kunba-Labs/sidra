import SwiftUI
import SidraDesign
import SidraWorkspace

/// When each herdr agent last ended a turn (went from working to done, idle or waiting), as seen by this app.
/// The board orders by it (2026-11-27: "turn ends"); new output does not move a square.
@MainActor @Observable
final class AgentActivity {
    static let shared = AgentActivity()
    private(set) var ended: [String: Date] = [:]

    static func key(_ monitorKey: String, _ pane: String) -> String { monitorKey + "|" + pane }

    func note(_ monitorKey: String, old: MuxSnapshot?, new: MuxSnapshot) {
        guard let old else { return }   // the first poll is history, not a change
        let before = Dictionary(old.agents.map { ($0.pane_id, $0.agent_status) }, uniquingKeysWith: { a, _ in a })
        for a in new.agents where before[a.pane_id] == .working && a.agent_status != .working {
            ended[Self.key(monitorKey, a.pane_id)] = Date()
        }
    }
}

/// The activity board (2026-11-27): one square per agent on every herdr machine of this window, the last turn
/// to end first. Squares slide to their new place when the order changes. Working agents carry Sidra's gradient
/// edge, ones that wait for you a gold one. A tap opens that agent's tab and focuses it in herdr.
struct ActivityBoard: View {
    @Environment(AppModel.self) private var app
    @Environment(WorkspaceStore.self) private var store
    private let activity = AgentActivity.shared

    struct Square: Identifiable {
        let id: String
        let tab: UUID
        let monitor: MuxMonitor
        let agent: MuxSnapshot.Agent
        let space: MuxSnapshot.Workspace?
        let machine: String
        let ended: Date?
        @MainActor var model: String? { agent.agent_session?.value.flatMap { monitor.models[$0] }.map(MuxMonitor.modelLabel) }
        /// The search field: the space, the machine, the agent, its model and its title line.
        @MainActor func matches(_ query: String) -> Bool {
            BoardSearch.matches(query, [space?.label, machine, agent.agent, model, agent.terminal_title_stripped])
        }
    }

    /// A herdr machine of this window, for New space (2026-11-30): also one with no agent yet.
    struct Machine: Identifiable {
        let tab: UUID
        let monitor: MuxMonitor
        let name: String
        let id: String
        let spaces: Int   // when New space opened, to see afterwards that one was made
    }
    private var machines: [Machine] { Self.machines(app: app, store: store) }
    static func machines(app: AppModel, store: WorkspaceStore) -> [Machine] {
        var seen = Set<String>(), out: [Machine] = []
        for tab in store.tabs {
            for pane in tab.panes {
                guard let target = pane.kind.multiplexer?.target, let m = MuxMonitors.shared.monitor(for: pane, app: app),
                      let s = m.snapshot, seen.insert(m.key).inserted else { continue }
                out.append(Machine(tab: tab.id, monitor: m, name: app.herdrMachineName(target), id: m.key, spaces: s.workspaces.count))
            }
        }
        return out
    }
    /// The machine whose folder picker is up, and the one a new folder is named for.
    @State private var picking: Machine?
    @State private var naming: Machine?
    @State private var newName = ""
    @State private var query = ""

    /// One monitor per machine and session among this window's herdr tabs.
    private var squares: [Square] { Self.squares(app: app, store: store) }

    /// Also the voice assistant's space picker: the same squares, so a space looks the same in both places.
    static func squares(app: AppModel, store: WorkspaceStore) -> [Square] {
        let activity = AgentActivity.shared
        var seen = Set<String>(), out: [Square] = []
        for tab in store.tabs {
            for pane in tab.panes {
                guard let target = pane.kind.multiplexer?.target, let m = MuxMonitors.shared.monitor(for: pane, app: app),
                      seen.insert(m.key).inserted, let s = m.snapshot else { continue }
                for a in s.agents {
                    out.append(Square(id: AgentActivity.key(m.key, a.pane_id), tab: tab.id, monitor: m, agent: a,
                                      space: s.workspaces.first { $0.id == a.workspace_id }, machine: app.herdrMachineName(target),
                                      ended: activity.ended[AgentActivity.key(m.key, a.pane_id)]))
                }
            }
        }
        // Turns seen ending first, newest first; before any is seen, herdr's own order of state changes.
        // ponytail: those numbers count per machine, so two machines interleave by number until their turns end here.
        return out.sorted {
            switch ($0.ended, $1.ended) {
            case let (a?, b?): a > b
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): ($0.agent.state_change_seq ?? 0) > ($1.agent.state_change_seq ?? 0)
            }
        }
    }

    var body: some View {
        let all = squares
        let list = all.filter { $0.matches(query) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Last activity").font(SidraFont.ui(15, weight: .bold)).foregroundStyle(SidraColor.text)
                    Text(list.count < all.count ? "\(list.count) of \(all.count) agents" : all.count == 1 ? "1 agent" : "\(all.count) agents").font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.dim)
                    Spacer()
                    if !Platform.isPhone { BoardSearch(text: $query) { list.first.map(open) }.frame(maxWidth: 320) }
                    newSpaceButton
                }
                if Platform.isPhone { BoardSearch(text: $query) { list.first.map(open) } }
                if !all.isEmpty, list.isEmpty {
                    Text("No agent matches.").font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).padding(.top, 20)
                }
                if all.isEmpty {
                    Text("No agents yet. Connect a machine that runs herdr or Rex: its agents show here, the last turn to end first.")
                        .font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).padding(.top, 20)
                    // The setup from the board itself (2026-12-05): the same connect sheets as the "+" sheet.
                    if machines.isEmpty {
                        HStack(spacing: 8) {
                            Button("Connect herdr") { app.startTab(.herdr) }.buttonStyle(.sidraPrimary).accessibilityIdentifier("board-connect-herdr")
                            Button("Connect Rex") { app.startTab(.rex) }.buttonStyle(.sidraSecondary).accessibilityIdentifier("board-connect-rex")
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Platform.isPhone ? 150 : 190), spacing: 12)], spacing: 12) {
                    ForEach(list) { sq in
                        AgentSquare(square: sq) { open(sq) }
                    }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: list.map(\.id))
            }
            .padding(Platform.isPhone ? 4 : 16)
        }
        .scrollIndicators(.hidden)
        .sheet(item: $picking, onDismiss: { if let m = made { made = nil; if (m.monitor.snapshot?.workspaces.count ?? 0) > m.spaces { store.select(tab: m.tab) } } }) { m in
            if let s = m.monitor.snapshot {
                NewSpacePicker(monitor: m.monitor, snapshot: s) { newName = ""; made = nil; naming = m }.environment(app)
            }
        }
        .alert("New space", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { m in
            TextField("Name", text: $newName).plainTextEntry().autocorrectionDisabled()
            Button("Create") {
                let label = newName.trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { return }
                Task {
                    if await m.monitor.newSpace(app, label: label, folder: m.monitor.projectRoot + "/" + label) { store.select(tab: m.tab) }
                    else { app.toast("herdr did not make the space") }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("\(m.monitor.adapter.name) makes \(m.monitor.projectRoot)/<name> on \(m.name) and opens a shell there.")
        }
        // The model each agent runs (2026-11-28): read from the machines while the board is open.
        .task(id: list.count) {   // again when agents come or go, so a new one gets its model at once
            while !Task.isCancelled {
                var seen = Set<String>()
                for sq in squares where seen.insert(sq.monitor.key).inserted { await sq.monitor.loadModels(app) }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SidraColor.pane, in: RoundedRectangle(cornerRadius: SidraRadius.pane, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SidraRadius.pane, style: .continuous).strokeBorder(SidraColor.hairline))
    }

    /// The machine the picker was opened for: after it closes with one more space, its tab opens.
    @State private var made: Machine?

    /// New space from the board (2026-11-30): the herdr bar's own folder picker. Several machines: pick one first.
    @ViewBuilder private var newSpaceButton: some View {
        let all = machines
        let label = Label("New space", systemImage: "rectangle.stack.badge.plus").font(SidraFont.ui(12.5))
        if all.count == 1 {
            Button { made = all[0]; picking = all[0] } label: { label }
                .buttonStyle(.sidraSecondary).accessibilityIdentifier("board-new-space")
        } else if !all.isEmpty {
            SidraMenu([SidraMenuSection("New space on", all.map { m in SidraMenuItem(m.name, systemImage: "desktopcomputer") { made = m; picking = m } })]) {
                label.foregroundStyle(SidraColor.text).padding(.horizontal, 12).frame(height: 30)
                    .background(SidraColor.raised, in: Capsule())
            }
            .accessibilityIdentifier("board-new-space")
        }
    }

    private func open(_ sq: Square) {
        store.select(tab: sq.tab)   // closes the board
        Task { await sq.monitor.focusAgent(app, pane: sq.agent.pane_id) }
    }
}

/// The search field on top of the grid (2026-12-05). With a keyboard attached it takes the letters at once, no tap
/// first. Return opens the first square; Esc clears.
struct BoardSearch: View {
    @Binding var text: String
    var prompt = "Search"
    let submit: () -> Void
    @FocusState private var focused: Bool

    static func matches(_ query: String, _ fields: [String?]) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || fields.contains { $0?.localizedCaseInsensitiveContains(q) == true }
    }
    private var hasKeys: Bool {
        #if os(macOS)
        true
        #else
        HardwareKeyboard.attached
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(SidraColor.dim)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain).plainTextEntry().autocorrectionDisabled()
                .font(SidraFont.ui(13.5)).foregroundStyle(SidraColor.text)
                .focused($focused).onSubmit(submit)
                .onKeyPress(.escape) { text = ""; return .handled }
                .accessibilityIdentifier("board-search")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(SidraColor.dim) }
                    .plainButton().accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(SidraColor.ground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SidraColor.hairline2))
        .onAppear { focused = hasKeys }
    }
}

struct AgentSquare: View {
    let square: ActivityBoard.Square
    let action: () -> Void

    var body: some View {
        let a = square.agent
        let status = a.agent_status
        let name = square.space?.label ?? a.workspace_id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HerdrLogoView(name: name, image: square.space.flatMap { square.monitor.logo(for: $0) }, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(SidraFont.ui(14.5, weight: .bold)).foregroundStyle(SidraColor.text).lineLimit(1)
                        Text(square.machine).font(SidraFont.ui(12)).foregroundStyle(SidraColor.dim).lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
                    HerdrStatusIcon(status: status, size: 8)
                    Text(HerdrStatusIcon.label(status)).font(SidraFont.ui(11.5)).foregroundStyle(SidraColor.muted)
                }
                .padding(.horizontal, 8).frame(height: 22)
                .background(SidraColor.tabActive, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(a.terminal_title_stripped.flatMap { $0.isEmpty ? nil : $0 } ?? a.agent)
                    .font(SidraFont.mono(12)).foregroundStyle(SidraColor.muted).lineLimit(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack(spacing: 6) {
                    HerdrAgentMark(agent: a.agent, size: 13)
                    if let m = square.model { Text(m).font(SidraFont.ui(11.5, weight: .semibold)).foregroundStyle(SidraColor.muted).lineLimit(1) }
                    Spacer(minLength: 4)
                    if let e = square.ended { Text(e, style: .relative).font(SidraFont.ui(11.5)).foregroundStyle(SidraColor.dim).monospacedDigit().lineLimit(1) }
                }
            }
            .padding(14)
            .aspectRatio(1, contentMode: .fit)
            .background(SidraColor.raised, in: shape)
            // Working: Sidra's gradient (2026-11-27). Waiting for you: the gradient turning around the edge, with a
            // glow, so it is clear you are needed (2026-11-28). Else a hairline.
            .gradientBorder(radius: 14, active: status == .working)
            .overlay { if status == .blocked { NeedsYouBorder(radius: 14) } }
            .contentShape(shape)
        }
        .plainButton()
        .accessibilityLabel("\(name), \(square.machine), \(square.model.map { $0 + ", " } ?? "")\(HerdrStatusIcon.label(status))")
    }
}

/// A thick gradient border that turns around the square, with a soft glow: an agent waits for you.
/// Reduce Motion: the same border, still.
private struct NeedsYouBorder: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(paused: still)) { t in
            let a = Angle.degrees(still ? 0 : t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3 * 360)
            let g = AngularGradient(colors: SidraGradient.stops.map(\.color) + [SidraGradient.stops[0].color], center: .center, angle: a)   // closed loop: no seam
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape.strokeBorder(g, lineWidth: 2.5)
                .background(shape.stroke(g, lineWidth: 6).blur(radius: 8).opacity(0.55))
        }
        .allowsHitTesting(false)
    }
}
