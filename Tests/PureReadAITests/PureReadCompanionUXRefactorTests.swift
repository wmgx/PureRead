import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

final class PureReadCompanionUXRefactorTests: XCTestCase {

    // MARK: - 1. buildPrompt preserves custom multi-chapter userQuestion for .summary and .characters

    // MARK: - 2. Loose relation parsing (name/alias/embedded target + relaxed confidence + invalid ID rejection)

    // MARK: - 3. Bio anti-degradation & legacy English predicate sanitization

    // MARK: - 4. Markdown plainPreviewText strips formatting symbols & cite URLs cleanly

    func testAskHistoryRoundTripsRawAnswersAndReadingAnchors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PureReadInsightStore(rootURL: root)
        let turn = PureReadAskTurn(
            question: "刚才发生了什么",
            answer: "刘亨去典当行。[^1]\n\n【引用】\n[^1] 第20章｜小爷到了典当行",
            anchor: .init(chapterIndex: 19, charOffset: 477), createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            reference: .passage("小爷到了典当行")
        )
        let session = PureReadAskSession()
        try await store.createAskSession(session, bookKey: "一本书")
        try await store.appendAskTurn(turn, sessionID: session.id, bookKey: "一本书")

        try await store.setWebSearch(true, sessionID: session.id, bookKey: "一本书")
        let reopened = PureReadInsightStore(rootURL: root)
        let saved = try await reopened.askHistory(bookKey: "一本书")
        let other = try await reopened.askHistory(bookKey: "另一本书")
        XCTAssertEqual(saved.turns(in: session.id), [turn])
        XCTAssertEqual(saved.sessions.first?.webSearchEnabled, true)
        XCTAssertTrue(other.sessions.isEmpty)
        try await reopened.deleteAskTurn(id: turn.id, sessionID: session.id, bookKey: "一本书")
        let afterDeletion = try await reopened.askHistory(bookKey: "一本书")
        XCTAssertTrue(afterDeletion.turns(in: session.id).isEmpty)
    }

    func testLegacyAskHistoryMigratesToOneSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookKey = "旧书"
        let dir = root.appendingPathComponent(PureReadInsightStore.safeName(bookKey))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let anchor = PureReadReadingAnchor(chapterIndex: 7, charOffset: 300)
        let first = PureReadAskTurn(question: "第一问", answer: "第一答", anchor: anchor, createdAt: Date(timeIntervalSince1970: 100))
        let last = PureReadAskTurn(question: "第二问", answer: "第二答", anchor: anchor, createdAt: Date(timeIntervalSince1970: 200))
        let recap = PureReadAskTurn(
            question: "续读回顾 · 最近几章", answer: "回顾内容", anchor: anchor,
            createdAt: Date(timeIntervalSince1970: 150)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode([last, recap, first]).write(to: dir.appendingPathComponent("ask-history.json"))

        let store = PureReadInsightStore(rootURL: root)
        let migrated = try await store.askHistory(bookKey: bookKey)
        let session = try XCTUnwrap(migrated.sessions.first)
        XCTAssertEqual(migrated.sessions.count, 1)
        XCTAssertEqual(session.title, "之前的对话")
        XCTAssertNil(session.webSearchEnabled)
        XCTAssertNil(session.turns.first?.reference)
        XCTAssertEqual(session.turns, [first, last])
        XCTAssertEqual(session.updatedAt, last.createdAt)
        XCTAssertEqual(migrated.recaps, [recap])
        let reopened = try await PureReadInsightStore(rootURL: root).askHistory(bookKey: bookKey)
        XCTAssertEqual(reopened.sessions, [session])
    }

    func testAskPlannerOnlyIncludesSelectedSessionTurns() async {
        let anchor = PureReadReadingAnchor(chapterIndex: 0, charOffset: 30)
        let current = PureReadAskSession(turns: [.init(question: "当前会话问题", answer: "当前会话回答", anchor: anchor)])
        let previous = PureReadAskSession(turns: [.init(question: "其他会话问题", answer: "其他会话回答", anchor: anchor)])
        var history = PureReadAskHistory()
        history.sessions = [previous, current]
        let source = PureReadChapterSource(bookTitle: "测试书", chapterTitles: ["第一章"]) { _ in nil }
        let prompt = await PureReadAskPlanner.build(
            question: "追问", source: source, anchor: anchor, genre: nil, insights: [],
            currentChapterText: nil, history: history.turns(in: current.id)
        )
        XCTAssertTrue(prompt.user.contains("当前会话问题"))
        XCTAssertFalse(prompt.user.contains("其他会话问题"))
    }

    func testSelectedPassageCanUseChatCharts() async {
        let prompt = await PureReadAskPlanner.build(
            question: "画出人物关系图和时间线", selection: "七叔送她过江。",
            source: .init(bookTitle: "雾津", chapterTitles: ["渡口"]) { _ in nil },
            anchor: .init(chapterIndex: 0, charOffset: 7), genre: nil, insights: [],
            currentChapterText: "七叔送她过江。", usesTools: true
        )
        XCTAssertTrue(prompt.system.contains("render_relation_graph"))
        XCTAssertTrue(prompt.system.contains("render_timeline"))
        XCTAssertFalse(prompt.system.contains("不绘图"))
    }

    func testSessionRelativeTimeUsesWholeUnitsAndCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 12, day: 7, hour: 12)))
        func label(secondsAgo: TimeInterval) -> String {
            PureReadAskSession(updatedAt: now.addingTimeInterval(-secondsAgo))
                .relativeUpdateLabel(now: now, calendar: calendar)
        }

        XCTAssertEqual(label(secondsAgo: 59), "刚刚")
        XCTAssertEqual(label(secondsAgo: 243), "4 分钟前")
        XCTAssertEqual(label(secondsAgo: 7_250), "2 小时前")
        XCTAssertEqual(label(secondsAgo: 86_400), "昨天")
        XCTAssertEqual(label(secondsAgo: 172_800), "2 天前")
        XCTAssertEqual(label(secondsAgo: 604_800), "11月30日")
    }

    func testMarkdownPlainPreviewTextStripsFormattingAndCiteLinksCleanly() {
        let raw = """
        ### 剧情概览
        > **韩立**在[第3章·原话↗](pureread://cite?ord=2048&seq=0&q=小绿瓶)中发现`掌天瓶`能催熟灵草，随后~~放弃~~改变了离开山谷的计划。

        - **关键推进**：与*墨大夫*暗中周旋
        """

        let preview = PureReadMarkdownParser.plainPreviewText(raw)
        XCTAssertFalse(preview.contains("###"))
        XCTAssertFalse(preview.contains("**"))
        XCTAssertFalse(preview.contains("~~"))
        XCTAssertFalse(preview.contains("`"))
        XCTAssertFalse(preview.contains("pureread://"))
        XCTAssertTrue(preview.contains("剧情概览"))
        XCTAssertTrue(preview.contains("韩立"))
        XCTAssertTrue(preview.contains("第3章·原话↗"))
        XCTAssertTrue(preview.contains("掌天瓶"))
        XCTAssertTrue(preview.contains("墨大夫"))
    }

    func testAskTurnReasoningPinReplaceAndTruncatePersistCleanly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PureReadInsightStore(rootURL: root)
        let anchor = PureReadReadingAnchor(chapterIndex: 5, charOffset: 120)
        let t1 = PureReadAskTurn(
            question: "第一问\n换行测试", answer: "初版回答", reasoning: "先核对前文人物关系",
            thinkingDuration: 3.2, anchor: anchor, createdAt: Date(timeIntervalSince1970: 100)
        )
        let t2 = PureReadAskTurn(
            question: "第二问", answer: "第二答", anchor: anchor, createdAt: Date(timeIntervalSince1970: 200)
        )
        let t3 = PureReadAskTurn(
            question: "第三问", answer: "第三答", anchor: anchor, createdAt: Date(timeIntervalSince1970: 300)
        )
        var session = PureReadAskSession(createdAt: t1.createdAt)
        session.append(t1)
        XCTAssertEqual(session.title, "第一问 换行测试")
        try await store.createAskSession(session, bookKey: "测试书")
        try await store.appendAskTurn(t2, sessionID: session.id, bookKey: "测试书")
        try await store.appendAskTurn(t3, sessionID: session.id, bookKey: "测试书")
        try await store.setPinned(true, sessionID: session.id, bookKey: "测试书")

        var regenerated = t3
        regenerated.answer = "重新生成的第三答"
        regenerated.reasoning = "补充检索第4章"
        regenerated.thinkingDuration = 2.0
        try await store.replaceAskTurn(regenerated, sessionID: session.id, bookKey: "测试书")

        let afterReplace = try await PureReadInsightStore(rootURL: root).askHistory(bookKey: "测试书")
        let savedSession = try XCTUnwrap(afterReplace.sessions.first)
        XCTAssertTrue(savedSession.pinned)
        XCTAssertEqual(savedSession.turns.count, 3)
        XCTAssertEqual(savedSession.turns[0].reasoning, "先核对前文人物关系")
        XCTAssertEqual(savedSession.turns[0].thinkingDuration, 3.2)
        XCTAssertEqual(savedSession.turns[2].answer, "重新生成的第三答")
        XCTAssertEqual(savedSession.turns[2].reasoning, "补充检索第4章")

        // 编辑第二问时截断第二问及后续回复
        try await store.truncateAskTurns(from: t2.id, sessionID: session.id, bookKey: "测试书")
        let afterTruncate = try await PureReadInsightStore(rootURL: root).askHistory(bookKey: "测试书")
        XCTAssertEqual(afterTruncate.turns(in: session.id).map(\.id), [t1.id])
    }

    // MARK: - 5. PureReadAIService single-book & global reset preserve config & usage ledger

}
