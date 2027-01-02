import AVFoundation
import PureReadAI
import PureReadModels
import PureReadTTS
import SwiftUI

/// 听书设置页中的「分角色朗读」音色选择（按当前朗读引擎区分保存，不串引擎）。
struct PureReadRoleVoicePickerView: View {
    let role: PureReadSpeechRole
    let engine: PureReadTTSEngineConfig?

    @EnvironmentObject private var container: PureReadAppContainer
    @StateObject private var systemSpeaker = PureReadSystemAuditionSpeaker()
    @State private var onlineVoices: [PureReadTTSVoiceOption] = []
    @State private var isLoadingVoices = false
    @State private var loadError: String? = nil
    @State private var customVoiceID: String = ""
    @State private var isAuditioning = false
    @State private var auditionError: String? = nil

    private let ttsService = PureReadHttpTTSService()

    private var currentVoiceID: String? {
        container.audioController.roleVoiceSet(for: engine).voiceID(for: role)
    }

    private var fallbackLabel: String {
        switch role {
        case .narrator:
            return engine == nil ? "跟随当前系统声音" : "跟随当前引擎音色"
        case .male, .female:
            return "跟随旁白音色"
        }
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
            Section {
                Button {
                    selectVoice(nil)
                } label: {
                    HStack {
                        Text(fallbackLabel)
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        if currentVoiceID == nil {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                Text(engine.map { "仅对当前在线引擎「\($0.name)」生效，切换引擎不会混用音色。" }
                     ?? "仅对系统离线语音生效，切换在线引擎不会混用音色。")
            }

            if let engine {
                onlineVoiceSection(engine)
            } else {
                systemVoiceSection
            }

            if let auditionError {
                Section {
                    Text(auditionError)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                }
            }
        }
        .navigationTitle(role.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            customVoiceID = currentVoiceID ?? ""
            if let engine {
                await fetchOnlineVoices(for: engine)
            }
        }
        .onDisappear {
            systemSpeaker.stop()
            container.audioController.stopAudition()
        }
    }

    @ViewBuilder
    private func onlineVoiceSection(_ engine: PureReadTTSEngineConfig) -> some View {
        Section {
            if isLoadingVoices {
                HStack(spacing: PRSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("正在获取声音列表…")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            } else {
                Button {
                    Task { await fetchOnlineVoices(for: engine) }
                } label: {
                    Text(onlineVoices.isEmpty ? "获取声音列表" : "刷新声音列表")
                }
            }

            if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.statusDanger)
            }

            ForEach(onlineVoices) { voice in
                let selected = currentVoiceID == voice.id
                Button {
                    selectVoice(voice.id)
                    Task { await auditionOnline(engine: engine, voiceID: voice.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voice.displayName)
                                .font(.body)
                                .foregroundStyle(ReadingTheme.ink)
                            Text(voice.id)
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("在线声音").textCase(nil)
        }

        Section {
            HStack {
                TextField("自定义音色 ID（如 zh-CN-YunxiNeural）", text: $customVoiceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("应用") {
                    let trimmed = customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
                    selectVoice(trimmed.isEmpty ? nil : trimmed)
                }
                .disabled(customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines) == (currentVoiceID ?? ""))
            }
            if let voiceID = currentVoiceID {
                Button {
                    Task { await auditionOnline(engine: engine, voiceID: voiceID) }
                } label: {
                    HStack {
                        if isAuditioning { ProgressView().controlSize(.small) }
                        Text(isAuditioning ? "正在试听…" : "试听所选音色")
                    }
                }
                .disabled(isAuditioning)
            }
        } header: {
            Text("手动输入").textCase(nil)
        }
    }

    private var systemVoiceSection: some View {
        Section {
            ForEach(chineseSystemVoices, id: \.identifier) { voice in
                let selected = currentVoiceID == voice.identifier
                Button {
                    selectVoice(voice.identifier)
                    systemSpeaker.speak(
                        "你好，我是\(voice.name)，正在为你朗读。",
                        voiceID: voice.identifier,
                        rateMultiplier: container.audioController.speechRate
                    )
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
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("系统中文声音（离线）").textCase(nil)
        }
    }

    private func selectVoice(_ voiceID: String?) {
        customVoiceID = voiceID ?? ""
        container.audioController.setRoleVoice(voiceID, role: role, for: engine)
    }

    private func fetchOnlineVoices(for engine: PureReadTTSEngineConfig) async {
        isLoadingVoices = true
        loadError = nil
        defer { isLoadingVoices = false }
        let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
        do {
            onlineVoices = try await ttsService.fetchVoices(endpoint: engine.urlTemplate, apiKey: key)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func auditionOnline(engine: PureReadTTSEngineConfig, voiceID: String) async {
        isAuditioning = true
        auditionError = nil
        defer { isAuditioning = false }
        let key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
        do {
            try await container.audioController.audition(
                engine: engine,
                apiKey: key,
                voiceOverride: voiceID,
                sampleText: "微风拂过青石巷口，远山暮色正缓缓降临。"
            )
        } catch {
            auditionError = error.localizedDescription
        }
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
