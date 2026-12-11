import SwiftUI
import CryptoKit
import SidraDesign
import SidraWorkLog

/// The note at the orb's corner when an agent's turn ended with a build or a preview (design: "Sidra: builds and
/// previews in a turn", 2026-12-11). It asks for nothing: the app's icon with a coloured dot at the right edge. A tap opens
/// its row, a tap on the icon there installs or opens, and the cross closes the note. The newest turn with news shows; a later one takes its place.
struct BuildNote: View {
    struct Note: Equatable, Codable { let turn: Int; let project: String; let targets: [TurnBuilds.Target] }

    /// The newest note seen, and the turn of the note the user closed (that one and the older ones stay away),
    /// for each Substrate account: turn numbers of one server say nothing about another.
    /// An agent's list entry holds only its last turn, so a later turn without a build would take the note away;
    /// it stays here until a newer build or the cross.
    /// Both are saved, so a note that was not closed is there again after a restart.
    @MainActor @Observable final class Kept {
        static let shared = Kept()
        var notes: [String: Note] = UserDefaults.standard.data(forKey: "sidra.buildNote.kept").flatMap { try? JSONDecoder().decode([String: Note].self, from: $0) } ?? [:] {
            didSet { UserDefaults.standard.set(try? JSONEncoder().encode(notes), forKey: "sidra.buildNote.kept") }
        }
        var closed: [String: Int] = (UserDefaults.standard.dictionary(forKey: "sidra.buildNote.closed") as? [String: Int]) ?? [:] {
            didSet { UserDefaults.standard.set(closed, forKey: "sidra.buildNote.closed") }
        }
    }
    nonisolated static func keep(_ old: Note?, _ new: Note?) -> Note? { (new?.turn ?? 0) >= (old?.turn ?? 0) ? (new ?? old) : old }

