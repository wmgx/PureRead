import PureReadAI
import SwiftUI

/// AI 伴读接口配置与 Token 用量账本视图。
struct PureReadAISettingsAndUsageView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var baseURL = "https://api.deepseek.com/v1"
    @State private var model = "deepseek-chat"
    @State private var fastModel = ""
    @State private var apiKey = ""
    @State private var temperature: Double = 0.4
    @State private var maxContextChars: Int = 6000
    @State private var records: [PureReadAIUsageRecord] = []

    private var summary: PureReadAIUsageSummary {
        PureReadAIService.summarize(records: records)
    }

    var body: some View {
        Form {
            configSection
            summarySection
            if !records.isEmpty {
                recordsSection
            }
        }
        .navigationTitle("AI 伴读与用量账本")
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

    private var configSection: some View {
        Section("OpenAI 兼容接口配置") {
            TextField("Base URL（如 https://api.deepseek.com/v1）", text: $baseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("主模型（对话/深度分析，如 deepseek-chat）", text: $model)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("轻量模型（可选，用于划词轻解与后台批量分析）", text: $fastModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API Key（仅保存在本机应用配置中）", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Text("创造度 Temperature")
                Slider(value: $temperature, in: 0...1, step: 0.1)
                Text(String(format: "%.1f", temperature))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Stepper("上下文上限：\(maxContextChars) 字", value: $maxContextChars, in: 1000...16000, step: 1000)

            Button("保存 AI 配置") {
                Task {
                    let cfg = PureReadAIProviderConfig(
                        baseURL: baseURL,
                        model: model,
                        fastModel: fastModel,
                        temperature: temperature,
                        maxContextChars: maxContextChars
                    )
                    try? await container.aiService.saveConfig(cfg)
                    try? await container.aiService.saveAPIKey(apiKey)
                    Toast.show("AI 伴读配置已保存")
                }
            }
        }
    }

    private var summarySection: some View {
        Section("Token 用量账本汇总") {
            PureReadLabeledRow("累计请求", value: "\(summary.totalRequests) 次（成功 \(summary.succeededRequests)）")
            PureReadLabeledRow("累计 Token", value: "\(summary.totalTokens)（输入 \(summary.totalPromptTokens) / 输出 \(summary.totalCompletionTokens)）")
            PureReadLabeledRow("平均响应耗时", value: "\(summary.averageLatencyMs) ms")
            if !records.isEmpty {
                Button("清空用量账本", role: .destructive) {
                    Task {
                        await container.aiService.clearUsageRecords()
                        records = []
                        Toast.show("已清空 AI 用量记录")
                    }
                }
            }
        }
    }

    private var recordsSection: some View {
        Section("最近请求明细（最多保留 500 条）") {
            ForEach(Array(records.prefix(30))) { rec in
                recordRow(rec)
            }
        }
    }

    private func recordRow(_ rec: PureReadAIUsageRecord) -> some View {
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
}
