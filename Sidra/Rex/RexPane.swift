import SwiftUI
import SidraDesign
import SidraWorkspace

/// Rex on another machine: Sidra's spaces bar over one terminal block, the one the bar's tab chips pick.
struct RexPane: View {
    let pane: Pane
    let target: TerminalTarget
    @Environment(AppModel.self) private var app
    @State private var width: CGFloat = 1000
    @State private var drawer = false
    @State private var newSpace = 0
    private var compact: Bool { width < 520 }

    var body: some View {
        let m = MuxMonitors.shared.byPane[pane.id], s = m?.snapshot
        let block = s?.focused_pane_id, session = s?.panes.first { $0.pane_id == block }?.workspace_id
        VStack(spacing: 0) {
            MuxSpacesBar(pane: pane, compact: compact, drawer: $drawer, newSpaceRequest: newSpace)
            if let block, let session {
                TerminalPane(pane: pane, target: target, opener: { try await RexPaneStream.open($0, session: session, block: block) }, streamKey: block)
                    .overlay { if AgentChats.shared.on.contains(pane.id) { AgentChatView(pane: pane) } }
            } else {
                Text(m?.error ?? (s == nil ? "Looking for Rex…" : "Rex has no terminal yet. Make a space with the + above."))
                    .font(SidraFont.ui(13)).foregroundStyle(SidraColor.muted).multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay { if compact, drawer { MuxDrawer(pane: pane, open: $drawer) { newSpace += 1 } } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { _ = MuxMonitors.shared.monitor(for: pane, app: app) }
        .onDisappear {
            if !app.allWorkspaces.contains(where: { $0.tabs.contains { $0.panes.contains { $0.id == pane.id } } }) { MuxMonitors.shared.remove(pane.id) }
        }
    }
}
