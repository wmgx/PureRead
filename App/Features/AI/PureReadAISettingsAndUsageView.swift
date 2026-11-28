import PureReadAI
import SwiftUI

/// AI 设置页（对齐原版结构：接口 + 按功能 5 子项独立模型/思考深度覆盖 + 阅读联动 + 用量统计与预算熔断）。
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
    @State private var records: [PureReadAIUsageRecord] = []

    // 阅读联动偏好
    @AppStorage("pureread.aiShowFloatingOrb") private var showFloatingOrb = true
    @AppStorage("pureread.aiInlineEntityTap") private var inlineEntityTap = true
    @AppStorage("pureread.aiSilentAutoUpdate") private var silentAutoUpdate = false
    @AppStorage("pureread.aiSilentUpdateInterval") private var silentUpdateInterval = 5

    private var totalTokens: Int {
        PureReadAIService.summarize(records: records).totalTokens
    }

    private var canTestConnection: Bool {
        !config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            interfaceSection
            perFeatureSection
            readerIntegrationSection
            usageEntrySection
        }
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            config = await container.aiService.loadConfig()
            apiKey = await container.aiService.loadAPIKey()
            records = await container.aiService.loadUsageRecords()
            if !apiKey.isEmpty && availableModels.isEmpty {
                await fetchModels(silent: true)
            }
        }
        .onChange(of: config) { newValue in
            Task { try? await container.aiService.saveConfig(newValue) }
        }
        .onChange(of: apiKey) { newValue in
            Task { try? await container.aiService.saveAPIKey(newValue) }
        }
    }

    // MARK: - 1. 接口

    private var interfaceSection: some View {
        Section {
            HStack(spacing: 8) {
                Text("接口地址")
                    .foregroundStyle(ReadingTheme.ink)
                TextField(text: $config.baseURL, prompt: Text(verbatim: "https://api.openai.com/v1")) {
                    Text("接口地址")
                }
                .multilineTextAlignment(.trailing)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .foregroundStyle(ReadingTheme.ink)
                Group {
                    if revealAPIKey {
                        TextField("sk-...", text: $apiKey)
                    } else {
                        SecureField("sk-...", text: $apiKey)
                    }
                }
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button {
                    revealAPIKey.toggle()
                } label: {
                    Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealAPIKey ? "隐藏 API Key" : "显示 API Key")
            }

            HStack(spacing: 8) {
                Text("默认模型")
                    .foregroundStyle(ReadingTheme.ink)
                TextField("输入或选择模型名称", text: $config.model)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(ReadingTheme.secondaryInk)
                if isLoadingModels {
                    ProgressView().controlSize(.small)
                } else if !availableModels.isEmpty {
                    Menu {
                        ForEach(availableModels, id: \.self) { m in
                            Button {
                                config.model = m
                            } label: {
                                if m == config.model {
                                    Label(m, systemImage: "checkmark")
                                } else {
                                    Text(m)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("选择模型")
                }
            }

            Picker("默认思考深度", selection: $config.reasoningEffort) {
                ForEach(PureReadAIReasoningEffort.allCases) { effort in
                    Text(effort.displayName).tag(effort.rawValue)
                }
            }

            HStack(spacing: 12) {
                Button {
                    Task { await fetchModels(silent: false) }
                } label: {
                    HStack(spacing: 6) {
                        if isLoadingModels { ProgressView().controlSize(.small) }
                        Text(isLoadingModels ? "拉取中…" : "获取模型列表")
                    }
                }
                .disabled(isLoadingModels || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                Button {
                    Task { await runConnectionTest() }
                } label: {
                    HStack(spacing: 6) {
                        if isTesting { ProgressView().controlSize(.small) }
                        Text(isTesting ? "测试中…" : "测试连接")
                    }
                }
                .disabled(isTesting || !canTestConnection)
            }

            if let modelFetchError {
                Text(modelFetchError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let testStatus {
                Text(testStatus)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        } header: {
            Text("接口").textCase(nil)
        } footer: {
            Text("兼容 OpenAI Chat Completions 协议（如 DeepSeek、OpenAI、自建中转等），密钥仅保存在本机应用配置内。")
        }
    }

    // MARK: - 2. 按功能（5 项独立模型与思考深度覆盖）

    private var perFeatureSection: some View {
        Section {
            ForEach(PureReadAIFeatureKind.allCases) { feature in
                NavigationLink {
                    PureReadAIFeatureOverrideView(
                        feature: feature,
                        config: $config,
                        apiKey: apiKey,
                        availableModels: $availableModels
                    )
                    .environmentObject(container)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feature.title)
                                .font(.body)
                                .foregroundStyle(ReadingTheme.ink)
                            Text(feature.subtitle)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(config.summaryLabel(for: feature))
                            .font(.caption)
                            .foregroundStyle(config.override(for: feature).isOverridden ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("按功能").textCase(nil)
        } footer: {
            Text("每个 AI 功能均可单独指定模型与思考深度，留空则跟随上方全局默认配置。")
        }
    }

    // MARK: - 3. 阅读联动

    private var readerIntegrationSection: some View {
        Section {
            Toggle("呼出菜单时显示 AI 悬浮球", isOn: $showFloatingOrb)
                .tint(ReadingTheme.toggleTint)
            Toggle("正文中点击人名与设定词查看卡片", isOn: $inlineEntityTap)
                .tint(ReadingTheme.toggleTint)
            Toggle("后台静默增量更新人物与设定", isOn: $silentAutoUpdate)
                .tint(ReadingTheme.toggleTint)
            if silentAutoUpdate {
                Picker("静默更新频率", selection: $silentUpdateInterval) {
                    Text("每 3 章").tag(3)
                    Text("每 5 章").tag(5)
                    Text("每 10 章").tag(10)
                }
            }
        } header: {
            Text("阅读联动").textCase(nil)
        } footer: {
            Text("开启后台静默更新后，将在阅读推进时低功耗增量整理人物档案与伏笔（不扫描私密书籍）。")
        }
    }

    // MARK: - 4. 用量

    private var usageEntrySection: some View {
        Section {
            NavigationLink {
                PureReadAIUsageAndBudgetView()
                    .environmentObject(container)
            } label: {
                HStack {
                    Text("用量统计")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text(totalTokens > 0 ? "\(formatTokens(totalTokens)) token" : "无")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
        } header: {
            Text("用量").textCase(nil)
        }
    }

    // MARK: - Actions

    private func fetchModels(silent: Bool) async {
        isLoadingModels = true
        modelFetchError = nil
        defer { isLoadingModels = false }
        do {
            let list = try await container.aiService.fetchAvailableModels(baseURL: config.baseURL, apiKey: apiKey)
            availableModels = list
            if config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = list.first {
                config.model = first
            }
            if !silent {
                Toast.show(list.isEmpty ? "未返回可用对话模型" : "已获取 \(list.count) 个可用模型")
            }
        } catch {
            if !silent {
                modelFetchError = error.localizedDescription
            }
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        testStatus = nil
        defer { isTesting = false }
        do {
            let ms = try await container.aiService.testConnection(
                baseURL: config.baseURL,
                apiKey: apiKey,
                model: config.model,
                reasoningEffort: config.reasoningEffort
            )
            records = await container.aiService.loadUsageRecords()
            testStatus = "连接正常 · \(config.model) · \(ms) ms"
            Toast.show("AI 接口连接正常（\(ms) ms）")
        } catch {
            records = await container.aiService.loadUsageRecords()
            testStatus = "连接失败：\(error.localizedDescription)"
            Toast.show("连接失败", kind: .warning)
        }
    }
}

// MARK: - 按功能独立模型与思考深度配置子页

struct PureReadAIFeatureOverrideView: View {
    private static let followDefaultSentinel = "__follow_default__"

    @EnvironmentObject private var container: PureReadAppContainer

    let feature: PureReadAIFeatureKind
    @Binding var config: PureReadAIProviderConfig
    let apiKey: String
    @Binding var availableModels: [String]

    @State private var customModelText = ""
    @State private var effortChoice = "__follow_default__"
    @State private var isTesting = false
    @State private var testMessage: String? = nil

    private var currentOverride: PureReadAIFeatureOverride {
        config.override(for: feature)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Text("模型")
                        .foregroundStyle(ReadingTheme.ink)
                    TextField("跟随默认（\(config.model)）", text: $customModelText)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .onChange(of: customModelText) { val in
                            var ov = currentOverride
                            ov.model = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            saveOverride(ov)
                        }
                    if !availableModels.isEmpty {
                        Menu {
                            Button {
                                customModelText = ""
                            } label: {
                                if customModelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Label("跟随默认（\(config.model)）", systemImage: "checkmark")
                                } else {
                                    Text("跟随默认（\(config.model)）")
                                }
                            }
                            Divider()
                            ForEach(availableModels, id: \.self) { m in
                                Button {
                                    customModelText = m
                                } label: {
                                    if m == customModelText {
                                        Label(m, systemImage: "checkmark")
                                    } else {
                                        Text(m)
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("选择功能模型")
                    }
                }

                Picker("思考深度", selection: $effortChoice) {
                    Text("跟随默认（\((PureReadAIReasoningEffort(rawValue: config.reasoningEffort) ?? .unspecified).displayName)）")
                        .tag(Self.followDefaultSentinel)
                    ForEach(PureReadAIReasoningEffort.allCases) { eff in
                        Text(eff.displayName).tag(eff.rawValue)
                    }
                }
                .onChange(of: effortChoice) { val in
                    var ov = currentOverride
                    ov.reasoningEffort = val == Self.followDefaultSentinel ? nil : val
                    saveOverride(ov)
                }
            } header: {
                Text(feature.subtitle).textCase(nil)
            } footer: {
                Text("当前生效：\(config.resolvedModel(for: feature)) · 思考深度 \((PureReadAIReasoningEffort(rawValue: config.resolvedEffort(for: feature)) ?? .unspecified).displayName)")
            }

            if currentOverride.isOverridden {
                Section {
                    Button {
                        Task { await testFeatureConnection() }
                    } label: {
                        HStack {
                            if isTesting { ProgressView().controlSize(.small) }
                            Text(isTesting ? "正在测试该功能配置…" : "测试连接")
                        }
                    }
                    .disabled(isTesting || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("恢复跟随默认", role: .destructive) {
                        customModelText = ""
                        effortChoice = Self.followDefaultSentinel
                        saveOverride(PureReadAIFeatureOverride())
                        Toast.show("已恢复跟随默认配置")
                    }

                    if let testMessage {
                        Text(testMessage)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
            }
        }
        .navigationTitle(feature.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let ov = currentOverride
            customModelText = ov.model
            effortChoice = ov.reasoningEffort ?? Self.followDefaultSentinel
        }
    }

    private func saveOverride(_ ov: PureReadAIFeatureOverride) {
        if ov.isOverridden {
            config.featureOverrides[feature.rawValue] = ov
        } else {
            config.featureOverrides.removeValue(forKey: feature.rawValue)
        }
    }

    private func testFeatureConnection() async {
        isTesting = true
        testMessage = nil
        defer { isTesting = false }
        let model = config.resolvedModel(for: feature)
        let effort = config.resolvedEffort(for: feature)
        do {
            let ms = try await container.aiService.testConnection(
                baseURL: config.baseURL,
                apiKey: apiKey,
                model: model,
                reasoningEffort: effort
            )
            testMessage = "连接正常 · \(model) · \(ms) ms"
            Toast.show("\(feature.title) 连接正常（\(ms) ms）")
        } catch {
            testMessage = "连接失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - AI 用量与预算熔断子页

struct PureReadAIUsageAndBudgetView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var records: [PureReadAIUsageRecord] = []
    @State private var showClearConfirm = false

    @AppStorage("pureread.aiDailyTokenLimit") private var dailyLimit = 0
    @AppStorage("pureread.aiMonthlyTokenLimit") private var monthlyLimit = 0
    @AppStorage("pureread.aiBatchTokenLimit") private var batchLimit = 0
    @AppStorage("pureread.aiBgStopPercent") private var bgStopPercent = 80
    @AppStorage("pureread.aiPriceInputPerM") private var inputPricePerM = ""
    @AppStorage("pureread.aiPriceOutputPerM") private var outputPricePerM = ""

    private var summary: PureReadAIUsageSummary {
        PureReadAIService.summarize(records: records)
    }

    private var todayTokens: Int {
        let cal = Calendar.current
        return records.filter { cal.isDateInToday($0.timestamp) }.reduce(0) { $0 + $1.totalTokens }
    }

    private var monthRecords: [PureReadAIUsageRecord] {
        let cal = Calendar.current
        let now = Date()
        return records.filter {
            cal.component(.year, from: $0.timestamp) == cal.component(.year, from: now)
                && cal.component(.month, from: $0.timestamp) == cal.component(.month, from: now)
        }
    }

    private var monthTokens: Int {
        monthRecords.reduce(0) { $0 + $1.totalTokens }
    }

    private var estimatedCostYuan: Double? {
        let inPrice = Double(inputPricePerM) ?? 0
        let outPrice = Double(outputPricePerM) ?? 0
        guard inPrice > 0 || outPrice > 0 else { return nil }
        let inTok = Double(monthRecords.reduce(0) { $0 + $1.promptTokens })
        let outTok = Double(monthRecords.reduce(0) { $0 + $1.completionTokens })
        return (inTok * inPrice + outTok * outPrice) / 1_000_000.0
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

    var body: some View {
        Form {
            // 本月用量主卡
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("本月用量")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        if let cost = estimatedCostYuan {
                            Text(String(format: "约 ¥%.2f", cost))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    Text("\(formatTokens(monthTokens)) token")
                        .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)

                    if dailyLimit > 0 {
                        budgetBar(label: "今日预算", used: todayTokens, limit: dailyLimit)
                    }
                    if monthlyLimit > 0 {
                        budgetBar(label: "本月预算", used: monthTokens, limit: monthlyLimit)
                    }

                    HStack(spacing: 12) {
                        Text("请求 \(summary.totalRequests) 次")
                        Text("·")
                        Text("输入 \(formatTokens(summary.totalPromptTokens))")
                        Text("·")
                        Text("输出 \(formatTokens(summary.totalCompletionTokens))")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            // Token 预算与熔断
            Section {
                HStack {
                    Text("今日已用")
                    Spacer()
                    Text("\(formatTokens(todayTokens)) token")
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
                    Picker("后台任务停跑阈值", selection: $bgStopPercent) {
                        Text("70%").tag(70)
                        Text("80%").tag(80)
                        Text("90%").tag(90)
                        Text("100%").tag(100)
                    }
                }
                HStack {
                    Text("参考单价（¥/百万）")
                        .font(.subheadline)
                    Spacer()
                    TextField("输入", text: $inputPricePerM)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 60)
                    Text("/").foregroundStyle(.secondary)
                    TextField("输出", text: $outputPricePerM)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 60)
                }
            } header: {
                Text("Token 预算与熔断").textCase(nil)
            } footer: {
                Text("达到后台停跑阈值时自动暂停静默与批量全书扫描，保留额度给手动提问。")
            }

            if !byModelStats.isEmpty {
                Section("按模型") {
                    ForEach(byModelStats, id: \.model) { row in
                        HStack {
                            Text(row.model).font(.subheadline)
                            Spacer()
                            Text("\(row.count) 次 · \(formatTokens(row.tokens))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                }
            }

            if !byFeatureStats.isEmpty {
                Section("按功能") {
                    ForEach(byFeatureStats, id: \.feature) { row in
                        HStack {
                            Text(row.feature).font(.subheadline)
                            Spacer()
                            Text("\(row.count) 次 · \(formatTokens(row.tokens)) token")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                }
            }

            if !records.isEmpty {
                Section("最近请求明细") {
                    ForEach(Array(records.prefix(20))) { rec in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(rec.taskKind) · \(rec.model)")
                                    .font(.caption.weight(.medium))
                                Text("\(rec.latencyMs) ms")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Spacer()
                            Text(rec.succeeded ? "\(rec.totalTokens) tok" : "失败")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(rec.succeeded ? ReadingTheme.secondaryInk : Color.red)
                        }
                    }
                    Button("清除用量记录", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .navigationTitle("AI 用量与预算")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            records = await container.aiService.loadUsageRecords()
        }
        .confirmationDialog("清除全部 AI 用量记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    await container.aiService.clearUsageRecords()
                    records = []
                    Toast.show("已清除 AI 用量记录")
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func budgetBar(label: String, used: Int, limit: Int) -> some View {
        let ratio = min(1.0, Double(used) / Double(max(1, limit)))
        let barColor: Color = ratio >= 1.0 ? .red : (ratio * 100 >= Double(bgStopPercent) ? .orange : .white)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption2).foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text("\(formatTokens(used)) / \(formatTokens(limit))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(barColor).frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 5)
        }
    }
}

private func formatTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
    if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000.0) }
    return "\(n)"
}
