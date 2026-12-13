import SwiftUI

struct ThreadView: View {
    let chat: Conversation
    let source: ChatSource

    @Environment(\.scenePhase) private var phase
    @State private var messages: [ChatMessage] = []
    @State private var loading = true
    @State private var error: String?
    @State private var draft = ""
    @State private var reply: ChatMessage?
    @State private var recalled: ChatMessage?
    @State private var pendingRecall: String?
    @State private var showRecall = false
    @State private var showQuickReplies = false
    @State private var sending = false
    @State private var revision = 0
    @State private var scrollRequest = 0
    @State private var pending: Submission?
    @State private var lastRead: String?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 9) {
                    if loading { ProgressView("正在同步…") }
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.orange)
                    } else if pendingRecall != nil {
                        Text("已请求撤回，等待 QQ 确认。").font(.footnote).foregroundStyle(.secondary)
                    } else if !loading && messages.isEmpty {
                        Text("还没有新消息").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(messages) { message in
                        bubble(message)
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
                .padding(.horizontal, 4)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: scrollRequest) { scroll.scrollTo("latest", anchor: .bottom) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle(chat.name)
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
        .confirmationDialog("撤回这条消息？", isPresented: $showRecall, titleVisibility: .visible) {
            Button("撤回", role: .destructive) {
                if let recalled { Task { await recall(recalled) } }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let reply {
                HStack {
                    Label("回复 \(reply.sender)", systemImage: "arrowshape.turn.up.left")
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("取消回复", systemImage: "xmark.circle.fill") { self.reply = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
            }
            HStack(spacing: 4) {
                TextField("写消息", text: $draft)
                    .accessibilityLabel("消息内容")
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        showQuickReplies = true
                    } label: {
                        Label("快捷回复", systemImage: "ellipsis.bubble")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .confirmationDialog("快捷回复", isPresented: $showQuickReplies, titleVisibility: .visible) {
                        ForEach(["收到", "好的", "我稍后回复", "👍", "😊", "❤️"], id: \.self) { text in
                            Button(text) { draft = text }
                        }
                    }
                } else {
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .accessibilityLabel("发送")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sending)
                }
            }
            .disabled(sending)
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
    }

    private func bubble(_ message: ChatMessage) -> some View {
        HStack(spacing: 0) {
            if message.mine { Spacer(minLength: 23) }
            VStack(alignment: .leading, spacing: 3) {
                if !message.mine && chat.kind == .group {
                    Text(message.sender).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(message.recalled ? "消息已撤回" : message.text)
                    .font(.body)
                    .foregroundStyle(message.recalled ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(message.sentAt, format: .dateTime.hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(message.mine ? Color.cyan.opacity(0.22) : Color.primary.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 13))
            .accessibilityElement(children: .combine)
            .contextMenu {
                if !message.recalled {
                    Button("回复", systemImage: "arrowshape.turn.up.left") { reply = message }
                    if message.mine {
                        Button("撤回", systemImage: "arrow.uturn.backward", role: .destructive) {
                            recalled = message
                            showRecall = true
                        }
                    }
                }
            }
            if !message.mine { Spacer(minLength: 23) }
        }
    }

    @MainActor
    private func refresh() async {
        let previousRevision = revision
        do {
            let result = try await source.messages(chat)
            try Task.checkCancellation()
            guard revision == previousRevision else { return }
            if loading { scrollRequest += 1 }
            loading = false
            messages = result
            if result.contains(where: { $0.id == pendingRecall && $0.recalled }) { pendingRecall = nil }
            if pending == nil { error = nil }
            if let last = result.last, last.id != lastRead {
                try await source.markRead(chat, through: last.id)
                lastRead = last.id
            }
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            if pending == nil { self.error = error.localizedDescription }
        }
    }

    @MainActor
    private func send() async {
        guard !sending else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request: Submission
        if let pending, pending.text == text, pending.reply?.id == reply?.id {
            request = pending
        } else {
            request = Submission(text: text, reply: reply)
        }
        pending = request
        sending = true
        defer { sending = false }
        do {
            let message = try await source.send(text, to: chat, replyingTo: request.reply, requestID: request.id)
            revision += 1
            if !messages.contains(where: { $0.id == message.id }) { messages.append(message) }
            draft = ""
            reply = nil
            error = nil
            pending = nil
            scrollRequest += 1
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func recall(_ message: ChatMessage) async {
        do {
            let confirmed = try await source.recall(message, in: chat)
            revision += 1
            if confirmed, let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index].recalled = true
            }
            pendingRecall = confirmed ? nil : message.id
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private struct Submission {
        let id = UUID().uuidString
        let text: String
        let reply: ChatMessage?
    }
}
