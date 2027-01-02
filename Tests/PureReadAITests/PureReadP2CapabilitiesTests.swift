import Foundation
import PureReadFoundation
import PureReadStorage
import PureReadSync
import PureReadTTS
import XCTest
@testable import PureReadAI

/// 覆盖 P2 新能力（分角色朗读、水章前瞻、找位置、设定表、旧配置与旧笔记兼容解码）的核心单测。
final class PureReadP2CapabilitiesTests: XCTestCase {

    // MARK: - A. 分角色多音色朗读

    func testRoleVoiceFallbackForUncertainSpeakerBriefAndEngineIsolation() {
        let engineAKey = PureReadRoleVoiceStorage.engineKey(forOnlineEngineID: 101)
        let engineBKey = PureReadRoleVoiceStorage.engineKey(forOnlineEngineID: 202)
        let voiceSets: [String: PureReadRoleVoiceSet] = [
            engineAKey: PureReadRoleVoiceSet(
                narratorVoiceID: "narrator-a",
                maleVoiceID: "male-a",
                femaleVoiceID: "female-a"
            )
        ]

        let insight = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第一章",
            summary: "",
            dialogues: [
                PureReadDialogueSpeaker(quote: "今日务必拿下此城", speaker: "林川", gender: .male, confidence: 0.92, emotion: "紧张"),
                PureReadDialogueSpeaker(quote: "此事尚需从长计议", speaker: "苏婉", gender: .female, confidence: 0.55, emotion: ""),
                PureReadDialogueSpeaker(quote: "谁在外面说话", speaker: "黑衣人", gender: nil, confidence: 0.95, emotion: "")
            ],
            sourceFingerprint: "fp"
        )
        let characterGenders: [String: PureReadCharacterGender] = ["沈清": .female]

