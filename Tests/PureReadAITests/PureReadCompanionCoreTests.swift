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

    func testFarPlotIsFoundByNotesAndAlternativePhrases() async {
        var chapters = Array(repeating: "赶路。", count: 60)
        chapters[3] = "林远拂袖而去，再未回山。"
        chapters[59] = "林远拂袖而去。未读秘密。"
        let source = makeSource(chapters)
        let notes = (0..<60).map { index in
            PureReadChapterInsight(
                chapterIndex: index, chapterTitle: source.title(index),
                summary: index == 3 || index == 59 ? "林远与师父决裂" : "林远赶路",
                characters: [.init(name: "林远", names: ["林师兄"], actions: "赶路")], sourceFingerprint: "x"
            )
        }
        var indexed = source
        indexed.indexedChapters = { query, _, _ in query == "拂袖而去" ? [59, 3] : [] }
        let tools = PureReadCompanionTools(source: indexed, anchor: .init(chapterIndex: 50, charOffset: 3),
                                           currentChapterText: nil, insights: notes)
        func rows(_ name: String, _ arguments: String) async -> [[String: Any]] {
            let text = await tools.answer(.init(id: "t", name: name, argumentsJSON: arguments))
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]]) ?? []
        }
        let found = await rows("search_notes", #"{"keywords":["林师兄","决裂","闹翻"]}"#)
        XCTAssertEqual(found.first?["chapter_index"] as? Int, 3)
        XCTAssertEqual(found.count, 8)
        XCTAssertTrue(found.allSatisfy { ($0["chapter_index"] as? Int ?? 99) < 50 })
        let text = await rows("search_text", #"{"queries":["闹翻","拂袖而去"]}"#)
        XCTAssertEqual(text.map { $0["chapter_index"] as? Int }, [3])
        let none = await rows("search_notes", #"{"keywords":["不存在"]}"#)
        XCTAssertTrue(none.isEmpty)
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

    func testConfirmedAnchorForCompanionRespectsIdleThresholdAndConditions() {
        let start = Date()
        let confirmed = PureReadReadingAnchor(chapterIndex: 3, charOffset: 100)
        let ahead = PureReadReadingAnchor(chapterIndex: 5, charOffset: 20)
        let record = PureReadListeningRecord(bookKey: "b", anchor: confirmed, sentence: "他推开门。", at: start)

        // 满 10 分钟且满足全部条件时返回确认进度锚点
        XCTAssertEqual(
            record.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: true, followsPlayback: true, now: start.addingTimeInterval(10 * 60)
            ),
            confirmed
        )
        // 不足 10 分钟不生效
        XCTAssertNil(
            record.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: true, followsPlayback: true, now: start.addingTimeInterval(10 * 60 - 1)
            )
        )
        // 未播放、未跟随朗读或确认位置未早于当前锚点时不生效
        XCTAssertNil(
            record.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: false, followsPlayback: true, now: start.addingTimeInterval(15 * 60)
            )
        )
        XCTAssertNil(
            record.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: true, followsPlayback: false, now: start.addingTimeInterval(15 * 60)
            )
        )
        XCTAssertNil(
            record.confirmedAnchorForCompanion(
                currentAnchor: confirmed, isPlaying: true, followsPlayback: true, now: start.addingTimeInterval(15 * 60)
            )
        )

        // 空闲 ≥ 10 分钟后用户先点暂停：确认位置不变，防剧透规则仍生效（且不触发睡着卡片）
        let suite = "test.listening.pause.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tracker = PureReadListeningTracker(defaults: defaults)
        tracker.noteInteraction(bookKey: "b", anchor: confirmed, sentence: "他推开门。", at: start)
        let pausedAt = start.addingTimeInterval(PureReadListeningRecord.idleThreshold)
        tracker.noteStop(bookKey: "b", anchor: ahead, sentence: "后续剧情。", reason: .userPaused, at: pausedAt)
        let pausedRecord = tracker.record(bookKey: "b")
        XCTAssertEqual(pausedRecord?.lastInteractionAnchor, confirmed)
        XCTAssertFalse(pausedRecord?.likelyFellAsleep() ?? true)
        XCTAssertEqual(
            pausedRecord?.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: false, followsPlayback: true, now: pausedAt.addingTimeInterval(30)
            ),
            confirmed
        )

        // 随后用户主动交互（如恢复播放/点“听到这里了”）：规则失效
        let resumedAt = pausedAt.addingTimeInterval(60)
        tracker.noteInteraction(bookKey: "b", anchor: ahead, sentence: "后续剧情。", at: resumedAt)
        XCTAssertNil(
            tracker.record(bookKey: "b")?.confirmedAnchorForCompanion(
                currentAnchor: ahead, isPlaying: true, followsPlayback: true, now: resumedAt.addingTimeInterval(5)
            )
        )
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

    func testVisibleInsightsDoesNotMergeUnrevealedCurrentChapterAlias() {
        let insights = [
            PureReadChapterInsight(
                chapterIndex: 0, chapterTitle: "第一章", summary: "s",
                characters: [.init(name: "张三", names: ["老张"]), .init(name: "夜枭")],
                sourceFingerprint: "a"
            ),
            PureReadChapterInsight(
                chapterIndex: 5, chapterTitle: "第六章", summary: "真相揭晓",
                characters: [.init(name: "张三", names: ["老张", "夜枭", "青衣客"], identity: "夜枭真身", actions: "摘下面具")],
                sourceFingerprint: "b"
            )
        ]
        let readPrefix = "张三与老张走进酒楼，看见屋顶上的夜枭和青衣客。"
        let fullText = readPrefix + "到了密室，夜枭摘下面具，原来夜枭和青衣客都是张三。"

        // 未读到真相揭晓前：已确立的旧别名「老张」仍归属「张三」，但新揭晓的「夜枭」「青衣客」绝不得与「张三」合并。
        let partialVisible = PureReadCharacterLookup.visibleInsights(
            insights,
            anchor: .init(chapterIndex: 5, charOffset: readPrefix.count),
            currentText: fullText
        )
        let partialIndex = PureReadCharacterIndex(insights: partialVisible)
        let zhang = partialIndex.identities(matching: "张三").first
        let yexiao = partialIndex.identities(matching: "夜枭").first
        let qingyi = partialIndex.identities(matching: "青衣客").first

        XCTAssertEqual(zhang?.name, "张三")
        XCTAssertTrue(zhang?.allNames.contains("老张") == true)
        XCTAssertFalse(zhang?.allNames.contains("夜枭") == true)
        XCTAssertFalse(zhang?.allNames.contains("青衣客") == true)
        XCTAssertEqual(yexiao?.name, "夜枭")
        XCTAssertFalse(yexiao?.allNames.contains("张三") == true)
        XCTAssertEqual(qingyi?.name, "青衣客")
        XCTAssertFalse(qingyi?.allNames.contains("张三") == true)

        // 整章读完后：真相已揭晓，身份允许正常合并。
        let fullVisible = PureReadCharacterLookup.visibleInsights(
            insights,
            anchor: .init(chapterIndex: 5, charOffset: fullText.count),
            currentText: fullText
        )
        let fullIndex = PureReadCharacterIndex(insights: fullVisible)
        XCTAssertEqual(fullIndex.identities(matching: "夜枭").first?.name, "张三")
        XCTAssertEqual(fullIndex.identities(matching: "青衣客").first?.name, "张三")
    }

    func testVisibleInsightsDoesNotFalseMergeViaSharedNonCanonicalAlias() {
        let insights = [
            PureReadChapterInsight(
                chapterIndex: 0, chapterTitle: "1", summary: "s",
                characters: [.init(name: "李云", names: ["李公子"])],
                sourceFingerprint: "a"
            ),
            PureReadChapterInsight(
                chapterIndex: 1, chapterTitle: "2", summary: "s",
                characters: [.init(name: "李风", names: ["李公子"])],
                sourceFingerprint: "b"
            ),
            PureReadChapterInsight(
                chapterIndex: 3, chapterTitle: "4", summary: "s",
                characters: [.init(name: "李风", names: ["李公子"])],
                sourceFingerprint: "c"
            )
        ]
        let read = "李公子笑了笑。"
        let visible = PureReadCharacterLookup.visibleInsights(
            insights,
            anchor: .init(chapterIndex: 3, charOffset: read.count),
            currentText: read + "李风推门而出。"
        )
        let index = PureReadCharacterIndex(insights: visible)
        XCTAssertEqual(index.identities(matching: "李公子").count, 2, "共用非规范称呼在未读完当前章时不得误合并两位人物")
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
        XCTAssertEqual(PureReadCitedAnswer.parse("刚才发生了冲突。\n【追").body, "刚才发生了冲突。")
    }

    func testParsesCitationsAndFollowUpsCleanly() {
        let raw = """
        克莱恩刚刚晋升为占卜家[^1]。
        【引用】
        [^1] [C5] 第六章｜魔药入口微凉
        【追问】
        1. 占卜家有哪些具体能力？
        - 邓恩为什么选这条途径？
        3. 接下来还缺哪些魔药材料？
        4. 超出上限的第四条应被忽略
        """
        let parsed = PureReadCitedAnswer.parse(raw)
        XCTAssertEqual(parsed.body, "克莱恩刚刚晋升为占卜家¹。")
        XCTAssertEqual(parsed.citations.count, 1)
        XCTAssertEqual(parsed.followUps, [
            "占卜家有哪些具体能力？",
            "邓恩为什么选这条途径？",
            "接下来还缺哪些魔药材料？"
        ])
    }

    func testParsesFollowUpsWithoutCitations() {
        let raw = "目前没有更多直接证据。\n【追问】\n• 之前哪章提过这封信？\n• 他和管家是什么关系？"
        let parsed = PureReadCitedAnswer.parse(raw)
        XCTAssertEqual(parsed.body, "目前没有更多直接证据。")
        XCTAssertTrue(parsed.citations.isEmpty)
        XCTAssertEqual(parsed.followUps, ["之前哪章提过这封信？", "他和管家是什么关系？"])
    }

    func testCitationLineWithPipeInChapterTitleParsesAndVerifiesCleanly() throws {
        // 1. 直接解析原始/历史引用行（含全角「｜」与半角「|」）
        let fullWidth = try XCTUnwrap(PureReadCitedAnswer.parseCitationLine("[^1] [C11] 第12章｜暴雨夜｜雨水打在窗棂上"))
        XCTAssertEqual(fullWidth.id, 1)
        XCTAssertEqual(fullWidth.chapterIndex, 11)
        XCTAssertEqual(fullWidth.chapter, "第12章｜暴雨夜")
        XCTAssertEqual(fullWidth.quote, "雨水打在窗棂上")

        let asciiPipe = try XCTUnwrap(PureReadCitedAnswer.parseCitationLine("[^2] [C0] 卷一 | 初入江湖｜少年背剑出门"))
        XCTAssertEqual(asciiPipe.id, 2)
        XCTAssertEqual(asciiPipe.chapterIndex, 0)
        XCTAssertEqual(asciiPipe.chapter, "卷一 | 初入江湖")
        XCTAssertEqual(asciiPipe.quote, "少年背剑出门")

        let legacyAscii = try XCTUnwrap(PureReadCitedAnswer.parseCitationLine("[^3] 卷一 | 初入江湖 | 少年背剑出门"))
        XCTAssertEqual(legacyAscii.chapter, "卷一 | 初入江湖")
        XCTAssertEqual(legacyAscii.quote, "少年背剑出门")

        // 2. 经 verifiedCitationSection 校验后，标题竖线被清洗，原句仍能精确回跳原文
        let answer = """
        夜雨骤起[^1]，少年启程[^2]。
        【引用】
        [^1] [C11] 第12章｜暴雨夜｜雨水打在窗棂上
        [^2] [C0] 卷一 | 初入江湖｜少年背剑出门
        """
        let evidence: [PureReadAnchoredContext.Segment] = [
            .init(chapterIndex: 11, chapterTitle: "第12章｜暴雨夜", text: "屋外雨水打在窗棂上，声如急鼓。"),
            .init(chapterIndex: 0, chapterTitle: "卷一 | 初入江湖", text: "天色微明，少年背剑出门。")
        ]
        let section = try XCTUnwrap(PureReadCompanionTools.verifiedCitationSection(
            in: answer, messages: [], initialEvidence: evidence
        ))
        let parsed = PureReadCitedAnswer.parse("夜雨骤起[^1]，少年启程[^2]。" + section, linkMarkers: true)
        XCTAssertEqual(parsed.citations.count, 2)
        XCTAssertEqual(parsed.citations[0].chapterIndex, 11)
        XCTAssertEqual(parsed.citations[0].chapter, "第12章·暴雨夜")
        XCTAssertEqual(parsed.citations[0].quote, "雨水打在窗棂上")
        XCTAssertNotNil(PureReadCitedAnswer.quoteRange(parsed.citations[0].quote, in: evidence[0].text))
        XCTAssertEqual(parsed.citations[1].chapterIndex, 0)
        XCTAssertEqual(parsed.citations[1].chapter, "卷一 · 初入江湖")
        XCTAssertEqual(parsed.citations[1].quote, "少年背剑出门")
        XCTAssertNotNil(PureReadCitedAnswer.quoteRange(parsed.citations[1].quote, in: evidence[1].text))
    }

    func testCitationBufferAndVerifiedTailPreserveBothCitationsAndFollowUps() throws {
        let fullAnswer = """
        克莱恩晋升为占卜家[^1]。
        【引用】
        [^1] [C5] 第六章｜魔药入口微凉
        【追问】
        1. 占卜家有哪些能力？
        2. 邓恩为什么推荐这条途径？
        """
        var buffer = PureReadCompanionTools.CitationBuffer()
        var streamedBody = ""
        for ch in fullAnswer {
            streamedBody += buffer.bodyDelta(String(ch))
        }
        streamedBody += buffer.flushPending()
        XCTAssertEqual(streamedBody.trimmingCharacters(in: .whitespacesAndNewlines), "克莱恩晋升为占卜家[^1]。")

        let evidence: [PureReadAnchoredContext.Segment] = [
            .init(chapterIndex: 5, chapterTitle: "第六章", text: "魔药入口微凉，随后化作星辉。")
        ]
        let verified = try XCTUnwrap(PureReadCompanionTools.verifiedCitationSection(
            in: fullAnswer, messages: [], initialEvidence: evidence
        ))
        let followUps = try XCTUnwrap(PureReadCompanionTools.preservedFollowUpSection(in: fullAnswer))
        let assembled = streamedBody + verified + followUps
        let parsed = PureReadCitedAnswer.parse(assembled)

        XCTAssertEqual(parsed.body, "克莱恩晋升为占卜家¹。")
        XCTAssertEqual(parsed.citations.count, 1)
        XCTAssertEqual(parsed.citations.first?.quote, "魔药入口微凉")
        XCTAssertEqual(parsed.followUps, ["占卜家有哪些能力？", "邓恩为什么推荐这条途径？"])
    }

    func testWebFooterNeverMisparsedAsFollowUpOrDropped() {
        let footers = [
            "网页来源　[example.org](https://example.org/history)",
            "联网检索 · 未找到可靠来源",
            "联网检索失败，未使用网页资料"
        ]
        for footer in footers {
            // 场景 A：无引用，联网页脚出现在【追问】之后（历史落盘兼容）
            let afterFollowUps = """
            唐代科举分常科与制科。
            【追问】
            1. 进士科主要考什么？
            2. 明经科为何地位稍低？
            3. 放榜后有哪些仪式？

            \(footer)
            """
            let parsedA = PureReadCitedAnswer.parse(afterFollowUps)
            XCTAssertTrue(parsedA.body.contains(footer), "联网页脚不应被吞掉：\(footer)")
            XCTAssertEqual(parsedA.followUps, ["进士科主要考什么？", "明经科为何地位稍低？", "放榜后有哪些仪式？"])
            XCTAssertFalse(parsedA.followUps.contains(footer), "联网状态行绝不能被当成追问按钮：\(footer)")

            // 场景 B：有引用 + 有追问，联网页脚在正文末尾
            let beforeSections = """
            唐代科举分常科与制科[^1]。

            \(footer)
            【引用】
            [^1] [C0] 第一章｜长安春试将近
            【追问】
            - 主角准备考哪一科？
            """
            let parsedB = PureReadCitedAnswer.parse(beforeSections)
            XCTAssertTrue(parsedB.body.contains(footer), "正文中联网页脚应完整保留：\(footer)")
            XCTAssertEqual(parsedB.citations.count, 1)
            XCTAssertEqual(parsedB.followUps, ["主角准备考哪一科？"])
        }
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

        // 上下文校验：兼容 一/不 变调、轻声、未改多音字回落、数字声调与单变更字读音
        XCTAssertTrue(PureReadPinyin.matches(word: "一行人", replacement: "一形人", reading: "yì xíng rén"))
        XCTAssertTrue(PureReadPinyin.matches(word: "不着调", replacement: "不灼调", reading: "bú zhuó diào"))
        XCTAssertTrue(PureReadPinyin.matches(word: "大夫", replacement: "代夫", reading: "dài fu"))
        XCTAssertTrue(PureReadPinyin.matches(word: "鲜为人知", replacement: "显为人知", reading: "xiǎn wéi rén zhī"))
        XCTAssertTrue(PureReadPinyin.matches(word: "银行", replacement: "银航", reading: "háng"))
        XCTAssertTrue(PureReadPinyin.matches(word: "行长", replacement: "航掌", reading: "hang2 zhang3"))
        // 变更字声调或音节错误必须依然严格拒绝
        XCTAssertFalse(PureReadPinyin.matches(word: "更加", replacement: "亘加", reading: "gèng jiā"))
        XCTAssertFalse(PureReadPinyin.matches(word: "着迷", replacement: "招迷", reading: "zháo mí"))
        XCTAssertFalse(PureReadPinyin.matches(word: "行长", replacement: "航掌", reading: "hang zhang"))

        // 含标点词与轻声变更字（允许同音节第一声）不再误杀；非第一声与错音仍拒绝
        XCTAssertTrue(PureReadPinyin.matches(word: "布行、酒楼", replacement: "布航、酒楼", reading: "bù háng jiǔ lóu"))
        XCTAssertTrue(PureReadPinyin.matches(word: "哭丧着脸", replacement: "哭桑着脸", reading: "kū sang zhe liǎn"))
        XCTAssertFalse(PureReadPinyin.matches(word: "哭丧着脸", replacement: "哭嗓着脸", reading: "kū sang zhe liǎn"))
        XCTAssertFalse(PureReadPinyin.matches(word: "布行、酒楼", replacement: "布航，酒楼", reading: "bù háng jiǔ lóu"))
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
