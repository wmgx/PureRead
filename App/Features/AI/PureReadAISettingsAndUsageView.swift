import PureReadAI
import SwiftUI
import UIKit

/// AI 设置页：接口（地址 / 密钥 / 模型 / 快速模型 / 推理强度 / 温度 / 测试连接）+ 阅读联动 + 用量报表 + 伴读数据清理。
struct PureReadAISettingsAndUsageView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var config = PureReadAIProviderConfig()
    @State private var apiKey = ""
    @State private var availableModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelFetchError: String? = nil
    @State private var isTesting = false
    @State private var testStatus: String? = nil
    @State private var revealAPIKey = false
    @FocusState private var focusedField: String?
    @State private var showResetAllAIDialog = false
    @State private var isResettingAllAI = false
    @State private var saveConfigTask: Task<Void, Never>? = nil
    @State private var saveAPIKeyTask: Task<Void, Never>? = nil
    @State private var didLoadInitialState = false
    @State private var lastPersistedConfig: PureReadAIProviderConfig? = nil
    @State private var lastPersistedAPIKey: String? = nil
    @State private var hasPendingConfigSave = false
    @State private var hasPendingAPIKeySave = false

    // 阅读联动偏好
    @AppStorage("pureread.aiAutomaticNotes") private var automaticNotes = true
    @AppStorage("pureread.aiEntityLinksEnabled") private var aiEntityLinksEnabled = true
    @AppStorage("pureread.aiDailyTokenLimit") private var dailyLimit = 0
    @AppStorage("pureread.aiMonthlyTokenLimit") private var monthlyLimit = 0

    private var budgetLimitSummary: String {
        switch (dailyLimit > 0, monthlyLimit > 0) {
        case (true, true):
            return "日限 \(formatCompactLimit(dailyLimit)) · 月限 \(formatCompactLimit(monthlyLimit))"
        case (true, false):
            return "日限 \(formatCompactLimit(dailyLimit))"
        case (false, true):
            return "月限 \(formatCompactLimit(monthlyLimit))"
        case (false, false):
            return "不限"
        }
    }

    private var canTestConnection: Bool {
        !config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            interfaceSection
            readerIntegrationSection
            usageEntrySection
            dataManagementSection
        }
        .prFormBackground()
        .readingDismissKeyboardOnScroll()
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "清空全部书籍 AI 伴读数据？",
            isPresented: $showResetAllAIDialog,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                Task { await runResetAllBooksAI() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除所有书籍的问答历史、章节笔记、书籍类型、本地使用事件与 AI 用量账本。章节笔记和书籍类型会在阅读时按需重新生成。")
        }
        .task {
            let rawConfig = await container.aiService.loadConfig()
            let rawKey = await container.aiService.loadAPIKey()
            let loadedConfig = normalizedConfig(rawConfig)
            let loadedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            lastPersistedConfig = rawConfig
            lastPersistedAPIKey = rawKey
            config = loadedConfig
            apiKey = loadedKey
            hasPendingConfigSave = loadedConfig != rawConfig
            hasPendingAPIKeySave = loadedKey != rawKey
            didLoadInitialState = true
            if hasPendingConfigSave { await persistConfig(loadedConfig) }
            if hasPendingAPIKeySave { await persistAPIKey(loadedKey) }
            if !loadedKey.isEmpty && availableModels.isEmpty {
                await fetchModels(silent: true)
            }
        }
        .onChange(of: focusedField) { newFocus in
            guard didLoadInitialState else { return }
            if newFocus != "接口地址" {
                let trimmed = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if config.baseURL != trimmed { config.baseURL = trimmed }
            }
            if newFocus != "API Key" {
                let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if apiKey != trimmed { apiKey = trimmed }
            }
            if newFocus != "问答模型" {
                let trimmed = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if config.model != trimmed { config.model = trimmed }
            }
            if newFocus != "笔记模型" {
                let trimmed = config.notesModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if config.notesModel != trimmed { config.notesModel = trimmed }
            }
        }
        .onChange(of: config) { newValue in
            guard didLoadInitialState else { return }
            testStatus = nil
            saveConfigTask?.cancel()
            let normalized = normalizedConfig(newValue)
            hasPendingConfigSave = normalized != lastPersistedConfig
            guard hasPendingConfigSave else { return }
            saveConfigTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await persistConfig(normalized)
            }
        }
        .onChange(of: config.baseURL) { newValue in
            modelFetchError = nil
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != lastPersistedConfig?.baseURL {
                availableModels = []
            }
        }
        .onChange(of: apiKey) { newValue in
            modelFetchError = nil
            guard didLoadInitialState else { return }
            testStatus = nil
            saveAPIKeyTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            hasPendingAPIKeySave = trimmed != lastPersistedAPIKey
            guard hasPendingAPIKeySave else { return }
            availableModels = []
            saveAPIKeyTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await persistAPIKey(trimmed)
            }
        }
        .onDisappear {
            saveConfigTask?.cancel()
            saveAPIKeyTask?.cancel()
            guard didLoadInitialState else { return }
            let latestConfig = normalizedConfig(config)
            let latestKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let shouldSaveConfig = hasPendingConfigSave || latestConfig != lastPersistedConfig
            let shouldSaveKey = hasPendingAPIKeySave || latestKey != lastPersistedAPIKey
            guard shouldSaveConfig || shouldSaveKey else { return }
            Task {
                if shouldSaveConfig { await persistConfig(latestConfig) }
                if shouldSaveKey { await persistAPIKey(latestKey) }
            }
        }
    }

    // MARK: - 1. 接口

    private var interfaceSection: some View {
        Section {
            interfaceField("接口地址") {
                TextField("https://api.openai.com/v1", text: $config.baseURL)
                    .keyboardType(.URL)
                    .accessibilityLabel("接口地址")
            }

            interfaceField("API Key") {
                Group {
                    if revealAPIKey {
                        TextField("sk-...", text: $apiKey)
                    } else {
                        SecureField("sk-...", text: $apiKey)
                    }
                }
                .accessibilityLabel("API Key")
                Button {
                    revealAPIKey.toggle()
                } label: {
                    Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealAPIKey ? "隐藏 API Key" : "显示 API Key")
            }

            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Button {
                    focusedField = nil
                    Task { await fetchModels(silent: false) }
                } label: {
                    HStack(spacing: PRSpacing.xs) {
                        if isLoadingModels { ProgressView().controlSize(.small) }
                        Text(isLoadingModels ? "拉取中…" : "获取模型列表")
                    }
                }
                .disabled(isLoadingModels || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let modelFetchError {
                    Text(modelFetchError)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                }
            }

            modelField("问答模型", selection: $config.model)
            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                modelField("笔记模型", selection: $config.notesModel, followsQuestionModel: true)
                Text("用于后台整理章节，可选更快、更便宜的模型。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            Picker("推理强度", selection: $config.reasoningEffort) {
                ForEach(PureReadAIReasoningEffort.allCases) { effort in
                    Text(effort.displayName).tag(effort.rawValue)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("温度")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text(String(format: "%.1f", config.temperature))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Slider(value: $config.temperature, in: 0...1.5, step: 0.1)
            }

            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Button {
                    focusedField = nil
                    Task { await runConnectionTest() }
                } label: {
                    HStack(spacing: PRSpacing.xs) {
                        if isTesting { ProgressView().controlSize(.small) }
                        Text(isTesting ? "测试中…" : "测试连接")
                    }
                }
                .disabled(isTesting || !canTestConnection)
                if let testStatus {
                    Text(testStatus)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(testStatus.hasPrefix("连接正常") ? ReadingTheme.statusHealthy : ReadingTheme.statusDanger)
                }
            }
        } header: {
            Text("接口").textCase(nil)
        } footer: {
            Text("支持 OpenAI 兼容接口（如 DeepSeek、OpenAI 等），密钥仅存本地。")
        }
    }

    private func interfaceField(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .accessibilityHidden(true)
            HStack(spacing: PRSpacing.xs) {
                content()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .focused($focusedField, equals: title)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
    }

    private func modelField(_ title: String, selection: Binding<String>, followsQuestionModel: Bool = false) -> some View {
        interfaceField(title) {
            TextField(followsQuestionModel ? "留空则跟随问答模型" : "输入或选择模型名称", text: selection)
                .accessibilityLabel(title)
            if isLoadingModels {
                ProgressView().controlSize(.small)
            } else if !availableModels.isEmpty {
                Menu {
                    if followsQuestionModel {
                        Button("跟随问答模型") { selection.wrappedValue = "" }
                        Divider()
                    }
                    ForEach(availableModels, id: \.self) { model in
                        Button {
                            selection.wrappedValue = model
                        } label: {
                            if model == selection.wrappedValue {
                                Label(model, systemImage: "checkmark")
                            } else {
                                Text(model)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("选择" + title)
            }
        }
    }

    // MARK: - 3. 阅读联动

    private var readerIntegrationSection: some View {
        Section {
            Toggle("自动整理已读章节", isOn: $automaticNotes)
                .tint(ReadingTheme.toggleTint)
            Toggle("标记久别重逢的人物", isOn: $aiEntityLinksEnabled)
                .tint(ReadingTheme.toggleTint)
        } header: {
            Text("阅读联动").textCase(nil)
        } footer: {
            Text("切章后只整理上一章已读内容，使用笔记模型。关闭后仍可查书、提问。人物相隔至少 30 章再次出现时，点按虚线名字可查看前情。")
        }
    }

    // MARK: - 4. 用量与预算

    private var usageEntrySection: some View {
        Section {
            NavigationLink {
                PureReadAIUsageAndBudgetView(showStatisticsShortcut: true)
                    .environmentObject(container)
            } label: {
                PRValueRow {
                    Text("本地使用统计与用量")
                        .foregroundStyle(ReadingTheme.ink)
                } value: {
                    Text(budgetLimitSummary)
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
        } header: {
            Text("用量与预算").textCase(nil)
        }
    }

    // MARK: - 5. 数据与缓存管理

    private var dataManagementSection: some View {
        Section {
            Button(role: .destructive) {
                showResetAllAIDialog = true
            } label: {
                HStack(spacing: 8) {
                    if isResettingAllAI {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(isResettingAllAI ? "正在清空全部 AI 伴读数据…" : "清空全部书籍 AI 伴读数据")
                    Spacer()
                }
            }
            .disabled(isResettingAllAI)
        } header: {
            Text("伴读数据管理").textCase(nil)
        } footer: {
            Text("清除问答历史、章节笔记、书籍类型、本地使用事件与 AI 用量账本。")
        }
    }

    // MARK: - Actions

    private func normalizedConfig(_ value: PureReadAIProviderConfig) -> PureReadAIProviderConfig {
        var normalized = value
        normalized.baseURL = value.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.model = value.model.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.fastModel = value.fastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.notesModel = value.notesModel.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.reasoningEffort = value.reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized
    }

    private func persistAPIKey(_ value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await container.aiService.saveAPIKey(trimmed)
            lastPersistedAPIKey = trimmed
            hasPendingAPIKeySave = apiKey.trimmingCharacters(in: .whitespacesAndNewlines) != trimmed
        } catch {
            Toast.show("API Key保存失败，请重试", kind: .warning)
        }
    }

    private func persistConfig(_ value: PureReadAIProviderConfig) async {
        let normalized = normalizedConfig(value)
        do {
            try await container.aiService.saveConfig(normalized)
            lastPersistedConfig = normalized
            hasPendingConfigSave = normalizedConfig(config) != normalized
        } catch {
            Toast.show("AI 配置保存失败，请重试", kind: .warning)
        }
    }

    private func interfaceError(_ error: Error) -> String {
        guard case let PureReadAIError.httpError(code, message) = error,
              message.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else {
            return error.localizedDescription
        }
        switch code {
        case 401, 402, 429: return error.localizedDescription
        case 500...599: return "服务暂时不可用（HTTP \(code)），请稍后重试。"
        default: return "接口返回了网页（HTTP \(code)），请检查接口地址和访问权限。"
        }
    }

    private func fetchModels(silent: Bool) async {
        isLoadingModels = true
        modelFetchError = nil
        defer { isLoadingModels = false }
        let requestedURL = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let list = try await container.aiService.fetchAvailableModels(baseURL: requestedURL, apiKey: requestedKey)
            guard requestedURL == config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                  requestedKey == apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            availableModels = list
            if config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = list.first {
                config.model = first
            }
            if !silent {
                Toast.show(list.isEmpty ? "未返回可用对话模型" : "已获取 \(list.count) 个可用模型")
            }
        } catch {
            if !silent,
               requestedURL == config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
               requestedKey == apiKey.trimmingCharacters(in: .whitespacesAndNewlines) {
                modelFetchError = interfaceError(error)
            }
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        testStatus = nil
        defer { isTesting = false }
        let testedConfig = normalizedConfig(config)
        let testedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let ms = try await container.aiService.testConnection(
                baseURL: testedConfig.baseURL,
                apiKey: testedKey,
                model: testedConfig.model,
                reasoningEffort: testedConfig.reasoningEffort, temperature: testedConfig.temperature
            )
            guard testedConfig == normalizedConfig(config),
                  testedKey == apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            testStatus = "连接正常 · \(testedConfig.model) · \(ms) ms"
            Toast.show("AI 接口连接正常（\(ms) ms）")
        } catch {
            guard testedConfig == normalizedConfig(config),
                  testedKey == apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            testStatus = "连接失败：\(interfaceError(error))"
        }
    }

    private func runResetAllBooksAI() async {
        guard !isResettingAllAI else { return }
        isResettingAllAI = true
        defer { isResettingAllAI = false }
        do {
            try await container.resetAllBooksAIData()
            Toast.show("已清空全部 AI 伴读数据")
        } catch {
            Toast.show("清除本地使用数据失败", kind: .warning)
        }
    }
}

struct PureReadAIUsageAndBudgetView: View {
    private enum PriceFocusField: Hashable {
        case inputPrice
        case outputPrice
    }

    private struct AnalyticsLoadKey: Equatable {
        let inputPrice: String
        let outputPrice: String
        let reloadTick: Int
    }

    var showStatisticsShortcut: Bool = false

    @EnvironmentObject private var container: PureReadAppContainer

    @State private var records: [PureReadAIUsageRecord] = []
    @State private var usageDays = 7
    @State private var localEvents: [PureReadUsageEntry] = []
    @State private var usageLedger: [PureReadAIUsageRecord] = []
    @State private var usageExport: UsageExport?
    @State private var usageExportDirectory: URL?
    @State private var monthlyAnalytics: PureReadAIAnalyticsSnapshot? = nil
    @State private var analyticsReloadTick: Int = 0
    @State private var showRecentRequests = false
    @State private var showClearConfirm = false
    @FocusState private var focusedPriceField: PriceFocusField?

    @AppStorage("pureread.aiDailyTokenLimit") private var dailyLimit = 0
    @AppStorage("pureread.aiMonthlyTokenLimit") private var monthlyLimit = 0
    @AppStorage("pureread.aiBatchTokenLimit") private var batchLimit = 0
    @AppStorage("pureread.aiBgStopPercent") private var bgStopPercent = 80
    @AppStorage("pureread.aiPriceInputPerM") private var inputPricePerM = ""
    @AppStorage("pureread.aiPriceOutputPerM") private var outputPricePerM = ""

    private static func parseUnitPrice(_ raw: String) -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value >= 0 else { return 0 }
        return value
    }

    private var parsedInputPricePerM: Double {
        Self.parseUnitPrice(inputPricePerM)
    }

    private var parsedOutputPricePerM: Double {
        Self.parseUnitPrice(outputPricePerM)
    }

    private var analyticsLoadKey: AnalyticsLoadKey {
        AnalyticsLoadKey(
            inputPrice: inputPricePerM,
            outputPrice: outputPricePerM,
            reloadTick: analyticsReloadTick
        )
    }

    private var fallbackTodayTokens: Int {
        let cal = Calendar.current
        return records.filter { cal.isDateInToday($0.timestamp) }.reduce(0) { $0 + $1.totalTokens }
    }

    private var fallbackMonthRecords: [PureReadAIUsageRecord] {
        let cal = Calendar.current
        let now = Date()
        return records.filter {
            cal.component(.year, from: $0.timestamp) == cal.component(.year, from: now)
                && cal.component(.month, from: $0.timestamp) == cal.component(.month, from: now)
        }
    }

    private var fallbackMonthSummary: PureReadAIUsageSummary {
        PureReadAIService.summarize(records: fallbackMonthRecords)
    }

    private var todayTokens: Int {
        monthlyAnalytics?.todayTokens ?? fallbackTodayTokens
    }

    private var calendarMonthTokens: Int {
        monthlyAnalytics?.monthTokens ?? fallbackMonthSummary.totalTokens
    }

    private var periodTotalTokens: Int {
        monthlyAnalytics?.totalTokens ?? fallbackMonthSummary.totalTokens
    }

    private var periodRequests: Int {
        monthlyAnalytics?.totalRequests ?? fallbackMonthSummary.totalRequests
    }

    private var periodPromptTokens: Int {
        monthlyAnalytics?.totalPromptTokens ?? fallbackMonthSummary.totalPromptTokens
    }

    private var periodCompletionTokens: Int {
        monthlyAnalytics?.totalCompletionTokens ?? fallbackMonthSummary.totalCompletionTokens
    }

    private var periodCachedTokens: Int {
        monthlyAnalytics?.totalCachedTokens ?? fallbackMonthRecords.reduce(0) { $0 + $1.cachedTokens }
    }

    private var totalCachedTokens: Int {
        max(periodCachedTokens, records.reduce(0) { $0 + $1.cachedTokens })
    }

    private var costEstimate: (costYuan: Double?, cacheSavingsYuan: Double?) {
        PureReadAIAnalyticsSnapshot.estimateCostYuan(
            promptTokens: periodPromptTokens,
            completionTokens: periodCompletionTokens,
            cachedTokens: periodCachedTokens,
            inputPricePerM: parsedInputPricePerM,
            outputPricePerM: parsedOutputPricePerM
        )
    }

    private var estimatedCostYuan: Double? {
        costEstimate.costYuan
    }

    private var estimatedCacheSavingsYuan: Double? {
        costEstimate.cacheSavingsYuan
    }

    private var byModelStats: [(model: String, count: Int, tokens: Int)] {
        var map: [String: (Int, Int)] = [:]
        for r in records {
            var cur = map[r.model] ?? (0, 0)
            cur.0 += 1
            cur.1 += r.totalTokens
            map[r.model] = cur
        }
        return map.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.tokens > $1.tokens }
    }

    private var byFeatureStats: [(feature: String, count: Int, tokens: Int)] {
        var map: [String: (Int, Int)] = [:]
        for r in records {
            var cur = map[r.taskKind] ?? (0, 0)
            cur.0 += 1
            cur.1 += r.totalTokens
            map[r.taskKind] = cur
        }
        return map.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.tokens > $1.tokens }
    }

    private var localUsageSection: some View {
        let cutoff = usageCutoff(days: usageDays)
        let rows = PureReadUsageFeature.summarize(
            localEvents.filter { $0.timestamp >= cutoff },
            ledger: usageLedger.filter { $0.timestamp >= cutoff }
        )
        return Section {
            Picker("统计时段", selection: $usageDays) {
                Text("近 7 天").tag(7)
                Text("近 30 天").tag(30)
            }
            .pickerStyle(.segmented)
            ForEach(rows, id: \.feature) { row in
                VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                    PRValueRow {
                        Text(row.feature.rawValue).font(.subheadline.weight(.medium))
                    } value: {
                        Text("\(row.count) 次").monospacedDigit()
                    }
                    let details = [
                        row.averageMs.map { "平均 \(Int($0).formatted()) ms" },
                        row.positiveRate.map { "好评率 \(rate($0))" },
                        row.reaskRate.map { "重问 \(rate($0))" }
                    ].compactMap { $0 }
                    if !details.isEmpty {
                        Text(details.joined(separator: " · ")).font(.caption)
                    }
                    if row.feature == .preprocess, let succeeded = row.succeeded, let failed = row.failed {
                        Text("成功 \(succeeded) · 失败 \(failed)").font(.caption)
                    }
                    if let skipped = row.skipped, skipped > 0 {
                        Text("听书略过 \(skipped) 个片段").font(.caption)
                    }
                }
                .monospacedDigit()
                .foregroundStyle(row.count == 0 ? ReadingTheme.secondaryInk : ReadingTheme.ink)
            }
            Button("导出数据", action: exportUsage)
        } header: {
            Text("本地使用统计").textCase(nil)
        } footer: {
            Text("重问率按回答完成后 30 秒内再次提问计算。人物卡耗时为停留时间。")
        }
    }

    private func usageCutoff(days: Int) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
    }

    private func rate(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func exportUsage() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            let entries = try PureReadLocalUsage.shared.entries()
            let cutoff = usageCutoff(days: 90)
            let daily = PureReadUsageFeature.daily(entries, ledger: usageLedger.filter { $0.timestamp >= cutoff })
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let readme = """
            PureRead 本地使用数据
            events.jsonl 每行一条事件。event 为事件类型，timestamp 为 UTC 时间，bookHash 为书键的 SHA-256，
            chapter 从 0 起算，milliseconds 为耗时，count 为段数，feature 为所属功能，answerID 关联回答、评价与重问。
            result 在 rating 中表示是否有帮助，在 optimization 中表示是否开启。notesRequest 的 model 为实际请求模型。
            summary.json 以本地日期为键。count 为使用次数，averageMs 和 p50Ms/p90Ms/p99Ms 为毫秒，
            positiveRate 为点赞占已评价回答的比例，reaskRate 为 30 秒内再次提问的比例。
            succeeded/failed 来自 AI 用量账本，skipped 为听书略过的片段数。比例取值为 0 到 1。
            """
            var raw = Data()
            for entry in entries {
                raw.append(try encoder.encode(entry))
                raw.append(10)
            }
            let files = ["README.txt", "events.jsonl", "summary.json"].map { directory.appendingPathComponent($0) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(readme.utf8).write(to: files[0])
            try raw.write(to: files[1])
            try encoder.encode(daily).write(to: files[2])
            usageExportDirectory = directory
            usageExport = UsageExport(files: files)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            Toast.show("导出使用数据失败", kind: .warning)
        }
    }

    var body: some View {
        Form {
            // 近 30 天用量主卡（与 AI 账本「月」视图同源 SQLite 聚合）
            Section {
                VStack(alignment: .leading, spacing: PRSpacing.sm) {
                    PRValueRow {
                        Text("近 30 天用量")
                            .font(.subheadline.weight(.semibold))
                    } value: {
                        if let cost = estimatedCostYuan {
                            Text("约 \(formatYuan(cost))")
                                .font(.subheadline)
                        }
                    }
                    Text("\(formatTokens(periodTotalTokens)) Token")
                        .font(.system(.title, design: .serif).weight(.semibold).monospacedDigit())

                    if dailyLimit > 0 {
                        budgetBar(label: "今日预算", used: todayTokens, limit: dailyLimit)
                    }
                    if monthlyLimit > 0 {
                        budgetBar(label: "本月预算", used: calendarMonthTokens, limit: monthlyLimit)
                    }

                    PRValueRow {
                        Text("请求 \(periodRequests) 次")
                    } value: {
                        Text("输入 \(formatTokens(periodPromptTokens)) · 输出 \(formatTokens(periodCompletionTokens))")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)

                    if totalCachedTokens > 0 {
                        let cachedSummary: String = {
                            if let savings = estimatedCacheSavingsYuan, savings > 0, periodCachedTokens > 0 {
                                return "近 30 天缓存命中 \(formatTokens(periodCachedTokens)) · 约省 \(formatYuan(savings))"
                            }
                            if periodCachedTokens > 0 && totalCachedTokens > periodCachedTokens {
                                return "缓存命中：近 30 天 \(formatTokens(periodCachedTokens)) · 累计 \(formatTokens(totalCachedTokens))"
                            }
                            if periodCachedTokens > 0 {
                                return "近 30 天缓存命中 \(formatTokens(periodCachedTokens)) Token"
                            }
                            return "累计缓存命中 \(formatTokens(totalCachedTokens)) Token"
                        }()
                        Text(cachedSummary)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                .padding(.vertical, PRSpacing.xs)
            }

            if showStatisticsShortcut {
                Section {
                    NavigationLink {
                        PureReadStatisticsView(initialMode: .aiLedger, showBudgetShortcut: false)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.body.weight(.medium))
                                .foregroundStyle(ReadingTheme.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("查看 AI 账本")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                Text("用量趋势、书籍排行和账本导出")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            // Token 预算与熔断
            Section {
                HStack {
                    Text("今日已用")
                    Spacer()
                    Text("\(formatTokens(todayTokens)) Token")
                        .monospacedDigit()
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Picker("每日上限", selection: $dailyLimit) {
                    Text("不限制").tag(0)
                    Text("50k").tag(50_000)
                    Text("100k").tag(100_000)
                    Text("200k").tag(200_000)
                    Text("500k").tag(500_000)
                    Text("1M").tag(1_000_000)
                }
                Picker("每月上限", selection: $monthlyLimit) {
                    Text("不限制").tag(0)
                    Text("500k").tag(500_000)
                    Text("2M").tag(2_000_000)
                    Text("5M").tag(5_000_000)
                    Text("10M").tag(10_000_000)
                    Text("30M").tag(30_000_000)
                }
                Picker("单次批量上限", selection: $batchLimit) {
                    Text("不限制").tag(0)
                    Text("50k").tag(50_000)
                    Text("100k").tag(100_000)
                    Text("300k").tag(300_000)
                    Text("500k").tag(500_000)
                }
                if dailyLimit > 0 || monthlyLimit > 0 {
                    Picker("后台分析限额比例", selection: $bgStopPercent) {
                        Text("70%").tag(70)
                        Text("80%").tag(80)
                        Text("90%").tag(90)
                        Text("100%").tag(100)
                    }
                }
            } header: {
                Text("用量限额").textCase(nil)
            } footer: {
                Text("达到后台限额比例时暂停后台章节预处理，保留剩余额度给手动提问。")
            }

            Section {
                priceField("输入单价", text: $inputPricePerM, focus: .inputPrice)
                priceField("输出单价", text: $outputPricePerM, focus: .outputPrice)
            } header: {
                Text("参考单价（元 / 百万 Token）").textCase(nil)
            }

            localUsageSection

            if !byModelStats.isEmpty {
                Section("按模型") {
                    ForEach(byModelStats, id: \.model) { row in
                        PRValueRow {
                            Text(row.model)
                                .font(.subheadline)
                        } value: {
                            Text("\(row.count) 次 · \(formatTokens(row.tokens)) Token")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                }
            }

            if !byFeatureStats.isEmpty {
                Section("按功能") {
                    ForEach(byFeatureStats, id: \.feature) { row in
                        PRValueRow {
                            Text(row.feature)
                                .font(.subheadline)
                        } value: {
                            Text("\(row.count) 次 · \(formatTokens(row.tokens)) Token")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                }
            }

            if !records.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showRecentRequests) {
                        ForEach(Array(records.prefix(20))) { rec in
                            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                                PRValueRow {
                                    Text(resolvedBookDisplayTitle(for: rec))
                                        .font(.subheadline.weight(.medium))
                                } value: {
                                    Text(rec.succeeded ? "\(rec.totalTokens) Token" : "失败")
                                        .font(.caption)
                                        .foregroundStyle(rec.succeeded ? ReadingTheme.secondaryInk : ReadingTheme.statusDanger)
                                }
                                PRValueRow {
                                    Text("\(rec.taskKind) · \(rec.model)")
                                } value: {
                                    Text("\(rec.latencyMs) ms · \(shortTimestamp(rec.timestamp))")
                                }
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .padding(.vertical, PRSpacing.xxs)
                        }
                        if records.count > 20 {
                            Text("仅展示最近 20 条，共 \(records.count) 条记录")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    } label: {
                        Text("最近请求明细（\(records.count) 条）")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                    }
                }

                Section {
                    Button("清除用量记录", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .prFormBackground()
        .readingDismissKeyboardOnScroll()
        .navigationTitle(showStatisticsShortcut ? "本地使用统计与用量" : "用量与预算")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    focusedPriceField = nil
                }
            }
        }
        .sheet(item: $usageExport, onDismiss: {
            if let directory = usageExportDirectory {
                try? FileManager.default.removeItem(at: directory)
                usageExportDirectory = nil
            }
        }) { export in
            UsageShareSheet(files: export.files)
        }
        .task {
            records = await container.aiService.loadUsageRecords()
            usageLedger = await container.aiService.loadUsageRecords(limit: -1)
            do {
                localEvents = try PureReadLocalUsage.shared.entries()
            } catch {
                Toast.show("本地使用统计读取失败", kind: .warning)
            }
        }
        .task(id: analyticsLoadKey) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let loaded = await container.aiService.loadAnalytics(
                period: .month,
                inputPricePerM: parsedInputPricePerM,
                outputPricePerM: parsedOutputPricePerM
            )
            guard !Task.isCancelled else { return }
            monthlyAnalytics = loaded
        }
        .confirmationDialog("清除全部 AI 用量记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    await container.aiService.clearUsageRecords()
                    records = []
                    usageLedger = []
                    monthlyAnalytics = .empty(period: .month)
                    analyticsReloadTick &+= 1
                    Toast.show("已清除 AI 用量记录")
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func priceField(_ title: String, text: Binding<String>, focus: PriceFocusField) -> some View {
        HStack(spacing: PRSpacing.sm) {
            Text(title).layoutPriority(1)
            TextField("未设置", text: text)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .focused($focusedPriceField, equals: focus)
                .accessibilityLabel(title)
        }
    }

    private func resolvedBookDisplayTitle(for record: PureReadAIUsageRecord) -> String {
        if let rawTitle = record.bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitle.isEmpty,
           rawTitle != "未知书籍" {
            return formatBookTitle(rawTitle)
        }
        if let rawUrl = record.bookUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawUrl.isEmpty,
           let matched = container.books.first(where: { $0.bookUrl == rawUrl })
            ?? container.privateBooks.first(where: { $0.bookUrl == rawUrl }) {
            let matchedName = matched.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !matchedName.isEmpty && matchedName != "未知书籍" {
                return formatBookTitle(matchedName)
            }
        }
        return "通用 / 连通测试"
    }

    private func formatBookTitle(_ raw: String) -> String {
        if raw.hasPrefix("《") && raw.hasSuffix("》") {
            return raw
        }
        return "《\(raw)》"
    }

    private func shortTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        if cal.isDateInToday(date) {
            return String(format: "%02d:%02d", hour, minute)
        }
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let currentYear = cal.component(.year, from: Date())
        if (comps.year ?? currentYear) == currentYear {
            return String(format: "%d/%d %02d:%02d", month, day, hour, minute)
        }
        return String(format: "%d/%d/%d", comps.year ?? currentYear, month, day)
    }

    private func formatYuan(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "¥0.00" }
        if value > 0 && value < 0.01 {
            return String(format: "¥%.3f", value)
        }
        return String(format: "¥%.2f", value)
    }

    private func budgetBar(label: String, used: Int, limit: Int) -> some View {
        let ratio = min(1.0, Double(used) / Double(max(1, limit)))
        let barColor: Color = ratio >= 1.0
            ? ReadingTheme.statusDanger
            : (ratio * 100 >= Double(bgStopPercent) ? ReadingTheme.statusWarning : ReadingTheme.accent)
        return VStack(alignment: .leading, spacing: PRSpacing.xxs) {
            PRValueRow {
                Text(label)
            } value: {
                Text("\(formatTokens(used)) / \(formatTokens(limit))")
            }
            .font(.caption)
            .foregroundStyle(ReadingTheme.secondaryInk)
            ProgressView(value: ratio).tint(barColor)
        }
    }
}

private func formatCompactLimit(_ n: Int) -> String {
    if n >= 1_000_000 {
        return n % 1_000_000 == 0
            ? "\(n / 1_000_000)M"
            : String(format: "%.1fM", Double(n) / 1_000_000.0)
    }
    if n >= 1_000 {
        return n % 1_000 == 0
            ? "\(n / 1_000)k"
            : String(format: "%.1fk", Double(n) / 1_000.0)
    }
    return "\(n)"
}

private func formatTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
    if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000.0) }
    return "\(n)"
}


private struct UsageExport: Identifiable {
    let id = UUID()
    let files: [URL]
}

private struct UsageShareSheet: UIViewControllerRepresentable {
    let files: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: files, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
