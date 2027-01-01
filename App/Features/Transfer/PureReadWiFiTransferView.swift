import PureReadFoundation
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
                    let expectedQRURL = qrCodeURL(host: host, port: port, pin: requirePIN ? pairingPIN : nil)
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
                    if let qr = cachedQRCodeImage, cachedQRCodeURL == expectedQRURL {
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
                    Text("支持拖拽上传 TXT / EPUB / PDF / CBZ 漫画 / MOBI / AZW3 / DOCX / MD / HTML、ZIP 备份包，以及书源 / 净化规则 / 朗读 JSON 文件。")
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

    private func qrCodeURL(host: String, port: UInt16, pin: String?) -> String {
        let base = "http://\(host):\(port)"
        if let pin, !pin.isEmpty {
            return "\(base)/?token=\(pin)"
        }
        return base
    }

    private func refreshQRCodeIfRunning() {
        if case .running(let host, let port) = serverState {
            let nextURL = qrCodeURL(host: host, port: port, pin: requirePIN ? pairingPIN : nil)
            if cachedQRCodeURL != nextURL || cachedQRCodeImage == nil {
                cachedQRCodeURL = nextURL
                cachedQRCodeImage = Self.generateQRCode(for: nextURL)
            }
        } else {
            cachedQRCodeURL = ""
            cachedQRCodeImage = nil
        }
    }

    private func startServer() {
        let pin = requirePIN ? pairingPIN : nil
        let srv = WiFiTransferServer(accessToken: pin, allowLoopbackWithoutToken: false)
        srv.onStateChange = { newState in
            Task { @MainActor in
                self.serverState = newState
                self.refreshQRCodeIfRunning()
            }
        }
        srv.onTokenRotated = { newPIN in
            Task { @MainActor in
                self.pairingPIN = newPIN
                self.refreshQRCodeIfRunning()
                self.logs.insert("⚠ 多次配对码错误，已临时锁定 60 秒并自动轮换新配对码", at: 0)
            }
        }
        srv.onReceivedFile = { fileURL, kind in
            await MainActor.run {
                self.logs.insert("收到文件：\(fileURL.lastPathComponent)", at: 0)
            }
            if fileURL.pathExtension.lowercased() == "json" {
                do {
                    let rawData = try Data(contentsOf: fileURL)
                    let rawText = PureReadTextDecoder.decode(data: rawData)
                    let summary = try await container.importConfigJSON(rawText)
                    await MainActor.run {
                        self.logs.insert("✓ \(summary)：\(fileURL.lastPathComponent)", at: 0)
                    }
                    return WiFiTransferImportOutcome(succeeded: true, status: summary)
                } catch {
                    let reason = error.localizedDescription
                    await MainActor.run {
                        self.logs.insert("✗ JSON 导入失败：\(fileURL.lastPathComponent)（\(reason)）", at: 0)
                    }
                    return WiFiTransferImportOutcome(succeeded: false, status: "JSON 解析失败", message: reason)
                }
            } else {
                let succeeded = await container.importLocalFile(at: fileURL)
                let banner = await MainActor.run { container.statusBanner ?? "" }
                if succeeded {
                    let okMsg = banner.isEmpty ? "已加入纯阅书架" : banner
                    await MainActor.run {
                        self.logs.insert("✓ \(okMsg)：\(fileURL.lastPathComponent)", at: 0)
                    }
                    return WiFiTransferImportOutcome(succeeded: true, status: okMsg)
                } else {
                    let errMsg = banner.isEmpty ? "不支持的格式或文件解析失败" : banner
                    await MainActor.run {
                        self.logs.insert("✗ 导入失败：\(fileURL.lastPathComponent)（\(errMsg)）", at: 0)
                    }
                    return WiFiTransferImportOutcome(succeeded: false, status: "导入失败", message: errMsg)
                }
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
