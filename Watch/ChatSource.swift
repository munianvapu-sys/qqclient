import Foundation
import Observation

@MainActor
enum ChatSource {
    case live(Gateway)
    case demo(DemoStore)

    func inbox() async throws -> [Conversation] {
        switch self {
        case .live(let gateway): try await gateway.conversations()
        case .demo(let store): store.inbox()
        }
    }

    func contacts() async throws -> ContactBook {
        switch self {
        case .live(let gateway): try await gateway.contacts()
        case .demo(let store): store.contacts
        }
    }

    func messages(_ chat: Conversation) async throws -> [ChatMessage] {
        switch self {
        case .live(let gateway): try await gateway.messages(chat.id)
        case .demo(let store): store.messages[chat.id, default: []]
        }
    }

    func markRead(_ chat: Conversation, through message: String) async throws {
        switch self {
        case .live(let gateway): try await gateway.markRead(chat.id, through: message)
        case .demo(let store): store.unread[chat.id] = 0
        }
    }

    func send(_ text: String, to chat: Conversation, replyingTo: ChatMessage?, requestID: String) async throws -> ChatMessage {
        switch self {
        case .live(let gateway):
            try await gateway.send(text, to: chat.id, reply: replyingTo?.id, requestID: requestID)
        case .demo(let store):
            store.send(text, to: chat, replyingTo: replyingTo)
        }
    }

    func recall(_ message: ChatMessage, in chat: Conversation) async throws -> Bool {
        switch self {
        case .live(let gateway):
            return try await gateway.recall(message.id, from: chat.id)
        case .demo(let store):
            store.recall(message, in: chat)
            return true
        }
    }
}

@MainActor
@Observable
final class DemoStore {
    let contacts = ContactBook(
        friends: [
            Conversation(id: "direct-1", kind: .direct, name: "小羽", detail: "好友", unread: 0),
            Conversation(id: "direct-2", kind: .direct, name: "方方", detail: "好友", unread: 0)
        ],
        groups: [
            Conversation(id: "group-1", kind: .group, name: "周末出逃计划", detail: "群聊", unread: 0),
            Conversation(id: "group-2", kind: .group, name: "摄影小队", detail: "群聊", unread: 0)
        ]
    )
    var unread = ["direct-1": 2, "group-1": 1]
    var messages: [String: [ChatMessage]] = [
        "direct-1": [
            DemoStore.message("要不要一起去喝咖啡？", by: "小羽", secondsAgo: 245),
            DemoStore.message("好呀，还是老地方？", by: "我", mine: true, secondsAgo: 162),
            DemoStore.message("嗯，靠窗给你留了个位置。", by: "小羽", secondsAgo: 90)
        ],
        "direct-2": [DemoStore.message("书收到了，谢谢！", by: "方方", secondsAgo: 840)],
        "group-1": [
            DemoStore.message("周六天气不错，有人去爬山吗？", by: "陈一", secondsAgo: 600),
            DemoStore.message("我可以，九点见？", by: "林林", secondsAgo: 330)
        ],
        "group-2": [DemoStore.message("下次想试试夜景。", by: "秋雨", secondsAgo: 7200)]
    ]

    func inbox() -> [Conversation] {
        (contacts.friends + contacts.groups).compactMap { contact in
            guard let last = messages[contact.id]?.last else { return nil }
            var row = contact
            row.detail = last.recalled ? "消息已撤回" : (contact.kind == .group ? "\(last.sender)：\(last.text)" : last.text)
            row.lastAt = last.sentAt
            row.unread = unread[contact.id, default: 0]
            return row
        }.sorted { ($0.lastAt ?? .distantPast) > ($1.lastAt ?? .distantPast) }
    }

    func send(_ text: String, to chat: Conversation, replyingTo: ChatMessage?) -> ChatMessage {
        let value = replyingTo.map { "回复 \($0.sender)：\($0.text)\n\(text)" } ?? text
        let message = Self.message(value, by: "我", mine: true, secondsAgo: 0)
        messages[chat.id, default: []].append(message)
        return message
    }

    func recall(_ message: ChatMessage, in chat: Conversation) {
        if let index = messages[chat.id]?.firstIndex(where: { $0.id == message.id }) {
            messages[chat.id]?[index].recalled = true
        }
    }

    private static func message(_ text: String, by sender: String, mine: Bool = false, secondsAgo: TimeInterval) -> ChatMessage {
        ChatMessage(id: UUID().uuidString, text: text, sender: sender, mine: mine,
                    sentAt: Date().addingTimeInterval(-secondsAgo), recalled: false)
    }
}
