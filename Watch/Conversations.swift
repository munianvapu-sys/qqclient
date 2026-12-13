import SwiftUI

struct Inbox: View {
    let source: ChatSource
    let title: String
    var exitDemo: (() -> Void)?

    @Environment(\.scenePhase) private var phase
    @AppStorage("pinnedChats") private var pinnedChats = ""
    @State private var rows: [Conversation] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
            if rows.isEmpty {
                if loading {
                    ProgressView("正在同步…")
                } else if error == nil {
                    Label("暂无会话", systemImage: "bubble")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(orderedRows) { chat in
                NavigationLink(value: chat) {
                    ConversationRow(chat: chat, pinned: pins.contains(chat.id))
                }
                .swipeActions(edge: .leading) {
                    Button {
                        togglePin(chat.id)
                    } label: {
                        Label(pins.contains(chat.id) ? "取消置顶" : "置顶", systemImage: "pin")
                    }
                    .tint(.indigo)
                }
            }
            NavigationLink(value: DirectoryRoute.contacts) {
                Label("联系人", systemImage: "person.2")
            }
            if let exitDemo {
                Button("退出演示", action: exitDemo)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .refreshable { await refresh() }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(6)) } catch { break }
            }
        }
    }

    private var pins: Set<String> {
        Set(pinnedChats.split(separator: ",").map(String.init))
    }

    private var orderedRows: [Conversation] {
        let pinned = pins
        return rows.filter { pinned.contains($0.id) } + rows.filter { !pinned.contains($0.id) }
    }

    private func togglePin(_ id: String) {
        var updated = pins
        if updated.remove(id) == nil { updated.insert(id) }
        pinnedChats = updated.sorted().joined(separator: ",")
    }

    @MainActor
    private func refresh() async {
        do {
            let result = try await source.inbox()
            try Task.checkCancellation()
            rows = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct DirectoryView: View {
    let source: ChatSource
    @State private var contacts: ContactBook?
    @State private var query = ""
    @State private var error: String?

    var body: some View {
        List {
            TextField("姓名或 QQ 号", text: $query)
                .accessibilityLabel("搜索联系人")
            if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
            if let contacts {
                let friends = filter(contacts.friends)
                let groups = filter(contacts.groups)
                if friends.isEmpty && groups.isEmpty {
                    Label("没有匹配的联系人", systemImage: "person.crop.circle.badge.questionmark")
                        .foregroundStyle(.secondary)
                }
                section("好友", chats: friends)
                section("群聊", chats: groups)
            } else if error == nil {
                ProgressView("正在同步…")
            }
        }
        .navigationTitle("联系人")
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func filter(_ chats: [Conversation]) -> [Conversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? chats : chats.filter {
            $0.name.localizedStandardContains(term) || $0.id.contains(term)
        }
    }

    @ViewBuilder
    private func section(_ name: String, chats: [Conversation]) -> some View {
        if !chats.isEmpty {
            Section(name) {
                ForEach(chats) { chat in
                    NavigationLink(value: chat) { ConversationRow(chat: chat) }
                }
            }
        }
    }

    @MainActor
    private func refresh() async {
        do {
            contacts = try await source.contacts()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct ConversationRow: View {
    let chat: Conversation
    var pinned = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(color.opacity(0.24))
                if chat.kind == .group {
                    Image(systemName: "person.2.fill").font(.caption.weight(.semibold))
                } else {
                    Text(String(chat.name.prefix(1))).font(.callout.weight(.semibold))
                }
            }
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                            .accessibilityLabel("已置顶")
                    }
                    Text(chat.name).font(.headline).lineLimit(1)
                    Spacer(minLength: 2)
                    if let lastAt = chat.lastAt {
                        Text(lastAt, format: Calendar.current.isDateInToday(lastAt) ?
                             Date.FormatStyle().hour().minute() : Date.FormatStyle().month().day())
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 3) {
                    Text(chat.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if chat.unread > 0 {
                        Text(chat.unread > 99 ? "99+" : "\(chat.unread)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 4)
                            .background(.cyan, in: Capsule())
                            .foregroundStyle(.black)
                            .accessibilityLabel("\(chat.unread) 条未读")
                    }
                }
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        let colors: [Color] = [.cyan, .mint, .orange, .pink, .purple]
        let index = chat.id.utf8.reduce(0) { ($0 + Int($1)) % colors.count }
        return colors[index]
    }
}
