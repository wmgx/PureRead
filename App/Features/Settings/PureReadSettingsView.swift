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

                    VStack(alignment: .leading, spacing: 22) {
                        PureReadSettingsSection(title: "我的阅读") {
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
                                    title: "AI 伴读",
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
                                PureReadReplaceRulesView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "替换净化",
                                    icon: "wand.and.stars",
                                    value: container.replaceRules.isEmpty ? nil : "\(container.replaceRules.count) 条"
                                )
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadWiFiTransferView()
                            } label: {
                                PureReadSettingsRow(title: "Wi-Fi 传书", icon: "wifi")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadOPDSBrowserView()
                            } label: {
                                PureReadSettingsRow(title: "OPDS 书库", icon: "books.vertical", showsSeparator: false)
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
            .background(ReadingTheme.canvas.ignoresSafeArea())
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
