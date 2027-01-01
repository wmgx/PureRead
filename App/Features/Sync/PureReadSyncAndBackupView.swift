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
    @AppStorage("pureread.backupIncludeLocalBooks") private var includeLocalBooks = true
    @AppStorage("pureread.backupIncludeSecrets") private var includeSecrets = false
    @AppStorage("pureread.icloudSyncEnabled") private var iCloudSyncEnabled = true
    @AppStorage("pureread.icloudLastSyncText") private var lastICloudSyncText = "尚未同步"
    @AppStorage("pureread.webdavAutoSyncProgress") private var webdavAutoSyncProgress = false
    @AppStorage("pureread.webdavLastSyncText") private var lastWebDAVSyncText = "尚未同步"

    @State private var remoteBackups: [WebDAVEntry] = []
    @State private var isBusy = false
    @State private var statusMessage: String? = nil
    @State private var localBackupStatus: String? = nil
    @State private var showImportZIP = false
    @State private var exportDocument: PureReadZIPDocument? = nil
    @State private var showExporter = false
    @State private var pendingRestoreFileName: String? = nil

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
        .confirmationDialog("恢复云端备份", isPresented: Binding(
            get: { pendingRestoreFileName != nil },
            set: { if !$0 { pendingRestoreFileName = nil } }
        ), titleVisibility: .visible) {
            if let fileName = pendingRestoreFileName {
                Button("确认从「\(fileName)」恢复", role: .destructive) {
                    pendingRestoreFileName = nil
                    Task { await restoreFromWebDAV(fileName) }
                }
            }
            Button("取消", role: .cancel) { pendingRestoreFileName = nil }
        } message: {
            Text("恢复将合并云端备份中的书架进度、书源、规则与笔记记录。")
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
            Text("支持坚果云、AList、群晖、Nextcloud 等标准 WebDAV 服务。")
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
            SecureField("应用密码", text: $webdavPassword)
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

            Toggle("前后台切换自动通过 WebDAV 同步进度", isOn: $webdavAutoSyncProgress)
                .tint(ReadingTheme.toggleTint)
                .disabled(webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if webdavAutoSyncProgress {
                PureReadLabeledRow("上次进度同步", value: lastWebDAVSyncText)
            }

            Button {
                Task { await saveAndTestWebDAV() }
            } label: {
                Label("保存并测试连接", systemImage: "globe")
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                Task { await syncWebDAVProgressNow() }
            } label: {
                Label("立即同步阅读进度（WebDAV 增量）", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                Task { await uploadBackupToWebDAV() }
            } label: {
                Label("立即上传完整备份到 WebDAV", systemImage: "icloud.and.arrow.up")
            }
            .disabled(isBusy || webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let statusMessage {
                let isErr = statusMessage.contains("失败")
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(isErr ? Color.red : ReadingTheme.secondaryInk)
            }
        } header: {
            Text("WebDAV 服务器配置")
                .textCase(nil)
        } footer: {
            Text("密码仅存本地，导出备份时默认不包含。")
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
                        pendingRestoreFileName = entry.name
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
            Toggle("启用 iCloud 阅读进度同步", isOn: $iCloudSyncEnabled)
                .tint(ReadingTheme.toggleTint)
                .onChange(of: iCloudSyncEnabled) { enabled in
                    if enabled {
                        Task { await syncICloudNow(showToast: false) }
                    }
                }
            if iCloudSyncEnabled {
                PureReadLabeledRow("上次同步", value: lastICloudSyncText)
                Button("立即同步阅读进度到 iCloud") {
                    Task {
                        await syncICloudNow(showToast: true)
                    }
                }
                .disabled(isBusy)
            }
        } header: {
            Text("iCloud 跨设备进度同步")
                .textCase(nil)
        } footer: {
            Text("开启后将在启动、回到前台及远端变更时自动同步，并保留最新阅读进度。")
        }
    }

    private var localBackupSection: some View {
        Section {
            Toggle("备份包含本地书籍与正文文件", isOn: $includeLocalBooks).tint(ReadingTheme.toggleTint)
            Toggle("导出包含服务与书源登录凭据（默认脱敏）", isOn: $includeSecrets).tint(ReadingTheme.toggleTint)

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
            Text("包含书架进度、本地书籍源文件与插图、AI 伴读笔记、自定义分组、书签、书源、净化规则、朗读纠音配置、阅读设置及划线笔记。")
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

    private func syncICloudNow(showToast: Bool = true) async {
        isBusy = true
        defer { isBusy = false }
        let pushed = await container.syncICloudProgressNow(showToast: showToast)
        statusMessage = "iCloud 已同步合并 \(pushed) 本书的阅读进度"
    }

    private func syncWebDAVProgressNow() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let acc = currentAccount
            try await container.syncCoordinator.saveWebDAVAccount(acc)
            let pushed = try await container.syncWebDAVProgressNow(showToast: true)
            statusMessage = "WebDAV 已同步合并 \(pushed) 本书的阅读进度"
        } catch {
            statusMessage = "进度同步失败：\(error.localizedDescription)"
            Toast.show("WebDAV 进度同步失败：\(error.localizedDescription)", kind: .warning)
        }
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
