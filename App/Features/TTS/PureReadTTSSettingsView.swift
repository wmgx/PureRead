import PureReadModels
import PureReadTTS
import SwiftUI

/// 朗读与在线 TTS 管理页：支持自建语音服务（如 `https://tts.wmgx.top`）、音色列表获取、保存前试听与设为默认。
struct PureReadTTSSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var showEditor = false
    @State private var editingEngine: PureReadTTSEngineConfig? = nil
    @State private var showAmbientSheet = false

    var body: some View {
        List {
            Section("在线朗读服务（\(container.ttsEngines.count)）") {
                if container.ttsEngines.isEmpty {
                    Text("尚未配置在线朗读服务，当前默认使用系统离线中文语音。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(container.ttsEngines) { engine in
                        Button {
                            editingEngine = engine
                            showEditor = true
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(engine.name).font(.headline).foregroundStyle(.primary)
                                        if engine.isDefault {
                                            Text("默认")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(ReadingTheme.accent.opacity(0.16), in: Capsule())
                                                .foregroundStyle(ReadingTheme.accent)
                                        }
                                    }
                                    Text(engine.urlTemplate)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if let voice = engine.voiceID, !voice.isEmpty {
                                        Text("音色：\(voice)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { await container.deleteTTSEngine(engine) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }

                Button {
                    editingEngine = nil
                    showEditor = true
                } label: {
                    Label("添加自建 / 在线语音服务", systemImage: "plus.circle")
                }
            }

            Section("氛围白噪音与对话配音") {
                Button {
                    showAmbientSheet = true
                } label: {
                    HStack {
                        Label("背景氛围白噪音", systemImage: "waveform")
                        Spacer()
                        Text(AmbientNoisePlayer.shared.kind.title)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("对话角色自动变调区分", isOn: $container.audioController.enableDialoguePitch)
            }
        }
        .navigationTitle("朗读与语音服务")
        .sheet(isPresented: $showEditor) {
            PureReadTTSEditorSheet(existing: editingEngine)
                .environmentObject(container)
        }
        .sheet(isPresented: $showAmbientSheet) {
            AmbientSoundPickerSheet(player: AmbientNoisePlayer.shared)
        }
    }
}

/// 统一的添加/编辑自建 TTS 表单：
/// - 仅填域名时自动补全 HTTPS；
/// - 修改地址只替换接口地址字面量，保留原规则与其他音色 ID；
/// - 错误密钥提示展示在连接按钮附近；
/// - 取消编辑绝不覆盖已保存的密钥；
/// - 保存前可直接试听真实解码音频，并明确选择是否设为默认。
struct PureReadTTSEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let existing: PureReadTTSEngineConfig?

    @State private var name: String = ""
    @State private var endpoint: String = ""
    @State private var originalEndpoint: String = ""
    @State private var apiKey: String = ""
    @State private var selectedVoiceID: String = ""
    @State private var customVoiceID: String = ""
    @State private var headerJSON: String = ""
    @State private var setAsDefault: Bool = true
    @State private var showAdvanced: Bool = false

    @State private var voices: [PureReadTTSVoiceOption] = []
    @State private var isConnecting = false
    @State private var connectError: String? = nil
    @State private var isAuditioning = false
    @State private var auditionStatus: String? = nil

    private let ttsService = PureReadHttpTTSService()

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("基本配置") {
                    TextField("服务名称（如：自建语音）", text: $name)
                    TextField("服务地址（填域名默认 HTTPS，如 tts.wmgx.top）", text: $endpoint)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("访问密钥（仅保存在本机应用配置中）", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        Task { await connectAndLoadVoices() }
                    } label: {
                        HStack {
                            if isConnecting { ProgressView().controlSize(.small) }
                            Text(isConnecting ? "正在连接并获取音色…" : "连接并获取中文音色列表")
                        }
                    }
                    .disabled(isConnecting || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let connectError {
                        Text(connectError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("音色选择") {
                    if !voices.isEmpty {
                        Picker("中文音色", selection: $selectedVoiceID) {
                            ForEach(voices) { voice in
                                Text("\(voice.displayName) (\(voice.id))").tag(voice.id)
                            }
                        }
                    }
                    TextField("自定义音色 ID（可选，保留原音色）", text: $customVoiceID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("保存前试听与默认设置") {
                    Button {
                        Task { await runAudition() }
                    } label: {
                        HStack {
                            if isAuditioning { ProgressView().controlSize(.small) }
                            Label(isAuditioning ? "正在获取并解码音频…" : "试听当前配置", systemImage: "play.circle")
                        }
                    }
                    .disabled(isAuditioning || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let auditionStatus {
                        Text(auditionStatus)
                            .font(.caption)
                            .foregroundStyle(auditionStatus.hasPrefix("试听失败") ? .red : .green)
                    }

                    Toggle("设为默认朗读引擎", isOn: $setAsDefault)
                }

                Section {
                    DisclosureGroup("高级请求规则（可选）", isExpanded: $showAdvanced) {
                        TextField("自定义请求头 JSON（如 {\"X-Custom\":\"1\"}）", text: $headerJSON)
                            .font(.system(.caption, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加在线语音" : "编辑在线语音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await saveAndDismiss() }
                    }
                    .disabled(endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task {
                if let existing {
                    name = existing.name
                    endpoint = existing.urlTemplate
                    originalEndpoint = existing.urlTemplate
                    selectedVoiceID = existing.voiceID ?? ""
                    customVoiceID = existing.voiceID ?? ""
                    headerJSON = existing.headerJSON ?? ""
                    setAsDefault = existing.isDefault
                    apiKey = await container.ttsConfigStore.loadAPIKey(forEngineId: existing.id) ?? ""
                }
            }
        }
    }

    private func buildDraftConfig() -> PureReadTTSEngineConfig {
        let normalizedURL: String
        if let existing, !originalEndpoint.isEmpty, originalEndpoint.contains("{{") {
            normalizedURL = PureReadHttpTTSService.replacingEndpointLiteral(
                in: existing.urlTemplate,
                oldEndpoint: originalEndpoint,
                newEndpoint: endpoint
            )
        } else {
            normalizedURL = PureReadHttpTTSService.normalizeEndpoint(endpoint)
        }
        let voice = !selectedVoiceID.isEmpty ? selectedVoiceID : customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        return PureReadTTSEngineConfig(
            id: existing?.id ?? Int64(Date().timeIntervalSince1970 * 1000),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? normalizedURL : name.trimmingCharacters(in: .whitespacesAndNewlines),
            urlTemplate: normalizedURL,
            headerJSON: headerJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : headerJSON,
            contentType: existing?.contentType,
            voiceID: voice.isEmpty ? nil : voice,
            isDefault: setAsDefault
        )
    }

    private func connectAndLoadVoices() async {
        isConnecting = true
        connectError = nil
        defer { isConnecting = false }
        do {
            let list = try await ttsService.fetchVoices(endpoint: endpoint, apiKey: apiKey)
            voices = list
            if selectedVoiceID.isEmpty, let first = list.first {
                selectedVoiceID = first.id
                customVoiceID = first.id
            }
            Toast.show("已加载 \(list.count) 个可用音色")
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func runAudition() async {
        isAuditioning = true
        auditionStatus = nil
        defer { isAuditioning = false }
        let draft = buildDraftConfig()
        do {
            try await container.audioController.audition(engine: draft, apiKey: apiKey)
            auditionStatus = "试听播放成功（已验证真实音频解码）"
        } catch {
            auditionStatus = "试听失败：\(error.localizedDescription)"
        }
    }

    private func saveAndDismiss() async {
        let draft = buildDraftConfig()
        await container.saveTTSEngine(draft, apiKey: apiKey, setAsDefault: setAsDefault)
        Toast.show("语音服务配置已保存")
        dismiss()
    }
}
