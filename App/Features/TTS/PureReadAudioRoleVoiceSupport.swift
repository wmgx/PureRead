import Foundation
import PureReadAI
import PureReadModels
import PureReadTTS

/// 听书分角色多音色解析与变更联动（独立小文件，避免撑大主播放控制器）。
extension PureReadAudioPlaybackController {
    func shouldSplitDialogue(for engine: PureReadTTSEngineConfig?) -> Bool {
        enableRoleVoices || (engine == nil && enableDialoguePitch)
    }

    static func roleEngineKey(for engine: PureReadTTSEngineConfig?) -> String {
        if let engine {
            return PureReadRoleVoiceStorage.engineKey(forOnlineEngineID: engine.id)
        }
        return PureReadRoleVoiceStorage.systemEngineKey
    }

    static func defaultVoiceID(for engine: PureReadTTSEngineConfig?) -> String? {
        if let engine {
            let trimmed = engine.voiceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let saved = UserDefaults.standard.string(forKey: "pureread.systemTtsVoice")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? nil : saved
    }

    func roleVoiceSet(for engine: PureReadTTSEngineConfig?) -> PureReadRoleVoiceSet {
        roleVoicesByEngine[Self.roleEngineKey(for: engine)] ?? PureReadRoleVoiceSet()
    }

    func setRoleVoice(_ voiceID: String?, role: PureReadSpeechRole, for engine: PureReadTTSEngineConfig?) {
        let key = Self.roleEngineKey(for: engine)
        var set = roleVoicesByEngine[key] ?? PureReadRoleVoiceSet()
        let old = set
        set.setVoiceID(voiceID, for: role)
        guard set != old else { return }
        if set.isEmpty {
            roleVoicesByEngine.removeValue(forKey: key)
        } else {
            roleVoicesByEngine[key] = set
        }
        PureReadRoleVoiceStorage.saveAll(roleVoicesByEngine)
        if Self.roleEngineKey(for: activeEngine) == key {
            handleRoleVoiceSettingsChanged(enableChanged: false)
        }
    }

    /// 当前章播放、滑窗预取、下一章预取共用的唯一音色解析函数。
    func resolvedVoiceID(
        for segment: PureReadDialogueSegment,
        displayText: String,
        dialogueOpeningText: String? = nil,
        isBrief: Bool,
        insight: PureReadChapterInsight?,
        characterGenders: [String: PureReadCharacterGender],
        engine: PureReadTTSEngineConfig?
    ) -> String? {
        PureReadRoleVoiceResolver.resolveVoiceID(
            enableRoleVoices: enableRoleVoices,
            isDialogue: segment.isDialogue,
            isBrief: isBrief,
            displayText: displayText,
            dialogueOpeningText: dialogueOpeningText,
            inferredSpeaker: segment.inferredSpeaker,
            insight: insight,
            characterGenders: characterGenders,
            engineKey: Self.roleEngineKey(for: engine),
            engineDefaultVoiceID: Self.defaultVoiceID(for: engine),
            voiceSets: roleVoicesByEngine
        )
    }

    /// 按当前章段号解析音色（`engineOverride` 用于系统语音单句降级时避免混入在线引擎音色 ID）。
    func resolvedVoiceID(
        forSegmentAt index: Int,
        engineOverride: PureReadTTSEngineConfig?? = nil
    ) -> String? {
        let engine = engineOverride ?? activeEngine
        guard segments.indices.contains(index) else {
            return Self.defaultVoiceID(for: engine)
        }
        let display = originalSegmentTexts.indices.contains(index) ? originalSegmentTexts[index] : segments[index].text
        let openingText = speechEntries.indices.contains(index) ? speechEntries[index].dialogueOpeningText : nil
        let isBrief = transcriptBrief(at: index) != nil
        let marks: PureReadChapterInsight?
        if isAIOptimizationEnabled && activeBook?.isPrivate != true,
           let cached = currentInsightCacheKey.flatMap({ insightCache[$0] }),
           cached.matchesSpeechSource(activeChapterBody) {
            marks = cached
        } else {
            marks = nil
        }
        return resolvedVoiceID(
            for: segments[index],
            displayText: display,
            dialogueOpeningText: openingText,
            isBrief: isBrief,
            insight: marks,
            characterGenders: chapterCharacterGenders,
            engine: engine
        )
    }

    /// 分角色开关或音色配置变更：绝不打断正在朗读的段，仅刷新后续分段/标注并使预取音频失效。
    func handleRoleVoiceSettingsChanged(enableChanged: Bool) {
        guard hasActiveSession else { return }
        if enableChanged,
           !activeChapterBody.isEmpty,
           speechEntries.indices.contains(currentSegmentIndex) {
            rebuildUpcomingEntriesAfterCurrentParagraph()
        }
        let currentMarks = (isAIOptimizationEnabled && activeBook?.isPrivate != true)
            ? currentInsightCacheKey.flatMap { insightCache[$0] }
            : nil
        if enableChanged && enableRoleVoices && isAIOptimizationEnabled && activeBook?.isPrivate != true
            && currentMarks?.hasSpeechPlans(for: speechMode, requiresRoleDialogues: true) != true {
            loadAIPlans()
        } else {
            _ = applyAIInsight(currentMarks)
        }
        refreshSpeechAudio()
    }

    /// 保持当前自然段（含正在朗读的段）完全不动，仅按新的分段策略重建后续自然段。
    private func rebuildUpcomingEntriesAfterCurrentParagraph() {
        let currentPara = speechEntries[currentSegmentIndex].paragraphIndex
        let split = shouldSplitDialogue(for: activeEngine)
        let rebuilt = Self.buildSpeakableEntries(
            from: activeChapterBody,
            maxChars: maxSegmentChars,
            bookName: activeBook?.name ?? currentBookTitle,
            sourceUrl: activeBook?.origin,
            splitDialogue: split
        )
        var keptEnd = currentSegmentIndex
        while keptEnd + 1 < speechEntries.count && speechEntries[keptEnd + 1].paragraphIndex <= currentPara {
            keptEnd += 1
        }
        var merged = Array(speechEntries[0...keptEnd])
        var nextID = (merged.last?.segment.id ?? -1) + 1
        for entry in rebuilt where entry.paragraphIndex > currentPara {
            let reindexedSegment = PureReadDialogueSegment(
                id: nextID,
                text: entry.segment.text,
                isDialogue: entry.segment.isDialogue,
                inferredSpeaker: entry.segment.inferredSpeaker
            )
            merged.append(SpeakableSegmentEntry(
                segment: reindexedSegment,
                displayText: entry.displayText,
                chapterFraction: entry.chapterFraction,
                paragraphIndex: entry.paragraphIndex,
                breakAfter: entry.breakAfter,
                isContinuation: entry.isContinuation,
                dialogueOpeningText: entry.dialogueOpeningText
            ))
            nextID += 1
        }
        speechEntries = merged
        segments = merged.map(\.segment)
        originalSegmentTexts = merged.map(\.displayText)
        segmentChapterFractions = merged.map(\.chapterFraction)
        aiPlans = aiPlans.filter { $0.key <= keptEnd }
        resolvedSegmentVoices = resolvedSegmentVoices.filter { $0.key <= keptEnd }
    }
}
