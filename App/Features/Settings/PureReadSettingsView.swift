import SwiftUI
import PureReadFoundation
import PureReadModels
import PureReadRuleEngine

/// 「我的」主页面：极简墨黑纸白卡片式分组布局（iPad 自动居中 760pt 宽）。
struct PureReadSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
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
                                PureReadStartupSettingsView()
                            } label: {
                                PureReadSettingsRow(title: "启动与手势", icon: "hand.draw")
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PureReadDownloadQueueView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "下载管理",
                                    icon: "arrow.down.circle",
                                    value: container.downloadSnapshots.isEmpty ? nil : "\(container.downloadSnapshots.count) 项"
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
            .readingHideNavBar(when: horizontalSizeClass != .regular)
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

// MARK: - 二级页：替换净化规则管理（搜索、分组、点击编辑、实时测试、作用域、正则开关与 JSON/URL 导入导出）

struct PureReadReplaceRulesView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var searchText = ""
    @State private var selectedGroup = "全部"
    @State private var editingRule: PureReadReplaceRule? = nil
    @State private var isCreatingNew = false
    @State private var showImportJSONSheet = false
    @State private var importJSONText = ""
    @State private var importError: String? = nil

    private var groups: [String] {
        let raw = container.replaceRules.compactMap { $0.group?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return ["全部"] + Array(Set(raw)).sorted()
    }

    private var filteredRules: [PureReadReplaceRule] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return container.replaceRules.filter { r in
            if selectedGroup != "全部", (r.group ?? "") != selectedGroup { return false }
            guard !q.isEmpty else { return true }
            return r.name.localizedCaseInsensitiveContains(q)
                || r.pattern.localizedCaseInsensitiveContains(q)
                || (r.group?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(groups, id: \.self) { g in
                            let active = selectedGroup == g
                            Button {
                                selectedGroup = g
                            } label: {
                                Text(g)
                                    .font(.caption.weight(active ? .semibold : .regular))
                                    .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            Form {
                if container.replaceRules.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Text("暂无替换净化规则")
                                .font(.subheadline.weight(.medium))
                            Text("可在阅读正文选中文字后一键添加净化规则，或点击右上角「+」新建或导入。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }
                } else {
                    Section("匹配规则（\(filteredRules.count) / \(container.replaceRules.count)）") {
                        ForEach(filteredRules) { rule in
                            HStack(spacing: 12) {
                                Button {
                                    isCreatingNew = false
                                    editingRule = rule
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(rule.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(rule.isEnabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                            if let g = rule.group, !g.isEmpty {
                                                Text(g)
                                                    .font(.caption2)
                                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1)
                                                    .background(ReadingTheme.flatCard, in: Capsule())
                                            }
                                            Text(rule.isRegex ? "正则" : "字面")
                                                .font(.caption2)
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                        }
                                        Text(rule.pattern)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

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
        }
        .searchable(text: $searchText, prompt: "搜索规则名、分组或表达式")
        .navigationTitle("替换净化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        isCreatingNew = true
                        editingRule = PureReadReplaceRule(name: "", pattern: "")
                    } label: {
                        Label("新建净化规则", systemImage: "plus")
                    }
                    Button {
                        importJSONText = ""
                        importError = nil
                        showImportJSONSheet = true
                    } label: {
                        Label("粘贴 JSON / 链接导入", systemImage: "doc.on.clipboard")
                    }
                    if !container.replaceRules.isEmpty {
                        Button {
                            let enc = JSONEncoder()
                            enc.outputFormatting = [.prettyPrinted]
                            if let data = try? enc.encode(container.replaceRules),
                               let str = String(data: data, encoding: .utf8) {
                                UIPasteboard.general.string = str
                                Toast.show("已复制 \(container.replaceRules.count) 条净化规则 JSON")
                            }
                        } label: {
                            Label("导出全部规则 JSON", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            PureReadReplaceRuleEditorSheet(rule: rule, isNew: isCreatingNew) { saved in
                Task {
                    await container.saveReplaceRule(saved)
                    Toast.show("净化规则已保存")
                }
            }
        }
        .sheet(isPresented: $showImportJSONSheet) {
            ReadingNavigationStack {
                Form {
                    Section("粘贴替换规则 JSON 数组或远程链接") {
                        TextEditor(text: $importJSONText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 180)
                        if let importError {
                            Text(importError).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle("导入净化规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showImportJSONSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导入") {
                            Task { await runRulesImport() }
                        }
                        .disabled(importJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func runRulesImport() async {
        var raw = importJSONText.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://"),
           let url = URL(string: raw),
           let (d, _) = try? await URLSession.shared.data(from: url) {
            raw = String(decoding: d, as: UTF8.self)
        }
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            importError = "无法解析为有效 JSON"
            return
        }
        let arr: [[String: Any]] = (obj as? [[String: Any]]) ?? ((obj as? [String: Any]).map { [$0] } ?? [])
        let baseID = Int64(Date().timeIntervalSince1970 * 1000)
        var imported: [PureReadReplaceRule] = []
        for (idx, item) in arr.enumerated() {
            let pat = (item["pattern"] as? String) ?? ""
            guard !pat.isEmpty else { continue }
            let nm = (item["name"] as? String) ?? "规则 \(idx + 1)"
            let rep = (item["replacement"] as? String) ?? ""
            let grp = item["group"] as? String
            let isRe = (item["isRegex"] as? Bool) ?? true
            let sc = item["scope"] as? String
            let scT = (item["scopeTitle"] as? Bool) ?? false
            let scC = (item["scopeContent"] as? Bool) ?? true
            let en = (item["isEnabled"] as? Bool) ?? true
            imported.append(PureReadReplaceRule(
                id: baseID + Int64(idx),
                name: nm,
                group: grp,
                pattern: pat,
                replacement: rep,
                isRegex: isRe,
                scope: sc,
                scopeTitle: scT,
                scopeContent: scC,
                isEnabled: en,
                sortOrder: idx
            ))
        }
        guard !imported.isEmpty else {
            importError = "未发现有效替换规则"
            return
        }
        try? await container.libraryStore.upsertReplaceRules(imported)
        await container.reloadAll()
        showImportJSONSheet = false
        Toast.show("已导入 \(imported.count) 条替换净化规则")
    }
}

struct PureReadReplaceRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let rule: PureReadReplaceRule
    let isNew: Bool
    let onSave: (PureReadReplaceRule) -> Void

    @State private var name: String
    @State private var group: String
    @State private var pattern: String
    @State private var replacement: String
    @State private var isRegex: Bool
    @State private var scope: String
    @State private var scopeContent: Bool
    @State private var scopeTitle: Bool
    @State private var isEnabled: Bool
    @State private var sampleText = "测试正文：请大家投月票支持本书！https://example.com"

    init(rule: PureReadReplaceRule, isNew: Bool, onSave: @escaping (PureReadReplaceRule) -> Void) {
        self.rule = rule
        self.isNew = isNew
        self.onSave = onSave
        _name = State(initialValue: rule.name)
        _group = State(initialValue: rule.group ?? "")
        _pattern = State(initialValue: rule.pattern)
        _replacement = State(initialValue: rule.replacement)
        _isRegex = State(initialValue: rule.isRegex)
        _scope = State(initialValue: rule.scope ?? "")
        _scopeContent = State(initialValue: rule.scopeContent)
        _scopeTitle = State(initialValue: rule.scopeTitle)
        _isEnabled = State(initialValue: rule.isEnabled)
    }

    private var previewResult: String {
        let draft = PureReadReplaceRule(
            id: rule.id,
            name: name,
            pattern: pattern,
            replacement: replacement,
            isRegex: isRegex,
            isEnabled: true
        )
        return draft.apply(to: sampleText)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("规则内容") {
                    TextField("规则名称", text: $name)
                    TextField("分组（可选）", text: $group)
                    TextField(isRegex ? "匹配正则表达式" : "匹配字面文本", text: $pattern)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("替换为（留空即删除）", text: $replacement)
                }

                Section("匹配模式与作用范围") {
                    Toggle("使用正则表达式", isOn: $isRegex).tint(ReadingTheme.toggleTint)
                    Toggle("作用于正文", isOn: $scopeContent).tint(ReadingTheme.toggleTint)
                    Toggle("作用于章节标题", isOn: $scopeTitle).tint(ReadingTheme.toggleTint)
                    TextField("限定书名或书源（逗号分隔，留空全局）", text: $scope)
                        .textInputAutocapitalization(.never)
                    Toggle("启用此规则", isOn: $isEnabled).tint(ReadingTheme.toggleTint)
                }

                Section("实时测试当前草稿") {
                    TextEditor(text: $sampleText)
                        .font(.caption)
                        .frame(minHeight: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("净化后结果").font(.caption2).foregroundStyle(.secondary)
                        Text(previewResult)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.ink)
                    }
                }
            }
            .navigationTitle(isNew ? "新建净化规则" : "编辑净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var saved = rule
                        saved.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanG = group.trimmingCharacters(in: .whitespacesAndNewlines)
                        saved.group = cleanG.isEmpty ? nil : cleanG
                        saved.pattern = pattern
                        saved.replacement = replacement
                        saved.isRegex = isRegex
                        let cleanS = scope.trimmingCharacters(in: .whitespacesAndNewlines)
                        saved.scope = cleanS.isEmpty ? nil : cleanS
                        saved.scopeContent = scopeContent
                        saved.scopeTitle = scopeTitle
                        saved.isEnabled = isEnabled
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pattern.isEmpty)
                }
            }
        }
    }
}

// MARK: - 二级页：存储空间与数据库维护

struct PureReadStorageMaintenanceView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.cacheLimitMB") private var cacheLimitMB: Int = 256
    @AppStorage("pureread.prefetchChapterCount") private var prefetchChapterCount: Int = 3
    @State private var storageHealth: PureReadStorageHealth?
    @State private var compactStatus: String?
    @State private var isWorking = false
    @State private var showClearAllConfirm = false

    var body: some View {
        Form {
            Section("缓存策略") {
                Picker("临时缓存上限", selection: $cacheLimitMB) {
                    Text("128 MB").tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                }
                Stepper("阅读预加载章节：\(prefetchChapterCount) 章", value: $prefetchChapterCount, in: 0...10)
            }

            Section {
                Button {
                    Task {
                        await container.chapterCacheStore.clearTemporaryCache()
                        Toast.show("已清理临时阅读缓存（离线下载已保留）")
                    }
                } label: {
                    Label("仅清理临时阅读缓存", systemImage: "trash.slash")
                }
                Button {
                    URLCache.shared.removeAllCachedResponses()
                    if let cookies = HTTPCookieStorage.shared.cookies {
                        for c in cookies { HTTPCookieStorage.shared.deleteCookie(c) }
                    }
                    Toast.show("已清理网页缓存与临时 Cookie")
                } label: {
                    Label("清理网页缓存与 Cookie", systemImage: "safari")
                }
                Button {
                    Task { await compactDatabase() }
                } label: {
                    Label("整理并压缩数据库", systemImage: "externaldrive.badge.checkmark")
                }
                .disabled(isWorking)

                Button(role: .destructive) {
                    showClearAllConfirm = true
                } label: {
                    Label("清空全部临时缓存", systemImage: "exclamationmark.triangle")
                }

                if let compactStatus {
                    Text(compactStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("缓存与维护")
            } footer: {
                Text("临时阅读缓存保存在可回收目录，主动离线下载保存在独立持久化目录，常规清理互不影响。")
            }

            if let health = storageHealth {
                Section("存储与数据库状态") {
                    PureReadLabeledRow("本地与在线书籍", value: "\(container.books.count + container.privateBooks.count) 本")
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
        .confirmationDialog("清空缓存", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
            Button("确认清理", role: .destructive) {
                Task {
                    await container.chapterCacheStore.clearTemporaryCache()
                    URLCache.shared.removeAllCachedResponses()
                    Toast.show("全部缓存已清理")
                }
            }
            Button("取消", role: .cancel) {}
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
    @AppStorage("pureread.diagnosticsEnabled") private var diagnosticsEnabled: Bool = true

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

            Section("诊断日志") {
                Toggle("记录运行诊断日志", isOn: $diagnosticsEnabled)
                    .tint(ReadingTheme.toggleTint)
                NavigationLink {
                    PureReadDiagnosticsLogListView()
                } label: {
                    Label("查看与导出运行诊断日志", systemImage: "doc.text.magnifyingglass")
                }
            }

            Section("开源组件与声明") {
                PureReadLabeledRow("Bundle ID", value: Bundle.main.bundleIdentifier ?? "top.wmgx.purereader")
                PureReadLabeledRow("第三方依赖", value: "SwiftSoup (MIT) · Kanna (MIT)")
                Text("纯阅为纯本地客户端阅读器，不内置任何第三方内容源，所有书源、AI 接口与朗读密钥均仅保存在您的本机设备配置中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("帮助与关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadDiagnosticsLogListView: View {
    @State private var searchText = ""
    @State private var levelFilter = "全部"
    @State private var events: [PureReadLogEvent] = []

    private var filtered: [PureReadLogEvent] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return events.filter { ev in
            if levelFilter != "全部" && ev.level.rawValue != levelFilter { return false }
            guard !q.isEmpty else { return true }
            return ev.category.localizedCaseInsensitiveContains(q) || ev.message.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("级别", selection: $levelFilter) {
                Text("全部").tag("全部")
                Text("INFO").tag("INFO")
                Text("WARN").tag("WARN")
                Text("ERROR").tag("ERROR")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            List(filtered) { event in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("[\(event.level.rawValue)] [\(event.category)]")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(event.level == .error ? .red : (event.level == .warning ? .orange : ReadingTheme.ink))
                        Spacer()
                        Text(event.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(event.message).font(.caption).textSelection(.enabled)
                }
            }
        }
        .searchable(text: $searchText, prompt: "筛选分类或关键字")
        .navigationTitle("运行诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("复制") {
                    let dump = filtered.map { "[\($0.date)] [\($0.level.rawValue)] [\($0.category)] \($0.message)" }.joined(separator: "\n")
                    UIPasteboard.general.string = dump
                    Toast.show("已复制 \(filtered.count) 条诊断日志")
                }
            }
        }
        .onAppear {
            events = PureReadDiagnostics.shared.recentEvents()
        }
    }
}

// MARK: - 二级页：阅读记录 / 全局阅读设置 / 高级设置 / 下载管理 / 启动与网络 / 文件管理

struct PureReadReadingHistoryView: View {
    enum HistorySort: String, CaseIterable, Identifiable {
        case recent = "最近阅读"
        case name = "按书名"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.recordReadingDuration") private var recordDuration: Bool = true
    @State private var searchText = ""
    @State private var sortMode: HistorySort = .recent
    @State private var totalMinutes: Int = 0
    @State private var activeBook: PureReadBook? = nil
    @State private var showClearConfirm = false

    private var recentBooks: [PureReadBook] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = container.books.filter { book in
            guard book.lastReadAt != nil || book.currentChapterIndex > 0 else { return false }
            guard !q.isEmpty else { return true }
            return book.name.localizedCaseInsensitiveContains(q) || book.author.localizedCaseInsensitiveContains(q)
        }
        switch sortMode {
        case .recent:
            return base.sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
        case .name:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        List {
            Section {
                PureReadLabeledRow("累计记录时长", value: totalMinutes >= 60 ? "\(totalMinutes / 60) 小时 \(totalMinutes % 60) 分钟" : "\(totalMinutes) 分钟")
                Toggle("自动记录阅读时长", isOn: $recordDuration)
                    .tint(ReadingTheme.toggleTint)
            }

            Section("最近阅读（\(recentBooks.count) 本）") {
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
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    await container.statsStore.deleteSessions(forBookUrl: book.bookUrl)
                                    var updated = book
                                    updated.lastReadAt = nil
                                    await container.upsertBook(updated)
                                    await reloadTotal()
                                }
                            } label: {
                                Label("清除记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "搜索阅读记录")
        .navigationTitle("阅读记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("排序", selection: $sortMode) {
                        ForEach(HistorySort.allCases) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空全部统计记录", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task { await reloadTotal() }
        .confirmationDialog("清空阅读记录", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("确认清空", role: .destructive) {
                Task {
                    await container.statsStore.clearAllSessions()
                    await reloadTotal()
                    Toast.show("阅读记录已清空")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $activeBook) { book in
            PureReadReaderView(book: book).environmentObject(container)
        }
    }

    private func reloadTotal() async {
        let snap = await container.statsStore.snapshot()
        totalMinutes = snap.totalSeconds / 60
    }
}

struct PureReadGlobalReadingPreferencesView: View {
    @AppStorage("pureread.fontSize") private var fontSize: Double = 19
    @AppStorage("pureread.readerFontName") private var readerFontName: String = ""
    @AppStorage("pureread.lineSpacing") private var lineSpacing: Double = 10
    @AppStorage("pureread.paragraphSpacing") private var paragraphSpacing: Double = 12
    @AppStorage("pureread.horizontalPadding") private var horizontalPadding: Double = 22
    @AppStorage("pureread.theme") private var themeRaw: String = PureReadTheme.system.rawValue
    @AppStorage("pureread.pageMode") private var pageModeRaw: String = PureReadPageMode.cover.rawValue
    @AppStorage("pureread.returnToChapterStart") private var returnToChapterStart: Bool = false
    @AppStorage("pureread.scheduledNightEnabled") private var scheduledNightEnabled: Bool = false
    @AppStorage("pureread.scheduledNightStartHour") private var nightStartHour: Int = 22
    @AppStorage("pureread.scheduledNightEndHour") private var nightEndHour: Int = 7
    @AppStorage("pureread.restReminderMinutes") private var restReminderMinutes: Int = 0

    var body: some View {
        Form {
            Section("排版预览") {
                VStack(alignment: .leading, spacing: paragraphSpacing) {
                    Text("\u{3000}\u{3000}山风拂过青石小径，远处松涛阵阵。阅读排版更改会立即应用到所有书籍正文。")
                        .font(.system(size: fontSize))
                        .lineSpacing(lineSpacing)
                }
                .padding(.vertical, 8)
            }
            Section("文字与间距") {
                Picker("阅读字体", selection: $readerFontName) {
                    ForEach(PureReadReaderFont.allCases) { f in
                        Text(f.displayName).tag(f.rawValue)
                    }
                }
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
            Section("主题、翻页与定时护眼") {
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
                Toggle("顶部返回章首按钮", isOn: $returnToChapterStart).tint(ReadingTheme.toggleTint)
                Toggle("定时自动夜间模式", isOn: $scheduledNightEnabled).tint(ReadingTheme.toggleTint)
                if scheduledNightEnabled {
                    Stepper("夜间开始时间：\(nightStartHour):00", value: $nightStartHour, in: 18...23)
                    Stepper("日间恢复时间：\(nightEndHour):00", value: $nightEndHour, in: 4...10)
                }
                Picker("护眼休息提醒", selection: $restReminderMinutes) {
                    Text("关闭").tag(0)
                    Text("每 30 分钟").tag(30)
                    Text("每 45 分钟").tag(45)
                    Text("每 60 分钟").tag(60)
                }
            }
        }
        .navigationTitle("阅读设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PureReadDownloadQueueView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    var body: some View {
        List {
            if container.downloadSnapshots.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("当前无活跃下载任务")
                            .font(.subheadline.weight(.medium))
                        Text("可在阅读目录或书籍详情中选择全本或后续章节离线下载，切换页面不会中断后台任务。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                ForEach(Array(container.downloadSnapshots.values), id: \.bookUrl) { snap in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(snap.bookTitle).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(snap.completedCount) / \(snap.totalTargetCount) 章")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: snap.progress)
                        HStack(spacing: 12) {
                            if snap.state == .running {
                                Button("暂停") {
                                    Task { await container.downloadManager.pause(bookUrl: snap.bookUrl) }
                                }
                                .font(.caption)
                            } else if snap.state == .paused {
                                Button("继续") {
                                    Task { await container.downloadManager.resume(bookUrl: snap.bookUrl) }
                                }
                                .font(.caption)
                            }
                            if snap.failedCount > 0 {
                                Button("重试 \(snap.failedCount) 章失败") {
                                    Task { await container.downloadManager.retryFailed(bookUrl: snap.bookUrl) }
                                }
                                .font(.caption)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PureReadAdvancedSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    var body: some View {
        Form {
            Section("规则与净化") {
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
                NavigationLink("网络与请求设置") { PureReadNetworkSettingsView() }
            }
            Section("文件与传书") {
                NavigationLink("本地文件与书籍管理") { PureReadFileManagementView() }
                NavigationLink("Wi-Fi 局域网传书") { PureReadWiFiTransferView() }
            }
        }
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadStartupSettingsView: View {
    @AppStorage("pureread.defaultLaunchTab") private var defaultTab: Int = 0
    @AppStorage("pureread.restoreLastReadingOnLaunch") private var restoreLastReading: Bool = false
    @AppStorage("pureread.autoRefreshShelfOnLaunch") private var autoRefreshShelf: Bool = false
    @AppStorage("pureread.autoDownloadNewChapters") private var autoDownloadNew: Bool = false
    @AppStorage(PureReadEdgeBackSettings.enabledKey) private var edgeBackEnabled: Bool = true
    @AppStorage(PureReadEdgeBackSettings.bothSidesKey) private var edgeBackBothSides: Bool = true

    var body: some View {
        Form {
            Section {
                Toggle("全局侧边阻尼返回", isOn: $edgeBackEnabled)
                    .tint(ReadingTheme.toggleTint)
                if edgeBackEnabled {
                    Picker("触发边缘", selection: $edgeBackBothSides) {
                        Text("左右双侧（阅读器仅左侧）").tag(true)
                        Text("仅左边缘").tag(false)
                    }
                }
            } header: {
                Text("全局返回手势")
            } footer: {
                Text("开启后从屏幕侧边向内轻滑可拉出带阻尼与轻震反馈的返回指示器，松手即可平滑返回上一页；关闭则恢复系统默认左滑返回。")
            }
            Section("启动行为") {
                Picker("默认启动页面", selection: $defaultTab) {
                    Text("书架").tag(0)
                    Text("找书").tag(1)
                    Text("我的").tag(2)
                }
                Toggle("启动时自动回到上次阅读", isOn: $restoreLastReading).tint(ReadingTheme.toggleTint)
            }
            Section("书架自动维护") {
                Toggle("打开书架时自动检查更新", isOn: $autoRefreshShelf).tint(ReadingTheme.toggleTint)
                Toggle("发现新章节时自动缓存", isOn: $autoDownloadNew).tint(ReadingTheme.toggleTint)
            }
        }
        .navigationTitle("启动与手势")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadNetworkSettingsView: View {
    @AppStorage("pureread.customUserAgent") private var userAgent: String = ""
    @AppStorage("pureread.requestTimeoutSec") private var timeoutSec: Int = 15
    @AppStorage("pureread.searchConcurrency") private var concurrency: Int = 8
    @AppStorage("pureread.ignoreCertErrors") private var ignoreCertErrors: Bool = false

    var body: some View {
        Form {
            Section("请求头与超时") {
                TextField("自定义 User-Agent（留空使用系统默认）", text: $userAgent)
                    .font(.caption)
                    .textInputAutocapitalization(.never)
                Stepper("单次请求超时：\(timeoutSec) 秒", value: $timeoutSec, in: 5...60, step: 5)
                Stepper("多源搜索并发数：\(concurrency)", value: $concurrency, in: 2...20)
            }
            Section("安全选项") {
                Toggle("忽略自签名证书错误（仅限内网书源）", isOn: $ignoreCertErrors).tint(ReadingTheme.toggleTint)
            }
        }
        .navigationTitle("网络与请求设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadFileManagementView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    private var localBooks: [PureReadBook] {
        (container.books + container.privateBooks).filter(\.isLocal)
    }

    var body: some View {
        List {
            Section("本地导入书籍（\(localBooks.count) 本）") {
                if localBooks.isEmpty {
                    Text("暂无本地导入书籍").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(localBooks) { book in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(book.name).font(.subheadline.weight(.medium))
                                Text("\(book.totalChapters) 章 · \(book.kind.rawValue)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    await container.deleteBook(book)
                                    Toast.show("已删除本地书籍《\(book.name)》")
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("本地文件管理")
        .navigationBarTitleDisplayMode(.inline)
    }
}
