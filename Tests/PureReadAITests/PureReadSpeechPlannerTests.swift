import XCTest
@testable import PureReadAI

final class PureReadSpeechPlannerTests: XCTestCase {
    private let insight = PureReadChapterInsight(
        chapterIndex: 0,
        chapterTitle: "第一章",
        summary: "",
        noiseParagraphs: ["本章完，求月票"],
        typoFixes: [PureReadTypoFix(wrong: "在次", right: "再次")],
        dialogues: [PureReadDialogueSpeaker(quote: "你竟敢来这里", speaker: "张三", confidence: 0.9, emotion: "愤怒")],
        polyphones: [PureReadPolyphoneFix(word: "银行", reading: "háng", replacement: "银航")],
        sourceFingerprint: "x"
    )

    /// 主路径：错字修正 + 多音字替换 + 段末停顿 + 情绪韵律。
    func testPlanAppliesFixesPauseAndProsody() throws {
        let narration = try XCTUnwrap(PureReadSpeechPlanner.plan(
            spoken: "他在次走进银行。", display: "他在次走进银行。", isParagraphEnd: true, insight: insight
        ))
        XCTAssertEqual(narration.text, "他再次走进银航。")
        XCTAssertEqual(narration.pauseAfter, 0.45, accuracy: 0.001)
        XCTAssertEqual(narration.rateDelta, 0)

        let original = "他在次走进银行迎面碰见了老陈。"
        var annotated = insight
        annotated.pauseAfterPhrases = ["他在次走进银行"]
        XCTAssertEqual(PureReadSpeechPlanner.plan(spoken: original, display: original, isParagraphEnd: true,
                                                  insight: annotated)?.text, "他再次走进银航，迎面碰见了老陈。")

        let angry = try XCTUnwrap(PureReadSpeechPlanner.plan(
            spoken: "“你竟敢来这里！”", display: "“你竟敢来这里！”", isParagraphEnd: false, insight: insight
        ))
        XCTAssertEqual(angry.rateDelta, 8)
        XCTAssertEqual(angry.pitchDelta, 4)
    }

    /// 噪声片段返回 nil（跳过不读）；无章节笔记时原样朗读。
    func testNoiseSegmentIsSkipped() {
        XCTAssertNil(PureReadSpeechPlanner.plan(
            spoken: "本章完，求月票！", display: "本章完，求月票！", isParagraphEnd: true, insight: insight
        ))
        XCTAssertNotNil(PureReadSpeechPlanner.plan(spoken: "本章完，求月票！", display: "本章完，求月票！",
                                                    isParagraphEnd: true, insight: insight, skipClutter: false))
        let plain = PureReadSpeechPlanner.plan(
            spoken: "本章完，求月票！", display: "本章完，求月票！", isParagraphEnd: false, insight: nil
        )
        XCTAssertEqual(plain?.text, "本章完，求月票！")
    }

