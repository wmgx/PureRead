import PureReadModels
import PureReadTTS
import SwiftUI

/// 朗读与在线 TTS 管理页：统一导入入口（链接 / JSON / 文件 / 自建表单）、自定义音色清晰切换、可编辑试听文本与单色状态反馈。
struct PureReadTTSSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var showEditor = false
    @State private var editingEngine: PureReadTTSEngineConfig? = nil
    @State private var showAmbientSheet = false
    @State private var showJSONImportSheet = false
    @State private var showFileImportPicker = false
    @State private var importInputText = ""
    @State private var importError: String? = nil

    var body: some View {
        List {
            Section {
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
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(engine.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(ReadingTheme.ink)
                                        if engine.isDefault {
                                            Text("默认")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(ReadingTheme.accentFill, in: Capsule())
                                                .foregroundStyle(ReadingTheme.onAccent)
                                        }
                                    }
                                    Text(engine.urlTemplate)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                    if let voice = engine.voiceID, !voice.isEmpty {
                                        Text("音色：\(voice)")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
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
            } header: {
                Text("在线朗读服务（\(container.ttsEngines.count)）").textCase(nil)
            }

            Section("氛围白噪音与朗读偏好") {
                Button {
                    showAmbientSheet = true
                } label: {
                    HStack {
                        Label("背景氛围白噪音", systemImage: "waveform")
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Text(AmbientNoisePlayer.shared.kind.title)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                Toggle("对话角色自动变调区分", isOn: $container.audioController.enableDialoguePitch)
            }
        }
        .navigationTitle("朗读设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        editingEngine = nil
                        showEditor = true
                    } label: {
                        Label("自建语音表单（推荐）", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        importInputText = ""
                        importError = nil
                        showJSONImportSheet = true
                    } label: {
                        Label("链接 / JSON 导入", systemImage: "link")
                    }
                    Button {
                        showFileImportPicker = true
                    } label: {
                        Label("本地 JSON 文件导入", systemImage: "folder")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showEditor) {
            PureReadTTSEditorSheet(existing: editingEngine)
                .environmentObject(container)
        }
        .sheet(isPresented: $showAmbientSheet) {
            AmbientSoundPickerSheet(player: AmbientNoisePlayer.shared)
        }
        .sheet(isPresented: $showFileImportPicker) {
            PureReadDocumentPicker(
                contentTypes: PureReadDocumentPicker.allImportableTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task {
                    if let data = try? PureReadLocalBookStore.readCoordinatedData(from: url) {
                        await importTTSPayload(String(decoding: data, as: UTF8.self))
                    }
                }
            }
        }
        .sheet(isPresented: $showJSONImportSheet) {
            ReadingNavigationStack {
                Form {
                    Section {
                        TextEditor(text: $importInputText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 140)
                        if let importError {
                            Text(importError).font(.caption).foregroundStyle(.red)
                        }
                    } header: {
                        Text("粘贴语音配置 JSON 或远程链接").textCase(nil)
                    }
                }
                .navigationTitle("导入在线语音")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showJSONImportSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导入") {
                            Task {
                                let ok = await importTTSPayload(importInputText)
                                if ok { showJSONImportSheet = false }
                            }
                        }
                        .disabled(importInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    @discardableResult
    private func importTTSPayload(_ raw: String) async -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var jsonString = trimmed
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"), let url = URL(string: trimmed) {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                jsonString = String(decoding: data, as: UTF8.self)
            } catch {
                importError = "拉取链接失败：\(error.localizedDescription)"
                return false
            }
        }
        guard let data = jsonString.data(using: .utf8),
              let rawObj = try? JSONSerialization.jsonObject(with: data) else {
            importError = "无法解析 JSON 格式"
            return false
        }
        let items: [[String: Any]]
        if let arr = rawObj as? [[String: Any]] { items = arr }
        else if let single = rawObj as? [String: Any] { items = [single] }
        else {
            importError = "JSON 根对象应为数组或单条配置"
            return false
        }
        var imported = 0
        for (idx, item) in items.enumerated() {
            guard let name = item["name"] as? String, !name.isEmpty,
                  let url = (item["url"] as? String) ?? (item["urlTemplate"] as? String), !url.isEmpty else { continue }
            let id = (item["id"] as? Int64) ?? Int64(Date().timeIntervalSince1970 * 1000) + Int64(idx)
            let header = (item["header"] as? String) ?? (item["headerJSON"] as? String)
            let ct = item["contentType"] as? String
            let cfg = PureReadTTSEngineConfig(id: id, name: name, urlTemplate: url, headerJSON: header, contentType: ct)
            await container.saveTTSEngine(cfg, apiKey: "", setAsDefault: container.ttsEngines.isEmpty && imported == 0)
            imported += 1
        }
        if imported == 0 {
            importError = "未识别到有效的语音服务条目"
            return false
        }
        Toast.show("已导入 \(imported) 条语音服务")
        return true
    }
}

/// 统一的添加/编辑自建 TTS 表单：
/// - 仅填域名时自动补全 HTTPS；
/// - 修改地址只替换接口地址字面量，保留原规则与其他音色 ID；
/// - 错误密钥提示展示在连接按钮附近，取消不覆盖已保存密钥；
/// - 选择「其他音色…」时显式输入自定义音色 ID（避免静默覆盖）；
/// - 支持编辑试听文本并在保存前真解码试听。
struct PureReadTTSEditorSheet: View {
    private static let customVoiceSentinel = "__custom_voice__"

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let existing: PureReadTTSEngineConfig?

    @State private var name: String = ""
    @State private var endpoint: String = ""
    @State private var originalEndpoint: String = ""
    @State private var apiKey: String = ""
    @State private var hasSavedKey: Bool = false
    @State private var selectedVoiceID: String = ""
    @State private var customVoiceID: String = ""
    @State private var auditionText: String = "刘邦笑了一声，抬眼望向沛县城楼。"
    @State private var headerJSON: String = ""
    @State private var setAsDefault: Bool = true
    @State private var showAdvanced: Bool = false

    @State private var voices: [PureReadTTSVoiceOption] = []
    @State private var isConnecting = false
    @State private var connectError: String? = nil
    @State private var isAuditioning = false
    @State private var auditionStatus: String? = nil
    @State private var auditionSucceeded: Bool = false

    private let ttsService = PureReadHttpTTSService()

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("基本配置") {
                    TextField("服务名称（如：自建语音）", text: $name)
                    HStack {
                        TextField(text: $endpoint, prompt: Text(verbatim: "服务地址（如 tts.wmgx.top）")) {
                            Text("服务地址")
                        }
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        if !endpoint.isEmpty {
                            Button { endpoint = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    SecureField(hasSavedKey ? "访问密钥（已保存，留空保持不变）" : "访问密钥（仅保存在本机钥匙串）", text: $apiKey)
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
                                Text(voice.displayName).tag(voice.id)
                            }
                            Text("其他音色 ID…").tag(Self.customVoiceSentinel)
                        }
                    }
                    if voices.isEmpty || selectedVoiceID == Self.customVoiceSentinel {
                        TextField("自定义音色 ID（如 zh-CN-XiaoxiaoNeural）", text: $customVoiceID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("试听与默认设置") {
                    TextField("试听例句", text: $auditionText)
                    Button {
                        Task { await audition() }
                    } label: {
                        HStack {
                            if isAuditioning { ProgressView().controlSize(.small) }
                            Label(isAuditioning ? "正在拉取并解码音频…" : "保存前试听", systemImage: "speaker.wave.2")
                        }
                    }
                    .disabled(isAuditioning || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let auditionStatus {
                        Label(auditionStatus, systemImage: auditionSucceeded ? "checkmark.circle" : "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(auditionSucceeded ? ReadingTheme.ink : .red)
                    }

                    Toggle("保存后设为默认在线朗读服务", isOn: $setAsDefault)
                }

                Section {
                    DisclosureGroup("高级请求规则（可选）", isExpanded: $showAdvanced) {
                        TextField("自定义请求头 JSON（如 {\"X-Custom\":\"1\"}）", text: $headerJSON)
                            .font(.system(.caption, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("修改上方服务地址时仅替换地址字面量，不会破坏已有高级规则。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加语音服务" : "编辑语音服务")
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
            .task { await populateInitialState() }
        }
    }

    private func populateInitialState() async {
        guard let existing else { return }
        name = existing.name
        endpoint = existing.urlTemplate
        originalEndpoint = existing.urlTemplate
        customVoiceID = existing.voiceID ?? ""
        selectedVoiceID = existing.voiceID ?? Self.customVoiceSentinel
        headerJSON = existing.headerJSON ?? ""
        setAsDefault = existing.isDefault
        let saved = await container.ttsConfigStore.loadAPIKey(forEngineId: existing.id) ?? ""
        hasSavedKey = !saved.isEmpty
        apiKey = saved
    }

    private func effectiveVoiceID() -> String {
        if !voices.isEmpty && selectedVoiceID != Self.customVoiceSentinel && !selectedVoiceID.isEmpty {
            return selectedVoiceID
        }
        return customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func buildDraftConfig() -> PureReadTTSEngineConfig {
        let finalURL: String
        if let existing, !originalEndpoint.isEmpty, originalEndpoint.contains("{{") {
            finalURL = PureReadHttpTTSService.replacingEndpointLiteral(
                in: existing.urlTemplate,
                oldEndpoint: originalEndpoint,
                newEndpoint: endpoint
            )
        } else {
            finalURL = PureReadHttpTTSService.normalizeEndpoint(endpoint)
        }
        let chosenVoice = effectiveVoiceID()
        return PureReadTTSEngineConfig(
            id: existing?.id ?? Int64(Date().timeIntervalSince1970 * 1000),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自建语音服务" : name.trimmingCharacters(in: .whitespacesAndNewlines),
            urlTemplate: finalURL,
            headerJSON: headerJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : headerJSON,
            contentType: existing?.contentType,
            voiceID: chosenVoice.isEmpty ? nil : chosenVoice,
            isDefault: setAsDefault
        )
    }

    private func connectAndLoadVoices() async {
        isConnecting = true
        connectError = nil
        defer { isConnecting = false }
        do {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let fetched = try await ttsService.fetchVoices(endpoint: endpoint, apiKey: key)
            voices = fetched
            if let existingVoice = existing?.voiceID, !existingVoice.isEmpty {
                if fetched.contains(where: { $0.id == existingVoice }) {
                    selectedVoiceID = existingVoice
                } else {
                    selectedVoiceID = Self.customVoiceSentinel
                    customVoiceID = existingVoice
                }
            } else if let first = fetched.first {
                selectedVoiceID = first.id
            }
            Toast.show("连接成功，获取到 \(fetched.count) 个中文音色")
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func audition() async {
        isAuditioning = true
        auditionStatus = nil
        auditionSucceeded = false
        defer { isAuditioning = false }
        let draft = buildDraftConfig()
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await container.audioController.audition(engine: draft, apiKey: key)
            auditionSucceeded = true
            auditionStatus = "试听播放成功（已验证真实音频解码）"
        } catch {
            auditionSucceeded = false
            auditionStatus = "试听失败：\(error.localizedDescription)"
        }
    }

    private func saveAndDismiss() async {
        let draft = buildDraftConfig()
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        await container.saveTTSEngine(draft, apiKey: key, setAsDefault: setAsDefault)
        Toast.show("语音服务「\(draft.name)」已保存")
        dismiss()
    }
}
