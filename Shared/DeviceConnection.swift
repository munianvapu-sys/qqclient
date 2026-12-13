import Foundation
import Combine
import WatchConnectivity

@MainActor
final class DeviceConnection: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var connection: Connection?
    @Published private(set) var storageError: String?
    @Published private(set) var delivery: String?

    override init() {
        super.init()
        do { connection = try Connection.load() } catch { storageError = error.localizedDescription }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func save(_ newValue: Connection?) throws {
        try Connection.save(newValue)
        connection = newValue
        storageError = nil
        #if os(iOS)
        if WCSession.isSupported() {
            UserDefaults.standard.set(true, forKey: "hasConfiguredGateway")
            publish()
        }
        #endif
    }

    #if os(iOS)
    private func publish() {
        guard WCSession.default.activationState == .activated else {
            delivery = "等待手表连接…"
            return
        }
        guard UserDefaults.standard.bool(forKey: "hasConfiguredGateway"), storageError == nil else { return }
        var payload: [String: Any] = ["wristQQConfigured": connection != nil]
        if let connection {
            payload["address"] = connection.address.absoluteString
            payload["token"] = connection.token
        }
        do {
            try WCSession.default.updateApplicationContext(payload)
            delivery = "已保存。请在手表上打开腕上 QQ。"
        } catch {
            delivery = error.localizedDescription
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in publish() }
    }
    #endif

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        #if os(iOS)
        Task { @MainActor in
            if let error { delivery = error.localizedDescription }
            else if activationState == .activated { publish() }
        }
        #else
        if activationState == .activated { receive(session.receivedApplicationContext) }
        #endif
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        #if os(watchOS)
        receive(applicationContext)
        #endif
    }

    #if os(watchOS)
    nonisolated private func receive(_ context: [String: Any]) {
        guard let configured = context["wristQQConfigured"] as? Bool else { return }
        let newValue: Connection?
        if configured {
            guard let address = context["address"] as? String, let token = context["token"] as? String,
                  let candidate = Connection(address: address, token: token) else { return }
            newValue = candidate
        } else {
            newValue = nil
        }
        Task { @MainActor in
            guard connection != newValue || storageError != nil else { return }
            do { try save(newValue) } catch { storageError = error.localizedDescription }
        }
    }
    #endif
}