        // 明确说话人 + 性别 + 达阈值 -> 使用男角音色
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true, isDialogue: true, isBrief: false,
                displayText: "今日务必拿下此城！", inferredSpeaker: nil,
                insight: insight, characterGenders: characterGenders,
                engineKey: engineAKey, engineDefaultVoiceID: "default-a", voiceSets: voiceSets
            ),
            "male-a"
        )

        // 置信度低于阈值 -> 回落旁白
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true, isDialogue: true, isBrief: false,
                displayText: "此事尚需从长计议。", inferredSpeaker: nil,
                insight: insight, characterGenders: characterGenders,
                engineKey: engineAKey, engineDefaultVoiceID: "default-a", voiceSets: voiceSets
            ),
            "narrator-a"
        )

        // 无明确性别依据 -> 回落旁白
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true, isDialogue: true, isBrief: false,
                displayText: "谁在外面说话？", inferredSpeaker: "黑衣人",
                insight: insight, characterGenders: characterGenders,
                engineKey: engineAKey, engineDefaultVoiceID: "default-a", voiceSets: voiceSets
            ),
            "narrator-a"
        )

        // 简述统一用旁白音色
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true, isDialogue: true, isBrief: true,
                displayText: "今日务必拿下此城！", inferredSpeaker: "林川",
                insight: insight, characterGenders: characterGenders,
                engineKey: engineAKey, engineDefaultVoiceID: "default-a", voiceSets: voiceSets
            ),
            "narrator-a"
        )

        // 切换引擎 B：不得将引擎 A 的音色 ID 发给引擎 B
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true, isDialogue: true, isBrief: false,
                displayText: "今日务必拿下此城！", inferredSpeaker: "林川",
                insight: insight, characterGenders: characterGenders,
                engineKey: engineBKey, engineDefaultVoiceID: "default-b", voiceSets: voiceSets
            ),
            "default-b"
        )
    }

    func testRoleVoiceDisabledKeepsOnlineUnsplitAndPromptUnchanged() {
        let paragraph = "林姑娘笑道：“今日天气不错，我们出去走走吧。”"
        // 关闭分角色时，在线引擎（splitDialogue = false）整段不切
        let unsplit = PureReadSpeechChunker.chunk(text: paragraph, maxChars: 160, splitDialogue: false)
        XCTAssertEqual(unsplit.count, 1)
        XCTAssertFalse(unsplit[0].isDialogue)

        // 开启分角色时，按旁白/对白分段
        let split = PureReadSpeechChunker.chunk(text: paragraph, maxChars: 160, splitDialogue: true)
        XCTAssertEqual(split.count, 2)
        XCTAssertFalse(split[0].isDialogue)
        XCTAssertTrue(split[1].isDialogue)

        // 开关关闭时提示词维持最多 3 条且不含 gender；开启后要求覆盖全章对白说话人并标 gender
        let offPrompt = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "第一章", chapterText: paragraph, pronunciations: [], mode: .full, includeRoleDialogues: false
        )
        let onPrompt = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "第一章", chapterText: paragraph, pronunciations: [], mode: .full, includeRoleDialogues: true
        )
        XCTAssertTrue(offPrompt.system.contains("最多 3 条"))
        XCTAssertFalse(offPrompt.system.contains("gender"))
        XCTAssertTrue(onPrompt.system.contains("不限 3 条"))
        XCTAssertTrue(onPrompt.system.contains("gender"))

        // 问题 3：分角色开启后平静条目排在前面，不得遮蔽同一句强情绪对白的韵律结果
        let emotionalSentence = "住手，别碰他！"
        let emotionEntry = PureReadDialogueSpeaker(quote: "住手，别碰他", speaker: "林川", gender: .male, confidence: 0.92, emotion: "愤怒")
        var offInsight = PureReadChapterInsight(
            chapterIndex: 0, chapterTitle: "第一章", summary: "",
            dialogues: [emotionEntry], sourceFingerprint: "fp"
        )
        offInsight.roleDialoguesAnalyzed = nil
        var onInsight = PureReadChapterInsight(
            chapterIndex: 0, chapterTitle: "第一章", summary: "",
            dialogues: [
                PureReadDialogueSpeaker(quote: "住手", speaker: "路人", gender: .male, confidence: 0.95, emotion: "平静"),
                emotionEntry
            ],
            sourceFingerprint: "fp"
        )
        onInsight.roleDialoguesAnalyzed = true
        let offPlan = PureReadSpeechPlanner.plan(spoken: emotionalSentence, display: emotionalSentence, isParagraphEnd: true, insight: offInsight)
        let onPlan = PureReadSpeechPlanner.plan(spoken: emotionalSentence, display: emotionalSentence, isParagraphEnd: true, insight: onInsight)
        XCTAssertEqual(onPlan?.rateDelta, offPlan?.rateDelta)
        XCTAssertEqual(onPlan?.pitchDelta, offPlan?.pitchDelta)
        XCTAssertEqual(onPlan?.rateDelta, 8)
    }

    func testLongSplitDialogueKeepsSameRoleAcrossContinuationChunks() {
        let longSpeech = "“这一战关乎全城百姓的安危，我们绝不能在城门外轻言退缩。请你立刻传令东门守军加固鹿角，同时通知后营把所有火油和箭矢运上城墙。只要天亮前援军能赶到南岸渡口，敌军粮道一断便只能仓皇撤退，切记不可泄气。”"
        let chunks = PureReadSpeechChunker.chunk(text: longSpeech, maxChars: 60, splitDialogue: true)
        XCTAssertGreaterThanOrEqual(chunks.count, 3)
        XCTAssertFalse(chunks[0].isContinuation)
        XCTAssertTrue(chunks.dropFirst().allSatisfy(\.isContinuation))
        XCTAssertTrue(chunks.allSatisfy(\.isDialogue))

        let insight = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第一章",
            summary: "",
            dialogues: [
                PureReadDialogueSpeaker(quote: "这一战关乎全城百姓", speaker: "沈清", gender: .female, confidence: 0.94, emotion: "")
            ],
            sourceFingerprint: "fp"
        )
        let inputs = chunks.map {
            PureReadRoleVoiceResolver.SegmentInput(
                isDialogue: $0.isDialogue,
                isContinuation: $0.isContinuation,
                displayText: $0.text,
                inferredSpeaker: $0.inferredSpeaker
            )
        }
        let roles = PureReadRoleVoiceResolver.resolveRoles(for: inputs, insight: insight)
        XCTAssertEqual(roles, Array(repeating: PureReadSpeechRole.female, count: chunks.count))

        // 校验单段入口携带 dialogueOpeningText 时，续片同样解析到女角音色
        let engineKey = PureReadRoleVoiceStorage.engineKey(forOnlineEngineID: 1)
        let voiceSets = [engineKey: PureReadRoleVoiceSet(narratorVoiceID: "n", maleVoiceID: "m", femaleVoiceID: "f")]
        for chunk in chunks.dropFirst() {
            let voice = PureReadRoleVoiceResolver.resolveVoiceID(
                enableRoleVoices: true,
                isDialogue: chunk.isDialogue,
                isBrief: false,
                displayText: chunk.text,
                dialogueOpeningText: chunks[0].text,
                inferredSpeaker: chunk.inferredSpeaker,
                insight: insight,
                engineKey: engineKey,
                engineDefaultVoiceID: "n",
                voiceSets: voiceSets
            )
            XCTAssertEqual(voice, "f")
        }
    }

    func testRoleVoicePrefixOnlyLongestQuoteAndConflictFallback() {
        let insight = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第一章",
            summary: "",
            dialogues: [
                PureReadDialogueSpeaker(quote: "好的", speaker: "苏婉", gender: .female, confidence: 0.9, emotion: ""),
                PureReadDialogueSpeaker(quote: "好的，我马上过去", speaker: "林川", gender: .male, confidence: 0.95, emotion: "")
            ],
            sourceFingerprint: "fp"
        )

        // 1. 只认对白开头：句中出现“好的”不得误配给苏婉
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveRole(
                isDialogue: true, isBrief: false,
                displayText: "你觉得这样真的是好的选择吗？", inferredSpeaker: nil, insight: insight
            ),
            .narrator
        )

        // 2. 多条开头匹配时优先取更长的 quote
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveRole(
                isDialogue: true, isBrief: false,
                displayText: "好的，我马上过去！", inferredSpeaker: nil, insight: insight
            ),
            .male
        )

        // 3. 同一最长 quote 存在性别冲突时回落旁白
        let conflictInsight = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第一章",
            summary: "",
            dialogues: [
                PureReadDialogueSpeaker(quote: "好的", speaker: "苏婉", gender: .female, confidence: 0.9, emotion: ""),
                PureReadDialogueSpeaker(quote: "好的", speaker: "林川", gender: .male, confidence: 0.9, emotion: "")
            ],
            sourceFingerprint: "fp"
        )
        XCTAssertEqual(
            PureReadRoleVoiceResolver.resolveRole(
                isDialogue: true, isBrief: false,
                displayText: "好的。", inferredSpeaker: nil, insight: conflictInsight
            ),
            .narrator
        )
    }

    // MARK: - B. 水章识别与前瞻隔离

    func testConsecutiveLowDensityRunTruncatesAtUnevaluatedOrNonLowAndHandlesBoundary() {
        let densities: [Int: PureReadChapterDensity] = [
            1: .low,
            // chapter 2 未评估 (nil) -> 必须在此截断
            3: .low
        ]
        let run1 = PureReadChapterDensityEvaluator.consecutiveLowRun(after: 0, totalChapters: 10) { densities[$0] }
        XCTAssertEqual(run1?.count, 1)
        XCTAssertEqual(run1?.targetChapter, 2)
        XCTAssertEqual(run1?.hasTargetChapter, true)

        // 连续 2 章 low 后接 normal -> 截断为 2 章，跳至第 3 章（索引 3）
        let run2 = PureReadChapterDensityEvaluator.consecutiveLowRun(after: 0, totalChapters: 10) { idx in
            [1: .low, 2: .low, 3: .normal][idx]
        }
        XCTAssertEqual(run2?.count, 2)
        XCTAssertEqual(run2?.targetChapter, 3)
        XCTAssertEqual(run2?.hasTargetChapter, true)

        // 尾章边界：目标章不存在时 hasTargetChapter == false
        let boundaryRun = PureReadChapterDensityEvaluator.consecutiveLowRun(after: 2, totalChapters: 4) { idx in
            [3: .low][idx]
        }
        XCTAssertEqual(boundaryRun?.count, 1)
        XCTAssertEqual(boundaryRun?.targetChapter, 4)
        XCTAssertEqual(boundaryRun?.hasTargetChapter, false)
    }

    func testLookaheadDensityIsIsolatedFromInsightsRecapAndAskContext() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadDensityIso-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let store = PureReadInsightStore(rootURL: dir)
        let bookKey = "book://density-iso"
        let assessment = PureReadDensityAssessment(
            chapterIndex: 1,
            density: .low,
            sourceFingerprint: PureReadTextFingerprint.of("第二章水文正文")
        )
        await store.saveDensityAssessment(assessment, bookKey: bookKey)

        // 前瞻密度可读取，但绝不进入章节笔记（insight / insights）
        let stored = await store.densityAssessment(bookKey: bookKey, chapterIndex: 1)
        XCTAssertEqual(stored?.density, .low)
        let ch1Note = await store.insight(bookKey: bookKey, chapterIndex: 1)
        XCTAssertNil(ch1Note)
        let allNotes = await store.insights(bookKey: bookKey, upToChapter: 5)
        XCTAssertTrue(allNotes.isEmpty)

        // 问答上下文构建不应包含任何未读章节的前瞻内容
        let source = PureReadChapterSource(
            bookTitle: "测试书",
            chapterTitles: ["第一章", "第二章"]
        ) { idx in
            idx == 0 ? "第一章主角出发。" : "第二章隐藏剧透内容。"
        }
        let askPrompt = await PureReadAskPlanner.build(
            question: "刚才发生了什么",
            source: source,
            anchor: PureReadReadingAnchor(chapterIndex: 0, charOffset: 8),
            genre: .fantasy,
            insights: allNotes,
            currentChapterText: "第一章主角出发。"
        )
        XCTAssertFalse(askPrompt.user.contains("隐藏剧透"))
    }

    // MARK: - C. 书内找位置与设定表

    func testPassageLocatorDropsAfterAnchorAndFabricatedCandidates() async {
        let ch0 = "第一章清晨，陆沉在铁匠铺角落第一次拿到了那把生锈的青铜长剑。"
        let ch1 = "第二章前半段他带着长剑来到渡口。第二章后半段藏着未读的秘密宝剑。"
        let ch2 = "第三章完全未读，这里也有一把神剑。"
        let source = PureReadChapterSource(
            bookTitle: "剑行录",
            chapterTitles: ["第一章", "第二章", "第三章"]
        ) { idx in
            [ch0, ch1, ch2][idx]
        }
        // 锚点停在第二章第 16 字（“第二章前半段他带着长剑来到渡口。”末尾）
        let anchor = PureReadReadingAnchor(chapterIndex: 1, charOffset: 16)
        let raw: [PureReadPassageLocator.RawCandidate] = [
            .init(chapterIndex: 0, quote: "陆沉在铁匠铺角落第一次拿到了那把生锈的青铜长剑", reason: "初得长剑"),
            .init(chapterIndex: 1, quote: "带着长剑来到渡口", reason: "本章锚点之前"),
            .init(chapterIndex: 1, quote: "藏着未读的秘密宝剑", reason: "同章锚点之后——必须丢弃"),
            .init(chapterIndex: 2, quote: "这里也有一把神剑", reason: "后续未读章——必须丢弃"),
            .init(chapterIndex: 0, quote: "陆沉从天而降拔出绝世魔刀", reason: "模型编造——必须丢弃")
        ]

        let verified = await PureReadPassageLocator.verifyCandidates(
            raw, source: source, anchor: anchor, currentChapterText: ch1
        )
        XCTAssertEqual(verified.count, 2)
        XCTAssertEqual(verified[0].chapterIndex, 0)
        XCTAssertEqual(verified[0].excerpt, "陆沉在铁匠铺角落第一次拿到了那把生锈的青铜长剑")
        XCTAssertEqual(verified[0].jumpText, ch0)
        XCTAssertEqual(verified[1].chapterIndex, 1)
        XCTAssertEqual(verified[1].excerpt, "带着长剑来到渡口")

        // 问题 4：跨段摘录展示可空格衔接，但 jumpText 必须是命中起点所在单段原文；重复短句按 offset 锁定对应段落
        let multiPara = "第一段在山门前低声说道：“走吧。”\n第二段夜雨中他握紧青铜长剑，低声说道：“走吧。”"
        let multiSource = PureReadChapterSource(bookTitle: "剑行录", chapterTitles: ["第一章"]) { _ in multiPara }
        let multiAnchor = PureReadReadingAnchor(chapterIndex: 0, charOffset: multiPara.count)
        let secondOffset = multiPara.distance(
            from: multiPara.startIndex,
            to: try! XCTUnwrap(multiPara.range(of: "低声说道：“走吧。”", options: .backwards)).lowerBound
        )
        let multiVerified = await PureReadPassageLocator.verifyCandidates(
            [
                .init(chapterIndex: 0, quote: "低声说道：“走吧。”\n第二段夜雨中他握紧青铜长剑", reason: "跨段"),
                .init(chapterIndex: 0, quote: "低声说道：“走吧。”", reason: "第二次出现", offset: secondOffset)
            ],
            source: multiSource,
            anchor: multiAnchor,
            currentChapterText: multiPara
        )
        XCTAssertEqual(multiVerified.count, 2)
        XCTAssertEqual(multiVerified[0].jumpText, "第一段在山门前低声说道：“走吧。”")
        XCTAssertFalse(multiVerified[0].jumpText.contains("\n"))
        XCTAssertEqual(multiVerified[1].jumpText, "第二段夜雨中他握紧青铜长剑，低声说道：“走吧。”")
    }

    func testSettingsTableToolFiltersUnreadAndAttachmentDecodesLegacyAndNew() throws {
        let source = PureReadChapterSource(
            bookTitle: "问道录",
            chapterTitles: ["第一章", "第二章", "第三章"]
        ) { _ in "正文" }
        let tools = PureReadCompanionTools(
            source: source,
            anchor: PureReadReadingAnchor(chapterIndex: 1, charOffset: 2),
            currentChapterText: "正文",
            insights: []
        )
        let call = PureReadAPIToolCall(
            id: "call_1",
            name: "render_settings_table",
            argumentsJSON: """
            {
              "title": "已知设定",
              "entries": [
                {"category": "境界", "name": "炼气期", "description": "初入修行的第一境", "chapterIndex": 0},
                {"category": "势力", "name": "青云宗", "description": "主角拜入的宗门", "chapterIndex": 1},
                {"category": "地理", "name": "未读秘境", "description": "后续章节剧透", "chapterIndex": 2}
              ]
            }
            """
        )
        guard case .settingsTable(let table) = tools.attachment(for: call) else {
            XCTFail("应成功生成 settingsTable 附件")
            return
        }
        XCTAssertEqual(table.asOfChapter, 1)
        XCTAssertEqual(table.entries.count, 2)
        XCTAssertEqual(table.entries.map(\.name), ["炼气期", "青云宗"])

        // 历史 timeline 附件 + 新 settingsTable 附件编解码兼容
        let legacyTimeline = PureReadAnswerAttachment.timeline(.init(
            title: "旧时间线",
            events: [.init(chapterIndex: 0, text: "拜师")],
            asOfChapter: 0
        ))
        let encoded = try JSONEncoder().encode([legacyTimeline, .settingsTable(table)])
        let decoded = try JSONDecoder().decode([PureReadAnswerAttachment].self, from: encoded)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0], legacyTimeline)
    }

    // MARK: - D. 旧配置、旧备份与旧章节笔记解码兼容

    func testLegacyConfigBackupAndInsightJSONDecodeWithoutLosingFields() throws {
        // 1. 旧 AI 配置（含已删除的 fastModel、featureOverrides）
        let legacyConfigJSON = """
        {
          "baseURL": "https://example.com/v1",
          "model": "gpt-5.6",
          "fastModel": "gpt-4o-mini",
          "notesModel": "deepseek-chat",
          "reasoningEffort": "medium",
          "featureOverrides": {
            "askBook": {"model": "legacy-override", "reasoningEffort": "low"}
          },
          "temperature": 0.65,
          "maxContextChars": 9000
        }
        """
        let cfg = try JSONDecoder().decode(PureReadAIProviderConfig.self, from: Data(legacyConfigJSON.utf8))
        XCTAssertEqual(cfg.baseURL, "https://example.com/v1")
        XCTAssertEqual(cfg.model, "gpt-5.6")
        XCTAssertEqual(cfg.notesModel, "deepseek-chat")
        XCTAssertEqual(cfg.reasoningEffort, "medium")
        XCTAssertEqual(cfg.temperature, 0.65, accuracy: 1e-6)
        XCTAssertEqual(cfg.maxContextChars, 9000)

        // 2. 旧备份设置（含已删除的 aiFeatureOverrides）
        let legacyBackupJSON = """
        {
          "fontSize": 19,
          "aiBaseURL": "https://example.com/v1",
          "aiModel": "gpt-5.6",
          "aiReasoningEffort": "low",
          "aiFeatureOverrides": {
            "recap": {"model": "old-model"}
          }
        }
        """
        let restored = try JSONDecoder().decode(PureReadRestoredSettings.self, from: Data(legacyBackupJSON.utf8))
        XCTAssertEqual(restored.fontSize, 19)
        XCTAssertEqual(restored.aiBaseURL, "https://example.com/v1")
        XCTAssertEqual(restored.aiModel, "gpt-5.6")
        XCTAssertEqual(restored.aiReasoningEffort, "low")

        // 3. 旧章节笔记（无 gender、无 roleDialoguesAnalyzed、无 densityEvaluated）
        let legacyInsightJSON = """
        {
          "version": 2,
          "chapterIndex": 3,
          "chapterTitle": "第四章",
          "summary": "旧版摘要",
          "events": ["进城"],
          "characters": [{"name": "林川", "actions": "进城买药"}],
          "terms": [],
          "openThreads": [],
          "noiseParagraphs": [],
          "typoFixes": [],
          "dialogues": [{"quote": "掌柜的来两斤药", "speaker": "林川", "confidence": 0.9, "emotion": "平静"}],
          "polyphones": [],
          "density": "normal",
          "sourceFingerprint": "100-abc",
          "createdAt": 1700000000
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let insight = try decoder.decode(PureReadChapterInsight.self, from: Data(legacyInsightJSON.utf8))
        XCTAssertNil(insight.characters.first?.gender)
        XCTAssertNil(insight.dialogues.first?.gender)
        XCTAssertNil(insight.roleDialoguesAnalyzed)
        XCTAssertNil(insight.densityEvaluated)
        XCTAssertNil(insight.evaluatedDensity, "旧缓存的 normal 应视为未评估")
    }
}
