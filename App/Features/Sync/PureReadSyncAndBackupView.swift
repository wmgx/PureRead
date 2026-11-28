import PureReadSync
import SwiftUI
import UniformTypeIdentifiers

/// 云同步与数据备份中心：WebDAV 备份/恢复、iCloud 阅读进度同步、本地 ZIP 完整导入导出。
struct PureReadSyncAndBackupView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var webdavURL = ""
    @State private var webdavUser = ""
    @State private var webdavPassword = ""
    @State private var webdavSubDir = "pureread"
    @AppStorage("pureread.webdavAllowSelfSigned") private var allowSelfSigned = false
    @AppStorage("pureread.backupIncludeLocalBooks") private var includeLocalBooks = true
    @AppStorage("pureread.backupIncludeSecrets") private var includeSecrets = false
    @AppStorage("pureread.backupKeepRecent10") private var keepRecent10 = true
    @AppStorage("pureread.backupAutoWebDAV") private var autoBackupWebDAV = false
    @AppStorage("pureread.restoreOverwriteExisting") private var restoreOverwrite = false
    @AppStorage("pureread.icloudSyncEnabled") private var iCloudSyncEnabled = true
    @AppStorage("pureread.icloudWifiOnly") private var iCloudWifiOnly = true
    @AppStorage("pureread.icloudLastSyncText") private var lastICloudSyncText = "尚未同步"

    @State private var remoteBackups: [WebDAVEntry] = []
    @State private var isBusy = false
    @State private var statusMessage: String? = nil
    @State private var localBackupStatus: String? = nil
    @State private var showImportZIP = false
    @State private var exportDocument: PureReadZIPDocument? = nil
    @State private var showExporter = false

    private var currentAccount: WebDAVAccount {
        WebDAVAccount(url: webdavURL, username: webdavUser, password: webdavPassword, subDirectory: webdavSubDir)
    }

    var body: some View {
        Form {
            webdavPresetSection
            webdavConfigSection
            webdavRemoteSection
            iCloudSection
            localBackupSection
            Section {
                Color.clear.frame(height: 54)
            }
            .listRowBackground(Color.clear)
        }
        .readingHideTabBar()
        .navigationTitle("云同步与备份")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let acc = await container.syncCoordinator.loadWebDAVAccount()
            webdavURL = acc.url
            webdavUser = acc.username
            webdavPassword = acc.password
            webdavSubDir = acc.subDirectory
        }
        .sheet(isPresented: $showImportZIP) {
            PureReadDocumentPicker(
                contentTypes: PureReadDocumentPicker.zipArchiveTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await importLocalZIP(from: url) }
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .zip,
            defaultFilename: "PureRead-Backup"
        ) { result in
            switch result {
            case .success:
                Toast.show("本地 ZIP 备份导出成功")
            case .failure(let err):
                Toast.show("导出失败：\(err.localizedDescription)", kind: .warning)
            }
        }
    }

    private var webdavPresetSection: some View {
        Section {
            HStack(spacing: 10) {
                presetButton("坚果云", url: "https://dav.jianguoyun.com/dav/")
                presetButton("AList", url: "http://127.0.0.1:5244/dav/")
                presetButton("自定义", url: "")
            }
            .padding(.vertical, 2)
        } header: {
            Text("常用预设").textCase(nil)
        } footer: {
            Text("兼容标准 WebDAV 服务（坚果云、AList、群晖、Nextcloud 等），支持标准 JSON 备份包互通。")
        }
    }

    private func presetButton(_ title: String, url: String) -> some View {
        let selected = !url.isEmpty && webdavURL.lowercased().hasPrefix(url.lowercased())
        return Button(title) {
            if !url.isEmpty { webdavURL = url }
        }
        .font(.footnote.weight(selected ? .semibold : .medium))
        .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(selected ? ReadingTheme.accentFill : Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .buttonStyle(.plain)
    }

    private var webdavConfigSection: some View {
        Section {
            TextField(text: $webdavURL, prompt: Text(verbatim: "服务器地址（如 dav.jianguoyun.com/dav/）")) {
                Text("服务器地址")
            }
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            TextField("用户名 / 邮箱", text: $webdavUser)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("应用密码（保存在本机配置）", text: $webdavPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Text("远端目录")
                    .foregroundStyle(.secondary)
                TextField("pureread", text: $webdavSubDir)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Toggle("允许自签名 HTTPS 证书（仅限可信内网）", isOn: $allowSelfSigned)

            Button {
                Task { await saveAndTestWebDAV() }
            } label: {
                Label("保存并测试连接", systemImage: "globe")
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                Task { await uploadBackupToWebDAV() }
            } label: {
                Label("立即上传备份到 WebDAV", systemImage: "icloud.and.arrow.up")
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("WebDAV 服务器配置")
                .textCase(nil)
        } footer: {
            Text("应用密码仅保存在本机应用配置，导出备份时自动脱敏。")
        }
    }

    private var webdavRemoteSection: some View {
        Section {
            Button("刷新远端备份列表") {
                Task { await refreshRemoteList() }
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            ForEach(remoteBackups) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(.subheadline)
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复") {
                        Task { await restoreFromWebDAV(entry.name) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
            }
        } header: {
            Text("WebDAV 远端备份列表")
                .textCase(nil)
        }
    }

    private var iCloudSection: some View {
        Section {
            Toggle("启用 iCloud 阅读进度同步", isOn: $iCloudSyncEnabled).tint(ReadingTheme.toggleTint)
            if iCloudSyncEnabled {
                Toggle("仅在 Wi-Fi 下同步大文件", isOn: $iCloudWifiOnly).tint(ReadingTheme.toggleTint)
                PureReadLabeledRow("上次同步", value: lastICloudSyncText)
                Button("立即同步阅读进度到 iCloud") {
                    Task {
                        await syncICloudNow()
                        let df = DateFormatter()
                        df.dateFormat = "MM-dd HH:mm"
                        lastICloudSyncText = df.string(from: Date())
                    }
                }
                .disabled(isBusy)
            }
        } header: {
            Text("iCloud 跨设备进度同步")
                .textCase(nil)
        } footer: {
            Text("按每本书最新阅读时间戳自动合并进度，避免多设备覆盖冲突。")
        }
    }

    private var localBackupSection: some View {
        Section {
            Toggle("备份包含本地书籍清单", isOn: $includeLocalBooks).tint(ReadingTheme.toggleTint)
            Toggle("导出包含服务凭据（默认脱敏）", isOn: $includeSecrets).tint(ReadingTheme.toggleTint)
            Toggle("云端仅保留最近 10 份备份", isOn: $keepRecent10).tint(ReadingTheme.toggleTint)
            Toggle("开启 WebDAV 自动增量备份", isOn: $autoBackupWebDAV).tint(ReadingTheme.toggleTint)
            Toggle("恢复时覆盖同名配置（关闭则智能合并）", isOn: $restoreOverwrite).tint(ReadingTheme.toggleTint)

            Button("导出本地完整备份（.zip）") {
                Task {
                    do {
                        let payload = await container.buildBackupPayload()
                        let data = try PureReadBackupArchiver.exportZIP(payload: payload)
                        exportDocument = PureReadZIPDocument(data: data)
                        showExporter = true
                    } catch {
                        Toast.show("打包备份失败：\(error.localizedDescription)", kind: .warning)
                    }
                }
            }
            Button("从本地 .zip 备份恢复") {
                showImportZIP = true
            }
            .accessibilityIdentifier("sync.importZipButton")
            if let localBackupStatus {
                Text(localBackupStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("本地 ZIP 完整备份与恢复")
                .textCase(nil)
        } footer: {
            Text("备份包含：书架书籍与阅读进度、书源规则、正文净化规则、TTS 引擎配置、知识库划线批注及阅读统计会话。")
        }
    }

    private func saveAndTestWebDAV() async {
        isBusy = true
        defer { isBusy = false }
        let acc = currentAccount
        do {
            try await container.syncCoordinator.saveWebDAVAccount(acc)
            try await container.syncCoordinator.testWebDAVConnection(account: acc)
            statusMessage = "WebDAV 连接测试通过"
            Toast.show("WebDAV 连接成功")
        } catch {
            statusMessage = "连接失败：\(error.localizedDescription)"
            Toast.show(error.localizedDescription, kind: .warning)
        }
    }

    private func uploadBackupToWebDAV() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let acc = currentAccount
            try await container.syncCoordinator.saveWebDAVAccount(acc)
            let payload = await container.buildBackupPayload()
            let fileName = try await container.syncCoordinator.uploadWebDAVBackup(account: acc, payload: payload)
            statusMessage = "已上传：\(fileName)"
            Toast.show("备份上传成功")
            await refreshRemoteList()
        } catch {
            statusMessage = "上传失败：\(error.localizedDescription)"
            Toast.show(error.localizedDescription, kind: .warning)
        }
    }

    private func refreshRemoteList() async {
        isBusy = true
        defer { isBusy = false }
        do {
            remoteBackups = try await container.syncCoordinator.listWebDAVBackups(account: currentAccount)
            statusMessage = "远端发现 \(remoteBackups.count) 份 ZIP 备份"
        } catch {
            statusMessage = "拉取列表失败：\(error.localizedDescription)"
        }
    }

    private func restoreFromWebDAV(_ fileName: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let payload = try await container.syncCoordinator.downloadWebDAVBackup(account: currentAccount, fileName: fileName)
            await container.restoreBackupPayload(payload)
            statusMessage = "已从 \(fileName) 恢复（\(payload.books.count) 本书 / \(payload.sources.count) 条书源）"
            Toast.show("云端备份恢复完成")
        } catch {
            statusMessage = "恢复失败：\(error.localizedDescription)"
            Toast.show(error.localizedDescription, kind: .warning)
        }
    }

    private func syncICloudNow() async {
        isBusy = true
        defer { isBusy = false }
        let res = await container.syncCoordinator.syncProgressWithICloud(localBooks: container.books)
        for rec in res.merged {
            if let existing = container.books.first(where: { $0.bookUrl == rec.bookUrl }),
               rec.updatedAt > (existing.lastReadAt ?? existing.addedAt) {
                try? await container.libraryStore.updateReadingProgress(
                    bookUrl: rec.bookUrl,
                    chapterIndex: rec.chapterIndex,
                    chapterPosition: rec.chapterPosition,
                    chapterTitle: rec.chapterTitle
                )
            }
        }
        await container.reloadAll()
        statusMessage = "iCloud 已同步合并 \(res.pushed) 本书的阅读进度"
        Toast.show("iCloud 进度同步完成")
    }

    private func importLocalZIP(from url: URL) async {
        do {
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let payload = try PureReadBackupArchiver.importZIP(data)
            let msg = await container.restoreBackupPayload(payload)
            localBackupStatus = msg
            Toast.show(msg)
        } catch {
            localBackupStatus = "备份恢复失败：\(error.localizedDescription)"
            Toast.show("备份恢复失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}

struct PureReadZIPDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
