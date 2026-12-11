import SwiftUI
import SidraDesign
import SidraWorkLog

/// The note at the orb's corner when an agent's turn ended with a build or a preview (design: "Sidra: builds and
/// previews in a turn", 2026-12-11). It asks for nothing: one round button for each target, and a cross that
/// closes it. The newest turn with news shows; a later one takes its place.
struct BuildNote: View {
    struct Note: Equatable { let turn: Int; let project: String; let targets: [TurnBuilds.Target] }

    @State private var store = WorkLogStore.shared
    /// The turn of the note the user closed: that one and the older ones stay away.
    @AppStorage("sidra.buildNote.closed") private var closed = 0
    /// Target name → the build id its link has now, for the turn in `checked`.
    @State private var now: [String: String] = [:]
    @State private var checking: Set<String> = []
    @Environment(\.openURL) private var openURL

    /// The newest turn that built something or failed to, unless the user closed it.
    nonisolated static func pick(_ lasts: [(turn: Int, project: String, text: String)], closed: Int) -> Note? {
        lasts.filter { $0.turn > closed }.sorted { $0.turn > $1.turn }.lazy.compactMap { l -> Note? in
            guard let news = TurnBuilds.split(l.text).builds?.news, !news.isEmpty else { return nil }
            return Note(turn: l.turn, project: l.project, targets: news)
        }.first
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

    nonisolated static func head(_ n: Note, newer: Bool) -> (text: String, color: Color) {
        let web = n.targets.allSatisfy { $0.kind == "web" }
        if n.targets.contains(where: { $0.status == "failed" }) { return (web ? "Preview failed" : "Build failed", SidraColor.red) }
        if newer { return ("Newer build", SidraColor.gold) }
        return (web ? "Preview ready" : "Build ready", SidraColor.jade)
    }

    private var note: Note? {
        let agents = store.activeLive?.agents?.agents ?? []
        return Self.pick(agents.compactMap { a in a.last.flatMap { l in l.text.map { (l.turn_id, a.logProject?.name ?? a.title ?? a.agent, $0) } } }, closed: closed)
    }

    var body: some View {
        if let n = note {
            let acts = n.targets.map { Self.action($0, device: Self.device, now: now[$0.name]) }
            let head = Self.head(n, newer: acts.contains { if case .newer = $0 { true } else { false } })
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Circle().fill(head.color).frame(width: 8, height: 8)
                    Text(n.project + " · " + head.text).font(SidraFont.ui(12.5, weight: .semibold)).foregroundStyle(SidraColor.muted).lineLimit(1)
                    Spacer(minLength: 8)
                    Button { closed = n.turn } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(SidraColor.muted).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .plainButton(Circle()).padding(-12).accessibilityLabel("Close this note").accessibilityIdentifier("buildnote-close")
                }
                .padding(.bottom, 8)
                ForEach(Array(zip(n.targets, acts)), id: \.0.id) { t, act in
                    Rectangle().fill(SidraColor.hairline).frame(height: 1)
                    row(t, act)
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            .frame(maxWidth: 340)
            .bubble(18)
            .transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
            .accessibilityIdentifier("buildnote")
            .task(id: n.turn) { await check(n) }
        }
    }

    private func row(_ t: TurnBuilds.Target, _ act: Action) -> some View {
        HStack(spacing: 10) {
            Image(systemName: t.kind == "web" ? "globe" : t.platform == "macos" ? "desktopcomputer" : t.platform == "visionos" ? "visionpro" : "iphone")
                .font(.system(size: 14)).foregroundStyle(SidraColor.text).frame(width: 32, height: 32)
                .background(SidraColor.tabActive, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(SidraFont.ui(14, weight: .semibold)).foregroundStyle(SidraColor.textBright).lineLimit(1)
                if case .newer(_, let id) = act {
                    Text([t.version, "now " + id].compactMap { $0 }.joined(separator: " · ")).font(SidraFont.mono(12)).foregroundStyle(SidraColor.gold).lineLimit(1)
                } else if !t.meta.isEmpty {
                    Text(t.meta).font(SidraFont.mono(12)).foregroundStyle(SidraColor.muted).lineLimit(1).truncationMode(.middle)
                }
                if act == .failed, let why = t.note, !why.isEmpty {
                    Text(why).font(SidraFont.ui(12.5)).foregroundStyle(SidraColor.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            button(t, act)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private func button(_ t: TurnBuilds.Target, _ act: Action) -> some View {
        switch act {
        case .failed:
            Image(systemName: "exclamationmark.triangle").font(.system(size: 15, weight: .semibold)).foregroundStyle(SidraColor.red).frame(width: 44, height: 44)
                .accessibilityLabel("Failed")
        case .none: EmptyView()
        case .install(let u):
            if checking.contains(t.name) { ProgressView().controlSize(.small).frame(width: 44, height: 44).accessibilityLabel("Checking the link") }
            else { round("arrow.down.to.line", "Install \(t.name)", fill: SidraColor.jade) { openURL(u) } }
        case .newer(let u, let id): round("arrow.up.circle", "Install the newer build \(id) of \(t.name)", fill: SidraColor.gold) { openURL(u) }
        case .link(let u): round("arrow.up.right", "Open the install link of \(t.name)", fill: nil) { openURL(u) }
        case .preview(let u): round("arrow.up.right", "Open \(t.name) in the browser", fill: SidraColor.jade) { openURL(u) }
        case .copy(let u): round("doc.on.doc", "Copy the install link of \(t.name)", fill: nil) { Platform.pasteString = u.absoluteString; SidraToast.show("Link copied.") }
        }
    }

    private func round(_ symbol: String, _ label: String, fill: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(fill == nil ? SidraColor.text : SidraColor.ground)
                .frame(width: 40, height: 40).background(fill ?? SidraColor.tabActive, in: Circle())
                .overlay { if fill == nil { Circle().strokeBorder(SidraColor.hairline2) } }
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .plainButton(Circle().inset(by: 2)).eyeTarget(Circle()).accessibilityLabel(label)
    }

    /// Where a target gives a build address, read the id its link has now. No address, or no answer: the plain link stays.
    private func check(_ n: Note) async {
        now = [:]
        let asks = n.targets.compactMap { t in t.status == "built" ? t.buildLink.map { (t.name, $0) } : nil }
        checking = Set(asks.map(\.0))
        for (name, url) in asks {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.httpShouldHandleCookies = false
            if let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200, data.count <= 256,
               let id = TurnBuilds.buildID(String(decoding: data, as: UTF8.self)) { now[name] = id }
            checking.remove(name)
        }
    }
}
