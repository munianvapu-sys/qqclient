import Foundation
import Security

struct Connection: Codable, Hashable, Sendable {
    let address: URL
    let token: String

    init?(address: String, token: String) {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              secret.count >= 24, secret.utf8.allSatisfy({ (33...126).contains($0) })
        else { return nil }
        self.address = url
        self.token = secret
    }

    static func load() throws -> Connection? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data else { throw StorageError() }
        return try JSONDecoder().decode(Connection.self, from: data)
    }

    static func save(_ connection: Connection?) throws {
        let query = keychainQuery as CFDictionary
        guard let connection else {
            let result = SecItemDelete(query)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw StorageError() }
            return
        }
        let data = try JSONEncoder().encode(connection)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updated = SecItemUpdate(query, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw StorageError() }
        var item = keychainQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StorageError() }
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "WristQQ.Gateway",
         kSecAttrAccount as String: "active"]
    }
}

private struct StorageError: LocalizedError {
    var errorDescription: String? { "无法访问系统钥匙串。请解锁设备后重试。" }
}

struct LoginStatus: Decodable, Sendable {
    let ready: Bool
    let canShowQR: Bool
    let canRefreshQR: Bool
    let displayName: String?
    let accountID: String?
}

enum ChatKind: String, Codable, Sendable {
    case direct, group

    var label: String { self == .group ? "群聊" : "好友" }
}

struct Conversation: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let kind: ChatKind
    let name: String
    var detail: String
    var lastAt: Date?
    var unread: Int
}

struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let sender: String
    let mine: Bool
    let sentAt: Date
    var recalled: Bool
}

struct ContactBook: Decodable, Sendable {
    let friends: [Conversation]
    let groups: [Conversation]
}

struct RecallResult: Decodable, Sendable {
    let confirmed: Bool
}

struct Gateway: Sendable {
    let connection: Connection

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    func status() async throws -> LoginStatus { try await decode("status") }
    func qr() async throws -> Data { try await request("login/qr") }
    func refreshQR() async throws { _ = try await request("login/refresh", method: "POST") }
    func conversations() async throws -> [Conversation] { try await decode("conversations") }
    func contacts() async throws -> ContactBook { try await decode("contacts") }
    func messages(_ chat: String) async throws -> [ChatMessage] {
        try await decode("conversations/\(chat)/messages")
    }
    func markRead(_ chat: String, through message: String) async throws {
        _ = try await request("conversations/\(chat)/read", method: "POST", body: ["through": message])
    }
    func send(_ text: String, to chat: String, reply: String?, requestID: String) async throws -> ChatMessage {
        var payload = ["text": text, "requestID": requestID]
        payload["reply"] = reply
        return try await decode("conversations/\(chat)/messages", method: "POST", body: payload)
    }
    func recall(_ message: String, from chat: String) async throws -> Bool {
        let result: RecallResult = try await decode("conversations/\(chat)/messages/\(message)/recall", method: "POST")
        return result.confirmed
    }

    private func decode<T: Decodable>(
        _ path: String, method: String = "GET", body: [String: String]? = nil
    ) async throws -> T {
        let data = try await request(path, method: method, body: body)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(T.self, from: data)
    }

    private func request(
        _ path: String, method: String = "GET", body: [String: String]? = nil
    ) async throws -> Data {
        let url = connection.address.appending(path: "v1/\(path)")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = method
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let message = try? JSONDecoder().decode(ServiceError.self, from: data)
            throw message ?? ServiceError(message: "网关返回 HTTP \(http.statusCode)。")
        }
        return data
    }
}

private struct ServiceError: Decodable, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
