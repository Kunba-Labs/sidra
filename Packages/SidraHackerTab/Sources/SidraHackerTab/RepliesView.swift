import SwiftUI

/// The replies feed (Waseem, 2026-11-29: "can we track our comments, specifically replies that people posted? maybe
/// we just put the username we want to track or otherwise certain thread-id's"). Replies to the last comments of
/// one HN name, and new comments under threads followed by id. Read from HN's public search; no login.
struct RepliesView: View {
    @Environment(AppModel.self) private var model
    var phone = false
    var onDiscussion: (Story) -> Void
    @State private var name = ""
    @State private var thread = ""
    @State private var opening: Int?
    /// One state for the two fields: a Bool shared by both let neither keep the keyboard.
    private enum Field { case name, thread }
    @FocusState private var typing: Field?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                field("your HN user name", text: $name, .name, id: "hn-user") {
                    model.user = HN.userName(name); name = model.user
                    Task { await model.loadFeed() }
                }
                Rule(color: T.hair)
                field("follow a thread: item number or HN link", text: $thread, .thread, id: "hn-follow") {
                    if model.follow(thread) { thread = ""; Task { await model.loadFeed() } }
                }
                if !model.followed.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.followed, id: \.self) { id in
                                Button { model.followed.removeAll { $0 == id }; Task { await model.loadFeed() } } label: {
                                    HStack(spacing: 5) {
                                        Text(verbatim: "\(id)")
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                    }
                                    .font(T.mono(11.5)).foregroundStyle(T.dim).padding(.horizontal, 9).frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityLabel("Stop following \(id)")
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                }
            }
            .background(T.panel)
            Rule()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.replies) { r in
                        Button { open(r) } label: { row(r) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Link(destination: URL(string: "https://news.ycombinator.com/item?id=\(r.id)")!) { Label("Open on Hacker News", systemImage: "safari") }
                                Link(destination: URL(string: "https://news.ycombinator.com/reply?id=\(r.id)")!) { Label("Reply on Hacker News", systemImage: "arrowshape.turn.up.left") }
                            }
                        Rule(color: T.hair)
                    }
                    Text(status).font(T.mono(11.5)).foregroundStyle(T.dim).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 14)
                }
            }
            .refreshable { await model.loadFeed() }
        }
        .onAppear { name = model.user }
        .onChange(of: typing) { model.typing = typing != nil }
        .onDisappear { model.typing = false; model.markRepliesSeen() }
        .task { if model.replies.isEmpty { await model.loadFeed() } }
    }

    private var status: String {
        if let e = model.feedError { return e }
        if model.loadingFeed { return "loading…" }
        if model.user.isEmpty && model.followed.isEmpty { return "enter your HN name to see who answered you" }
        return model.replies.isEmpty ? "no replies yet. pull to check again" : "pull to check again"
    }

    private func field(_ prompt: String, text: Binding<String>, _ which: Field, id: String, submit: @escaping () -> Void) -> some View {
        TextField(prompt, text: text)
            .font(T.mono(13)).foregroundStyle(T.text).tint(T.accent)
            .plainTextEntry().autocorrectionDisabled().submitLabel(.done)
            .focused($typing, equals: which).onSubmit(submit)
            // Said before the pane hears the same tap: the pane takes the keyboard back for its letter commands
            // unless a field is being typed in, and the focus change alone arrives too late for that.
            .simultaneousGesture(TapGesture().onEnded { model.typing = true; typing = which })
            .onKeyPress(.escape) { typing = nil; return .handled }
            .padding(.horizontal, 14).frame(height: 44)
            .accessibilityIdentifier(id)
    }

    private func open(_ r: Reply) {
        opening = r.id
        Task {
            if let s = await model.open(r) { onDiscussion(s) }
            opening = nil
        }
    }

    private func row(_ r: Reply) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if model.isNew(r) { Circle().fill(T.accent).frame(width: 6, height: 6).accessibilityLabel("New") }
                Text(r.by).font(T.mono(12, bold: true)).foregroundStyle(T.text)
                Text(r.age).font(T.mono(11.5)).foregroundStyle(T.dim)
                Spacer(minLength: 0)
                if opening == r.id { ProgressView().controlSize(.mini) }
            }
            Text(HN.attributed(r.text, size: phone ? 14.5 : 13)).foregroundStyle(T.text).lineLimit(5).multilineTextAlignment(.leading)
            if let y = r.yours { Text("to you: " + y).font(T.sans(12)).foregroundStyle(T.dim).lineLimit(2).multilineTextAlignment(.leading) }
            if !r.storyTitle.isEmpty { Text(r.storyTitle).font(T.mono(11)).foregroundStyle(T.dim).lineLimit(1) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