    @State private var store = WorkLogStore.shared
    @State private var kept = Kept.shared
    /// The signed-in Substrate account, as a key: its server and a mark of its token. Nil while signed out.
    private var account: String? { store.activeLive.map { $0.client.base.absoluteString + "#" + SHA256.hash(data: Data(($0.client.token ?? "").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() } }
    private var closed: Int { account.flatMap { kept.closed[$0] } ?? 0 }
    /// Target name → the build id its link has now, for the turn in `checked`.
    @State private var now: [String: String] = [:]
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var checked = ""
    @State private var copiedRow: String?
    /// The target whose row is open.
    @State private var open: String?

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

    private var seen: Note? {
        let agents = store.activeLive?.agents?.agents ?? []
        return Self.pick(agents.compactMap { a in a.last.flatMap { l in l.text.map { (l.turn_id, a.logProject?.name ?? a.title ?? a.agent, $0) } } }, closed: closed)
    }
    private var note: Note? { account.flatMap { Self.keep(kept.notes[$0], seen) }.flatMap { $0.turn > closed ? $0 : nil } }

    var body: some View {
        Group {
            if let n = note {
                let acts = n.targets.map { Self.action($0, device: Self.device, now: now[$0.id]) }
                // Small by default (2026-12-11: "taking too much visual weight"): the app's icon with a dot. A tap
                // opens the row with the name and the action; a tap on the icon then does the action.
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(Array(zip(n.targets, acts)), id: \.0.id) { t, act in
                        if open == t.id { row(t, act) { if let account { kept.closed[account] = n.turn } } }
                        else { dot(t, act, label: "\(t.name), \(n.project): \(Self.state(t, act))") }
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: open)
                .transition(.scale(scale: 0.3, anchor: .trailing).combined(with: .opacity))
                .accessibilityIdentifier("buildnote")
                // A turn number alone repeats across accounts. The phase is in the key so the ids are read again
                // each time the app comes to the front: the link can get a newer build while the note stays.
                .task(id: (account ?? "") + "|\(n.turn)|\(phase == .active)") { if phase == .active { await check(n, key: (account ?? "") + "|\(n.turn)") } }
            }
        }
        .onChange(of: seen, initial: true) { _, new in if let account { kept.notes[account] = Self.keep(kept.notes[account], new) } }
        // A later build, or another account, starts as the icon again.
        .onChange(of: (account ?? "") + "|\(note?.turn ?? 0)", initial: true) {
            open = nil
            #if DEBUG
            // -sidra.buildNoteOpen YES: the first row open, for a screenshot (the simulator takes no taps here).
            if UserDefaults.standard.bool(forKey: "sidra.buildNoteOpen") { open = note?.targets.first?.id }
            #endif
        }
    }

    /// The closed state: the icon alone. The dot is jade for a build or preview that is ready, gold when the link
    /// has a newer build than the turn made, red for a failure (the app's colours for those three states).
    private func dot(_ t: TurnBuilds.Target, _ act: Action, label: String) -> some View {
        let color = if case .newer = act { SidraColor.gold } else if act == .failed { SidraColor.red } else { SidraColor.jade }
        // The state is a symbol too, the same one as the badge in the open row: colour alone does not say it.
        let symbol = switch act {
        case .install: "arrow.down"
        case .newer: "arrow.up"
        case .link, .preview: "arrow.up.right"
        case .copy: "doc.on.doc.fill"
        case .failed: "exclamationmark"
        case .none: "checkmark"   // built, with nothing to open on this device
        }
        // Round, solid and the size of the microphone and keyboard buttons (2026-12-11).
        return Button { open = t.id } label: {
            icon(t)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: symbol).font(.system(size: 9, weight: .heavy)).foregroundStyle(SidraColor.ground)
                        .frame(width: 18, height: 18).background(color, in: Circle()).overlay(Circle().strokeBorder(SidraColor.ground, lineWidth: 2))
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
            // The row stays open until you tap its text (back to the icon) or the cross (the note ends).
            Button { open = nil } label: {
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
            .plainButton().accessibilityHint("Closes the row")
            button(t, act)
        }
        .padding(.leading, 2).padding(.trailing, 4).padding(.vertical, 4)
        .bubble(28)
        .frame(maxWidth: 320, alignment: .trailing)
    }

    /// The app's own icon when the build gives one; the platform glyph while it loads or when it does not.
    /// A solid circle: no see-through fill or border (2026-12-11: "keep it non-transparent").
    private func icon(_ t: TurnBuilds.Target) -> some View {
        let glyph = Image(systemName: t.kind == "web" ? "globe" : t.platform == "macos" ? "desktopcomputer" : t.platform == "visionos" ? "visionpro" : "iphone")
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(SidraColor.text)
        return ZStack {
            SidraColor.raised
            if let u = t.iconLink {
                AsyncImage(url: u) { phase in if let img = phase.image { img.resizable().scaledToFill() } else { glyph } }
            } else { glyph }
        }
        .frame(width: 48, height: 48).clipShape(Circle())
        .overlay(Circle().strokeBorder(SidraColor.hairline2))   // the microphone button's border, on a solid fill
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
        case .install(let u): tap(badged(t, "arrow.down", fill: SidraColor.jade), "Install \(t.name)") { openURL(u) }
        case .newer(let u, let id): tap(badged(t, "arrow.up", fill: SidraColor.gold), "Install the newer build \(id) of \(t.name)") { openURL(u) }
        case .link(let u): tap(badged(t, "arrow.up.right", fill: SidraColor.tabActive, dark: false), "Open the install link of \(t.name)") { openURL(u) }
        case .preview(let u): tap(badged(t, "arrow.up.right", fill: SidraColor.jade), "Open \(t.name) in the browser") { openURL(u) }
        case .copy(let u): tap(badged(t, "doc.on.doc.fill", fill: SidraColor.tabActive, dark: false), "Copy the install link of \(t.name)") { Platform.pasteString = u.absoluteString; copied(t.id) }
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
