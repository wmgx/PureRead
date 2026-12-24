import SwiftUI
import UIKit

/// 局域网 Wi-Fi 传书管理页：支持 6 位配对码与防爆破自动轮换，电脑/手机浏览器直传书籍与书源 JSON。
struct PureReadWiFiTransferView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var server: WiFiTransferServer? = nil
    @State private var serverState: WiFiTransferServerState = .stopped
    @State private var requirePIN: Bool = true
    @State private var pairingPIN: String = WiFiTransferServer.generatePairingToken()
    @State private var logs: [String] = []
    @State private var cachedQRCodeURL: String = ""
    @State private var cachedQRCodeImage: UIImage? = nil

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    var body: some View {
        Form {
            Section("局域网传书服务") {
                Toggle("启用 6 位配对码保护", isOn: $requirePIN)
                    .disabled(isRunning)
                if requirePIN {
                    PureReadLabeledRow("当前配对码", value: pairingPIN)
                }

                Button {
                    if isRunning { stopServer() } else { startServer() }
                } label: {
                    Label(isRunning ? "停止 Wi-Fi 传书服务" : "启动 Wi-Fi 传书服务", systemImage: isRunning ? "stop.circle.fill" : "wifi")
                        .foregroundStyle(isRunning ? Color.red : ReadingTheme.accent)
                }
            }

            if case .running(let host, let port) = serverState {
                Section("在同局域网浏览器中打开或扫码") {
                    let urlStr = "http://\(host):\(port)"
                    HStack {
                        Text(urlStr)
                            .font(.system(.subheadline, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = urlStr
                            Toast.show("已复制传书地址")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let qr = cachedQRCodeImage, cachedQRCodeURL == urlStr {
                        HStack {
                            Spacer()
                            Image(uiImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 150, height: 150)
                                .padding(8)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    Text("支持拖拽上传 TXT / EPUB / PDF / CBZ 漫画 / MOBI / DOCX 以及书源 JSON 文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if case .failed(let reason) = serverState {
                Section("错误") {
                    Text(reason).font(.caption).foregroundStyle(.red)
                }
            }

            if !logs.isEmpty {
                Section("传输与导入记录") {
                    ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Wi-Fi 局域网传书")
        .onDisappear { stopServer() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if isRunning {
                stopServer()
                logs.insert("已随 App 退后台自动暂停局域网服务以节省电量", at: 0)
            }
        }
    }

    private var isRunning: Bool {
        if case .running = serverState { return true }
        if case .starting = serverState { return true }
        return false
    }

    private func startServer() {
        let pin = requirePIN ? pairingPIN : nil
        let srv = WiFiTransferServer(accessToken: pin, allowLoopbackWithoutToken: false)
        srv.onStateChange = { newState in
            Task { @MainActor in
                self.serverState = newState
                if case .running(let host, let port) = newState {
                    let nextURL = "http://\(host):\(port)"
                    if self.cachedQRCodeURL != nextURL || self.cachedQRCodeImage == nil {
                        self.cachedQRCodeURL = nextURL
                        self.cachedQRCodeImage = Self.generateQRCode(for: nextURL)
                    }
                } else {
                    self.cachedQRCodeURL = ""
                    self.cachedQRCodeImage = nil
                }
            }
        }
        srv.onTokenRotated = { newPIN in
            Task { @MainActor in
                self.pairingPIN = newPIN
                self.logs.insert("⚠ 多次配对码错误，已临时锁定 60 秒并自动轮换新配对码", at: 0)
            }
        }
        srv.onReceivedFile = { fileURL, kind in
            await MainActor.run {
                self.logs.insert("收到文件：\(fileURL.lastPathComponent)", at: 0)
            }
            if fileURL.pathExtension.lowercased() == "json" {
                if let raw = try? String(contentsOf: fileURL, encoding: .utf8),
                   let count = try? await container.importSourcesJSON(raw) {
                    await MainActor.run {
                        self.logs.insert("✓ 已导入 \(count) 条书源：\(fileURL.lastPathComponent)", at: 0)
                    }
                    return WiFiTransferImportOutcome(succeeded: true, status: "已导入 \(count) 条书源")
                }
                return WiFiTransferImportOutcome(succeeded: false, status: "书源 JSON 解析失败")
            } else {
                await container.importLocalFile(at: fileURL)
                await MainActor.run {
                    self.logs.insert("✓ 已导入书籍：\(fileURL.lastPathComponent)", at: 0)
                }
                return WiFiTransferImportOutcome(succeeded: true, status: "已加入纯阅书架")
            }
        }
        server = srv
        srv.start()
    }

    private func stopServer() {
        server?.stop()
        server = nil
        serverState = .stopped
        cachedQRCodeURL = ""
        cachedQRCodeImage = nil
    }

    private static func generateQRCode(for string: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
