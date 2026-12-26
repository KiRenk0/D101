import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UserNotifications
import D101Core

/// 轻量本地通知（仅在应用不在前台且用户已授权时提醒，无须付费 Push 权限）。
@MainActor
enum LocalNotifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func notifyIfBackground(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }
}

/// 生成高清无锯齿二维码。
enum QrCode {
    static func image(for text: String, size: CGFloat = 220) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaleX = size / max(1, output.extent.size.width)
        let scaleY = size / max(1, output.extent.size.height)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct RoomHostSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var table: HostTable

    @State private var portText = "38917"
    @State private var selectedHost = ""
    @State private var localIps: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                if !table.roomOpen {
                    Section("开启局域网房间") {
                        TextField("监听端口", text: $portText)
                            .keyboardType(.numberPad)
                        Text("同一 Wi-Fi（或 Tailscale）下的手机与电脑可通过二维码、链接或“自动发现”加入。数据与模型密钥始终留在本机。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Button {
                            let port = max(1, min(65535, Int(portText.trimmingCharacters(in: .whitespaces)) ?? 38917))
                            do {
                                try table.openRoom(port: port)
                                localIps = RoomServer.localAddresses()
                                if selectedHost.isEmpty { selectedHost = localIps.first ?? "" }
                                LocalNotifier.requestPermission()
                                app.toastMessage = "房间已开启（端口 \(table.roomPort)）"
                            } catch {
                                app.showError(error)
                            }
                        } label: {
                            Label("开启房间", systemImage: "antenna.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    let activeHost = selectedHost.isEmpty ? (localIps.first ?? "127.0.0.1") : selectedHost
                    let link = RoomLink(host: activeHost, port: table.roomPort, code: table.roomCode)

                    Section("邀请玩家加入") {
                        if let qr = QrCode.image(for: link.urlString, size: 220) {
                            HStack {
                                Spacer()
                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 200, height: 200)
                                    .padding(8)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                                Spacer()
                            }
                            .listRowBackground(Color.clear)
                        }

                        if localIps.count > 1 {
                            Picker("局域网地址", selection: $selectedHost) {
                                ForEach(localIps, id: \.self) { ip in
                                    Text(ip).tag(ip)
                                }
                            }
                        } else {
                            LabeledContent("房间地址", value: "\(activeHost):\(table.roomPort)")
                        }
                        LabeledContent("房间码", value: table.roomCode)
                            .font(.headline.monospacedDigit())
                        LabeledContent("在线人数", value: "玩家 \(table.seatedCount) · 旁观 \(table.spectatorCount)")

                        Button {
                            UIPasteboard.general.string = link.urlString
                            app.toastMessage = "已复制房间链接"
                        } label: {
                            Label("复制加入链接", systemImage: "doc.on.doc")
                        }
                        Button {
                            UIPasteboard.general.string = table.roomCode
                            app.toastMessage = "已复制房间码"
                        } label: {
                            Label("复制房间码", systemImage: "number")
                        }
                    }

                    if !table.joins.isEmpty {
                        Section("待审批申请（\(table.joins.count)）") {
                            ForEach(table.joins) { req in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(req.name).font(.headline)
                                        Text(req.address).font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button("拒绝") { req.reply(false) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    Button("允许") { req.reply(true) }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                }
                            }
                        }
                    }

                    Section("远程座位") {
                        let remoteSeats = table.view.state.investigators.filter { $0.control == .remote }
                        if remoteSeats.isEmpty {
                            Text("还没有给联机玩家预留的空位。")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(remoteSeats, id: \.id) { s in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(s.displayName)
                                        Text(table.roomOnline(s.id) ? "在线" : (table.roomTaken(s.id) ? "离线（保留座位）" : "空位等待加入"))
                                            .font(.caption)
                                            .foregroundColor(table.roomOnline(s.id) ? .green : .secondary)
                                    }
                                    Spacer()
                                    if table.roomTaken(s.id) {
                                        Button("收回") { table.releaseRoomSeat(s.id) }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                            .tint(.orange)
                                    }
                                }
                            }
                        }
                        Button {
                            Task {
                                do { try await table.addRemoteSeat() }
                                catch { app.showError(error) }
                            }
                        } label: {
                            Label("新增远程空位", systemImage: "person.badge.plus")
                        }
                    }

                    Section {
                        Button("关闭房间", role: .destructive) {
                            table.closeRoom()
                            app.toastMessage = "已关闭房间"
                        }
                    }
                }
            }
            .navigationTitle("局域网开房")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                localIps = RoomServer.localAddresses()
                if selectedHost.isEmpty { selectedHost = localIps.first ?? "" }
                portText = String(table.roomPort)
            }
        }
    }
}
