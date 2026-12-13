import SwiftUI

@main
struct WristQQPhone: App {
    @StateObject private var device = DeviceConnection()

    var body: some Scene {
        WindowGroup {
            NavigationStack { PhoneSetup(device: device) }
                .tint(.cyan)
        }
    }
}

private struct PhoneSetup: View {
    @ObservedObject var device: DeviceConnection
    @State private var address = ""
    @State private var token = ""
    @State private var busy = false
    @State private var status: LoginStatus?
    @State private var error: String?
    @State private var removing = false

    var body: some View {
        Form {
            Section {
                TextField("https://qq.example.com", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("网关地址")
                SecureField("网关令牌", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("测试并同步到手表") {
                    Task { await configure() }
                }
                .disabled(busy)
            } header: {
                Text("消息网关")
            } footer: {
                Text("连接自托管的网关后，在手表上打开腕上 QQ，用手机 QQ 扫描表盘上的登录码。")
            }

            if busy { ProgressView("正在连接…") }
            if let error = error ?? device.storageError {
                Text(error).foregroundStyle(.red)
            }
            if let delivery = device.delivery { Text(delivery).foregroundStyle(.secondary) }
            if let status {
                Label(
                    status.ready ? (status.displayName ?? "QQ 已登录") : "等待 QQ 扫码",
                    systemImage: status.ready ? "checkmark.circle" : "qrcode"
                )
            }
            if device.connection != nil {
                Button("移除手表连接", role: .destructive) { removing = true }
                    .disabled(busy)
            }
            Section {
                Label("手表可直接访问网关。也可在手表上选择演示模式。", systemImage: "applewatch")
            }
        }
        .navigationTitle("腕上 QQ")
        .confirmationDialog("移除 iPhone 和手表上的网关配置？", isPresented: $removing) {
            Button("移除连接", role: .destructive) {
                do {
                    try device.save(nil)
                    address = ""
                    token = ""
                    status = nil
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
        }
        .onAppear {
            if let connection = device.connection, address.isEmpty {
                address = connection.address.absoluteString
                token = connection.token
            }
        }
    }

    @MainActor
    private func configure() async {
        error = nil
        status = nil
        guard let connection = Connection(address: address, token: token) else {
            error = "请输入 HTTPS 地址和网关令牌。"
            return
        }
        busy = true
        defer { busy = false }
        do {
            let result = try await Gateway(connection: connection).status()
            try device.save(connection)
            status = result
        } catch {
            self.error = error.localizedDescription
        }
    }
}
