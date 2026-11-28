import SwiftUI
import PureReadFoundation
import PureReadModels
import PureReadRuleEngine

/// 「我的」主页面：极简墨黑纸白卡片式分组布局（iPad 自动居中 760pt 宽）。
struct PureReadSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var highlightCount: Int = 0
    @State private var aiModelLabel: String = "未设置"

    private var appearanceTitle: String {
        switch container.appThemeMode {
        case "1": return "浅色"
        case "2": return "深色"
        default: return "跟随系统"
        }
    }

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PureReadPageHeader(title: "我的") {
                        EmptyView()
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        PureReadSettingsSection(title: "我的阅读") {
                            NavigationLink {
                                PureReadReadingHistoryView()
                            } label: {
                                PureReadSettingsRow(title: "阅读记录", icon: "clock")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadStatisticsView()
                            } label: {
                                PureReadSettingsRow(title: "阅读统计", icon: "chart.bar")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadKnowledgeHubView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "笔记与摘录",
                                    icon: "highlighter",
                                    value: highlightCount > 0 ? "\(highlightCount) 条" : nil,
                                    showsSeparator: false
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        PureReadSettingsSection(title: "阅读偏好") {
                            NavigationLink {
                                PureReadGlobalReadingPreferencesView()
                            } label: {
                                PureReadSettingsRow(title: "阅读设置", icon: "textformat.size")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadTTSSettingsView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "朗读设置",
                                    icon: "waveform",
                                    value: container.defaultTTSEngine?.name
                                )
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadAISettingsAndUsageView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "AI",
                                    icon: "sparkles",
                                    value: aiModelLabel,
                                    showsSeparator: false
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        PureReadSettingsSection(title: "内容与来源") {
                            NavigationLink {
                                PureReadSourcesView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "书源管理",
                                    icon: "globe",
                                    value: container.sources.isEmpty ? nil : "\(container.sources.count) 条"
                                )
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadAdvancedSettingsView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "高级设置",
                                    icon: "slider.horizontal.3",
                                    showsSeparator: false
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        PureReadSettingsSection(title: "应用与数据") {
                            Menu {
                                Picker("应用外观", selection: $container.appThemeMode) {
                                    Text("跟随系统").tag("0")
                                    Text("浅色").tag("1")
                                    Text("深色").tag("2")
                                }
                                if container.appThemeMode == "0" || container.appThemeMode == "2" {
                                    Divider()
                                    Toggle("深色使用 OLED 纯黑背景", isOn: $container.useOLEDPureBlack)
                                }
                            } label: {
                                PureReadSettingsRow(
                                    title: "应用外观",
                                    icon: "circle.lefthalf.filled",
                                    value: appearanceTitle
                                )
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadSyncAndBackupView()
                            } label: {
                                PureReadSettingsRow(title: "同步与备份", icon: "icloud")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadStorageMaintenanceView()
                            } label: {
                                PureReadSettingsRow(title: "存储空间", icon: "internaldrive")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadDiagnosticsAndAboutView()
                            } label: {
                                PureReadSettingsRow(title: "帮助与关于", icon: "info.circle", showsSeparator: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .padding(.bottom, container.audioController.hasActiveSession ? 104 : 32)
            }
            .background(ReadingTheme.profileCanvas.ignoresSafeArea())
            .navigationBarHidden(true)
            .task {
                await refreshSummaryBadges()
            }
            .onAppear {
                Task { await refreshSummaryBadges() }
            }
        }
    }

    private func refreshSummaryBadges() async {
        let highlights = (try? await container.highlightStore.allHighlights()) ?? []
        highlightCount = highlights.count
        let aiCfg = await container.aiService.loadConfig()
        let key = await container.aiService.loadAPIKey().trimmingCharacters(in: .whitespacesAndNewlines)
        aiModelLabel = (!key.isEmpty && !aiCfg.model.isEmpty) ? aiCfg.model : "未设置"
    }
}

// MARK: - 二级页：替换净化规则管理

struct PureReadReplaceRulesView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var showAddSheet = false
    @State private var name = ""
    @State private var pattern = ""
    @State private var replacement = ""

    var body: some View {
        Form {
            if container.replaceRules.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Text("暂无替换净化规则")
                            .font(.subheadline.weight(.medium))
                        Text("可在阅读正文选中文字后一键添加净化规则，或点击右上角「+」新建。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                Section("已保存规则（\(container.replaceRules.count)）") {
                    ForEach(container.replaceRules) { rule in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(rule.isEnabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                Text(rule.pattern)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Toggle("", isOn: Binding(
                                get: { rule.isEnabled },
                                set: { enabled in
                                    var updated = rule
                                    updated.isEnabled = enabled
                                    Task { await container.saveReplaceRule(updated) }
                                }
                            ))
                            .labelsHidden()
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await container.deleteReplaceRule(rule) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("替换净化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    name = ""
                    pattern = ""
                    replacement = ""
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            ReadingNavigationStack {
                Form {
                    Section("规则内容") {
                        TextField("规则名称", text: $name)
                        TextField("匹配正则", text: $pattern)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("替换为（留空即删除）", text: $replacement)
                    }
                }
                .navigationTitle("新建净化规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showAddSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !n.isEmpty, !p.isEmpty else { return }
                            let rule = PureReadReplaceRule(name: n, pattern: p, replacement: replacement)
                            showAddSheet = false
                            Task {
                                await container.saveReplaceRule(rule)
                                Toast.show("净化规则已保存")
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

// MARK: - 二级页：存储空间与数据库维护

struct PureReadStorageMaintenanceView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var storageHealth: PureReadStorageHealth?
    @State private var compactStatus: String?
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                Button {
                    Task {
                        await container.chapterCacheStore.clearTemporaryCache()
                        Toast.show("已清理临时阅读缓存（离线下载已保留）")
                    }
                } label: {
                    Label("清理临时阅读缓存", systemImage: "trash.slash")
                }
                Button {
                    Task { await compactDatabase() }
                } label: {
                    Label("整理并压缩数据库", systemImage: "externaldrive.badge.checkmark")
                }
                .disabled(isWorking)
                if let compactStatus {
                    Text(compactStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("缓存与维护")
            } footer: {
                Text("临时阅读缓存清理不会影响已主动下载的离线章节与本地导入书籍。")
            }

            if let health = storageHealth {
                Section("数据库状态") {
                    PureReadLabeledRow("WAL 读写分离", value: health.walEnabled ? "已开启" : "未开启")
                    PureReadLabeledRow("并发读连接池", value: "\(health.readerPoolSize) 条")
                    PureReadLabeledRow("数据结构版本", value: "v\(health.schemaVersion)")
                    PureReadLabeledRow("主库 / WAL 占用", value: "\(formatBytes(health.databaseBytes)) / \(formatBytes(health.walBytes))")
                }
            }
        }
        .navigationTitle("存储空间")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            storageHealth = try? await container.libraryStore.pool.healthSnapshot()
        }
    }

    private func compactDatabase() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await container.libraryStore.pool.compact()
            compactStatus = "数据库整理完成"
            storageHealth = try? await container.libraryStore.pool.healthSnapshot()
            Toast.show("数据库整理完成")
        } catch {
            compactStatus = "整理失败：\(error.localizedDescription)"
        }
    }

    private func formatBytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

// MARK: - 二级页：帮助、诊断与关于

struct PureReadDiagnosticsAndAboutView: View {
    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("BrandIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("纯阅 PureRead")
                            .font(.headline)
                        Text("版本 \(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("诊断") {
                NavigationLink {
                    List(PureReadDiagnostics.shared.recentEvents()) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("[\(event.category)]").font(.caption.weight(.semibold))
                                Spacer()
                                Text(event.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(event.message).font(.caption)
                        }
                    }
                    .navigationTitle("运行诊断日志")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("查看运行诊断日志", systemImage: "doc.text.magnifyingglass")
                }
            }

            Section("开源与信息") {
                PureReadLabeledRow("Bundle ID", value: Bundle.main.bundleIdentifier ?? "top.wmgx.purereader")
                PureReadLabeledRow("第三方依赖", value: "SwiftSoup (MIT) · Kanna (MIT)")
            }
        }
        .navigationTitle("帮助与关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 二级页：阅读记录 / 全局阅读设置 / 高级设置

struct PureReadReadingHistoryView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var activeBook: PureReadBook? = nil

    private var recentBooks: [PureReadBook] {
        container.books
            .filter { $0.lastReadAt != nil || $0.currentChapterIndex > 0 }
            .sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
    }

    var body: some View {
        List {
            if recentBooks.isEmpty {
                Text("暂无阅读记录，打开任意书籍开始阅读后将在此展示。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(recentBooks) { book in
                    Button {
                        activeBook = book
                    } label: {
                        HStack(spacing: 12) {
                            PureReadBookCoverView(
                                title: book.name,
                                author: book.author,
                                coverURL: book.customCoverUrl ?? book.coverUrl,
                                cornerRadius: 5
                            )
                            .frame(width: 40, height: 56)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.name).font(.body.weight(.medium)).foregroundStyle(ReadingTheme.ink)
                                Text(book.currentChapterTitle ?? "第 \(book.currentChapterIndex + 1) 章")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let dt = book.lastReadAt {
                                Text(dt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("阅读记录")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $activeBook) { book in
            PureReadReaderView(book: book).environmentObject(container)
        }
    }
}

struct PureReadGlobalReadingPreferencesView: View {
    @AppStorage("pureread.fontSize") private var fontSize: Double = 19
    @AppStorage("pureread.lineSpacing") private var lineSpacing: Double = 10
    @AppStorage("pureread.paragraphSpacing") private var paragraphSpacing: Double = 12
    @AppStorage("pureread.horizontalPadding") private var horizontalPadding: Double = 22
    @AppStorage("pureread.theme") private var themeRaw: String = PureReadTheme.system.rawValue
    @AppStorage("pureread.pageMode") private var pageModeRaw: String = PureReadPageMode.cover.rawValue
    @AppStorage("pureread.returnToChapterStart") private var returnToChapterStart: Bool = false

    var body: some View {
        Form {
            Section("排版预览") {
                VStack(alignment: .leading, spacing: paragraphSpacing) {
                    Text("\u{3000}\u{3000}秦末天下大乱，沛县风起云涌。阅读排版更改会立即应用到所有书籍正文。")
                        .font(.system(size: fontSize))
                        .lineSpacing(lineSpacing)
                }
                .padding(.vertical, 8)
            }
            Section("文字与间距") {
                Stepper("字号：\(Int(fontSize)) pt", value: $fontSize, in: 13...32, step: 1)
                HStack {
                    Text("行间距")
                    Slider(value: $lineSpacing, in: 4...24, step: 1).tint(ReadingTheme.accent)
                    Text("\(Int(lineSpacing))").monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Text("段间距")
                    Slider(value: $paragraphSpacing, in: 4...28, step: 2).tint(ReadingTheme.accent)
                    Text("\(Int(paragraphSpacing))").monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Text("左右边距")
                    Slider(value: $horizontalPadding, in: 10...44, step: 2).tint(ReadingTheme.accent)
                    Text("\(Int(horizontalPadding))").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Section("主题与翻页") {
                Picker("阅读主题", selection: $themeRaw) {
                    ForEach(PureReadTheme.allCases) { item in
                        Text(item.rawValue).tag(item.rawValue)
                    }
                }
                Picker("翻页方式", selection: $pageModeRaw) {
                    ForEach(PureReadPageMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode.rawValue)
                    }
                }
                Toggle("顶部返回章首按钮", isOn: $returnToChapterStart)
            }
        }
        .navigationTitle("阅读设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PureReadAdvancedSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    var body: some View {
        Form {
            Section("正文净化") {
                NavigationLink {
                    PureReadReplaceRulesView()
                } label: {
                    HStack {
                        Text("替换净化")
                        Spacer()
                        Text("\(container.replaceRules.count) 条")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("扩展传书与书库") {
                NavigationLink("Wi-Fi 局域网传书") { PureReadWiFiTransferView() }
                NavigationLink("OPDS 在线书库") { PureReadOPDSBrowserView() }
            }
        }
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
