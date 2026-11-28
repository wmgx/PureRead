import AVFoundation
import PureReadLocalBook
import PureReadModels
import PureReadTTS
import SwiftUI

// MARK: - 多音字与读音纠正持久化模型

struct PureReadPronunciationRule: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var original: String
    var replacement: String
    var isRegex: Bool = false
    var bookScope: String = ""
    var isEnabled: Bool = true
}

enum PureReadPronunciationStore {
    private static let storageKey = "pureread.pronunciationRulesJSON"

    static func load() -> [PureReadPronunciationRule] {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([PureReadPronunciationRule].self, from: data) else {
            return []
        }
        return list
    }

    static func save(_ rules: [PureReadPronunciationRule]) {
        if let data = try? JSONEncoder().encode(rules),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: storageKey)
        }
    }
}

// MARK: - 1. 顶级朗读设置页（对齐原版完整 5 大分区：声音 / 对话配音 / 语速 / 试听 / 额外与更多播放设置）

struct PureReadTTSSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @AppStorage("pureread.systemTtsVoice") private var systemVoiceID: String = ""
    @AppStorage("pureread.speechUseDefaultRate") private var useDefaultRate: Bool = true
    @AppStorage("pureread.speechDialogueVoices") private var dialogueVoicesEnabled: Bool = false
    @AppStorage("pureread.speechDialogueMaleVoice") private var maleVoiceID: String = ""
    @AppStorage("pureread.speechDialogueFemaleVoice") private var femaleVoiceID: String = ""
    @AppStorage("pureread.speechDialogueUnknownVoice") private var unknownVoiceID: String = ""
    @AppStorage("pureread.speechDialogueAI") private var dialogueAIEnabled: Bool = false

    @State private var auditionText: String = "微风拂过青石巷口，远山暮色正缓缓降临。"
    @State private var isAuditioning = false
    @State private var auditionError: String? = nil
    @State private var showAmbientSheet = false
    @State private var aiConfigured = false
    @State private var pronunciationRules: [PureReadPronunciationRule] = []
    @StateObject private var systemAuditionSpeaker = PureReadSystemAuditionSpeaker()

    private var defaultOnlineEngine: PureReadTTSEngineConfig? {
        container.ttsEngines.first(where: \.isDefault)
    }

    private var currentVoiceSummary: String {
        if let engine = defaultOnlineEngine {
            if let v = engine.voiceID, !v.isEmpty {
                return "\(engine.name) · \(v)"
            }
            return engine.name
        }
        if !systemVoiceID.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: systemVoiceID) {
            return "系统声音 · \(voice.name)"
        }
        return "系统声音 · 默认中文"
    }

    private var enabledPronunciationCount: Int {
        pronunciationRules.filter(\.isEnabled).count
    }

    var body: some View {
        Form {
            voiceSection
            dialogueSection
            speedSection
            auditionSection
            extraAndPlaybackSection
        }
        .navigationTitle("朗读设置")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            pronunciationRules = PureReadPronunciationStore.load()
            let key = await container.aiService.loadAPIKey()
            aiConfigured = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        .onAppear {
            pronunciationRules = PureReadPronunciationStore.load()
        }
        .sheet(isPresented: $showAmbientSheet) {
            AmbientSoundPickerSheet(player: AmbientNoisePlayer.shared)
        }
    }

    // MARK: Section 1: 声音

    private var voiceSection: some View {
        Section("声音") {
            NavigationLink {
                PureReadVoiceSelectionView()
                    .environmentObject(container)
            } label: {
                HStack {
                    Text("默认声音")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer(minLength: 10)
                    Text(currentVoiceSummary)
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                }
            }

            NavigationLink {
                PureReadHttpTTSManagementView()
                    .environmentObject(container)
            } label: {
                HStack {
                    Text("管理朗读服务")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text(container.ttsEngines.isEmpty ? "系统离线" : "\(container.ttsEngines.count) 个在线服务")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
        }
    }

    // MARK: Section 2: 对话配音

    private var dialogueSection: some View {
        Section {
            Toggle("对话使用不同声音", isOn: $dialogueVoicesEnabled)
                .tint(ReadingTheme.toggleTint)

            if dialogueVoicesEnabled {
                TextField("男声对话音色（留空自动变调）", text: $maleVoiceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("女声对话音色（留空自动变调）", text: $femaleVoiceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("未知对话音色（留空同旁白）", text: $unknownVoiceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("同音色音高微调扩声", isOn: $container.audioController.enableDialoguePitch)
                    .tint(ReadingTheme.toggleTint)
            }

            if aiConfigured {
                Toggle("AI 角色分析", isOn: $dialogueAIEnabled)
                    .tint(ReadingTheme.toggleTint)
            } else {
                NavigationLink {
                    PureReadAISettingsAndUsageView()
                        .environmentObject(container)
                } label: {
                    HStack {
                        Text("AI 角色分析")
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Text("未设置")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
            }
        } header: {
            Text("对话配音").textCase(nil)
        } footer: {
            Text("优先复用已生成的人物小传角色信息（零额外 Token 消耗），同音色开启音高微调后可自动区分旁白与角色对话。")
        }
    }

    // MARK: Section 3: 语速

    private var speedSection: some View {
        Section {
            Toggle("使用默认语速", isOn: $useDefaultRate)
                .tint(ReadingTheme.toggleTint)
                .onChange(of: useDefaultRate) { isDefault in
                    if isDefault {
                        container.audioController.speechRate = 1.0
                    }
                }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("朗读速度")
                    Spacer()
                    Text(String(format: "%.1f×", container.audioController.speechRate))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ReadingTheme.ink)
                }

                Slider(
                    value: Binding(
                        get: { container.audioController.speechRate },
                        set: { val in
                            useDefaultRate = false
                            container.audioController.speechRate = (val * 10).rounded() / 10
                        }
                    ),
                    in: 0.5...5.0,
                    step: 0.1
                )
                .tint(ReadingTheme.accent)

                HStack(spacing: 8) {
                    ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { preset in
                        let active = abs(container.audioController.speechRate - preset) < 0.05
                        Button {
                            useDefaultRate = (preset == 1.0)
                            container.audioController.speechRate = preset
                        } label: {
                            Text(String(format: "%.1f×", preset))
                                .font(.caption.weight(active ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(active ? ReadingTheme.accentFill : Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("语速").textCase(nil)
        } footer: {
            Text("所有书籍共用，修改后立即生效。")
        }
    }

    // MARK: Section 4: 试听

    private var auditionSection: some View {
        Section("试听") {
            TextField("试听文本", text: $auditionText)

            Button {
                if isAuditioning || systemAuditionSpeaker.isSpeaking {
                    systemAuditionSpeaker.stop()
                    container.audioController.stop()
                    isAuditioning = false
                } else {
                    Task { await runAudition() }
                }
            } label: {
                HStack {
                    if isAuditioning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: systemAuditionSpeaker.isSpeaking ? "stop.circle.fill" : "play.circle.fill")
                    }
                    Text((isAuditioning || systemAuditionSpeaker.isSpeaking) ? "停止试听" : "试听当前声音")
                }
            }

            if let auditionError {
                Text(auditionError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: Section 5: 额外与播放设置

    private var extraAndPlaybackSection: some View {
        Section {
            Button {
                showAmbientSheet = true
            } label: {
                HStack {
                    Text("氛围白噪音")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text(AmbientNoisePlayer.shared.kind.title)
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            NavigationLink {
                PureReadPronunciationSettingsView()
            } label: {
                HStack {
                    Text("多音字与读音纠正")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text(enabledPronunciationCount == 0 ? "未添加" : "\(enabledPronunciationCount) 条启用")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            NavigationLink {
                PureReadPlaybackSettingsView()
            } label: {
                Text("更多播放设置")
                    .foregroundStyle(ReadingTheme.ink)
            }
        }
    }

    private func runAudition() async {
        auditionError = nil
        let sample = auditionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return }

        if let engine = defaultOnlineEngine {
            isAuditioning = true
            defer { isAuditioning = false }
            let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
            do {
                try await container.audioController.audition(engine: engine, apiKey: key, sampleText: sample)
            } catch {
                auditionError = error.localizedDescription
            }
        } else {
            systemAuditionSpeaker.speak(
                sample,
                voiceID: systemVoiceID.isEmpty ? nil : systemVoiceID,
                rateMultiplier: container.audioController.speechRate
            )
        }
    }
}

// MARK: - 2. 声音选择器（在线 HTTP TTS 服务 + 本机中文 Siri / 增强版系统声音）

struct PureReadVoiceSelectionView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.systemTtsVoice") private var systemVoiceID: String = ""
    @StateObject private var speaker = PureReadSystemAuditionSpeaker()
    @State private var auditionError: String? = nil

    private var defaultOnlineEngine: PureReadTTSEngineConfig? {
        container.ttsEngines.first(where: \.isDefault)
    }

    private var chineseSystemVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                if lhs.language != rhs.language {
                    return lhs.language < rhs.language
                }
                return lhs.name < rhs.name
            }
    }

    var body: some View {
        List {
            if !container.ttsEngines.isEmpty {
                Section("在线朗读服务") {
                    ForEach(container.ttsEngines) { engine in
                        Button {
                            Task {
                                let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id) ?? ""
                                await container.saveTTSEngine(engine, apiKey: key, setAsDefault: true)
                                Toast.show("已切换到「\(engine.name)」")
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(engine.name)
                                        .font(.body)
                                        .foregroundStyle(ReadingTheme.ink)
                                    Text(engine.voiceID?.isEmpty == false ? "音色：\(engine.voiceID!)" : engine.urlTemplate)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if engine.isDefault {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(ReadingTheme.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                Button {
                    Task {
                        await clearDefaultOnlineEngine()
                        systemVoiceID = ""
                        speaker.speak("默认中文离线朗读声音测试。", voiceID: nil, rateMultiplier: container.audioController.speechRate)
                    }
                } label: {
                    HStack {
                        Text("默认中文声音")
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        if defaultOnlineEngine == nil && systemVoiceID.isEmpty {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                }
                .buttonStyle(.plain)

                ForEach(chineseSystemVoices, id: \.identifier) { voice in
                    let isSelected = defaultOnlineEngine == nil && systemVoiceID == voice.identifier
                    Button {
                        Task {
                            await clearDefaultOnlineEngine()
                            systemVoiceID = voice.identifier
                            speaker.speak("你好，我是\(voice.name)，正在为你朗读。", voiceID: voice.identifier, rateMultiplier: container.audioController.speechRate)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(voice.name)
                                        .font(.body)
                                        .foregroundStyle(ReadingTheme.ink)
                                    Text(dialectLabel(for: voice.language))
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                    if let q = qualityLabel(for: voice.quality) {
                                        Text(q)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(ReadingTheme.ink)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(ReadingTheme.accentSoft, in: Capsule())
                                    }
                                }
                                Text(voice.language)
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.tertiaryInk)
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("系统声音（离线）").textCase(nil)
            } footer: {
                Text("可在 iOS「设置 → 辅助功能 → 朗读内容 → 声音 → 中文」下载更多增强版与 Siri 离线中文声音。")
            }

            Section {
                NavigationLink("管理朗读服务") {
                    PureReadHttpTTSManagementView()
                        .environmentObject(container)
                }
            }
        }
        .navigationTitle("选择声音")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { speaker.stop() }
    }

    private func clearDefaultOnlineEngine() async {
        for var eng in container.ttsEngines where eng.isDefault {
            eng.isDefault = false
            try? await container.ttsConfigStore.saveEngine(eng, setAsDefault: false)
        }
        await container.reloadAll()
    }

    private func dialectLabel(for lang: String) -> String {
        switch lang.lowercased() {
        case "zh-cn": return "普通话"
        case "zh-tw": return "台湾"
        case "zh-hk": return "粤语"
        default: return lang
        }
    }

    private func qualityLabel(for quality: AVSpeechSynthesisVoiceQuality) -> String? {
        switch quality {
        case .premium: return "优质"
        case .enhanced: return "增强版"
        default: return nil
        }
    }
}

// MARK: - 3. 更多播放设置（人声 EQ + 段间停顿 + 后台/缓存/亮屏/混音开关）

struct PureReadPlaybackSettingsView: View {
    @AppStorage("pureread.speechByPage") private var readByPage = false
    @AppStorage("pureread.speechStreaming") private var streamWhileLoading = true
    @AppStorage("pureread.speechOfflineCache") private var cacheOnlineAudio = true
    @AppStorage("pureread.speechKeepScreenOn") private var keepScreenOn = false
    @AppStorage("pureread.speechHeadphoneParagraph") private var headphoneSwitchParagraph = false
    @AppStorage("pureread.speechSkipClutter") private var skipClutter = true
    @AppStorage("pureread.speechMixWithOthers") private var mixWithOthers = false
    @AppStorage("pureread.speechPauseOnCall") private var pauseOnCall = true

    @State private var eqPreset: SpeechVocalEQPreset = .flat
    @State private var paragraphPause: Double = SpeechPacingSettings.defaultParagraphPause

    var body: some View {
        Form {
            Section {
                Toggle("按页朗读", isOn: $readByPage).tint(ReadingTheme.toggleTint)
                Toggle("边加载边朗读", isOn: $streamWhileLoading).tint(ReadingTheme.toggleTint)
                Toggle("离线缓存朗读音频", isOn: $cacheOnlineAudio).tint(ReadingTheme.toggleTint)
                Toggle("朗读时保持亮屏", isOn: $keepScreenOn).tint(ReadingTheme.toggleTint)
                Toggle("耳机切歌键改为切换段落", isOn: $headphoneSwitchParagraph).tint(ReadingTheme.toggleTint)
            }

            Section {
                Picker("人声均衡器 (EQ)", selection: $eqPreset) {
                    ForEach(SpeechVocalEQPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .onChange(of: eqPreset) { newPreset in
                    UserDefaults.standard.set(newPreset.rawValue, forKey: SpeechVocalEQPreset.defaultsKey)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("段间停顿")
                        Spacer()
                        Text(String(format: "%.2f 秒", paragraphPause))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Slider(value: $paragraphPause, in: 0.0...1.2, step: 0.05)
                        .tint(ReadingTheme.accent)
                        .onChange(of: paragraphPause) { newVal in
                            UserDefaults.standard.set(newVal, forKey: SpeechPacingSettings.paragraphPauseKey)
                        }
                }
            } header: {
                Text("音质与节奏").textCase(nil)
            } footer: {
                Text("\(eqPreset.subtitle)。段间停顿用于控制自然段之间的呼吸间隔。")
            }

            Section {
                Toggle("朗读时跳过杂项", isOn: $skipClutter).tint(ReadingTheme.toggleTint)
            } footer: {
                Text("自动跳过纯分割线、网址与作者求票感言。")
            }

            Section {
                Toggle("与其他音频同时播放", isOn: $mixWithOthers).tint(ReadingTheme.toggleTint)
                if mixWithOthers {
                    Toggle("来电时暂停", isOn: $pauseOnCall).tint(ReadingTheme.toggleTint)
                }
            }
        }
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let rawEQ = UserDefaults.standard.integer(forKey: SpeechVocalEQPreset.defaultsKey)
            eqPreset = SpeechVocalEQPreset(rawValue: rawEQ) ?? .flat
            paragraphPause = SpeechPacingSettings.paragraphPauseSeconds()
        }
    }
}

// MARK: - 4. 多音字与读音纠正子页

struct PureReadPronunciationSettingsView: View {
    @State private var rules: [PureReadPronunciationRule] = []
    @State private var editingRule: PureReadPronunciationRule? = nil
    @State private var showAddSheet = false

    var body: some View {
        List {
            if rules.isEmpty {
                VStack(spacing: 8) {
                    Text("尚未添加读音纠正规则")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    Text("可为小说中常见多音字或生僻地名指定正确读音（例如：重瞳 → 崇瞳）。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ForEach($rules) { $rule in
                    HStack {
                        Button {
                            editingRule = rule
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("\(rule.original) → \(rule.replacement.isEmpty ? "（跳过）" : rule.replacement)")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                    if rule.isRegex {
                                        Text("正则")
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(ReadingTheme.accentSoft, in: Capsule())
                                    }
                                }
                                if !rule.bookScope.isEmpty {
                                    Text("仅限书名含「\(rule.bookScope)」")
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Toggle("", isOn: $rule.isEnabled)
                            .labelsHidden()
                            .tint(ReadingTheme.toggleTint)
                            .onChange(of: rule.isEnabled) { _ in PureReadPronunciationStore.save(rules) }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            rules.removeAll { $0.id == rule.id }
                            PureReadPronunciationStore.save(rules)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("多音字与读音纠正")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .onAppear {
            rules = PureReadPronunciationStore.load()
        }
        .sheet(isPresented: $showAddSheet) {
            PureReadPronunciationEditorSheet(existing: nil) { newRule in
                rules.append(newRule)
                PureReadPronunciationStore.save(rules)
            }
        }
        .sheet(item: $editingRule) { target in
            PureReadPronunciationEditorSheet(existing: target) { updated in
                if let idx = rules.firstIndex(where: { $0.id == updated.id }) {
                    rules[idx] = updated
                    PureReadPronunciationStore.save(rules)
                }
            }
        }
    }
}

private struct PureReadPronunciationEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: PureReadPronunciationRule?
    let onSave: (PureReadPronunciationRule) -> Void

    @State private var original = ""
    @State private var replacement = ""
    @State private var isRegex = false
    @State private var bookScope = ""
    @State private var isEnabled = true

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("匹配与替换") {
                    TextField("原词（如：重瞳）", text: $original)
                    TextField("替换为（如：崇瞳，留空则跳过）", text: $replacement)
                    Toggle("使用正则表达式", isOn: $isRegex).tint(ReadingTheme.toggleTint)
                }
                Section("生效范围") {
                    TextField("书名范围（留空表示全局生效）", text: $bookScope)
                    Toggle("启用该规则", isOn: $isEnabled).tint(ReadingTheme.toggleTint)
                }
            }
            .navigationTitle(existing == nil ? "新增纠音规则" : "编辑纠音规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let rule = PureReadPronunciationRule(
                            id: existing?.id ?? UUID(),
                            original: original.trimmingCharacters(in: .whitespacesAndNewlines),
                            replacement: replacement.trimmingCharacters(in: .whitespacesAndNewlines),
                            isRegex: isRegex,
                            bookScope: bookScope.trimmingCharacters(in: .whitespacesAndNewlines),
                            isEnabled: isEnabled
                        )
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let existing {
                    original = existing.original
                    replacement = existing.replacement
                    isRegex = existing.isRegex
                    bookScope = existing.bookScope
                    isEnabled = existing.isEnabled
                }
            }
        }
    }
}

// MARK: - 5. 管理在线朗读服务（搜索 + 试听 + 新增/更新/已有导入预览 + 自建表单）

struct PureReadHttpTTSManagementView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var searchText = ""
    @State private var showEditor = false
    @State private var editingEngine: PureReadTTSEngineConfig? = nil
    @State private var showImportSheet = false
    @State private var showFileImportPicker = false
    @State private var importedRawPayload = ""
    @State private var auditioningID: Int64? = nil

    private var filteredEngines: [PureReadTTSEngineConfig] {
        let sorted = container.ttsEngines.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name < rhs.name
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.urlTemplate.localizedCaseInsensitiveContains(q)
                || ($0.voiceID?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        List {
            Section {
                if filteredEngines.isEmpty {
                    Text("尚未添加在线朗读服务，点击右上角「+」可连接自建语音服务或导入配置。")
                        .font(.footnote)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .padding(.vertical, 6)
                } else {
                    ForEach(filteredEngines) { engine in
                        HStack(spacing: 12) {
                            Button {
                                editingEngine = engine
                                showEditor = true
                            } label: {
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
                                    Text(URL(string: engine.urlTemplate)?.host ?? engine.urlTemplate)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                    if let voice = engine.voiceID, !voice.isEmpty {
                                        Text("音色：\(voice)")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.tertiaryInk)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await quickAudition(engine) }
                            } label: {
                                if auditioningID == engine.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "play.circle")
                                        .font(.title3)
                                        .foregroundStyle(ReadingTheme.ink)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .contextMenu {
                            Button {
                                editingEngine = engine
                                showEditor = true
                            } label: {
                                Label("配置声音与服务", systemImage: "slider.horizontal.3")
                            }
                            if !engine.isDefault {
                                Button {
                                    Task {
                                        let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id) ?? ""
                                        await container.saveTTSEngine(engine, apiKey: key, setAsDefault: true)
                                        Toast.show("已设为默认朗读声音")
                                    }
                                } label: {
                                    Label("设为默认朗读声音", systemImage: "checkmark.circle")
                                }
                            }
                            Button(role: .destructive) {
                                Task { await container.deleteTTSEngine(engine) }
                            } label: {
                                Label("删除", systemImage: "trash")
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
            } footer: {
                Text("\(container.ttsEngines.count) 个声音配置")
            }
        }
        .searchable(text: $searchText, prompt: "搜索声音或服务")
        .navigationTitle("朗读服务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        editingEngine = nil
                        showEditor = true
                    } label: {
                        Label("自定义朗读服务（推荐）", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        importedRawPayload = ""
                        showImportSheet = true
                    } label: {
                        Label("链接或 JSON 导入", systemImage: "link")
                    }
                    Button {
                        showFileImportPicker = true
                    } label: {
                        Label("从文件导入", systemImage: "folder")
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
        .sheet(isPresented: $showImportSheet) {
            PureReadTTSImportPreviewSheet(initialText: importedRawPayload)
                .environmentObject(container)
        }
        .sheet(isPresented: $showFileImportPicker) {
            PureReadDocumentPicker(
                contentTypes: PureReadDocumentPicker.allImportableTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                if let data = try? PureReadLocalBookStore.readCoordinatedData(from: url) {
                    importedRawPayload = String(decoding: data, as: UTF8.self)
                    showImportSheet = true
                }
            }
        }
    }

    private func quickAudition(_ engine: PureReadTTSEngineConfig) async {
        auditioningID = engine.id
        defer { auditioningID = nil }
        let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
        do {
            try await container.audioController.audition(engine: engine, apiKey: key, sampleText: "微风拂过青石巷口，远山暮色正缓缓降临。")
        } catch {
            Toast.show("试听失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}

// MARK: - 6. 语音导入预览页（支持链接 / 深链 / JSON + 新增 / 更新 / 已有 多选）

struct PureReadTTSImportPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let initialText: String

    @State private var rawInput: String = ""
    @State private var parsedItems: [PureReadTTSEngineConfig] = []
    @State private var selectedIDs: Set<Int64> = []
    @State private var setSingleAsDefault = true
    @State private var isLoading = false
    @State private var errorMessage: String? = nil

    var body: some View {
        ReadingNavigationStack {
            Form {
                if parsedItems.isEmpty {
                    Section {
                        Button("从剪贴板粘贴") {
                            if let clip = UIPasteboard.general.string { rawInput = clip }
                        }
                        TextEditor(text: $rawInput)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 140)
                        Button {
                            Task { await parseInput() }
                        } label: {
                            HStack {
                                if isLoading { ProgressView().controlSize(.small) }
                                Text(isLoading ? "正在解析…" : "读取并预览")
                            }
                        }
                        .disabled(isLoading || rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let errorMessage {
                            Text(errorMessage).font(.caption).foregroundStyle(.red)
                        }
                    } header: {
                        Text("引擎链接或 JSON").textCase(nil)
                    }
                } else {
                    Section("选择引擎（\(selectedIDs.count)/\(parsedItems.count)）") {
                        ForEach(parsedItems) { item in
                            let exists = container.ttsEngines.contains(where: { $0.id == item.id })
                            Toggle(isOn: Binding(
                                get: { selectedIDs.contains(item.id) },
                                set: { on in
                                    if on { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.subheadline.weight(.medium))
                                    Text(exists ? "已有 · 选择后覆盖" : "新增")
                                        .font(.caption2)
                                        .foregroundStyle(exists ? ReadingTheme.secondaryInk : Color.green)
                                }
                            }
                            .tint(ReadingTheme.toggleTint)
                        }
                    }

                    if selectedIDs.count == 1 {
                        Section {
                            Toggle("设为默认朗读声音", isOn: $setSingleAsDefault)
                                .tint(ReadingTheme.toggleTint)
                        }
                    }

                    Section {
                        Button("重新输入") {
                            parsedItems = []
                            selectedIDs = []
                        }
                    }
                }
            }
            .navigationTitle("导入朗读引擎")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !parsedItems.isEmpty {
                        Button("导入") {
                            Task { await commitImport() }
                        }
                        .disabled(selectedIDs.isEmpty)
                    }
                }
            }
            .onAppear {
                if !initialText.isEmpty {
                    rawInput = initialText
                    Task { await parseInput() }
                }
            }
        }
    }

    private func parseInput() async {
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }

        var sourceText = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: sourceText),
           let srcParam = components.queryItems?.first(where: { $0.name == "src" })?.value {
            sourceText = srcParam
        }

        if sourceText.hasPrefix("http://") || sourceText.hasPrefix("https://"), let url = URL(string: sourceText) {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                sourceText = String(decoding: data, as: UTF8.self)
            } catch {
                errorMessage = "拉取链接失败：\(error.localizedDescription)"
                return
            }
        }

        guard let data = sourceText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            errorMessage = "无法解析 JSON 配置"
            return
        }

        let rawList: [[String: Any]]
        if let arr = obj as? [[String: Any]] { rawList = arr }
        else if let one = obj as? [String: Any] { rawList = [one] }
        else {
            errorMessage = "JSON 根对象应为数组或对象"
            return
        }

        let decoded: [PureReadTTSEngineConfig] = rawList.enumerated().compactMap { idx, item in
            guard let name = item["name"] as? String, !name.isEmpty,
                  let rawURL = (item["url"] as? String) ?? (item["urlTemplate"] as? String), !rawURL.isEmpty else {
                return nil
            }
            let id = (item["id"] as? Int64) ?? Int64(Date().timeIntervalSince1970 * 1000) + Int64(idx)
            let url = PureReadHttpTTSService.normalizeEndpoint(rawURL)
            let header = (item["header"] as? String) ?? (item["headerJSON"] as? String)
            let ct = item["contentType"] as? String
            return PureReadTTSEngineConfig(id: id, name: name, urlTemplate: url, headerJSON: header, contentType: ct)
        }

        if decoded.isEmpty {
            errorMessage = "未发现有效的朗读引擎配置"
            return
        }
        parsedItems = decoded
        let existingIDs = Set(container.ttsEngines.map(\.id))
        selectedIDs = Set(decoded.filter { !existingIDs.contains($0.id) }.map(\.id))
        if selectedIDs.isEmpty {
            selectedIDs = Set(decoded.map(\.id))
        }
    }

    private func commitImport() async {
        let chosen = parsedItems.filter { selectedIDs.contains($0.id) }
        for (idx, item) in chosen.enumerated() {
            let makeDefault = (chosen.count == 1 && setSingleAsDefault) || (container.ttsEngines.isEmpty && idx == 0)
            await container.saveTTSEngine(item, apiKey: "", setAsDefault: makeDefault)
        }
        Toast.show("已导入 \(chosen.count) 个朗读引擎")
        dismiss()
    }
}

// MARK: - 7. 系统离线语音试听辅助器

@MainActor
private final class PureReadSystemAuditionSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isSpeaking = false
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(_ text: String, voiceID: String?, rateMultiplier: Double) {
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        if let voiceID, let voice = AVSpeechSynthesisVoice(identifier: voiceID) {
            u.voice = voice
        } else {
            u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        }
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(rateMultiplier)))
        isSpeaking = true
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.isSpeaking = false }
    }
}

// MARK: - 8. 自建 / 在线 TTS 服务表单编辑器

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
    @State private var auditionText: String = "微风拂过青石巷口，远山暮色正缓缓降临。"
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
                Section("服务") {
                    TextField("名称（如：自建语音）", text: $name)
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
                    SecureField(hasSavedKey ? "密钥（已保存，留空保持不变）" : "密钥（无需鉴权可留空）", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        Task { await connectAndLoadVoices() }
                    } label: {
                        HStack {
                            if isConnecting { ProgressView().controlSize(.small) }
                            Text(isConnecting ? "正在连接并获取声音…" : "获取声音列表")
                        }
                    }
                    .disabled(isConnecting || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let connectError {
                        Text(connectError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("声音") {
                    if !voices.isEmpty {
                        Picker("声音", selection: $selectedVoiceID) {
                            ForEach(voices) { voice in
                                Text(voice.displayName).tag(voice.id)
                            }
                            Text("其他音色…").tag(Self.customVoiceSentinel)
                        }
                    }
                    if voices.isEmpty || selectedVoiceID == Self.customVoiceSentinel {
                        TextField("服务提供的音色 ID（如 zh-CN-YunxiNeural）", text: $customVoiceID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("试听") {
                    TextField("试听文本", text: $auditionText)
                    Button {
                        Task { await audition() }
                    } label: {
                        HStack {
                            if isAuditioning { ProgressView().controlSize(.small) }
                            Text(isAuditioning ? "正在获取并解码音频…" : "试听当前声音")
                        }
                    }
                    .disabled(isAuditioning || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let auditionStatus {
                        Text(auditionStatus)
                            .font(.caption)
                            .foregroundStyle(auditionSucceeded ? ReadingTheme.ink : Color.red)
                    }
                }

                Section("默认") {
                    Toggle("设为默认朗读声音", isOn: $setAsDefault)
                        .tint(ReadingTheme.toggleTint)
                }

                Section {
                    DisclosureGroup("高级规则（自定义请求头 / 模板）", isExpanded: $showAdvanced) {
                        TextEditor(text: $headerJSON)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 80)
                    }
                }
            }
            .navigationTitle(existing == nil ? "连接自定义朗读服务" : "声音与连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task {
                if let existing {
                    name = existing.name
                    endpoint = existing.urlTemplate
                    originalEndpoint = existing.urlTemplate
                    customVoiceID = existing.voiceID ?? ""
                    selectedVoiceID = existing.voiceID ?? ""
                    headerJSON = existing.headerJSON ?? ""
                    setAsDefault = existing.isDefault
                    let storedKey = await container.ttsConfigStore.loadAPIKey(forEngineId: existing.id)
                    hasSavedKey = !(storedKey ?? "").isEmpty
                }
            }
        }
    }

    private var effectiveVoiceID: String {
        if !voices.isEmpty && selectedVoiceID != Self.customVoiceSentinel && !selectedVoiceID.isEmpty {
            return selectedVoiceID
        }
        return customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolvedAPIKey() async -> String? {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        if let existing {
            return await container.ttsConfigStore.loadAPIKey(forEngineId: existing.id)
        }
        return nil
    }

    private func buildCandidateConfig() -> PureReadTTSEngineConfig {
        let normalized = PureReadHttpTTSService.normalizeEndpoint(endpoint)
        let finalTemplate: String
        if let existing, !originalEndpoint.isEmpty {
            finalTemplate = PureReadHttpTTSService.replacingEndpointLiteral(
                in: existing.urlTemplate,
                oldEndpoint: originalEndpoint,
                newEndpoint: normalized
            )
        } else {
            finalTemplate = normalized
        }
        let voice = effectiveVoiceID
        return PureReadTTSEngineConfig(
            id: existing?.id ?? Int64(Date().timeIntervalSince1970 * 1000),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自建语音" : name,
            urlTemplate: finalTemplate,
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
        let key = await resolvedAPIKey()
        do {
            let list = try await ttsService.fetchVoices(endpoint: endpoint, apiKey: key)
            voices = list
            if list.contains(where: { $0.id == customVoiceID }) {
                selectedVoiceID = customVoiceID
            } else if !customVoiceID.isEmpty {
                selectedVoiceID = Self.customVoiceSentinel
            } else if let first = list.first {
                selectedVoiceID = first.id
                customVoiceID = first.id
            }
            Toast.show("已连接 · 获取到 \(list.count) 个中文声音")
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func audition() async {
        isAuditioning = true
        auditionStatus = nil
        auditionSucceeded = false
        defer { isAuditioning = false }

        let key = await resolvedAPIKey()
        let candidate = buildCandidateConfig()
        do {
            try await container.audioController.audition(
                engine: candidate,
                apiKey: key,
                sampleText: auditionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "这是一段朗读试听。" : auditionText
            )
            auditionSucceeded = true
            auditionStatus = "连接成功，正在播放试听音频"
        } catch {
            auditionSucceeded = false
            auditionStatus = error.localizedDescription
        }
    }

    private func save() async {
        let candidate = buildCandidateConfig()
        let keyToSave = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        await container.saveTTSEngine(candidate, apiKey: keyToSave, setAsDefault: setAsDefault)
        Toast.show("语音服务已保存")
        dismiss()
    }
}
