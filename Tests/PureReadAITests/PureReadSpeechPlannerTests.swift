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
        let cuts = PureReadSpeechPlanner.skipLevels(in: text, insight: insight)
        func skipped(_ level: PureReadSpeechLevel) -> [Int] {
            cuts.filter { level.skips($0.value) }.keys.sorted()
        }
        XCTAssertEqual(skipped(.original), [])
        XCTAssertEqual(skipped(.clean), [1])
        XCTAssertEqual(skipped(.concise), [1, 3])
        XCTAssertEqual(skipped(.brief), [1, 3, 4])
        XCTAssertEqual(PureReadSpeechPlanner.skipLevels(in: text + "正文有变。", insight: insight), [1: .clean])
    }

    func testBriefListeningOnlySummarizesMatchedNarration() throws {
        let line = "他把随身带来的旧地图一张一张铺在桌上，对照沿途留下的记号，又翻了几遍笔记，终于确认明天该走北边的小路。"
        let body = "天快黑了。\n\(line)\n\(line)\n“\(line)”\n他收好地图。"
        let prompt = PureReadChapterPreprocessor.speechPrompt(chapterTitle: "归途", chapterText: body, pronunciations: [], level: .brief)
        XCTAssertTrue(prompt.system.contains("briefs"))
        XCTAssertFalse(PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "归途", chapterText: body, pronunciations: [], level: .concise
        ).system.contains("briefs"))
        let marks = try XCTUnwrap(PureReadChapterPreprocessor.parse(response: """
            {"briefs":[{"p":2,"start":"他把随身带来的旧","text":"他核对地图，确认明天走北边的小路。"},
                       {"p":3,"start":"他把随身带来的新","text":"段号和摘录不符。"},
                       {"p":4,"start":"“他把随身带来的","text":"不应改写对白。"}]}
            """, chapterIndex: 0, chapterTitle: "归途", sourceText: body, speechOnly: true))
        XCTAssertEqual(marks.speechBriefs, [1: "他核对地图，确认明天走北边的小路。"])
        XCTAssertTrue(marks.hasSpeechPlans(for: .brief))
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
        XCTAssertEqual(marks.speechCuts, [1: .concise, 2: .brief])
    }

    func testQuotedTermInNarrationIsNotTreatedAsDialogue() throws {
        let narrationWithTerm = "他拿起那块“玄铁令”仔细端详，确认上面刻着古老的符文，随后小心翼翼地收入怀中。"
        let detailWithTerm = "院子里摆着那块被称为“镇魂碑”的石柱，四周青苔斑驳，风吹过时发出低沉呜咽。"
        let colonDialogue = "他沉声道：“此事万万不可声张。”"
        let midSentenceDialogue = "他冷笑一声，说着“你以为这样就能逃得掉吗？”，随即拔剑出鞘。"
        let body = [
            "开篇第一段。",
            detailWithTerm,
            narrationWithTerm,
            colonDialogue,
            midSentenceDialogue,
            "尾声最后一段。"
        ].joined(separator: "\n")

        let response = """
        {"cuts":[
          {"p":2,"kind":"detail","start":"院子里摆着那块"},
          {"p":4,"kind":"detail","start":"他沉声道"},
          {"p":5,"kind":"detail","start":"他冷笑一声"}
        ],"briefs":[
          {"p":3,"start":"他拿起那块“玄铁令”","text":"他端详“玄铁令”上的符文后将其收好。"},
          {"p":4,"start":"他沉声道","text":"他叮嘱不可声张。"},
          {"p":5,"start":"他冷笑一声","text":"他冷笑拔剑。"}
        ]}
        """
        let marks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "山门", sourceText: body, speechOnly: true
        ))
        XCTAssertEqual(marks.speechCuts, [1: .brief])
        XCTAssertEqual(marks.speechBriefs, [2: "他端详“玄铁令”上的符文后将其收好。"])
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
            aggressiveness: .aggressive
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
        XCTAssertEqual(PureReadSpeechPlanner.skipLevels(in: spokenBody, insight: loadedSpeech), [1: .concise])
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
        XCTAssertFalse(legacy.hasSpeechPlans(for: .clean))
        XCTAssertFalse(legacy.hasSpeechPlans(for: .brief))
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

    func testSpeechAggressivenessLevelsPromptThresholdsAndCacheKey() throws {
        let line32 = "他在院中来回踱步思考了许久，终于下定决心连夜动身前往京城去探查。"
        let brief21 = "他在思索良久后终于决定连夜前往京城去探查。"
        let line38 = "他在院中来回踱步思考了整整一夜，终于下定决心连夜动身前往京城去查明当年真相。"
        let brief21b = "他思考一夜后终于决定连夜前往京城查明真相。"
        XCTAssertEqual(line32.count, 32)
        XCTAssertEqual(brief21.count, 21)
        XCTAssertEqual(line38.count, 38)
        XCTAssertEqual(brief21b.count, 21)

        let body = "开篇第一段。\n\(line32)\n\(line38)\n结尾段。"
        let pCon = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "启程", chapterText: body, pronunciations: [], level: .brief, aggressiveness: .conservative
        ).system
        let pBal = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "启程", chapterText: body, pronunciations: [], level: .brief, aggressiveness: .balanced
        ).system
        let pAgg = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: "启程", chapterText: body, pronunciations: [], level: .brief, aggressiveness: .aggressive
        ).system
        XCTAssertNotEqual(pCon, pBal)
        XCTAssertNotEqual(pBal, pAgg)
        XCTAssertTrue(pCon.contains("严格克制"))
        XCTAssertTrue(pAgg.contains("高速听书模式"))

        let response = """
        {"briefs":[
          {"p":2,"start":"他在院中来回踱步","text":"\(brief21)"},
          {"p":3,"start":"他在院中来回踱步","text":"\(brief21b)"}
        ]}
        """
        let conMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "启程", sourceText: body,
            speechOnly: true, aggressiveness: .conservative
        ))
        XCTAssertEqual(conMarks.speechBriefs, [:])

        let balMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "启程", sourceText: body,
            speechOnly: true, aggressiveness: .balanced
        ))
        XCTAssertEqual(balMarks.speechBriefs, [2: brief21b])
        XCTAssertTrue(balMarks.hasSpeechPlans(for: .brief, aggressiveness: .balanced))
        XCTAssertFalse(balMarks.hasSpeechPlans(for: .brief, aggressiveness: .conservative))
        XCTAssertFalse(balMarks.hasSpeechPlans(for: .brief, aggressiveness: .aggressive))

        let aggMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "启程", sourceText: body,
            speechOnly: true, aggressiveness: .aggressive
        ))
        XCTAssertEqual(aggMarks.speechBriefs, [1: brief21, 2: brief21b])
    }

    func testExtremeAggressivenessAllowsWaterDialogueAndMergedBriefSpans() async throws {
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
            chapterTitle: "大比", chapterText: body, pronunciations: [], level: .brief, aggressiveness: .extreme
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

        // 激进档仍保护对白且不启用多段合并
        let aggMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "大比", sourceText: body,
            speechOnly: true, aggressiveness: .aggressive
        ))
        XCTAssertEqual(aggMarks.speechCuts, [:])
        XCTAssertNil(aggMarks.speechBriefSpans)
        XCTAssertNil(aggMarks.speechBriefs?[5])

        // 脱水档允许水对白裁剪与多段合并简述，同时仍保护尾段
        let extMarks = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: response, chapterIndex: 0, chapterTitle: "大比", sourceText: body,
            speechOnly: true, aggressiveness: .extreme
        ))
        XCTAssertEqual(extMarks.speechCuts, [1: .brief])
        XCTAssertEqual(extMarks.speechBriefs?[2], "围观众人震惊议论，红袍青年与跟班趁机冷嘲热讽。")
        XCTAssertEqual(extMarks.speechBriefSpans, [2: 3])
        XCTAssertEqual(extMarks.briefSpan(at: 2), 3)
        XCTAssertEqual(extMarks.speechBriefs?[5], "执法长老喝止喧闹，带众人去内门登记。")
        XCTAssertEqual(extMarks.briefSpan(at: 5), 1)
        XCTAssertNil(extMarks.speechBriefs?[6])
        XCTAssertTrue(extMarks.hasSpeechPlans(for: .brief, aggressiveness: .extreme))
        XCTAssertFalse(extMarks.hasSpeechPlans(for: .brief, aggressiveness: .aggressive))

        let summary = PureReadChapterPreprocessor.speechParseSummary(
            response: response, sourceText: body, parsed: extMarks, aggressiveness: .extreme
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
        XCTAssertEqual(reloaded.speechAggressiveness, .extreme)
    }
}