    func testListeningLevelsKeepOriginalParagraphAnchors() throws {
        let text = "众人出门。\n求月票！\n\n“确定要走吗？”\n　“确定要走吗？”\n远山的云一片接着一片。\n他交出了钥匙。\n大门关上了。"
        let insight = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: """
            {"cuts":[{"p":4,"kind":"repeat","start":"“确定要走吗？”"},
                     {"p":5,"kind":"detail","start":"远山的云一片接着"},
                     {"p":6,"kind":"repeat","start":"模型臆造的段落"}]}
            """, chapterIndex: 0, chapterTitle: "启程", sourceText: text, speechOnly: true))
        let cuts = PureReadSpeechPlanner.cuts(in: text, insight: insight)
        func skipped(_ mode: PureReadSpeechMode) -> [Int] {
            cuts.filter { mode.skips($0.value) }.keys.sorted()
        }
        XCTAssertEqual(skipped(.full), [1])
        XCTAssertEqual(skipped(.concise), [1, 3, 4])
        XCTAssertEqual(skipped(.fast), [1, 3, 4])
        XCTAssertEqual(PureReadSpeechPlanner.cuts(in: text + "正文有变。", insight: insight), [1: .clutter])
    }

    func testBriefListeningOnlySummarizesMatchedParagraphs() throws {
        let line = "他把随身带来的旧地图一张一张铺在桌上，对照沿途留下的记号，又翻了几遍笔记，终于确认明天该走北边的小路。"
        let body = "天快黑了。\n\(line)\n\(line)\n“\(line)”\n他收好地图。"
        let prompt = PureReadChapterPreprocessor.speechPrompt(chapterTitle: "归途", chapterText: body, pronunciations: [], mode: .concise)
        XCTAssertTrue(prompt.system.contains("briefs"))
        XCTAssertFalse(PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "归途", chapterText: body, pronunciations: [], mode: .full
        ).system.contains("briefs"))
        let marks = try XCTUnwrap(PureReadChapterPreprocessor.parse(response: """
            {"briefs":[{"p":2,"start":"他把随身带来的旧","text":"他核对地图，确认明天走北边的小路。"},
                       {"p":3,"start":"他把随身带来的新","text":"段号和摘录不符。"},
                       {"p":4,"start":"“他把随身带来的","text":"他说明天走北边的小路。"}]}
            """, chapterIndex: 0, chapterTitle: "归途", sourceText: body, speechOnly: true))
        XCTAssertEqual(marks.speechBriefs, [1: "他核对地图，确认明天走北边的小路。", 3: "他说明天走北边的小路。"])
        XCTAssertTrue(marks.hasSpeechPlans(for: .concise))
        XCTAssertTrue(marks.hasSpeechPlans(for: .full))
        XCTAssertFalse(marks.hasSpeechPlans(for: .fast))
    }

    func testLooseJSONStripsThinkBlockBeforeParsing() throws {
        let raw = """
        <think>先分析 {这里不是合法JSON} 嗯</think>
        ```json
        {"cuts":[{"p":2,"kind":"repeat","start":"他点了点头"}]}
        ```
        """
        let obj = try XCTUnwrap(PureReadLooseJSON.object(in: raw))
        XCTAssertEqual(PureReadLooseJSON.objects(obj["cuts"]).count, 1)
    }

    func testParseAcceptsBracketedParagraphAndFuzzyStart() throws {
        let body = "开篇第一段。\n“他推开门”走进屋里。\n远山如黛，晚风轻拂过青石小巷。\n尾声最后一段。"
        let response = """
        {"cuts":[
          {"p":"[2]","kind":"repeat","start":"\\"他推开门\\"..."},
          {"p":3,"kind":"detail","start":"[3] 远山如黛…"}
        ]}
        """
        let marks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "测试", sourceText: body, speechOnly: true
        ))
        XCTAssertEqual(marks.speechCuts, [1: .padding, 2: .padding])
    }

    func testRelaxedBriefBounds() throws {
        // 32 字叙述段（>= 30 字）
        let line32 = "他在院中来回踱步思考了许久，终于下定决心连夜动身前往京城去探查。"
        XCTAssertEqual(line32.count, 32)
        // 21 字简述（约 65.6% <= 70%）：应保留；26 字简述（约 81.3% > 70%）：应拒绝。
        let brief21 = "他在思索良久后终于决定连夜前往京城去探查。"
        XCTAssertEqual(brief21.count, 21)
        let brief26 = "他在院中思考很久之后终于决定连夜动身赶往京城去探查。"
        XCTAssertEqual(brief26.count, 26)

        let body = "第一段开篇。\n\(line32)\n\(line32)\n结尾段。"
        let response = """
        {"briefs":[
          {"p":2,"start":"他在院中来回踱步","text":"\(brief21)"},
          {"p":3,"start":"他在院中来回踱步","text":"\(brief26)"}
        ]}
        """
        let marks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response,
            chapterIndex: 0,
            chapterTitle: "启程",
            sourceText: body,
            speechOnly: true,
            mode: .concise
        ))
        XCTAssertEqual(marks.speechBriefs, [1: brief21])
    }

    func testInsightStorePreservesReadingNoteAndSeparateSpeechFingerprint() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadInsightTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PureReadInsightStore(rootURL: dir)
        let rawBody = "第一段。\n[[IMG:map.png|地图]]\n第二段重复废话内容。\n第三段结尾。"
        let spokenBody = "第一段。\n第二段重复废话内容。\n第三段结尾。"

        let note = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第1章",
            summary: "主角查看了地图并准备出发。",
            sourceFingerprint: PureReadTextFingerprint.of(rawBody)
        )
        await store.save(note, bookKey: "book-1")

        let speech = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: #"{"cuts":[{"p":2,"kind":"repeat","start":"第二段重复"}]}"#,
            chapterIndex: 0,
            chapterTitle: "第1章",
            sourceText: spokenBody,
            speechOnly: true
        ))
        await store.save(speech, bookKey: "book-1")

        let loadedNote = await store.insight(bookKey: "book-1", chapterIndex: 0)
        XCTAssertEqual(loadedNote?.summary, "主角查看了地图并准备出发。")

        let loadedSpeech = await store.speechInsight(bookKey: "book-1", chapterIndex: 0)
        XCTAssertEqual(loadedSpeech?.matchesSpeechSource(spokenBody), true)
        XCTAssertEqual(loadedSpeech?.matchesSpeechSource(rawBody), false)
        XCTAssertEqual(PureReadSpeechPlanner.cuts(in: spokenBody, insight: loadedSpeech), [1: .padding])
    }

    func testLegacySpeechInsightWithoutSpeechFingerprintTriggersReanalysis() {
        var legacy = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "第1章",
            summary: "",
            sourceFingerprint: "fp"
        )
        legacy.speechCuts = [:]
        legacy.speechBriefs = [:]
        XCTAssertNil(legacy.speechSourceFingerprint)
        XCTAssertFalse(legacy.hasSpeechPlans(for: .full))
        XCTAssertFalse(legacy.hasSpeechPlans(for: .concise))
    }

    func testSpeechParseSummaryReportsRawVsKeptAndDropReasons() {
        let body = "开篇第一段。\n第二段重复内容。\n第三段普通叙述内容。\n第四段结尾。"
        let response = """
        {"cuts":[
          {"p":2,"kind":"repeat","start":"第二段重复"},
          {"p":3,"kind":"repeat","start":"不存在的开头"}
        ]}
        """
        let parsed = PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "测试", sourceText: body, speechOnly: true
        )
        let summary = PureReadChapterPreprocessor.speechParseSummary(
            response: response, sourceText: body, parsed: parsed
        )
        XCTAssertTrue(summary.contains("cuts=1/2"), summary)
        XCTAssertTrue(summary.contains("cut:start-mismatch"), summary)

        let invalidSummary = PureReadChapterPreprocessor.speechParseSummary(
            response: "not json", sourceText: body, parsed: nil
        )
        XCTAssertTrue(invalidSummary.contains("rawJSON=nil"), invalidSummary)
    }

    func testWaterDialogueAndMergedBriefSpans() async throws {
        let p2 = "“天哪，他竟然在半炷香内就突破了第三重禁制，这怎么可能！”"
        let p3 = "周围数十名外门弟子顿时倒吸一口凉气，纷纷议论起来，脸上写满了难以置信的震撼。"
        let p4 = "“哼，不过是运气好罢了，等会儿进了试炼塔自然会现出原形！”一名红袍青年冷哼着阴阳怪气道。"
        let p5 = "几名跟班立刻附和着吹捧起来，一时间场中喧闹不止，足足吵嚷了一刻钟才渐渐停歇。"
        let p6 = "“够了，闲话少说，既然考核已经结束，立刻随我前往内门大殿登记造册。”执法长老沉声打断众人。"
        let p7 = "随后众人顺着青石阶一路向上，沿途经过七座偏殿和九道石门，终于来到了主殿广场。"
        let body = [
            "开篇第一段交代时间地点。",
            p2, p3, p4, p5, p6, p7,
            "尾声最后一段留下悬念。"
        ].joined(separator: "\n")

        let prompt = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "大比", chapterText: body, pronunciations: [], mode: .fast
        ).system
        XCTAssertTrue(prompt.contains("深度脱水模式"))
        XCTAssertTrue(prompt.contains("end_p"))

        let response = """
        {"cuts":[
          {"p":2,"kind":"detail","start":"“天哪，他竟然在"}
        ],"briefs":[
          {"p":3,"end_p":5,"start":"周围数十名外门弟子","text":"围观众人震惊议论，红袍青年与跟班趁机冷嘲热讽。"},
          {"p":6,"start":"“够了，闲话少说","text":"执法长老喝止喧闹，带众人去内门登记。"},
          {"p":7,"end_p":8,"start":"随后众人顺着青石","text":"不可跨过尾段。"}
        ]}
        """

        // 允许水对白裁剪与多段合并简述，同时仍保护尾段
        let extMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "大比", sourceText: body,
            speechOnly: true, mode: .fast
        ))
        XCTAssertEqual(extMarks.speechCuts, [1: .padding])
        XCTAssertEqual(extMarks.speechBriefs?[2], "围观众人震惊议论，红袍青年与跟班趁机冷嘲热讽。")
        XCTAssertEqual(extMarks.speechBriefSpans, [2: 3])
        XCTAssertEqual(extMarks.briefSpan(at: 2), 3)
        XCTAssertEqual(extMarks.speechBriefs?[5], "执法长老喝止喧闹，带众人去内门登记。")
        XCTAssertEqual(extMarks.briefSpan(at: 5), 1)
        XCTAssertNil(extMarks.speechBriefs?[6])
        XCTAssertTrue(extMarks.hasSpeechPlans(for: .fast))
        XCTAssertFalse(extMarks.hasSpeechPlans(for: .concise))

        let summary = PureReadChapterPreprocessor.speechParseSummary(
            response: response, sourceText: body, parsed: extMarks, mode: .fast
        )
        XCTAssertTrue(summary.contains("briefs=2/3(1 merged)"), summary)
        XCTAssertTrue(summary.contains("brief:end-p-invalid"), summary)

        // 验证 InsightStore 持久化与合并阅读笔记时保留 speechBriefSpans
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadExtremeInsight-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PureReadInsightStore(rootURL: dir)
        await store.save(extMarks, bookKey: "book-ext")
        let note = PureReadChapterInsight(
            chapterIndex: 0,
            chapterTitle: "大比",
            summary: "主角通过考核进入内门。",
            sourceFingerprint: PureReadTextFingerprint.of(body)
        )
        await store.save(note, bookKey: "book-ext")
        let loaded = await store.speechInsight(bookKey: "book-ext", chapterIndex: 0)
        let reloaded = try XCTUnwrap(loaded)
        XCTAssertEqual(reloaded.summary, "主角通过考核进入内门。")
        XCTAssertEqual(reloaded.speechBriefSpans, [2: 3])
        XCTAssertEqual(reloaded.speechMode, .fast)
    }

    func testPolyphoneSinglePassPreventsCascadeAndMergesInheritedBookReadings() throws {
        // 本章 AI 读音覆盖前文继承读音，同时自动继承前文其他一致读音，且绝不发生级联二次替换
        let chapterInsight = PureReadChapterInsight(
            chapterIndex: 2,
            chapterTitle: "第三章",
            summary: "",
            polyphones: [
                PureReadPolyphoneFix(word: "行长", reading: "háng zhǎng", replacement: "航掌"),
                // 若是旧的循环 replacingOccurrences，后续短词会把前一条替换出的“航掌”再次串改
                PureReadPolyphoneFix(word: "航掌", reading: "háng zhǎng", replacement: "错字")
            ],
            sourceFingerprint: "x"
        )
        let inherited = [
            PureReadPolyphoneFix(word: "尉迟恭", reading: "yù chí gōng", replacement: "玉池公"),
            // 同词被本章读音覆盖
            PureReadPolyphoneFix(word: "行长", reading: "xíng cháng", replacement: "形常")
        ]
        let plan = try XCTUnwrap(PureReadSpeechPlanner.plan(
            spoken: "尉迟恭去见行长。",
            display: "尉迟恭去见行长。",
            isParagraphEnd: true,
            insight: chapterInsight,
            inheritedPolyphones: inherited
        ))
        XCTAssertEqual(plan.text, "玉池公去见航掌。")
    }

    func testPauseAfterAcceptsBookTitleMarksAndQuoteBoundaries() throws {
        let body = "他捧着那卷《道德经》缓缓走出大殿“天色不早了”。"
        let response = """
        {
          "pause_after": ["他捧着那卷《道德经》", "缓缓走出大殿"],
          "polyphones": [
            {"word": "一行人", "reading": "yì xíng rén", "replacement": "一形人"}
          ]
        }
        """
        let fullBody = body + "\n一行人踏入山门。"
        let parsed = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "测试", sourceText: fullBody, speechOnly: true
        ))
        XCTAssertEqual(parsed.pauseAfterPhrases, ["他捧着那卷《道德经》", "缓缓走出大殿"])
        XCTAssertEqual(parsed.polyphones.map(\.replacement), ["一形人"])

        let plan = try XCTUnwrap(PureReadSpeechPlanner.plan(
            spoken: body, display: body, isParagraphEnd: true, insight: parsed
        ))
        XCTAssertEqual(plan.text, "他捧着那卷《道德经》，缓缓走出大殿，“天色不早了”。")

        let summary = PureReadChapterPreprocessor.speechParseSummary(
            response: response, sourceText: fullBody, parsed: parsed
        )
        XCTAssertTrue(summary.contains("poly=1/1"), summary)
        XCTAssertTrue(summary.contains("pause=2/2"), summary)
    }

    func testBookSpeechSettingsAreIsolatedPerBookAndPersisted() throws {
        let suiteName = "PureReadBookSpeechSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var map = PureReadBookSpeechSettingsStorage.loadAll(from: defaults)
        XCTAssertTrue(map.isEmpty)
        XCTAssertEqual(PureReadBookSpeechSettingsStorage.settings(for: "书A|作者甲", in: map), .default)
        XCTAssertEqual(PureReadBookSpeechSettingsStorage.settings(for: "书B|作者乙", in: map), .default)

        // 修改书 A 的档位与 AI 开关，书 B 仍保持默认值
        let changeA = PureReadBookSpeechSettingsStorage.update(for: "书A|作者甲", in: &map) {
            $0.mode = .fast
            $0.aiOptimizationEnabled = false
        }
        XCTAssertEqual(changeA.old, .default)
        XCTAssertEqual(changeA.new, PureReadBookSpeechSettings(mode: .fast, aiOptimizationEnabled: false))
        XCTAssertEqual(PureReadBookSpeechSettingsStorage.settings(for: "书B|作者乙", in: map), .default)

        // 单独修改书 B 的档位，不影响书 A
        _ = PureReadBookSpeechSettingsStorage.update(for: "书B|作者乙", in: &map) {
            $0.mode = .concise
        }
        PureReadBookSpeechSettingsStorage.saveAll(map, to: defaults)

        let reloaded = PureReadBookSpeechSettingsStorage.loadAll(from: defaults)
        XCTAssertEqual(
            PureReadBookSpeechSettingsStorage.settings(for: "书A|作者甲", in: reloaded),
            PureReadBookSpeechSettings(mode: .fast, aiOptimizationEnabled: false)
        )
        XCTAssertEqual(
            PureReadBookSpeechSettingsStorage.settings(for: "书B|作者乙", in: reloaded),
            PureReadBookSpeechSettings(mode: .concise, aiOptimizationEnabled: true)
        )
        XCTAssertEqual(PureReadBookSpeechSettingsStorage.settings(for: "未配置的新书|作者丙", in: reloaded), .default)

        // 还原书 B 为默认值后自动清理冗余键，不影响书 A
        var compacted = reloaded
        _ = PureReadBookSpeechSettingsStorage.update(for: "书B|作者乙", in: &compacted) {
            $0 = .default
        }
        XCTAssertNil(compacted["书B|作者乙"])
        XCTAssertNotNil(compacted["书A|作者甲"])
        PureReadBookSpeechSettingsStorage.saveAll(compacted, to: defaults)
        XCTAssertEqual(PureReadBookSpeechSettingsStorage.loadAll(from: defaults).keys.sorted(), ["书A|作者甲"])
    }

    func testLegacyLevelAndStrengthMigrateToSingleMode() throws {
        func mode(_ level: Int, _ strength: String) throws -> PureReadSpeechMode {
            let json = #"{"level":\#(level),"aggressiveness":"\#(strength)","aiOptimizationEnabled":false}"#
            let settings = try JSONDecoder().decode(PureReadBookSpeechSettings.self, from: Data(json.utf8))
            XCTAssertFalse(settings.aiOptimizationEnabled)
            return settings.mode
        }
        XCTAssertEqual(try mode(0, "extreme"), .full)
        XCTAssertEqual(try mode(1, "balanced"), .full)
        XCTAssertEqual(try mode(2, "extreme"), .concise)
        XCTAssertEqual(try mode(3, "balanced"), .concise)
        XCTAssertEqual(try mode(3, "extreme"), .fast)
    }

    func testInaudibleFixesAndKnownMisreadingsAreDropped() throws {
        XCTAssertTrue(PureReadChapterPreprocessor.isQuoteFragment("一定有问题。”"))
        XCTAssertEqual(PureReadCompanionEngine.speechEffort(forModel: "gpt-6.2-sol"), "low")
        XCTAssertEqual(PureReadCompanionEngine.speechEffort(forModel: "deepseek-chat"), "")
        XCTAssertFalse(PureReadChapterPreprocessor.soundsDifferent("慢慢的走", "慢慢地走"))
        XCTAssertTrue(PureReadChapterPreprocessor.soundsDifferent("他拨出长剑", "他拔出长剑"))
        XCTAssertFalse(PureReadPinyin.matches(word: "刘亨一行", replacement: "刘亨一航", reading: "liú hēng yī háng"))
        XCTAssertTrue(PureReadPinyin.matches(word: "干这一行", replacement: "干这一航", reading: "gàn zhè yī háng"))
        XCTAssertFalse(PureReadPinyin.matches(word: "部曲", replacement: "部取", reading: "bù qǔ"))
        XCTAssertTrue(PureReadPinyin.matches(word: "三部曲", replacement: "三部取", reading: "sān bù qǔ"))
    }

    func testParsePartialSpeechHandlesTruncatedJSONWithEscapedQuotesAndBraces() throws {
        let p2 = "他说：“这里有{花括号}”，众人随声附和了几句。"
        let p3 = "他在院中来回踱步思考了许久，对照地图上的记号反复核对，终于下定决心连夜动身前往京城去探查真相。"
        let p4 = "刘亨一行人随后走出山门，迎面正好遇上银行掌柜。"
        let body = [
            "开篇第一段交代时间地点。",
            p2,
            p3,
            p4,
            "尾声最后一段留下悬念。"
        ].joined(separator: "\n")

        let orderHint = "输出顺序：先 cuts，再 briefs，然后才是其余字段；每项写成紧凑单行。"
        XCTAssertTrue(PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "夜行", chapterText: body, pronunciations: [], mode: .concise
        ).system.hasSuffix(orderHint))
        XCTAssertTrue(PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "夜行", chapterText: body, pronunciations: [], mode: .fast
        ).system.hasSuffix(orderHint))
        XCTAssertFalse(PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "夜行", chapterText: body, pronunciations: [], mode: .full
        ).system.contains(orderHint))

        // 模拟流式截断：前导 <think> 与代码块、字符串含转义引号/反斜杠/花括号，末尾对象截断在字符串中间。
        let truncated = """
        <think>先思考 {"cuts":[{"p":1,"start":"开篇"}]}</think>
        ```json
        {"cuts":[{"p":2,"start":"他说：\\"{花括号}"}],"briefs":[{"p":3,"start":"他在院中来回踱步","text":"他核对\\"地图{线索}\\"后决定连夜去京城。"}],"polyphones":[{"word":"一行人","reading":"yì xíng rén","replacement":"一形人"},{"word":"银行","reading":"yín háng
        """
        // 上方第一条 cut 的 start 故意不匹配（应被 parse 校验过滤），换一条合法带转义引号和花括号的 cut 一起测试。
        let truncatedValid = """
        <think>先思考 {"cuts":[{"p":1,"start":"开篇"}]}</think>
        ```json
        {"cuts":[{"p":2,"start":"他说：\\"这里有{花括号}\\"，众人"}],"briefs":[{"p":3,"start":"他在院中来回踱步","text":"他核对\\"地图{线索}\\"后决定连夜去京城。"}],"polyphones":[{"word":"一行人","reading":"yì xíng rén","replacement":"一形人"},{"word":"银行","reading":"yín háng
        """
        let partial = try XCTUnwrap(PureReadChapterPreprocessor.parsePartialSpeech(
            response: truncatedValid,
            chapterIndex: 0,
            chapterTitle: "夜行",
            sourceText: body,
            mode: .concise
        ))
        XCTAssertEqual(partial.speechCuts, [1: .padding])
        XCTAssertEqual(partial.speechBriefs, [2: "他核对\"地图{线索}\"后决定连夜去京城。"])
        XCTAssertEqual(partial.polyphones.map(\.word), ["一行人"])
        XCTAssertEqual(partial.polyphones.map(\.replacement), ["一形人"])

        // 只有不匹配的 cut 且 brief/polyphone 未闭合时，不误产出空结果。
        XCTAssertNil(PureReadChapterPreprocessor.parsePartialSpeech(
            response: #"{"cuts":[{"p":2,"start":"不存在的开头"},{"p":3,"start":"截断中"#,
            chapterIndex: 0,
            chapterTitle: "夜行",
            sourceText: body,
            mode: .concise
        ))
        // 前导截断（尚未闭合任何对象）返回 nil。
        XCTAssertNil(PureReadChapterPreprocessor.parsePartialSpeech(
            response: truncated.replacingOccurrences(of: truncated, with: #"{"cuts":[{"p":2,"start":"他说：\"这里有{花括号}"#),
            chapterIndex: 0,
            chapterTitle: "夜行",
            sourceText: body,
            mode: .concise
        ))
    }
}
