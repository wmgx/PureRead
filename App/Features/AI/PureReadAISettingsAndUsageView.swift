import PureReadAI
import SwiftUI

/// AI 伴读接口配置与 Token 用量仪表盘（深色主汇总卡 + 连接测试 + 双模型配置 + 账本明细）。
struct PureReadAISettingsAndUsageView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var baseURL = "https://api.deepseek.com/v1"
    @State private var model = "deepseek-chat"
    @State private var fastModel = ""
    @State private var apiKey = ""
    @State private var temperature: Double = 0.4
    @State private var maxContextChars: Int = 6000
    @State private var records: [PureReadAIUsageRecord] = []
    @State private var isTesting = false
    @State private var testStatus: String? = nil

    private var summary: PureReadAIUsageSummary {
        PureReadAIService.summarize(records: records)
    }

    var body: some View {
        Form {
            heroSummarySection
            configSection
            if !records.isEmpty {
                recordsSection
            }
        }
        .navigationTitle("AI 伴读")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let cfg = await container.aiService.loadConfig()
            baseURL = cfg.baseURL
            model = cfg.model
            fastModel = cfg.fastModel
            temperature = cfg.temperature
            maxContextChars = cfg.maxContextChars
            apiKey = await container.aiService.loadAPIKey()
            records = await container.aiService.loadUsageRecords()
        }
    }

    private var heroSummarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("累计 Token 消耗")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text("\(summary.totalRequests) 次请求")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                }
                Text(formatTokens(summary.totalTokens))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                HStack(spacing: 14) {
                    Text("输入 \(formatTokens(summary.totalPromptTokens))")
                    Text("·")
                    Text("输出 \(formatTokens(summary.totalCompletionTokens))")
                    Text("·")
                    Text("均耗时 \(summary.averageLatencyMs) ms")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.68))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    private var configSection: some View {
        Section {
            TextField(text: $baseURL, prompt: Text(verbatim: "Base URL（如 api.deepseek.com/v1）")) {
                Text("Base URL")
            }
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            TextField("主模型（对话/深度分析，如 deepseek-chat）", text: $model)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("轻量模型（可选，用于划词轻解与后台批量分析）", text: $fastModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField("API Key（保存在本机应用配置）", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Text("创造度")
                Slider(value: $temperature, in: 0...1, step: 0.1).tint(ReadingTheme.accent)
                Text(String(format: "%.1f", temperature))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Stepper("上下文上限：\(maxContextChars) 字", value: $maxContextChars, in: 1000...16000, step: 1000)

            HStack {
                Button("保存配置") {
                    Task { await saveConfig() }
                }
                .readingProminentButtonStyle()

                Spacer()

                Button(isTesting ? "测试中…" : "测试连接") {
                    Task { await testConnection() }
                }
                .readingSecondaryButtonStyle()
                .disabled(isTesting || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.vertical, 2)

            if let testStatus {
                Text(testStatus)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        } header: {
            Text("OpenAI 兼容接口配置").textCase(nil)
        }
    }

    private var recordsSection: some View {
        Section {
            ForEach(Array(records.prefix(30))) { rec in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(rec.taskKind) · \(rec.model)")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(rec.succeeded ? "\(rec.totalTokens) tok" : "失败")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(rec.succeeded ? Color.secondary : Color.red)
                    }
                    HStack {
                        Text(rec.timestamp, style: .date)
                        Text(rec.timestamp, style: .time)
                        Spacer()
                        Text("\(rec.latencyMs) ms")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            Button("清空用量账本", role: .destructive) {
                Task {
                    await container.aiService.clearUsageRecords()
                    records = []
                    Toast.show("已清空 AI 用量记录")
                }
            }
        } header: {
            Text("最近请求明细（最多保留 500 条）").textCase(nil)
        }
    }

    private func saveConfig() async {
        let normalizedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = normalizedURL.contains("://") ? normalizedURL : "https://\(normalizedURL)"
        let cfg = PureReadAIProviderConfig(
            baseURL: finalURL,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            fastModel: fastModel.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: temperature,
            maxContextChars: maxContextChars
        )
        try? await container.aiService.saveConfig(cfg)
        try? await container.aiService.saveAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Toast.show("AI 伴读配置已保存")
    }

    private func testConnection() async {
        isTesting = true
        testStatus = nil
        defer { isTesting = false }
        await saveConfig()
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/models") else {
            testStatus = "接口地址格式无效"
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                testStatus = (200...299).contains(http.statusCode)
                    ? "连接成功（HTTP \(http.statusCode)）"
                    : "服务器返回 HTTP \(http.statusCode)，请检查地址与 API Key"
            }
        } catch {
            testStatus = "连接失败：\(error.localizedDescription)"
        }
    }

    private func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.2fM", Double(count) / 1_000_000.0) }
        if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000.0) }
        return "\(count)"
    }
}
