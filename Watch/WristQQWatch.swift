import SwiftUI
import WatchKit

@main
struct WristQQWatch: App {
    @StateObject private var device = DeviceConnection()

    var body: some Scene {
        WindowGroup {
            WatchHome(connection: device.connection, storageError: device.storageError)
                .id(device.connection)
                .tint(.cyan)
        }
    }
}

private struct WatchHome: View {
    let connection: Connection?
    let storageError: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var path = NavigationPath()
    @State private var login: LoginStatus?
    @State private var qr: UIImage?
    @State private var error: String?
    @State private var refreshing = false
    @State private var demo = false
    @State private var demoStore = DemoStore()

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if demo {
                    Inbox(source: .demo(demoStore), title: "演示消息") { endDemo() }
                } else if let connection, let login, login.ready {
                    Inbox(source: .live(Gateway(connection: connection)), title: "消息")
                        .id(login.accountID)
                } else {
                    signIn
                }
            }
            .navigationDestination(for: Conversation.self) { chat in
                if demo {
                    ThreadView(chat: chat, source: .demo(demoStore))
                } else if let connection, login?.ready == true {
                    ThreadView(chat: chat, source: .live(Gateway(connection: connection)))
                }
            }
            .navigationDestination(for: DirectoryRoute.self) { _ in
                if demo {
                    DirectoryView(source: .demo(demoStore))
                } else if let connection, login?.ready == true {
                    DirectoryView(source: .live(Gateway(connection: connection)))
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, let connection else { return }
            let gateway = Gateway(connection: connection)
            while !Task.isCancelled {
                if !refreshing && !demo { await update(gateway) }
                do { try await Task.sleep(for: .seconds(login?.ready == true ? 10 : 3)) }
                catch { break }
            }
        }
    }

    private var signIn: some View {
        ScrollView {
            VStack(spacing: 11) {
                if let qr {
                    Image(uiImage: qr)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: 144)
                        .padding(6)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("QQ 登录二维码")
                    Text("打开手机 QQ 扫一扫").font(.footnote)
                } else {
                    Image(systemName: connection == nil ? "bubble.left.and.bubble.right.fill" : "qrcode.viewfinder")
                        .font(.system(size: 35, weight: .medium))
                        .foregroundStyle(.cyan)
                        .accessibilityHidden(true)
                    Text(connection == nil ? "连接你的 QQ" : "准备扫码")
                        .font(.title3.weight(.semibold))
                    Text(connection == nil ? "先在 iPhone 上配置网关。" : "二维码会显示在这里。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error = error ?? storageError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                if let connection, login?.canRefreshQR == true {
                    Button {
                        Task { await refresh(Gateway(connection: connection)) }
                    } label: {
                        Label("换一个码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(refreshing)
                }
                Button("体验演示") { demo = true }
                    .buttonStyle(.bordered)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 5)
            .padding(.top, 8)
        }
        .navigationTitle("腕上 QQ")
    }

    @MainActor
    private func update(_ gateway: Gateway) async {
        do {
            let next = try await gateway.status()
            try Task.checkCancellation()
            if !next.ready || (login?.accountID != nil && login?.accountID != next.accountID) {
                if !demo { path = NavigationPath() }
            }
            login = next
            error = nil
            if next.canShowQR && !next.ready {
                let data = try await gateway.qr()
                try Task.checkCancellation()
                if !refreshing { qr = UIImage(data: data) }
            } else {
                qr = nil
            }
        } catch {
            guard !Task.isCancelled else { return }
            qr = nil
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func refresh(_ gateway: Gateway) async {
        refreshing = true
        defer { refreshing = false }
        qr = nil
        do {
            try await gateway.refreshQR()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func endDemo() {
        path = NavigationPath()
        demo = false
    }
}

enum DirectoryRoute: Hashable { case contacts }
