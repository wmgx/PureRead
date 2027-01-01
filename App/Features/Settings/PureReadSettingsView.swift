import SwiftUI
import PureReadFoundation
import PureReadLibrary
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
        case "3":
            let d = PureReadThemeSchedule.formatMinutes(container.themeScheduleDarkMinutes)
            let l = PureReadThemeSchedule.formatMinutes(container.themeScheduleLightMinutes)
            return "定时 \(d)–\(l)"
        default: return "跟随系统"
        }
    }

    private func minutesDateBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding<Date>(
            get: {
                let cal = Calendar.current
                let clamped = PureReadThemeSchedule.clampedMinutes(minutes.wrappedValue)
                var comps = cal.dateComponents([.year, .month, .day], from: Date())
                comps.hour = clamped / 60
                comps.minute = clamped % 60
                return cal.date(from: comps) ?? Date()
            },
            set: { newDate in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                minutes.wrappedValue = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            }
        )
    }

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                    PureReadPageHeader(title: "我的") {
                        EmptyView()
                    }

                    VStack(alignment: .leading, spacing: PRSpacing.xl) {
                        PureReadSettingsSection(title: "我的阅读") {
                            NavigationLink {
                                PureReadReadingHistoryView()
                            } label: {
                                PureReadSettingsRow(title: "阅读记录", icon: "clock")
                            }
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadStatisticsView()
                            } label: {
                                PureReadSettingsRow(title: "阅读统计", icon: "chart.bar")
                            }
                            .buttonStyle(PureReadPressStyle())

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
                            .buttonStyle(PureReadPressStyle())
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
                            .buttonStyle(PureReadPressStyle())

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
                            .buttonStyle(PureReadPressStyle())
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
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadAdvancedSettingsView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "高级设置",
                                    icon: "slider.horizontal.3",
                                    showsSeparator: false
                                )
                            }
                            .buttonStyle(PureReadPressStyle())
                        }

                        PureReadSettingsSection(title: "应用与数据") {
                            Menu {
                                Picker("应用外观", selection: $container.appThemeMode) {
                                    Text("跟随系统").tag("0")
                                    Text("浅色").tag("1")
                                    Text("深色").tag("2")
                                    Text("定时切换").tag("3")
                                }
                            } label: {
                                PureReadSettingsRow(
                                    title: "应用外观",
                                    icon: "circle.lefthalf.filled",
                                    value: appearanceTitle
                                )
                            }
                            .buttonStyle(PureReadPressStyle())

                            if container.appThemeMode == "3" {
                                VStack(spacing: 0) {
                                    HStack(spacing: PRSpacing.sm) {
                                        Image(systemName: "moon.stars")
                                            .font(.body)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .frame(width: 24)
                                        Text("进入深色时间")
                                            .font(.subheadline)
                                            .foregroundStyle(ReadingTheme.ink)
                                        Spacer()
                                        DatePicker(
                                            "进入深色时间",
                                            selection: minutesDateBinding($container.themeScheduleDarkMinutes),
                                            displayedComponents: .hourAndMinute
                                        )
                                        .labelsHidden()
                                    }
                                    .padding(.horizontal, PRSpacing.md)
                                    .padding(.vertical, 8)
                                    Divider().padding(.leading, 52)
                                    HStack(spacing: PRSpacing.sm) {
                                        Image(systemName: "sun.max")
                                            .font(.body)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .frame(width: 24)
                                        Text("恢复浅色时间")
                                            .font(.subheadline)
                                            .foregroundStyle(ReadingTheme.ink)
                                        Spacer()
                                        DatePicker(
                                            "恢复浅色时间",
                                            selection: minutesDateBinding($container.themeScheduleLightMinutes),
                                            displayedComponents: .hourAndMinute
                                        )
                                        .labelsHidden()
                                    }
                                    .padding(.horizontal, PRSpacing.md)
                                    .padding(.vertical, 8)
                                    Divider().padding(.leading, 52)
                                }
                            }

                            if container.appThemeMode == "0" || container.appThemeMode == "2" || container.appThemeMode == "3" {
                                PureReadSettingsRow(
                                    title: "深色使用 OLED 纯黑背景",
                                    icon: "moon",
                                    toggle: $container.useOLEDPureBlack
                                )
                            }

                            NavigationLink {
                                PureReadStartupSettingsView()
                            } label: {
                                PureReadSettingsRow(title: "启动与手势", icon: "hand.draw")
                            }
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadDownloadQueueView()
                            } label: {
                                PureReadSettingsRow(
                                    title: "下载管理",
                                    icon: "arrow.down.circle",
                                    value: container.downloadSnapshots.isEmpty ? nil : "\(container.downloadSnapshots.count) 项"
                                )
                            }
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadSyncAndBackupView()
                            } label: {
                                PureReadSettingsRow(title: "同步与备份", icon: "icloud")
                            }
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadStorageMaintenanceView()
                            } label: {
                                PureReadSettingsRow(title: "存储空间", icon: "internaldrive")
                            }
                            .buttonStyle(PureReadPressStyle())

                            NavigationLink {
                                PureReadDiagnosticsAndAboutView()
                            } label: {
                                PureReadSettingsRow(title: "帮助与关于", icon: "info.circle", showsSeparator: false)
                            }
                            .buttonStyle(PureReadPressStyle())
                        }
                    }
                    .padding(.horizontal, PRSpacing.page)
                }
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .padding(.bottom, container.audioController.hasActiveSession ? 104 : PRSpacing.xxl)
            }
            .background(ReadingTheme.profileCanvas.ignoresSafeArea())
            .readingHideNavBar(when: horizontalSizeClass != .regular)
            .onAppear {
                Task { await refreshSummaryBadges() }
            }
        }
    }

    private func refreshSummaryBadges() async {
        let privateBookURLs = Set(container.privateBooks.map(\.bookUrl))
        let highlights = ((try? await container.highlightStore.allHighlights()) ?? [])
            .filter { !privateBookURLs.contains($0.bookUrl) }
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
                            Text("可在正文中选中文字添加净化，或点右上角「+」新建。")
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
    private struct BookStorageItem: Identifiable, Hashable, Sendable {
        var id: String { directoryHash }
        let directoryHash: String
        let bookUrl: String
        let bookName: String
        let currentChapterIndex: Int
        let permanentBytes: Int64
        let tempBytes: Int64
        let totalBytes: Int64
        let downloadedChapterCount: Int
        let removableReadCount: Int
        let removableEstimatedBytes: Int64
        let keptUnreadCount: Int
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.cacheLimitMB") private var cacheLimitMB: Int = 256
    @AppStorage("pureread.prefetchChapterCount") private var prefetchChapterCount: Int = 3
    @State private var storageHealth: PureReadStorageHealth?
    @State private var cacheSizes: (permanentBytes: Int64, tempCacheBytes: Int64) = (0, 0)
    @State private var bookStorageItems: [BookStorageItem] = []
    @State private var privateStorageBytes: Int64 = 0
    @State private var orphanCount: Int = 0
    @State private var orphanBytes: Int64 = 0
    @State private var showAllBookStorage: Bool = false
    @State private var slimTargetItem: BookStorageItem?
    @State private var deleteAllTargetItem: BookStorageItem?
    @State private var compactStatus: String?
    @State private var isWorking = false
    @State private var showClearCacheConfirm = false
    @State private var showSlimAllConfirm = false

    private let collapsedBookLimit = 15

    private var displayedBookStorageItems: [BookStorageItem] {
        if showAllBookStorage || bookStorageItems.count <= collapsedBookLimit {
            return bookStorageItems
        }
        return Array(bookStorageItems.prefix(collapsedBookLimit))
    }

    private var slimmableBookItems: [BookStorageItem] {
        bookStorageItems.filter { $0.removableReadCount > 0 }
    }

    private var totalRemovableReadCount: Int {
        slimmableBookItems.reduce(0) { $0 + $1.removableReadCount }
    }

    private var totalRemovableEstimatedBytes: Int64 {
        slimmableBookItems.reduce(0) { $0 + $1.removableEstimatedBytes }
    }

    private var totalKeptUnreadCount: Int {
        slimmableBookItems.reduce(0) { $0 + $1.keptUnreadCount }
    }

    var body: some View {
        Form {
            Section("缓存策略") {
                Picker("临时缓存上限", selection: $cacheLimitMB) {
                    Text("128 MB").tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                }
                .onChange(of: cacheLimitMB) { _ in
                    Task {
                        await container.chapterCacheStore.enforceTempCacheLimit()
                        await refreshSizes()
                    }
                }
                Stepper("阅读预加载章节：\(prefetchChapterCount) 章", value: $prefetchChapterCount, in: 0...10)
            }

            Section {
                PureReadLabeledRow("书架书籍", value: "\(container.books.count) 本")
                PureReadLabeledRow("离线下载（永久保留）", value: formatBytes(cacheSizes.permanentBytes))
                PureReadLabeledRow("临时阅读缓存", value: formatBytes(cacheSizes.tempCacheBytes))
                if privateStorageBytes > 0 {
                    PureReadLabeledRow("私密书架", value: formatBytes(privateStorageBytes))
                }
                if let health = storageHealth {
                    PureReadLabeledRow("数据库占用", value: formatBytes(health.databaseBytes + health.walBytes))
                }
                if orphanCount > 0 {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("已删/换源残留缓存")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                            Text("发现 \(orphanCount) 项已删或换源书籍的残留文件（\(formatBytes(orphanBytes))）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("清理残留", role: .destructive) {
                            Task { await cleanOrphanCaches() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(isWorking)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("存储占用").textCase(nil)
            }

            Section {
                if bookStorageItems.isEmpty {
                    Text("暂无单书离线缓存占用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    if slimmableBookItems.count >= 2 {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("共 \(totalRemovableReadCount) 章已读离线可瘦身，约释放 \(formatBytes(totalRemovableEstimatedBytes))")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                Text("涉及 \(slimmableBookItems.count) 本书 · 划线、书签与未读章节完整保留")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Spacer(minLength: 6)
                            Button("一键全架瘦身") {
                                showSlimAllConfirm = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(isWorking)
                        }
                        .padding(.vertical, 2)
                    }

                    ForEach(displayedBookStorageItems) { item in
                        let isTempCacheOnly = item.downloadedChapterCount == 0 && item.permanentBytes == 0
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.bookName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(1)
                                if isTempCacheOnly {
                                    HStack(spacing: 6) {
                                        Text("仅临时缓存")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(ReadingTheme.separator.opacity(0.45), in: Capsule())
                                            .fixedSize(horizontal: true, vertical: false)
                                        Text(formatBytes(item.tempBytes > 0 ? item.tempBytes : item.totalBytes))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                } else {
                                    Text("\(item.downloadedChapterCount) 章永久离线 · \(formatBytes(item.totalBytes))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if item.removableReadCount > 0 {
                                        Text("可清理 \(item.removableReadCount) 章已读（约 \(formatBytes(item.removableEstimatedBytes))）")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    } else {
                                        Text("暂无已读历史章可瘦身")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.tertiaryInk)
                                    }
                                }
                            }
                            Spacer(minLength: 6)
                            if isTempCacheOnly {
                                Button("清除临时缓存") {
                                    Task { await clearTemporaryCache(for: item) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(isWorking)
                            } else {
                                HStack(spacing: 6) {
                                    Button("瘦身已读") {
                                        slimTargetItem = item
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .disabled(item.removableReadCount == 0 || isWorking)

                                    Menu {
                                        Button(role: .destructive) {
                                            deleteAllTargetItem = item
                                        } label: {
                                            Label("删全本离线", systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .font(.body)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .frame(minWidth: 36, minHeight: 36)
                                            .contentShape(Rectangle())
                                    }
                                    .disabled(isWorking)
                                    .accessibilityLabel("更多操作")
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if bookStorageItems.count > collapsedBookLimit {
                        Button {
                            withAnimation(PRMotion.standard) {
                                showAllBookStorage.toggle()
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Text(showAllBookStorage ? "收起列表" : "展开全部 \(bookStorageItems.count) 本")
                                    .font(.subheadline)
                                    .foregroundStyle(ReadingTheme.accent)
                                Spacer()
                            }
                        }
                    }
                }
            } header: {
                Text("各书离线占用").textCase(nil)
            } footer: {
                if !bookStorageItems.isEmpty {
                    Text("「瘦身已读」仅清理已读过的历史离线章节，始终保留当前章、上一章、全部未读离线章及笔记划线。")
                }
            }

            Section {
                Button(role: .destructive) {
                    showClearCacheConfirm = true
                } label: {
                    Label("清理临时阅读与网页缓存", systemImage: "trash.slash")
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
                Text("维护操作").textCase(nil)
            } footer: {
                Text("清理缓存仅移除临时阅读缓存与网页缓存，不会删除已主动离线下载的章节。")
            }
        }
        .prFormBackground()
        .navigationTitle("存储空间")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshSizes()
        }
        .confirmationDialog("清理临时缓存", isPresented: $showClearCacheConfirm, titleVisibility: .visible) {
            Button("确认清理", role: .destructive) {
                Task {
                    await container.chapterCacheStore.clearTemporaryCache()
                    URLCache.shared.removeAllCachedResponses()
                    await refreshSizes()
                    Toast.show("临时缓存已清理（离线下载已保留）")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理临时阅读缓存与网页缓存，主动离线下载的章节会完整保留。")
        }
        .confirmationDialog(
            "瘦身已读缓存",
            isPresented: Binding(
                get: { slimTargetItem != nil },
                set: { if !$0 { slimTargetItem = nil } }
            ),
            titleVisibility: .visible,
            presenting: slimTargetItem
        ) { item in
            Button("确认清理 \(item.removableReadCount) 章已读", role: .destructive) {
                Task { await slimReadDownloads(for: item) }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将清理《\(item.bookName)》的 \(item.removableReadCount) 章已读历史缓存（约释放 \(formatBytes(item.removableEstimatedBytes))）。您的全部划线、批注、书签、当前章、上一章及 \(item.keptUnreadCount) 章未读离线章都将 100% 完整保留。")
        }
        .confirmationDialog(
            "一键全架瘦身已读",
            isPresented: $showSlimAllConfirm,
            titleVisibility: .visible
        ) {
            Button("确认清理 \(totalRemovableReadCount) 章已读", role: .destructive) {
                Task { await slimAllReadDownloads() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理 \(slimmableBookItems.count) 本书的 \(totalRemovableReadCount) 章已读历史缓存（约释放 \(formatBytes(totalRemovableEstimatedBytes))）。您的全部划线、批注、书签、当前章、上一章及 \(totalKeptUnreadCount) 章未读离线章都将 100% 完整保留。")
        }
        .confirmationDialog(
            "删除全本离线缓存",
            isPresented: Binding(
                get: { deleteAllTargetItem != nil },
                set: { if !$0 { deleteAllTargetItem = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteAllTargetItem
        ) { item in
            Button("确认删除全本离线", role: .destructive) {
                Task { await removeAllDownloads(for: item) }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将删除《\(item.bookName)》的 \(item.downloadedChapterCount) 章永久离线下载（约释放 \(formatBytes(item.permanentBytes))），书籍本身、阅读进度与划线批注不受影响。")
        }
    }

    /// 包含公开书架、私密书架及 30 天最近删除回收站的全部受保护书籍 URL，防止清理残留缓存误删。
    private var allProtectedKnownBookUrls: [String] {
        container.books.map(\.bookUrl)
            + container.privateBooks.map(\.bookUrl)
            + container.recentlyDeletedBooks.map(\.book.bookUrl)
    }

    private func refreshSizes() async {
        storageHealth = try? await container.libraryStore.pool.healthSnapshot()
        cacheSizes = await container.chapterCacheStore.storageSizes()

        let publicBookByUrl = Dictionary(container.books.map { ($0.bookUrl, $0) }, uniquingKeysWith: { first, _ in first })
        let privateBookUrls = Set(container.privateBooks.map(\.bookUrl))
        let breakdown = await container.chapterCacheStore.bookStorageBreakdown(knownBookUrls: allProtectedKnownBookUrls)

        var nextOrphanCount = 0
        var nextOrphanBytes: Int64 = 0
        var nextPrivateBytes: Int64 = 0
        var items: [BookStorageItem] = []
        items.reserveCapacity(breakdown.count)

        for usage in breakdown {
            if usage.isOrphan {
                nextOrphanCount += 1
                nextOrphanBytes += usage.totalBytes
                continue
            }
            guard usage.totalBytes > 0 || usage.downloadedChapterCount > 0,
                  let bookUrl = usage.bookUrl else {
                continue
            }
            if privateBookUrls.contains(bookUrl) {
                nextPrivateBytes += usage.totalBytes
                continue
            }
            guard let book = publicBookByUrl[bookUrl] else {
                continue
            }

            let preview: (removableCount: Int, estimatedBytes: Int64, keptUnreadCount: Int)
            if usage.downloadedChapterCount > 0 {
                let readSet = await container.chapterCacheStore.readIndices(bookUrl: bookUrl)
                preview = await container.chapterCacheStore.previewReadDownloadsCleanup(
                    bookUrl: bookUrl,
                    readIndices: readSet,
                    currentChapterIndex: book.currentChapterIndex
                )
            } else {
                preview = (0, 0, 0)
            }

            items.append(BookStorageItem(
                directoryHash: usage.directoryHash,
                bookUrl: bookUrl,
                bookName: book.name,
                currentChapterIndex: book.currentChapterIndex,
                permanentBytes: usage.permanentBytes,
                tempBytes: usage.tempBytes,
                totalBytes: usage.totalBytes,
                downloadedChapterCount: usage.downloadedChapterCount,
                removableReadCount: preview.removableCount,
                removableEstimatedBytes: preview.estimatedBytes,
                keptUnreadCount: preview.keptUnreadCount
            ))
        }

        items.sort { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.bookName.localizedStandardCompare(rhs.bookName) == .orderedAscending
        }

        orphanCount = nextOrphanCount
        orphanBytes = nextOrphanBytes
        privateStorageBytes = nextPrivateBytes
        bookStorageItems = items
    }

    private func cleanOrphanCaches() async {
        isWorking = true
        defer { isWorking = false }
        let result = await container.chapterCacheStore.removeOrphanDirectories(knownBookUrls: allProtectedKnownBookUrls)
        await refreshSizes()
        if result.removedCount > 0 {
            Toast.show("已清理 \(result.removedCount) 个残留缓存，释放 \(formatBytes(result.freedBytes))")
        } else {
            Toast.show("未发现可清理的残留缓存")
        }
    }

    private func slimReadDownloads(for item: BookStorageItem) async {
        isWorking = true
        defer { isWorking = false }
        let readSet = await container.chapterCacheStore.readIndices(bookUrl: item.bookUrl)
        let result = await container.chapterCacheStore.removeReadDownloads(
            bookUrl: item.bookUrl,
            readIndices: readSet,
            currentChapterIndex: item.currentChapterIndex
        )
        await refreshSizes()
        if result.removedCount > 0 {
            Toast.show("已清理《\(item.bookName)》\(result.removedCount) 章已读缓存，释放 \(formatBytes(result.freedBytes))")
        } else {
            Toast.show("暂无可清理的已读离线章节")
        }
    }

    private func slimAllReadDownloads() async {
        isWorking = true
        defer { isWorking = false }
        let targets = slimmableBookItems
        var affectedBooks = 0
        var totalRemoved = 0
        var totalFreed: Int64 = 0
        for item in targets {
            let readSet = await container.chapterCacheStore.readIndices(bookUrl: item.bookUrl)
            let result = await container.chapterCacheStore.removeReadDownloads(
                bookUrl: item.bookUrl,
                readIndices: readSet,
                currentChapterIndex: item.currentChapterIndex
            )
            if result.removedCount > 0 {
                affectedBooks += 1
                totalRemoved += result.removedCount
                totalFreed += result.freedBytes
            }
        }
        await refreshSizes()
        if totalRemoved > 0 {
            Toast.show("已为 \(affectedBooks) 本书瘦身 \(totalRemoved) 章已读缓存，释放 \(formatBytes(totalFreed))")
        } else {
            Toast.show("暂无可清理的已读离线章节")
        }
    }

    private func clearTemporaryCache(for item: BookStorageItem) async {
        isWorking = true
        defer { isWorking = false }
        let freed = await container.chapterCacheStore.removeTemporaryCache(bookUrl: item.bookUrl)
        await refreshSizes()
        if freed > 0 {
            Toast.show("已清除《\(item.bookName)》临时缓存，释放 \(formatBytes(freed))")
        } else {
            Toast.show("《\(item.bookName)》暂无临时缓存可清理")
        }
    }

    private func removeAllDownloads(for item: BookStorageItem) async {
        isWorking = true
        defer { isWorking = false }
        await container.chapterCacheStore.removeDownloads(bookUrl: item.bookUrl)
        await refreshSizes()
        Toast.show("已删除《\(item.bookName)》的全本离线缓存")
    }

    private func compactDatabase() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await container.libraryStore.pool.compact()
            compactStatus = "数据库整理完成"
            await refreshSizes()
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
    @State private var eventCount: Int = 0
    @State private var crashCount: Int = 0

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

            Section {
                Toggle("记录运行诊断日志", isOn: $diagnosticsEnabled)
                    .tint(ReadingTheme.toggleTint)
                NavigationLink {
                    PureReadDiagnosticsLogListView()
                } label: {
                    HStack {
                        Label("查看与导出运行诊断日志", systemImage: "doc.text.magnifyingglass")
                        Spacer()
                        if crashCount > 0 {
                            Text("含 \(crashCount) 条崩溃")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(ReadingTheme.statusDanger)
                        } else if eventCount > 0 {
                            Text("\(eventCount) 条")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("诊断日志")
            } footer: {
                Text("日志会实时持久化到本地磁盘，重启或闪退后不丢失；崩溃现场、信号栈回溯与异常终止记录会自动保留。")
            }

            Section("开源组件与声明") {
                PureReadLabeledRow("Bundle ID", value: Bundle.main.bundleIdentifier ?? "top.wmgx.purereader")
                PureReadLabeledRow("第三方依赖", value: "SwiftSoup (MIT) · Kanna (MIT)")
                Text("纯阅为纯本地客户端阅读器，不内置任何第三方内容源，所有书源、AI 接口与朗读密钥均仅保存在您的本机设备配置中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .prFormBackground()
        .navigationTitle("帮助与关于")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let all = PureReadDiagnostics.shared.recentEvents()
            eventCount = all.count
            crashCount = all.filter { $0.category == "crash" }.count
        }
    }
}

private struct PureReadDiagnosticsLogListView: View {
    private enum LevelFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case crash = "崩溃"
        case error = "错误"
        case warning = "警告"
        case info = "信息"
        var id: String { rawValue }
    }

    private struct ShareableLogFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    private static let timestampFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MM-dd HH:mm:ss"
        return df
    }()

    @State private var searchText = ""
    @State private var levelFilter: LevelFilter = .all
    @State private var events: [PureReadLogEvent] = []
    @State private var shareFile: ShareableLogFile? = nil
    @State private var showClearConfirm = false

    private var crashCount: Int {
        events.filter { $0.category == "crash" }.count
    }

    private var filtered: [PureReadLogEvent] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return events.filter { ev in
            switch levelFilter {
            case .all: break
            case .crash:
                if ev.category != "crash" { return false }
            case .error:
                if ev.level != .error { return false }
            case .warning:
                if ev.level != .warning { return false }
            case .info:
                if ev.level != .info { return false }
            }
            guard !q.isEmpty else { return true }
            return ev.category.localizedCaseInsensitiveContains(q)
                || ev.message.localizedCaseInsensitiveContains(q)
                || ev.level.displayBadge.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("级别", selection: $levelFilter) {
                ForEach(LevelFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if crashCount > 0 && levelFilter != .crash {
                Button {
                    levelFilter = .crash
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ReadingTheme.statusDanger)
                        Text("检测到 \(crashCount) 条崩溃或异常终止记录，点此查看")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.statusDanger.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                    Text(events.isEmpty ? "暂无诊断日志" : "当前筛选条件下无匹配日志")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("应用启动、打开书籍、网络请求与崩溃/异常终止都会实时写入本地磁盘并跨重启保留。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { event in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(event.level.displayBadge)
                                .font(.caption2.weight(.bold).monospaced())
                                .foregroundStyle(badgeColor(for: event))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badgeColor(for: event).opacity(0.12), in: Capsule())

                            Text(event.category)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(event.category == "crash" ? ReadingTheme.statusDanger : ReadingTheme.ink)

                            Spacer()

                            Text(Self.timestampFormatter.string(from: event.date))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(event.message)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.ink)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
                .refreshable {
                    reloadEvents()
                }
            }
        }
        .searchable(text: $searchText, prompt: "筛选分类或关键字")
        .navigationTitle("运行诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    reloadEvents()
                    Toast.show("已刷新，共 \(events.count) 条日志")
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新日志")

                Menu {
                    Button {
                        let dump = PureReadDiagnostics.formatEventsForExport(
                            filtered,
                            header: "PureRead \(PureReadCrashReporter.appVersionString()) · iOS \(PureReadCrashReporter.osVersionString()) · \(PureReadCrashReporter.hardwareModelIdentifier())"
                        )
                        UIPasteboard.general.string = dump
                        Toast.show("已复制 \(filtered.count) 条诊断日志")
                    } label: {
                        Label("复制当前筛选日志", systemImage: "doc.on.doc")
                    }
                    .disabled(filtered.isEmpty)

                    Button {
                        if let url = PureReadCrashReporter.shared.exportDiagnosticReportFile(events: filtered) {
                            shareFile = ShareableLogFile(url: url)
                        } else {
                            Toast.show("导出日志文件失败", kind: .warning)
                        }
                    } label: {
                        Label("导出 .log 文件", systemImage: "square.and.arrow.up")
                    }
                    .disabled(filtered.isEmpty)

                    Divider()

                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空全部日志", systemImage: "trash")
                    }
                    .disabled(events.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("日志操作")
            }
        }
        .sheet(item: $shareFile) { item in
            PureReadActivityShareSheet(items: [item.url])
        }
        .alert("清空诊断日志", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                PureReadDiagnostics.shared.clear()
                reloadEvents()
                Toast.show("已清空诊断日志")
            }
        } message: {
            Text("将删除本地保存的全部运行与崩溃诊断日志，操作不可恢复。")
        }
        .onAppear {
            reloadEvents()
        }
    }

    private func reloadEvents() {
        events = PureReadDiagnostics.shared.recentEvents()
    }

    private func badgeColor(for event: PureReadLogEvent) -> Color {
        if event.category == "crash" || event.level == .error {
            return ReadingTheme.statusDanger
        }
        if event.level == .warning {
            return ReadingTheme.statusWarning
        }
        return ReadingTheme.accent
    }
}

// MARK: - 二级页：阅读记录 / 高级设置 / 下载管理 / 启动与网络 / 文件管理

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
            guard book.lastReadAt != nil else { return false }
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
            switch book.kind {
            case .localPDF:
                PureReadPDFReaderView(book: book).environmentObject(container)
            case .localComic:
                PureReadComicReaderView(book: book).environmentObject(container)
            default:
                PureReadReaderView(book: book).environmentObject(container)
            }
        }
    }

    private func reloadTotal() async {
        let snap = await container.statsStore.snapshot()
        totalMinutes = snap.totalSeconds / 60
    }
}

struct PureReadDownloadQueueView: View {
    private struct ExportedFileItem: Identifiable, Sendable {
        let id = UUID()
        let url: URL
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @State private var healingBookUrls: Set<String> = []
    @State private var exportingBookUrls: Set<String> = []
    @State private var exportedFileItem: ExportedFileItem?

    private var sortedSnapshots: [PureReadDownloadTaskSnapshot] {
        func rank(_ state: PureReadDownloadState) -> Int {
            switch state {
            case .running: return 0
            case .paused: return 1
            case .completedWithFailures: return 2
            case .completed: return 3
            case .cancelled: return 4
            case .idle: return 5
            }
        }
        return container.downloadSnapshots.values.sorted { lhs, rhs in
            if rank(lhs.state) != rank(rhs.state) {
                return rank(lhs.state) < rank(rhs.state)
            }
            return lhs.bookTitle.localizedStandardCompare(rhs.bookTitle) == .orderedAscending
        }
    }

    private var hasFinishedTasks: Bool {
        container.downloadSnapshots.values.contains { $0.state != .running && $0.state != .paused }
    }

    private func stateLabel(_ state: PureReadDownloadState) -> (String, Color) {
        switch state {
        case .running: return ("下载中", ReadingTheme.accent)
        case .paused: return ("已暂停", ReadingTheme.statusWarning)
        case .completed: return ("已完成", ReadingTheme.statusHealthy)
        case .completedWithFailures: return ("部分失败", ReadingTheme.statusDanger)
        case .cancelled: return ("已取消", ReadingTheme.secondaryInk)
        case .idle: return ("空闲", ReadingTheme.secondaryInk)
        }
    }

    private func canExport(_ snap: PureReadDownloadTaskSnapshot) -> Bool {
        snap.state == .completed || (snap.state == .completedWithFailures && snap.completedCount > 0)
    }

    private func formatBytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    var body: some View {
        List {
            Section {
                Picker("下载速度", selection: $container.downloadConcurrency) {
                    Text("温和（2 路）").tag(2)
                    Text("标准（4 路）").tag(4)
                    Text("极速（8 路）").tag(8)
                }
                Toggle("失败时自动换源补齐", isOn: $container.downloadAutoHeal)
                    .tint(ReadingTheme.toggleTint)
                Toggle("追更时 Wi-Fi 自动预下最新 3 章", isOn: $container.autoPrefetchUpdatesOnWiFi)
                    .tint(ReadingTheme.toggleTint)
            } header: {
                Text("下载策略").textCase(nil)
            } footer: {
                Text("同站点书源内置限流保护，避免高并发触发访问限制；下载时已启用后台保活，息屏或切换应用不会立刻中断。")
            }

            if sortedSnapshots.isEmpty {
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
                Section {
                    ForEach(sortedSnapshots, id: \.bookUrl) { snap in
                        let badge = stateLabel(snap.state)
                        let isHealing = healingBookUrls.contains(snap.bookUrl)
                        let isExporting = exportingBookUrls.contains(snap.bookUrl)
                        let isActive = snap.state == .running || snap.state == .paused
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(snap.bookTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(badge.0)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(badge.1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(badge.1.opacity(0.14), in: Capsule())
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 4)
                                Text("\(snap.completedCount) / \(snap.totalTargetCount) 章")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            ProgressView(value: snap.progress)
                                .tint(badge.1)

                            if snap.healedCount > 0 || snap.bytesDownloaded > 0 || canExport(snap) {
                                HStack(spacing: 8) {
                                    if snap.healedCount > 0 {
                                        Text("已换源补齐 \(snap.healedCount) 章")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(ReadingTheme.accent)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(ReadingTheme.accentSoft, in: Capsule())
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    if snap.bytesDownloaded > 0 {
                                        Text("已下载 \(formatBytes(snap.bytesDownloaded))")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if canExport(snap) {
                                        Menu {
                                            Button {
                                                Task { await exportBook(snap, format: .epub) }
                                            } label: {
                                                Label("导出 EPUB", systemImage: "book.closed")
                                            }
                                            Button {
                                                Task { await exportBook(snap, format: .txt) }
                                            } label: {
                                                Label("导出 TXT", systemImage: "doc.plaintext")
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                if isExporting {
                                                    ProgressView()
                                                        .controlSize(.mini)
                                                } else {
                                                    Image(systemName: "square.and.arrow.up")
                                                        .font(.caption)
                                                }
                                                Text(isExporting ? "导出中" : "导出")
                                                    .font(.caption.weight(.medium))
                                            }
                                            .foregroundStyle(ReadingTheme.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .disabled(isExporting)
                                    }
                                }
                            }

                            if isActive {
                                HStack(spacing: 8) {
                                    if snap.state == .running {
                                        Button("暂停") {
                                            Task { await container.downloadManager.pause(bookUrl: snap.bookUrl) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .fixedSize(horizontal: true, vertical: false)
                                    } else if snap.state == .paused {
                                        Button("继续") {
                                            Task { await container.downloadManager.resume(bookUrl: snap.bookUrl) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .tint(ReadingTheme.accent)
                                        .fixedSize(horizontal: true, vertical: false)
                                    }
                                    Button("取消", role: .destructive) {
                                        Task { await container.downloadManager.cancel(bookUrl: snap.bookUrl) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            if snap.failedCount > 0 {
                                HStack(spacing: 8) {
                                    Button("重试 \(snap.failedCount) 章") {
                                        Task { await container.downloadManager.retryFailed(bookUrl: snap.bookUrl) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .disabled(isHealing)

                                    Button {
                                        Task { await healBook(snap) }
                                    } label: {
                                        HStack(spacing: 4) {
                                            if isHealing {
                                                ProgressView()
                                                    .controlSize(.mini)
                                            }
                                            Text(isHealing ? "补齐中" : "换源补齐")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .disabled(isHealing)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("下载队列").textCase(nil)
                }
            }
        }
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if hasFinishedTasks {
                    Button("清理已完成") {
                        container.clearFinishedDownloads()
                    }
                    .font(.subheadline)
                }
            }
        }
        .sheet(item: $exportedFileItem) { item in
            PureReadActivityShareSheet(items: [item.url])
        }
    }

    private func healBook(_ snap: PureReadDownloadTaskSnapshot) async {
        guard !healingBookUrls.contains(snap.bookUrl) else { return }
        healingBookUrls.insert(snap.bookUrl)
        defer { healingBookUrls.remove(snap.bookUrl) }
        let result = await container.healBookDownload(bookUrl: snap.bookUrl)
        if result.healed > 0 && result.remaining == 0 {
            Toast.show("《\(snap.bookTitle)》换源补齐完成：已补全 \(result.healed) 章")
        } else if result.healed > 0 {
            Toast.show("《\(snap.bookTitle)》已换源补齐 \(result.healed) 章，仍剩 \(result.remaining) 章失败")
        } else {
            Toast.show("备选书源暂未找到可用正文，仍剩 \(result.remaining) 章失败")
        }
    }

    private func exportBook(_ snap: PureReadDownloadTaskSnapshot, format: PureReadBookExportFormat) async {
        guard !exportingBookUrls.contains(snap.bookUrl) else { return }
        exportingBookUrls.insert(snap.bookUrl)
        defer { exportingBookUrls.remove(snap.bookUrl) }
        let book = (container.books + container.privateBooks).first(where: { $0.bookUrl == snap.bookUrl })
            ?? PureReadBook(bookUrl: snap.bookUrl, name: snap.bookTitle)
        do {
            let result = try await container.exportBookFile(book: book, format: format)
            if result.isPartial {
                Toast.show("已导出离线可用的 \(result.exportedChapters) / \(result.totalChapters) 章")
            }
            exportedFileItem = ExportedFileItem(url: result.url)
        } catch {
            Toast.show("导出 \(format.rawValue) 失败：\(error.localizedDescription)")
        }
    }
}

struct PureReadAdvancedSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    var body: some View {
        Form {
            Section {
                Picker("搜书速度", selection: $container.searchConcurrency) {
                    Text("省流（4 路）").tag(4)
                    Text("均衡（8 路）").tag(8)
                    Text("快速（16 路）").tag(16)
                    Text("极速（24 路）").tag(24)
                }
            } header: {
                Text("搜书与网络").textCase(nil)
            } footer: {
                Text("速度越高全网搜书越快；同站点书源仍受限流保护，避免频繁触发站点访问限制。")
            }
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
            }
            Section("文件与传书") {
                NavigationLink("本地文件与书籍管理") { PureReadFileManagementView() }
                NavigationLink("Wi-Fi 局域网传书") { PureReadWiFiTransferView() }
            }
        }
        .prFormBackground()
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadStartupSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.defaultLaunchTab") private var defaultTab: Int = 0
    @AppStorage("pureread.restoreLastReadingOnLaunch") private var restoreLastReading: Bool = false
    @AppStorage("pureread.autoRefreshShelfOnLaunch") private var autoRefreshShelf: Bool = false
    @AppStorage(PureReadEdgeBackSettings.enabledKey) private var edgeBackEnabled: Bool = true
    @AppStorage(PureReadEdgeBackSettings.bothSidesKey) private var edgeBackBothSides: Bool = true

    var body: some View {
        Form {
            Section {
                Toggle("额外的侧边返回手势", isOn: $edgeBackEnabled)
                    .tint(ReadingTheme.toggleTint)
                if edgeBackEnabled {
                    Picker("触发边缘", selection: $edgeBackBothSides) {
                        Text("左右双侧边缘").tag(true)
                        Text("仅左边缘").tag(false)
                    }
                }
            } header: {
                Text("全局返回手势")
            } footer: {
                Text("左侧使用系统侧滑返回。启用后，根页面和全屏阅读器也支持从边缘返回。")
            }
            Section("启动行为") {
                Picker("默认启动页面", selection: $defaultTab) {
                    Text("书架").tag(0)
                    Text("找书").tag(1)
                    Text("我的").tag(2)
                }
                Toggle("启动时自动回到上次阅读", isOn: $restoreLastReading).tint(ReadingTheme.toggleTint)
            }
            Section {
                Toggle("打开书架时自动检查更新", isOn: $autoRefreshShelf).tint(ReadingTheme.toggleTint)
                Toggle("发现更新时仅 Wi-Fi 自动预下最新 3 章", isOn: $container.autoPrefetchUpdatesOnWiFi)
                    .tint(ReadingTheme.toggleTint)
            } header: {
                Text("书架自动维护")
            } footer: {
                Text("开启预下后，无论是自动检查还是手动下拉刷新书架，发现新章节都会仅在 Wi-Fi 下静默预缓存最新 3 章，通勤或弱网时可直接翻阅。")
            }
        }
        .prFormBackground()
        .navigationTitle("启动与手势")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PureReadFileManagementView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    private var localBooks: [PureReadBook] {
        container.books.filter(\.isLocal)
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
