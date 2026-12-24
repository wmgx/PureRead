import XCTest
@testable import PureReadAI

final class PureReadCompanionCoreTests: XCTestCase {
    private func makeSource(_ chapters: [String]) -> PureReadChapterSource {
        PureReadChapterSource(
            bookTitle: "测试书",
            chapterTitles: chapters.indices.map { "第\($0 + 1)章" },
            loadText: { idx in chapters.indices.contains(idx) ? chapters[idx] : nil }
        )
    }

    func testRecentTextNeverIncludesContentAfterAnchor() async {
        let source = makeSource(["甲章内容。", "乙章前半。乙章后半秘密。", "丙章秘密。"])
        let anchor = PureReadReadingAnchor(chapterIndex: 1, charOffset: 5)
        let segments = await PureReadAnchoredContext.recentText(source: source, anchor: anchor, budget: 1000)
        let rendered = PureReadAnchoredContext.render(segments)
        XCTAssertTrue(rendered.contains("甲章内容"))
        XCTAssertTrue(rendered.contains("乙章前半"))
        XCTAssertFalse(rendered.contains("秘密"))
    }

    func testIndexedLookupRechecksSkippedChaptersAndVisibleText() async {
        var book = makeSource(["渡口旧事。", "渡口秘密。"] + Array(repeating: "无关。", count: 20) + ["渡口秘密。", "渡口秘密。"])
        book.readChapters = Set(0...22).subtracting([1])
        book.indexedChapters = { _, through, _ in
            XCTAssertEqual(through, 21)
            return [23, 22, 1, 0]
        }
        let tools = PureReadCompanionTools(source: book, anchor: .init(chapterIndex: 22, charOffset: 2),
                                          currentChapterText: "到了渡口。", insights: [])
        let result = await tools.answer(.init(id: "lookup", name: "character_trail", argumentsJSON: #"{"name":"渡口"}"#))
        XCTAssertTrue(result.contains("渡口旧事"))
        XCTAssertFalse(result.contains("秘密"))
        XCTAssertFalse(result.contains("到了渡口"))
    }

    func testSpeechAndReadingNotesMergeWithoutCountingSpeechAsReading() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PureReadInsightStore(rootURL: dir)
        let speech = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: #"{"polyphones":[{"word":"行长","reading":"háng zhǎng","replacement":"航长"}]}"#,
            chapterIndex: 0, chapterTitle: "开篇", sourceText: "行长来了。", speechOnly: true))
        await store.save(speech, bookKey: "书")
        let before = await store.insights(bookKey: "书", upToChapter: 0)
        XCTAssertTrue(before.isEmpty)
        let notes = try XCTUnwrap(PureReadChapterPreprocessor.parse(
            response: #"{"summary":"行长到场。"}"#, chapterIndex: 0, chapterTitle: "开篇", sourceText: "行长来了。"))
        await store.save(notes, bookKey: "书")
        let reopened = PureReadInsightStore(rootURL: dir)
        let result = await reopened.speechInsight(bookKey: "书", chapterIndex: 0)
        XCTAssertEqual(result?.summary, "行长到场。")
        XCTAssertEqual(result?.polyphones.first?.replacement, "航长")
    }

    func testCompanionToolsNeverReturnUnreadContent() async {
        let source = makeSource(["甲章前情。", "另一份未排版正文。", "后章秘密。"])
        let prefix = "😀甲章回忆。"
        let insights = [0, 1, 2].map { index in
            PureReadChapterInsight(
                chapterIndex: index, chapterTitle: source.title(index), summary: "笔记\(index)",
                characters: [.init(name: "甲", actions: "行动\(index)")], sourceFingerprint: "x"
            )
        }
        let tools = PureReadCompanionTools(
            source: source, anchor: .init(chapterIndex: 1, charOffset: prefix.count),
            currentChapterText: prefix + "本章秘密。", insights: insights
        )
        func call(_ name: String, _ arguments: String) async -> String {
            await tools.answer(.init(id: "test", name: name, argumentsJSON: arguments))
        }
        XCTAssertEqual(tools.progressLabel(for: [
            .init(id: "read", name: "read_passage", argumentsJSON: #"{"chapter_index":1,"offset":1}"#)
        ]), "正在翻第 2 章…")
        XCTAssertEqual(tools.progressLabel(for: [
            .init(id: "future", name: "read_passage", argumentsJSON: #"{"chapter_index":2,"offset":0}"#)
        ]), "正在查书…")
        let search = await call("search_text", #"{"query":"甲章"}"#)
        XCTAssertTrue(search.contains(prefix))
        XCTAssertTrue(search.contains(#""offset":1"#))
        XCTAssertTrue(search.contains("甲章前情。"))
        let secret = await call("search_text", #"{"query":"秘密"}"#)
        let passage = await call("read_passage", #"{"chapter_index":1,"offset":1,"radius":600}"#)
        let pastAnchor = await call("read_passage", #"{"chapter_index":1,"offset":6}"#)
        let future = await call("read_passage", #"{"chapter_index":2,"offset":0}"#)
        XCTAssertEqual(secret, "[]")
        XCTAssertTrue(passage.contains(prefix))
        XCTAssertFalse(passage.contains("秘密"))
        XCTAssertEqual(pastAnchor, "[]")
        XCTAssertEqual(future, "[]")
        let notes = await call("chapter_notes", #"{"from":0,"to":1}"#)
        let trail = await call("character_trail", #"{"name":"甲"}"#)
        XCTAssertTrue(notes.contains("笔记0"))
        XCTAssertFalse(notes.contains("笔记1"))
        XCTAssertTrue(trail.contains("行动0"))
        XCTAssertFalse(trail.contains("行动1"))
        XCTAssertFalse(trail.contains("行动2"))
        let requested = await tools.requestedChapterEvidence(for: "对照第 1 章和第 3 章")
        XCTAssertEqual(requested.map(\.text), ["甲章前情。"])
    }

    func testChartToolsDropUnreadEntries() throws {
        let tools = PureReadCompanionTools(
            source: makeSource(["甲", "乙", "丙"]), anchor: .init(chapterIndex: 1, charOffset: 1),
            currentChapterText: "乙", insights: []
        )
        let timeline = try XCTUnwrap(tools.attachment(for: .init(
            id: "timeline", name: "render_timeline",
            argumentsJSON: #"{"events":[{"chapterIndex":2,"text":"未读"},{"chapterIndex":1,"text":"当前"},{"chapterIndex":0,"text":"之前"}]}"#
        )))
        XCTAssertEqual(timeline, .timeline(.init(title: nil, events: [
            .init(chapterIndex: 0, text: "之前"), .init(chapterIndex: 1, text: "当前")
        ], asOfChapter: 1)))

        let graph = try XCTUnwrap(tools.attachment(for: .init(
            id: "graph", name: "render_relation_graph",
            argumentsJSON: #"{"center":"甲","nodes":[{"name":"甲"},{"name":"乙"},{"name":"丙","chapterIndex":2}],"edges":[{"from":"甲","to":"乙","label":"盟友","kind":"ally"},{"from":"乙","to":"甲","label":"反目","kind":"hostile","chapterIndex":2},{"from":"甲","to":"丙","label":"兄弟","kind":"family"}],"asOfChapter":1}"#
        )))
        guard case .relationGraph(let relationship) = graph else { return XCTFail("应生成关系图") }
        XCTAssertEqual(relationship.nodes.map(\.name), ["甲", "乙"])
        XCTAssertEqual(relationship.edges.map(\.label), ["盟友"])
        XCTAssertNil(tools.attachment(for: .init(id: "unread", name: "render_timeline",
            argumentsJSON: #"{"events":[{"chapterIndex":2,"text":"未读"}]}"#)))
    }

    func testSessionPersistsAnswerAttachments() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PureReadInsightStore(rootURL: directory)
        let turn = PureReadAskTurn(question: "发生了什么？", answer: "他到了渡口。",
                                   anchor: .init(chapterIndex: 1, charOffset: 8), createdAt: Date(timeIntervalSince1970: 1000),
                                   attachments: [
            .timeline(.init(title: "渡口", events: [.init(chapterIndex: 1, text: "到了渡口")], asOfChapter: 1))
        ])
        let session = PureReadAskSession(title: "渡口", turns: [turn])
        try await store.createAskSession(session, bookKey: "test")
        let loaded = try await PureReadInsightStore(rootURL: directory).askHistory(bookKey: "test")
        XCTAssertEqual(loaded.turns(in: session.id), [turn])
    }

    func testRecapExcludesCurrentChapterInsight() async {
        let source = makeSource(["一", "二"])
        let insights = [
            PureReadChapterInsight(chapterIndex: 0, chapterTitle: "第1章", summary: "早先的事", sourceFingerprint: "x"),
            PureReadChapterInsight(chapterIndex: 1, chapterTitle: "第2章", summary: "本章结尾的反转", sourceFingerprint: "y"),
        ]
        let prompt = await PureReadRecapPlanner.build(
            source: source, anchor: .init(chapterIndex: 1, charOffset: 0), tier: .full,
            genre: .fantasy, insights: insights, currentChapterText: nil
        )
        XCTAssertTrue(prompt.user.contains("早先的事"))
        XCTAssertFalse(prompt.user.contains("本章结尾的反转"))
    }

    func testParseDropsSnippetsNotInSource() {
        let source = "张三走进银行，找到了行长。\n求月票！本书首发某某网站，请支持正版。"
        let response = """
        ```json
        {"summary":"张三去银行找行长。","characters":[{"name":"张三","names":["老张","中年人"],"descriptors":["中年人","掌柜的"],"actions":"去银行"}],
         "noise_paragraphs":["求月票！本书首发某某网站","这段并不存在于原文中"],
         "typo_fixes":[{"wrong":"不存在的错字","right":"x"}],
         "polyphones":[{"word":"行长","reading":"háng zhǎng","replacement":"航长"}],
         "density":"low"}
        ```
        """
        let insight = PureReadChapterPreprocessor.parse(response: response, chapterIndex: 0, chapterTitle: "t", sourceText: source)
        XCTAssertEqual(insight?.characters.first?.names, ["老张"])
        XCTAssertEqual(insight?.characters.first?.descriptors, ["中年人", "掌柜的"])
        XCTAssertEqual(insight?.version, 2)
        let legacy = try? JSONDecoder().decode(
            PureReadChapterCharacter.self, from: Data(#"{"name":"张三","aliases":["中年人"],"actions":"去银行"}"#.utf8)
        )
        XCTAssertEqual(legacy?.allNames, ["张三"])
        XCTAssertEqual(insight?.noiseParagraphs, ["求月票！本书首发某某网站"])
        XCTAssertTrue(insight?.typoFixes.isEmpty ?? false)
        XCTAssertEqual(insight?.density, .low)
        let cleaned = PureReadTextCleaner.clean(source, insight: insight)
        XCTAssertFalse(cleaned.contains("月票"))
        XCTAssertEqual(PureReadTTSShaper.applyPolyphones("找到了行长", insight: insight), "找到了航长")
    }

    func testParseReturnsNilForGarbage() {
        XCTAssertNil(PureReadChapterPreprocessor.parse(response: "抱歉，我无法处理", chapterIndex: 0, chapterTitle: "t", sourceText: "x"))
    }

    func testLikelyFellAsleepOnlyAfterLongIdleSleepTimer() {
        let suite = "test.listening.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tracker = PureReadListeningTracker(defaults: defaults)
        let start = Date()
        tracker.noteInteraction(bookKey: "b", anchor: .init(chapterIndex: 3, charOffset: 100), sentence: "他推开门。", at: start)
        tracker.noteStop(bookKey: "b", anchor: .init(chapterIndex: 5, charOffset: 0), sentence: "", reason: .sleepTimer, at: start.addingTimeInterval(1800))
        XCTAssertTrue(tracker.record(bookKey: "b")?.likelyFellAsleep() ?? false)

        tracker.acknowledge(bookKey: "b")
        XCTAssertFalse(tracker.record(bookKey: "b")?.likelyFellAsleep() ?? true)

        tracker.noteInteraction(bookKey: "b", anchor: .init(chapterIndex: 5, charOffset: 0), sentence: "", at: start)
        tracker.noteStop(bookKey: "b", anchor: .init(chapterIndex: 5, charOffset: 50), sentence: "", reason: .sleepTimer, at: start.addingTimeInterval(60))
        XCTAssertFalse(tracker.record(bookKey: "b")?.likelyFellAsleep() ?? true)
    }

    func testCharacterResolvePrefersContextAndRecency() {
        let insights = [
            PureReadChapterInsight(chapterIndex: 0, chapterTitle: "1", summary: "s",
                                   characters: [.init(name: "李云", names: ["李公子"])], sourceFingerprint: "a"),
            PureReadChapterInsight(chapterIndex: 4, chapterTitle: "5", summary: "s",
                                   characters: [.init(name: "李风", names: ["李公子", "李少白"], actions: "揭开真相")], sourceFingerprint: "b"),
        ]
        let index = PureReadCharacterIndex(insights: insights)
        XCTAssertEqual(PureReadCharacterLookup.resolve(tapped: "李公子", contextSentence: "李公子笑了", anchorChapter: 5, index: index)?.name, "李风")
        XCTAssertEqual(PureReadCharacterLookup.resolve(tapped: "李公子", contextSentence: "李公子即李云", anchorChapter: 5, index: index)?.name, "李云")
        let read = "李风说话。"
        let visible = PureReadCharacterLookup.visibleInsights(
            insights, anchor: .init(chapterIndex: 4, charOffset: read.count), currentText: read + "李少白揭开真相。"
        )
        let character = visible.last?.characters.first
        XCTAssertEqual(character?.allNames, ["李风"])
        XCTAssertEqual(character?.actions, "")
    }

    func testMentionMatcherPrefersLongestNameAndSkipsDescriptors() {
        let chars = [PureReadChapterCharacter(name: "李云", names: ["李云飞"], descriptors: ["公子", "老人", "中年人", "臭小子"])]
        let matches = PureReadEntityMentionMatcher.matchEntities(in: "李云飞对老人说，中年人是公子，李云叫他臭小子。", characters: chars)
        XCTAssertEqual(matches.map(\.range.length), [3, 2])
        XCTAssertTrue(matches.allSatisfy { $0.entityID == "李云" })
    }
}

final class PureReadAIEndpointTests: XCTestCase {
    func testBareHostGetsV1AndExistingPathKept() {
        XCTAssertEqual(PureReadAIService.appendingDefaultAPIVersionIfBareHost("https://api.example.com"), "https://api.example.com/v1")
        XCTAssertEqual(PureReadAIService.appendingDefaultAPIVersionIfBareHost("https://api.example.com/api/v3"), "https://api.example.com/api/v3")
    }
}

final class PureReadSentenceSnippetTests: XCTestCase {
    func testSentenceStopsAtChapterMarkerAndPunctuation() {
        let text = "【第三回：董卓】\n且說曹操當日對何進曰：宦官之禍，古今皆有。後文。"
        XCTAssertEqual(PureReadAnchoredContext.sentence(containing: "曹操", in: text, fromEnd: true), "且說曹操當日對何進曰：宦官之禍，古今皆有。")
    }
}

final class PureReadSentenceHardWrapTests: XCTestCase {
    func testHardWrapBeforePeriodKeepsPeriod() {
        let text = "且說曹操曰：使至於此\n。若欲治罪"
        XCTAssertEqual(PureReadAnchoredContext.sentence(containing: "曹操", in: text), "且說曹操曰：使至於此。")
    }
}

final class PureReadCitedAnswerTests: XCTestCase {
    func testSplitsBodyAndCitations() {
        let raw = "董卓暗生废立之意[^1]，又收编旧部[^2][^9]。\n【引用】\n[^1] 第三回｜卓見陳留王言語無失\n[^2] 第三回｜盡歸掌握"
        let parsed = PureReadCitedAnswer.parse(raw)
        XCTAssertEqual(parsed.body, "董卓暗生废立之意¹，又收编旧部²。")
        XCTAssertEqual(parsed.citations.count, 2)
        XCTAssertEqual(parsed.citations.first?.chapter, "第三回")
    }

    func testStreamingHidesPartialMarker() {
        XCTAssertEqual(PureReadCitedAnswer.parse("刚才发生了冲突[^1]。\n【引").body, "刚才发生了冲突¹。")
    }
}

final class PureReadWebNovelRegressionTests: XCTestCase {
    func testIdentityMergesAcrossChaptersButNotViaSharedGenericAlias() {
        let insights = [
            PureReadChapterInsight(chapterIndex: 0, chapterTitle: "1", summary: "s",
                                   characters: [.init(name: "周明瑞"), .init(name: "张三", descriptors: ["老人"])], sourceFingerprint: "a"),
            PureReadChapterInsight(chapterIndex: 6, chapterTitle: "7", summary: "s",
                                   characters: [.init(name: "克莱恩", names: ["周明瑞", "莫雷蒂"]), .init(name: "邓恩", descriptors: ["老人", "张三"])], sourceFingerprint: "b"),
        ]
        let index = PureReadCharacterIndex(insights: insights)
        let klein = index.identities(matching: "莫雷蒂")
        XCTAssertEqual(klein.count, 1)
        XCTAssertEqual(klein.first?.chapters, [0, 6])
        XCTAssertTrue(index.identities(matching: "老人").isEmpty)
        XCTAssertEqual(index.identities(matching: "张三").first?.chapters, [0])
    }

    func testSelectionOnlyOffersAskWhoForAnExactDescriptor() {
        let insight = PureReadChapterInsight(
            chapterIndex: 0, chapterTitle: "第一章", summary: "",
            characters: [.init(name: "张三", descriptors: ["披着斗篷的老人"])], sourceFingerprint: "a"
        )
        let index = PureReadCharacterIndex(insights: [insight])
        XCTAssertTrue(index.matchesDescriptor(" 披着斗篷的老人 "))
        XCTAssertFalse(index.matchesDescriptor("茶杯"))
        XCTAssertFalse(index.matchesDescriptor("老人"))
    }

    func testNoiseIncludingChapterTitleIsRejectedAndMixedSegmentNotSkipped() {
        let source = "第二十二章 罗珊\n第二十二章 罗珊 克莱恩上了楼梯。\n请收藏本站阅读最新章节！"
        let response = #"{"summary":"s","noise_paragraphs":["第二十二章 罗珊 克莱恩上了楼梯","请收藏本站阅读最新章节"]}"#
        let insight = PureReadChapterPreprocessor.parse(response: response, chapterIndex: 21, chapterTitle: "第二十二章 罗珊", sourceText: source)
        XCTAssertEqual(insight?.noiseParagraphs, ["请收藏本站阅读最新章节"])
        XCTAssertTrue(PureReadSpeechPlanner.isNoise("请收藏本站阅读最新章节！", insight: insight))
        XCTAssertFalse(PureReadSpeechPlanner.isNoise("他说完，请收藏本站阅读最新章节，然后转身走上楼梯，推开了那扇很旧的门，屋里一片漆黑。", insight: insight))
    }

    func testPolyphoneReplacementMustKeepTone() {
        XCTAssertTrue(PureReadPinyin.matches("航长", reading: "háng zhǎng"))
        XCTAssertFalse(PureReadPinyin.matches("亘加", reading: "gèng jiā"))
        XCTAssertFalse(PureReadPinyin.matches("航长", reading: "hang zhang"))
    }

    func testLongAbsenceUsesMergedIdentityAndPreviousChapterActions() throws {
        let notes = [
            PureReadChapterInsight(chapterIndex: 1, chapterTitle: "第2章", summary: "s",
                                   characters: [.init(name: "周明瑞", identity: "来自现代的穿越者", actions: "找到了笔记。离开公寓。")],
                                   sourceFingerprint: "a"),
            PureReadChapterInsight(chapterIndex: 31, chapterTitle: "第32章", summary: "s",
                                   characters: [.init(name: "克莱恩", names: ["周明瑞"], descriptors: ["老人"]),
                                                .init(name: "梅丽莎")],
                                   sourceFingerprint: "b"),
        ]
        let index = PureReadCharacterIndex(insights: notes)
        let person = try XCTUnwrap(index.identities(matching: "克莱恩").first)
        let reminder = PureReadCharacterLookup.reminder(for: person, at: 31, insights: notes)
        XCTAssertNil(person.reunion(at: 30))
        XCTAssertEqual(reminder.lastSeen?.gap, 30)
        XCTAssertEqual(reminder.lastSeen?.chapterIndex, 1)
        XCTAssertEqual(reminder.lastSeen?.actions, "找到了笔记。离开公寓。")
        XCTAssertEqual(reminder.identity, "来自现代的穿越者")
        XCTAssertTrue(index.identities(matching: "老人").isEmpty)
        XCTAssertNil(index.identities(matching: "梅丽莎").first?.reunion(at: 31))
    }

    func testLongAbsenceMarkLastsThreeChaptersWithoutRestartingOnAnotherAppearance() {
        let person = PureReadCharacterIndex.Identity(
            name: "李云", canonicalNames: ["李云"], allNames: ["李云", "李少白"], chapters: [0, 29, 59, 60, 62]
        )
        XCTAssertNil(person.reunion(at: 29))
        XCTAssertEqual(person.reunion(at: 59)?.previous, 29)
        XCTAssertEqual(person.reunion(at: 60)?.gap, 30)
        XCTAssertEqual(person.reunion(at: 61)?.gap, 30)
        XCTAssertNil(person.reunion(at: 62))
    }
}
