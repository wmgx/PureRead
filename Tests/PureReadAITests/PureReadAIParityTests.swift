import CryptoKit
import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

private struct ParityMockBook: PureReadBookIdentity {
    var bookUrl: String
    var name: String
    var author: String
}

private final class ParityMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    static let handlerBox = LockedBox<Handler?>(nil)
    static let requestCountBox = LockedBox<Int>(0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCountBox.withLock { $0 += 1 }
        guard let handler = Self.handlerBox.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PureReadAIParityTests: XCTestCase {
    private func makeTestStack() throws -> (dir: URL, stack: PureReadStorageStack) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAIParity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("parity.sqlite"))
        return (dir, stack)
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: - Pillar 1: Canonical Book Key & Multi-Session Chat Persistence

    func testCanonicalBookKeyDeterminismNormalizationAndFallback() {
        let keyA = PureReadAIService.canonicalBookKey(
            bookName: "诡秘之主",
            author: "爱潜水的乌贼",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        let keyB = PureReadAIService.canonicalBookKey(
            bookName: "  诡秘之主 \n",
            author: " 爱潜水的乌贼 ",
            fallbackBookUrl: "https://source-b.example/book/999"
        )
        XCTAssertEqual(keyA, keyB, "同名同作者换源后规范主键必须保持一致")
        XCTAssertEqual(keyA.count, 64, "应为 64 位小写 SHA256 十六进制字符串")

        let diffAuthor = PureReadAIService.canonicalBookKey(
            bookName: "诡秘之主",
            author: "其他作者",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        XCTAssertNotEqual(keyA, diffAuthor)

        let fallback1 = PureReadAIService.canonicalBookKey(
            bookName: "   ",
            author: "爱潜水的乌贼",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        let fallback2 = PureReadAIService.canonicalBookKey(
            bookName: "",
            author: "",
            fallbackBookUrl: "https://source-b.example/book/2"
        )
        XCTAssertNotEqual(fallback1, fallback2, "书名为空时应回退至 fallbackBookUrl")
        XCTAssertEqual(
            fallback1,
            PureReadBookWiki.canonicalBookKey(bookName: "", author: "", fallbackBookUrl: "https://source-a.example/book/1")
        )
    }

    func testMultiSessionPersistenceCapsDeletionAndLegacyFallbackMigration() async throws {
        let (dir, stack) = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = PureReadAIService(kvStore: stack.kv)

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. 构造 35 个会话，其中最新会话包含 75 条消息 -> 保存后应截断为最新 30 个会话、每个会话最新 60 条消息
        var sessions: [PureReadAIChatSession] = []
        for i in 0..<35 {
            var msgs: [PureReadAIChatMessage] = []
            if i == 34 {
                for m in 0..<75 {
                    msgs.append(PureReadAIChatMessage(
                        role: m % 2 == 0 ? "user" : "assistant",
                        text: "msg-\(m)",
                        reasoning: m % 2 == 1 ? "think-\(m)" : nil,
                        citations: m == 74 ? [PureReadWebCitation(title: "史记", snippet: "注记", url: "https://zh.wikipedia.org/wiki/史记")] : [],
                        createdAt: baseDate.addingTimeInterval(Double(m))
                    ))
                }
            } else {
                msgs.append(PureReadAIChatMessage(role: "user", text: "hi-\(i)", createdAt: baseDate.addingTimeInterval(Double(i))))
            }
            sessions.append(PureReadAIChatSession(
                title: "会话 \(i)",
                createdAt: baseDate.addingTimeInterval(Double(i * 10)),
                updatedAt: baseDate.addingTimeInterval(Double(i * 100)),
                messages: msgs
            ))
        }

        try await service.saveChatSessions(
            sessions,
            bookName: "雪中悍刀行",
            author: "烽火戏诸侯",
            bookUrl: "https://src1.example/xz"
        )

        // 换源后使用不同 bookUrl 读取，仍命中规范主键
        let loaded = await service.loadChatSessions(
            bookName: "雪中悍刀行",
            author: "烽火戏诸侯",
            bookUrl: "https://src2.example/xz-new"
        )
        XCTAssertEqual(loaded.count, 30)
        XCTAssertEqual(loaded.first?.title, "会话 34")
        XCTAssertEqual(loaded.last?.title, "会话 5")
        XCTAssertEqual(loaded.first?.messages.count, 60)
        XCTAssertEqual(loaded.first?.messages.first?.text, "msg-15")
        XCTAssertEqual(loaded.first?.messages.last?.text, "msg-74")
        XCTAssertEqual(loaded.first?.messages.last?.citations.count, 1)

        // 2. 删除单个会话
        let toDelete = try XCTUnwrap(loaded.first?.id)
        try await service.deleteChatSession(
            id: toDelete,
            bookName: "雪中悍刀行",
            author: "烽火戏诸侯",
            bookUrl: "https://src2.example/xz-new"
        )
        let afterDelete = await service.loadChatSessions(
            bookName: "雪中悍刀行",
            author: "烽火戏诸侯",
            bookUrl: "https://src2.example/xz-new"
        )
        XCTAssertEqual(afterDelete.count, 29)
        XCTAssertFalse(afterDelete.contains { $0.id == toDelete })

        // 3. 旧 bookUrl 键写入后，通过真实书名+作者加载时自动回退并透明迁移至规范主键
        let legacySession = PureReadAIChatSession(
            title: "旧源讨论",
            messages: [PureReadAIChatMessage(role: "user", text: "旧问题")]
        )
        try await service.saveChatSessions(
            [legacySession],
            bookName: "",
            author: "",
            bookUrl: "https://legacy.example/book-old"
        )
        let migrated = await service.loadChatSessions(
            bookName: "庆余年",
            author: "猫腻",
            bookUrl: "https://legacy.example/book-old"
        )
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.title, "旧源讨论")
        XCTAssertEqual(
            migrated.first?.bookKey,
            PureReadAIService.canonicalBookKey(bookName: "庆余年", author: "猫腻", fallbackBookUrl: "https://legacy.example/book-old")
        )
        // 验证迁移后换新 URL 也能读到且旧键已清理
        let fromNewURL = await service.loadChatSessions(
            bookName: "庆余年",
            author: "猫腻",
            bookUrl: "https://brand-new.example/qyn"
        )
        XCTAssertEqual(fromNewURL.count, 1)
        XCTAssertEqual(fromNewURL.first?.id, legacySession.id)
    }

    func testMigrateChatAndExplainCacheBetweenBookUrls() async throws {
        let (dir, stack) = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = makeMockSession()
        let service = PureReadAIService(kvStore: stack.kv, session: session)

        let oldKey = await service.loadAPIKey()
        try await service.saveAPIKey("sk-parity-migrate")
        defer { Task { try? await service.saveAPIKey(oldKey) } }

        // 先在旧 URL（书名为空，写入旧 URL 键）下存储聊天会话和选句释义缓存
        let oldBook = ParityMockBook(bookUrl: "https://old-host.example/b1", name: "", author: "")
        let oldSession = PureReadAIChatSession(
            title: "旧书源对话",
            messages: [PureReadAIChatMessage(role: "user", text: "谁是太傅？")]
        )
        try await service.saveChatSessions([oldSession], bookName: "", author: "", bookUrl: oldBook.bookUrl)

        ParityMockURLProtocol.requestCountBox.value = 0
        ParityMockURLProtocol.handlerBox.value = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let sse = """
            data: {"choices":[{"delta":{"content":"{\\"brief\\":\\"古代三公之一\\",\\"detail\\":\\"太傅为辅佐君主之重臣。\\",\\"historicalOrContextNote\\":\\"始于周代\\"}"}}]}

            data: [DONE]

            """
            return (response, Data(sse.utf8))
        }

        let firstExplain = try await service.explainSelectionStructured(
            book: oldBook,
            chapterTitle: "第一章",
            selection: "太傅",
            surroundingContext: "太傅步入朝堂。"
        )
        XCTAssertEqual(firstExplain.brief, "古代三公之一")
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, 1)

        // 迁移到新书源 URL + 规范书名/作者
        await service.migrateChatAndExplainCache(
            fromBookUrl: oldBook.bookUrl,
            toBookUrl: "https://new-host.example/b1-mirror",
            bookName: "大明风华",
            author: "莲静竹衣"
        )

        let migratedSessions = await service.loadChatSessions(
            bookName: "大明风华",
            author: "莲静竹衣",
            bookUrl: "https://new-host.example/b1-mirror"
        )
        XCTAssertEqual(migratedSessions.count, 1)
        XCTAssertEqual(migratedSessions.first?.id, oldSession.id)

        // 命中迁移后的释义缓存，不应再次发网络请求
        let newBook = ParityMockBook(bookUrl: "https://new-host.example/b1-mirror", name: "大明风华", author: "莲静竹衣")
        let cachedExplain = try await service.explainSelectionStructured(
            book: newBook,
            chapterTitle: "第一章",
            selection: "太傅",
            surroundingContext: "太傅步入朝堂。",
            forceRefresh: false
        )
        XCTAssertEqual(cachedExplain.brief, "古代三公之一")
        XCTAssertEqual(cachedExplain.historicalOrContextNote, "始于周代")
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, 1, "迁移后应直接命中释义缓存")
    }

    // MARK: - Pillar 2: Wiki Model Upgrades (Lore, Foreshadowing, Anti-Spoiler, Merge/Rename/Delete, JobManager, EnrichLore)

    func testBackwardCompatibleWikiAndCharacterDecoding() throws {
        let legacyCharacterJSON = """
        {
          "name": "林远",
          "aliases": ["阿远"],
          "roleTitle": "书生",
          "faction": "青山社",
          "summary": "温润如玉的游历书生",
          "firstSeenChapterIndex": 1,
          "appearanceChapterIndices": [1, 4, 7],
          "relations": [{"targetName": "沈墨", "label": "好友"}]
        }
        """
        let decodedChar = try JSONDecoder().decode(PureReadCharacterProfile.self, from: Data(legacyCharacterJSON.utf8))
        XCTAssertEqual(decodedChar.name, "林远")
        XCTAssertEqual(decodedChar.roleTier, "")
        XCTAssertEqual(decodedChar.personality, "")
        XCTAssertEqual(decodedChar.lastUpdatedChapterIndex, 7)

        let legacyWikiJSON = """
        {
          "bookUrl": "book://legacy-v1",
          "analyzedChapterIndices": [0, 1],
          "characters": [\(legacyCharacterJSON)],
          "digests": [],
          "updatedAt": 0
        }
        """
        let decodedWiki = try JSONDecoder().decode(PureReadBookWiki.self, from: Data(legacyWikiJSON.utf8))
        XCTAssertEqual(decodedWiki.characters.count, 1)
        XCTAssertTrue(decodedWiki.lore.isEmpty)
        XCTAssertTrue(decodedWiki.foreshadowings.isEmpty)

        // 验证 WorldLoreCategory 原始值及中英文归一化
        XCTAssertEqual(PureReadWorldLoreCategory.faction.rawValue, "势力")
        XCTAssertEqual(PureReadWorldLoreCategory.location.rawValue, "地点")
        XCTAssertEqual(PureReadWorldLoreCategory.system.rawValue, "体系")
        XCTAssertEqual(PureReadWorldLoreCategory.item.rawValue, "器物")
        XCTAssertEqual(PureReadWorldLoreCategory.concept.rawValue, "设定")
        XCTAssertEqual(PureReadWorldLoreCategory.normalize("faction"), .faction)
        XCTAssertEqual(PureReadWorldLoreCategory.normalize("法宝"), .item)
    }

    func testWikiAntiSpoilerVisibilityAndForeshadowingClamping() {
        let earlyChar = PureReadCharacterProfile(
            name: "林远",
            summary: "早期初出茅庐。",
            firstSeenChapterIndex: 0,
            lastUpdatedChapterIndex: 3,
            appearanceChapterIndices: [0, 2, 3],
            relations: [PureReadCharacterRelation(targetName: "沈墨", label: "好友")]
        )
        let backtrackedChar = PureReadCharacterProfile(
            name: "沈墨",
            summary: "第十章揭示其真实身份竟是前朝皇子。",
            firstSeenChapterIndex: 1,
            lastUpdatedChapterIndex: 10,
            appearanceChapterIndices: [1, 3, 10],
            relations: [PureReadCharacterRelation(targetName: "皇帝", label: "宿敌")]
        )
        let futureChar = PureReadCharacterProfile(
            name: "萧寒",
            summary: "后期登场的剑客。",
            firstSeenChapterIndex: 8,
            lastUpdatedChapterIndex: 9,
            appearanceChapterIndices: [8, 9]
        )

        let earlyLore = PureReadWorldLoreCard(
            name: "青山社",
            category: .faction,
            summary: "读书人雅集之所。",
            firstSeenChapterIndex: 0,
            lastUpdatedChapterIndex: 2,
            appearanceChapterIndices: [0, 2]
        )
        let backtrackedLore = PureReadWorldLoreCard(
            name: "断魂玉",
            category: .item,
            summary: "第十五章发现其为开启皇陵的钥匙。",
            firstSeenChapterIndex: 2,
            lastUpdatedChapterIndex: 15,
            appearanceChapterIndices: [2, 4, 15]
        )
        let futureLore = PureReadWorldLoreCard(
            name: "九幽境",
            category: .location,
            summary: "后期秘境。",
            firstSeenChapterIndex: 12,
            lastUpdatedChapterIndex: 12,
            appearanceChapterIndices: [12]
        )

        let fResolvedEarly = PureReadForeshadowingThread(
            title: "密信落款",
            summary: "第一章的密信签名在第四章揭晓。",
            plantedChapterIndex: 0,
            resolvedChapterIndex: 3,
            isResolved: true
        )
        let fResolvedFuture = PureReadForeshadowingThread(
            title: "玉佩来历",
            summary: "第二章出现的玉佩在第二十章回收。",
            plantedChapterIndex: 1,
            resolvedChapterIndex: 20,
            isResolved: true
        )
        let fResolvedUnknownChapter = PureReadForeshadowingThread(
            title: "黑衣人身份",
            summary: "已标记回收但缺回收章号。",
            plantedChapterIndex: 2,
            resolvedChapterIndex: nil,
            isResolved: true
        )
        let fPlantedFuture = PureReadForeshadowingThread(
            title: "北境叛乱",
            summary: "第九章才埋设。",
            plantedChapterIndex: 8,
            resolvedChapterIndex: nil,
            isResolved: false
        )

        let wiki = PureReadBookWiki(
            bookUrl: "book://anti-spoiler",
            characters: [earlyChar, backtrackedChar, futureChar],
            lore: [earlyLore, backtrackedLore, futureLore],
            foreshadowings: [fResolvedEarly, fResolvedFuture, fResolvedUnknownChapter, fPlantedFuture]
        )

        // 当前读者回退到第 5 章（index = 4）
        let visibleChars = wiki.visibleCharacters(maxChapterIndex: 4)
        XCTAssertEqual(visibleChars.map(\.name), ["林远", "沈墨"], "未出场的萧寒必须被过滤")
        let visibleEarly = try! XCTUnwrap(visibleChars.first { $0.name == "林远" })
        XCTAssertEqual(visibleEarly.summary, "早期初出茅庐。")
        XCTAssertEqual(visibleEarly.relations.count, 1)

        let visibleBacktracked = try! XCTUnwrap(visibleChars.first { $0.name == "沈墨" })
        XCTAssertEqual(visibleBacktracked.summary, PureReadBookWiki.antiSpoilerMaskedSummary)
        XCTAssertEqual(visibleBacktracked.appearanceChapterIndices, [1, 3], "未来出场章 10 必须隐藏")
        XCTAssertTrue(visibleBacktracked.relations.isEmpty, "回退时必须隐藏后续关系")

        let visibleLore = wiki.visibleLore(maxChapterIndex: 4)
        XCTAssertEqual(visibleLore.map(\.name), ["青山社", "断魂玉"])
        let maskedLore = try! XCTUnwrap(visibleLore.first { $0.name == "断魂玉" })
        XCTAssertEqual(maskedLore.summary, PureReadBookWiki.antiSpoilerMaskedSummary)
        XCTAssertEqual(maskedLore.appearanceChapterIndices, [2, 4])

        let visibleThreads = wiki.visibleForeshadowings(maxChapterIndex: 4)
        XCTAssertEqual(visibleThreads.map(\.title), ["密信落款", "玉佩来历", "黑衣人身份"])
        XCTAssertTrue(visibleThreads[0].isResolved)
        XCTAssertEqual(visibleThreads[0].resolvedChapterIndex, 3)
        XCTAssertFalse(visibleThreads[1].isResolved, "第 20 章才回收的伏笔在 index=4 时必须还原为未回收")
        XCTAssertNil(visibleThreads[1].resolvedChapterIndex)
        XCTAssertFalse(visibleThreads[2].isResolved, "resolvedChapterIndex 为 nil 时也必须还原为未回收")
    }

    func testWikiCharacterMergeRenameDeleteAndLoreUpsertDelete() {
        var charTarget = PureReadCharacterProfile(
            name: "林远",
            aliases: ["阿远"],
            roleTitle: "书生",
            faction: "",
            roleTier: "配角",
            personality: "沉稳",
            summary: "短简介",
            firstSeenChapterIndex: 2,
            lastUpdatedChapterIndex: 4,
            appearanceChapterIndices: [2, 4],
            relations: [
                PureReadCharacterRelation(targetName: "青衫客", label: "疑似同一人"),
                PureReadCharacterRelation(targetName: "苏晴", label: "旧识")
            ]
        )
        let charSource = PureReadCharacterProfile(
            name: "青衫客",
            aliases: ["云川客"],
            roleTitle: "云川客卿兼掌院",
            faction: "青山社",
            roleTier: "主角",
            personality: "沉稳冷静、深谋远虑",
            summary: "化名青衫客游历江南的书生，精通古籍考据并暗中调查旧案。",
            firstSeenChapterIndex: 0,
            lastUpdatedChapterIndex: 8,
            appearanceChapterIndices: [0, 4, 8],
            relations: [
                PureReadCharacterRelation(targetName: "林远", label: "本尊"),
                PureReadCharacterRelation(targetName: "沈墨", label: "挚友")
            ]
        )
        let charOther = PureReadCharacterProfile(
            name: "沈墨",
            firstSeenChapterIndex: 1,
            appearanceChapterIndices: [1, 5],
            relations: [
                PureReadCharacterRelation(targetName: "青衫客", label: "生死之交"),
                PureReadCharacterRelation(targetName: "林远", label: "好友")
            ]
        )
        let charFourth = PureReadCharacterProfile(
            name: "苏晴",
            firstSeenChapterIndex: 3,
            appearanceChapterIndices: [3],
            relations: [PureReadCharacterRelation(targetName: "青衫客", label: "救命恩人")]
        )

        var wiki = PureReadBookWiki(bookUrl: "book://merge-test", characters: [charTarget, charSource, charOther, charFourth])

        // 1. Merge source ("青衫客") into target ("林远")
        XCTAssertTrue(wiki.mergeCharacter(sourceID: charSource.id, into: charTarget.id))
        XCTAssertEqual(wiki.characters.count, 3)
        XCTAssertNil(wiki.characters.first { $0.id == charSource.id })

        let merged = try! XCTUnwrap(wiki.characters.first { $0.id == charTarget.id })
        XCTAssertEqual(merged.name, "林远")
        XCTAssertEqual(merged.aliases, ["云川客", "阿远", "青衫客"])
        XCTAssertEqual(merged.roleTitle, "云川客卿兼掌院")
        XCTAssertEqual(merged.faction, "青山社")
        XCTAssertEqual(merged.roleTier, "主角")
        XCTAssertEqual(merged.personality, "沉稳冷静、深谋远虑")
        XCTAssertTrue(merged.summary.contains("化名青衫客游历江南"))
        XCTAssertEqual(merged.firstSeenChapterIndex, 0)
        XCTAssertEqual(merged.lastUpdatedChapterIndex, 8)
        XCTAssertEqual(merged.appearanceChapterIndices, [0, 2, 4, 8])
        XCTAssertFalse(merged.relations.contains { $0.targetName == "林远" || $0.targetName == "青衫客" })
        XCTAssertEqual(Set(merged.relations.map(\.targetName)), Set(["苏晴", "沈墨"]))

        // 验证其他人物的关系已级联重写为 "林远" 且去重
        let updatedShen = try! XCTUnwrap(wiki.characters.first { $0.name == "沈墨" })
        XCTAssertEqual(updatedShen.relations.count, 1)
        XCTAssertEqual(updatedShen.relations.first?.targetName, "林远")
        XCTAssertEqual(updatedShen.relations.first?.label, "生死之交/好友")

        let updatedSu = try! XCTUnwrap(wiki.characters.first { $0.name == "苏晴" })
        XCTAssertEqual(updatedSu.relations.first?.targetName, "林远")

        // 2. Rename "林远" -> "林知远"，旧名进别名并级联到沈墨/苏晴
        charTarget = merged
        XCTAssertTrue(wiki.renameCharacter(id: charTarget.id, newName: "林知远"))
        let renamed = try! XCTUnwrap(wiki.characters.first { $0.id == charTarget.id })
        XCTAssertEqual(renamed.name, "林知远")
        XCTAssertTrue(renamed.aliases.contains("林远"))
        XCTAssertEqual(wiki.characters.first { $0.name == "沈墨" }?.relations.first?.targetName, "林知远")
        XCTAssertEqual(wiki.characters.first { $0.name == "苏晴" }?.relations.first?.targetName, "林知远")

        // 3. Delete character
        XCTAssertTrue(wiki.deleteCharacter(id: charFourth.id))
        XCTAssertEqual(wiki.characters.count, 2)
        XCTAssertFalse(wiki.deleteCharacter(id: UUID()))

        // 4. Upsert & delete lore
        let loreCard = PureReadWorldLoreCard(
            name: "青云剑宗",
            aliases: ["青云宗"],
            category: .faction,
            summary: "执正道牛耳的百年剑修宗门，门下剑阵威震九州。",
            firstSeenChapterIndex: 1,
            appearanceChapterIndices: [1, 3]
        )
        wiki.upsertLore(loreCard)
        XCTAssertEqual(wiki.lore.count, 1)
        // 同别名再 upsert 应自动合并并保留丰富描述
        wiki.upsertLore(PureReadWorldLoreCard(
            name: "青云宗",
            category: .concept,
            summary: "小门派",
            firstSeenChapterIndex: 0,
            appearanceChapterIndices: [0, 5]
        ))
        XCTAssertEqual(wiki.lore.count, 1)
        XCTAssertEqual(wiki.lore.first?.firstSeenChapterIndex, 0)
        XCTAssertEqual(wiki.lore.first?.appearanceChapterIndices, [0, 1, 3, 5])
        XCTAssertEqual(wiki.lore.first?.summary, "执正道牛耳的百年剑修宗门，门下剑阵威震九州。")
        XCTAssertTrue(wiki.deleteLore(id: loreCard.id))
        XCTAssertTrue(wiki.lore.isEmpty)
    }

    func testJobManagerAliasAutoMergeBioDegradationGuardAndLoreForeshadowingParsing() throws {
        let batch1JSON = """
        <think>提取第一章人物、设定与伏笔</think>
        ```json
        {
          "digests": [{"chapterIndex": 0, "chapterTitle": "第一章 启程", "summary": "林远携断剑离开青山。"}],
          "characters": [
            {
              "name": "林远",
              "aliases": ["青衫客"],
              "roleTitle": "游历书生",
              "faction": "青山社",
              "roleTier": "主角",
              "personality": "沉稳冷静",
              "summary": "出身青山小镇的年轻书生，精通古籍考据并背负家族密信踏上云川之旅。",
              "chapterIndices": [0],
              "relations": [{"targetName": "沈墨", "label": "同行好友"}]
            }
          ],
          "lore": [
            {
              "name": "天机阁",
              "aliases": ["机阁"],
              "category": "势力",
              "summary": "掌握天下情报网的隐秘组织，消息灵通且收费高昂。",
              "chapterIndices": [0]
            }
          ],
          "foreshadowings": [
            {
              "title": "家族密信之谜",
              "summary": "信封盖有未知朱雀印记。",
              "plantedChapterIndex": 0,
              "isResolved": false
            }
          ]
        }
        ```
        """

        // 第二批以别名 "青衫客" 出现，且小模型只给了极短泛泛简介 -> 必须自动归并到 "林远" 且不覆盖丰富简介！
        let batch2JSON = """
        {
          "digests": [{"chapterIndex": 3, "chapterTitle": "第四章 揭秘", "summary": "朱雀印记指向天机阁旧部。"}],
          "characters": [
            {
              "name": "青衫客",
              "aliases": ["阿远"],
              "roleTier": "配角",
              "summary": "一个书生",
              "chapterIndices": [3],
              "relations": [{"targetName": "苏晴", "label": "线人"}]
            }
          ],
          "lore": [
            {
              "name": "机阁",
              "category": "faction",
              "summary": "掌握天下情报网的隐秘组织，消息灵通且与前朝密档有关。",
              "chapterIndices": [3]
            }
          ],
          "foreshadowings": [
            {
              "title": "家族密信之谜",
              "summary": "信封朱雀印记证实出自天机阁前代阁主之手。",
              "plantedChapterIndex": 0,
              "resolvedChapterIndex": 3,
              "isResolved": true
            }
          ]
        }
        """

        let p1 = try PureReadAIJobManager.parseExtractionJSONStrict(batch1JSON, chapterIndices: [0])
        let p2 = try PureReadAIJobManager.parseExtractionJSONStrict(batch2JSON, chapterIndices: [3])

        var wiki = PureReadBookWiki(bookUrl: "book://job-upgrade")
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p1)
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p2)

        XCTAssertEqual(wiki.characters.count, 1, "别名重叠应自动合并为同一人物")
        let hero = try XCTUnwrap(wiki.characters.first)
        XCTAssertEqual(hero.name, "林远")
        XCTAssertEqual(hero.aliases, ["阿远", "青衫客"])
        XCTAssertEqual(hero.roleTier, "主角", "更核心的角色层级不应被低层级覆盖")
        XCTAssertEqual(
            hero.summary,
            "出身青山小镇的年轻书生，精通古籍考据并背负家族密信踏上云川之旅。",
            "小模型极短泛泛简介不得覆盖已有丰富小传"
        )
        XCTAssertEqual(hero.appearanceChapterIndices, [0, 3])
        XCTAssertEqual(hero.lastUpdatedChapterIndex, 3)
        XCTAssertEqual(Set(hero.relations.map(\.targetName)), Set(["沈墨", "苏晴"]))

        XCTAssertEqual(wiki.lore.count, 1, "同别名世界设定应自动归并")
        XCTAssertEqual(wiki.lore.first?.name, "天机阁")
        XCTAssertEqual(wiki.lore.first?.appearanceChapterIndices, [0, 3])
        XCTAssertTrue(wiki.lore.first?.summary.contains("前朝密档") ?? false)

        XCTAssertEqual(wiki.foreshadowings.count, 1)
        XCTAssertTrue(wiki.foreshadowings.first?.isResolved ?? false)
        XCTAssertEqual(wiki.foreshadowings.first?.resolvedChapterIndex, 3)
    }

    func testEnrichLoreCardViaMockSession() async throws {
        let (dir, stack) = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = PureReadAIService(kvStore: stack.kv, session: makeMockSession())
        let oldKey = await service.loadAPIKey()
        try await service.saveAPIKey("sk-lore-enrich")
        defer { Task { try? await service.saveAPIKey(oldKey) } }

        ParityMockURLProtocol.handlerBox.value = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            let payload: [String: Any] = [
                "choices": [[
                    "message": [
                        "content": "<think>核对已读片段</think>```json\n{\"name\":\"青云剑宗\",\"aliases\":[\"青云宗\",\"剑宗\"],\"category\":\"势力\",\"summary\":\"坐落于青云峰的名门正派，以御剑阵法闻名于世。\"}\n```"
                    ]
                ]],
                "usage": ["prompt_tokens": 120, "completion_tokens": 60]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (response, data)
        }

        let book = ParityMockBook(bookUrl: "book://sword", name: "剑来", author: "烽火戏诸侯")
        let card = try await service.enrichLoreCard(
            book: book,
            loreName: "青云剑宗",
            category: .faction,
            excerpts: ["青云剑宗立于青云峰巅，剑阵可御外敌。"],
            chapterIndex: 5
        )
        XCTAssertEqual(card.name, "青云剑宗")
        XCTAssertEqual(card.aliases, ["剑宗", "青云宗"])
        XCTAssertEqual(card.category, .faction)
        XCTAssertTrue(card.summary.contains("青云峰"))
        XCTAssertEqual(card.firstSeenChapterIndex, 5)
        XCTAssertEqual(card.lastUpdatedChapterIndex, 5)
        XCTAssertEqual(card.appearanceChapterIndices, [5])
    }

    // MARK: - Pillar 3: Structured Quick Explain, Streaming Formatter & Anti-Spoiler Clamp

    func testStreamingFormatterSplitReasoningPreviewAndTolerantParse() {
        // 1. splitReasoning: 闭合、未闭合、多段、普通文本
        let unclosed = "<think>正在结合前文梳理典故，不要剧透"
        let s1 = PureReadAIStreamingFormatter.splitReasoning(unclosed)
        XCTAssertEqual(s1.reasoning, "正在结合前文梳理典故，不要剧透")
        XCTAssertEqual(s1.content, "")

        let closed = "<think>先查官职</think>\n\n御史中丞掌管监察。"
        let s2 = PureReadAIStreamingFormatter.splitReasoning(closed)
        XCTAssertEqual(s2.reasoning, "先查官职")
        XCTAssertEqual(s2.content, "御史中丞掌管监察。")

        let plain = "普通正文，无思考标签"
        let s3 = PureReadAIStreamingFormatter.splitReasoning(plain)
        XCTAssertNil(s3.reasoning)
        XCTAssertEqual(s3.content, plain)

        // 2. previewExplainStream: 隐藏原始 JSON 花括号与键名，增量提取已流出字段
        let earlyJSON = "<think>分析词义</think>\n```json\n{\"bri"
        let p1 = PureReadAIStreamingFormatter.previewExplainStream(earlyJSON)
        XCTAssertEqual(p1.reasoning, "分析词义")
        XCTAssertNil(p1.brief)
        XCTAssertNil(p1.detail)
        XCTAssertNil(p1.note)

        let partialJSON = "<think>分析词义</think>\n{\"brief\":\"古代监察要职\",\"detail\":\"负责弹劾百官\\n并执掌"
        let p2 = PureReadAIStreamingFormatter.previewExplainStream(partialJSON)
        XCTAssertEqual(p2.brief, "古代监察要职")
        XCTAssertEqual(p2.detail, "负责弹劾百官\n并执掌")
        XCTAssertNil(p2.note)

        let fullStream = "{\"brief\":\"古代监察要职\",\"detail\":\"负责弹劾百官。\",\"historicalOrContextNote\":\"汉代置御史中丞\"}"
        let p3 = PureReadAIStreamingFormatter.previewExplainStream(fullStream)
        XCTAssertEqual(p3.brief, "古代监察要职")
        XCTAssertEqual(p3.detail, "负责弹劾百官。")
        XCTAssertEqual(p3.note, "汉代置御史中丞")

        // 3. parseQuickExplainResult: 标准 JSON（带 think + fence + 前后缀说明）
        let wrapped = """
        <think>校验无剧透</think>
        好的，释义如下：
        ```json
        {"brief": "指代朝廷监察长官", "detail": "御史中丞为汉唐时期的核心监察官，负责纠察百官。", "historicalOrContextNote": "见《汉书·百官公卿表》"}
        ```
        """
        let parsed = PureReadAIStreamingFormatter.parseQuickExplainResult(wrapped)
        XCTAssertEqual(parsed.brief, "指代朝廷监察长官")
        XCTAssertEqual(parsed.detail, "御史中丞为汉唐时期的核心监察官，负责纠察百官。")
        XCTAssertEqual(parsed.historicalOrContextNote, "见《汉书·百官公卿表》")
        XCTAssertEqual(parsed.reasoning, "校验无剧透")

        // 4. parseQuickExplainResult: 非 JSON 纯文本平滑降级到 detail
        let nonJSON = "<think>思考</think>这是一句化用自《左传》的委婉表达，意在试探对方立场。"
        let fallback = PureReadAIStreamingFormatter.parseQuickExplainResult(nonJSON)
        XCTAssertEqual(fallback.detail, "这是一句化用自《左传》的委婉表达，意在试探对方立场。")
        XCTAssertFalse(fallback.brief.isEmpty)
        XCTAssertNil(fallback.historicalOrContextNote)
        XCTAssertEqual(fallback.reasoning, "思考")
    }

    func testExplainSelectionStructuredStreamingCacheAndCap() async throws {
        let (dir, stack) = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = PureReadAIService(kvStore: stack.kv, session: makeMockSession())
        let oldKey = await service.loadAPIKey()
        try await service.saveAPIKey("sk-explain-test")
        defer { Task { try? await service.saveAPIKey(oldKey) } }

        let book = ParityMockBook(bookUrl: "book://explain", name: "长安十二时辰", author: "马伯庸")
        ParityMockURLProtocol.requestCountBox.value = 0
        ParityMockURLProtocol.handlerBox.value = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let sse = """
            data: {"choices":[{"delta":{"reasoning_content":"梳理唐代制度"}}]}

            data: {"choices":[{"delta":{"content":"{\\"brief\\":\\"唐代长安情报机构\\","}}]}

            data: {"choices":[{"delta":{"content":"\\"detail\\":\\"靖安司负责统筹京城安防与情报研判。\\",\\"historicalOrContextNote\\":\\"小说虚构官署\\"}"}}]}

            data: [DONE]

            """
            return (response, Data(sse.utf8))
        }

        let partialsBox = LockedBox<[String]>([])
        let r1 = try await service.explainSelectionStructured(
            book: book,
            chapterTitle: "巳正",
            selection: "靖安司",
            surroundingContext: "李必坐镇靖安司，调遣望楼传信。",
            webContext: nil,
            forceRefresh: false
        ) { partial in
            partialsBox.withLock { $0.append(partial) }
        }
        XCTAssertEqual(r1.brief, "唐代长安情报机构")
        XCTAssertEqual(r1.detail, "靖安司负责统筹京城安防与情报研判。")
        XCTAssertEqual(r1.historicalOrContextNote, "小说虚构官署")
        XCTAssertEqual(r1.reasoning, "梳理唐代制度")
        XCTAssertGreaterThanOrEqual(partialsBox.value.count, 3)
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, 1)

        // 第二次相同选句命中 KV 磁盘缓存，不触发网络请求
        let r2 = try await service.explainSelectionStructured(
            book: book,
            chapterTitle: "巳正",
            selection: "靖安司",
            surroundingContext: "李必坐镇靖安司。",
            webContext: nil,
            forceRefresh: false
        ) { _ in }
        XCTAssertEqual(r2, r1)
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, 1)

        // forceRefresh = true 绕过缓存重新请求
        let r3 = try await service.explainSelectionStructured(
            book: book,
            chapterTitle: "巳正",
            selection: "靖安司",
            surroundingContext: "李必坐镇靖安司。",
            webContext: nil,
            forceRefresh: true
        ) { _ in }
        XCTAssertEqual(r3.brief, "唐代长安情报机构")
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, 2)

        // 验证单书最多缓存 60 条：再写入 61 个不同词条后，最早的 "靖安司" 应被淘汰
        for i in 0..<61 {
            _ = try await service.explainSelectionStructured(
                book: book,
                chapterTitle: "巳正",
                selection: "词条\(i)",
                surroundingContext: "上下文词条\(i)",
                forceRefresh: false
            ) { _ in }
        }
        let countBeforeRequery = ParityMockURLProtocol.requestCountBox.value
        _ = try await service.explainSelectionStructured(
            book: book,
            chapterTitle: "巳正",
            selection: "靖安司",
            surroundingContext: "李必坐镇靖安司。",
            forceRefresh: false
        ) { _ in }
        XCTAssertEqual(ParityMockURLProtocol.requestCountBox.value, countBeforeRequery + 1, "超出 60 条上限后最早缓存应被淘汰")
    }

    func testClampContextForAntiSpoilerStrictTruncation() {
        let prefix = String(repeating: "前", count: 800)
        let selection = "青铜古剑"
        let safeAfter = String(repeating: "中", count: 60)
        let spoiler = "【剧透：师尊实为幕后黑手】"
        let tail = String(repeating: "后", count: 400)
        let chapter = prefix + selection + safeAfter + spoiler + tail

        // 将可见偏移锁定在 safeAfter 结束处（剧透之前）
        let visibleEnd = (prefix + selection + safeAfter).utf16.count
        let clamped = PureReadAIService.clampContextForAntiSpoiler(
            chapterBody: chapter,
            selection: selection,
            visibleEndUTF16Offset: visibleEnd
        )
        XCTAssertTrue(clamped.contains(selection))
        XCTAssertFalse(clamped.contains("剧透"), "绝不允许包含阅读位置之后的剧透内容")
        XCTAssertLessThanOrEqual(clamped.count, 600 + selection.count + 200)

        // 即使 visibleEndUTF16Offset == nil，后文也严格截断在 <=200 字符内
        let farSpoilerChapter = prefix + selection + String(repeating: "平", count: 250) + spoiler
        let clampedNil = PureReadAIService.clampContextForAntiSpoiler(
            chapterBody: farSpoilerChapter,
            selection: selection,
            visibleEndUTF16Offset: nil
        )
        XCTAssertTrue(clampedNil.contains(selection))
        XCTAssertFalse(clampedNil.contains("剧透"))
        XCTAssertLessThanOrEqual(clampedNil.count, 600 + selection.count + 200)
    }

    // MARK: - Pillar 4: Reader Text Entity Mention Matcher

    func testEntityMentionMatcherPriorityAntiSpoilerExclusionAndLookup() {
        let hero = PureReadCharacterProfile(
            name: "刘邦",
            aliases: ["汉高祖刘邦", "陛下", "沛公"],
            roleTier: "主角",
            firstSeenChapterIndex: 0,
            appearanceChapterIndices: [0, 1, 2]
        )
        let futureChar = PureReadCharacterProfile(
            name: "韩信",
            aliases: ["淮阴侯"],
            firstSeenChapterIndex: 10,
            appearanceChapterIndices: [10]
        )
        let tieChar = PureReadCharacterProfile(
            name: "青云",
            firstSeenChapterIndex: 1,
            appearanceChapterIndices: [1]
        )
        let tieLore = PureReadWorldLoreCard(
            name: "青云",
            aliases: ["青云剑宗"],
            category: .faction,
            summary: "剑修门派",
            firstSeenChapterIndex: 1,
            appearanceChapterIndices: [1]
        )
        let palaceLore = PureReadWorldLoreCard(
            name: "长乐宫",
            aliases: ["未央", "a", "这是一个超过十六个字的非常非常非常长的词条名称"],
            category: .location,
            summary: "皇宫主殿",
            firstSeenChapterIndex: 0,
            appearanceChapterIndices: [0]
        )
        let futureLore = PureReadWorldLoreCard(
            name: "垓下阵",
            category: .concept,
            summary: "后期战阵",
            firstSeenChapterIndex: 12,
            appearanceChapterIndices: [12]
        )

        let wiki = PureReadBookWiki(
            bookUrl: "book://mentions",
            characters: [hero, futureChar, tieChar],
            lore: [tieLore, palaceLore, futureLore]
        )

        let text = "陛下与众人皆言，汉高祖刘邦于长乐宫召见青云，而青云剑宗与韩信及垓下阵暂未提及。"
        let matches = PureReadEntityMentionMatcher.matchEntities(in: text, wiki: wiki, maxChapterIndex: 3)

        let nsText = text as NSString
        let matchedTexts = matches.map { nsText.substring(with: $0.range) }

        // 1. 排除泛称 ("陛下", "众人")、排除未出场人物 ("韩信") 和未来设定 ("垓下阵")
        XCTAssertFalse(matchedTexts.contains("陛下"))
        XCTAssertFalse(matchedTexts.contains("众人"))
        XCTAssertFalse(matchedTexts.contains("韩信"))
        XCTAssertFalse(matchedTexts.contains("垓下阵"))

        // 2. 最长词条优先："汉高祖刘邦" 覆盖 "刘邦"（不重叠），"青云剑宗" 覆盖 "青云"
        XCTAssertEqual(matchedTexts, ["汉高祖刘邦", "长乐宫", "青云", "青云剑宗"])

        // 3. ID 前缀与同词人物优先于设定校验
        XCTAssertEqual(matches[0].entityID, hero.id.uuidString)
        XCTAssertFalse(matches[0].isLore)
        XCTAssertEqual(matches[0].displayName, "刘邦")

        XCTAssertEqual(matches[1].entityID, "lore::" + palaceLore.id.uuidString)
        XCTAssertTrue(matches[1].isLore)

        // "青云" 同词冲突：人物优先于世界观设定
        XCTAssertEqual(matches[2].entityID, tieChar.id.uuidString)
        XCTAssertFalse(matches[2].isLore)

        // "青云剑宗" 更长 UTF-16 词条匹配为世界观设定且不与内部 "青云" 重叠
        XCTAssertEqual(matches[3].entityID, "lore::" + tieLore.id.uuidString)
        XCTAssertTrue(matches[3].isLore)

        // 4. lookupEntity 精确匹配人物卡/百科卡并遵守防剧透上限
        let charHit = PureReadEntityMentionMatcher.lookupEntity(matchingSelectedText: " 沛公 ", wiki: wiki, maxChapterIndex: 3)
        XCTAssertEqual(charHit?.entityID, hero.id.uuidString)
        XCTAssertEqual(charHit?.label, "人物卡")
        XCTAssertEqual(charHit?.isLore, false)

        let loreHit = PureReadEntityMentionMatcher.lookupEntity(matchingSelectedText: "长乐宫", wiki: wiki, maxChapterIndex: 3)
        XCTAssertEqual(loreHit?.entityID, "lore::" + palaceLore.id.uuidString)
        XCTAssertEqual(loreHit?.label, "百科卡")
        XCTAssertEqual(loreHit?.isLore, true)

        // 未来人物/设定不得在 maxChapterIndex = 3 时被查出
        XCTAssertNil(PureReadEntityMentionMatcher.lookupEntity(matchingSelectedText: "韩信", wiki: wiki, maxChapterIndex: 3))
        XCTAssertNil(PureReadEntityMentionMatcher.lookupEntity(matchingSelectedText: "垓下阵", wiki: wiki, maxChapterIndex: 3))

        // 进度推进到 12 后可查出
        let unlockedChar = PureReadEntityMentionMatcher.lookupEntity(matchingSelectedText: "淮阴侯", wiki: wiki, maxChapterIndex: 12)
        XCTAssertEqual(unlockedChar?.entityID, futureChar.id.uuidString)
        XCTAssertEqual(unlockedChar?.label, "人物卡")
    }

    func testCJKMarkdownParserHandlesPunctuationBoldNoSpaceHeadingsTablesCodeAndLists() {
        let sample = """
        ```markdown
        ###核心矛盾
        **《庆余年》**的剧情中，*范闲*与`监察院`产生了~~旧约~~冲突，详见[百科](https://example.com)。
        ---
        > 第一行引用
        > 第二行引用
        1.紧接中文的有序列表
        - [x] 已完成伏笔
        | 人物 | 势力 |
        | --- | --- |
        | **林远** | 青云宗 |
        ```swift
        let x = 1
        ```
        ```
        """
        let blocks = PureReadAIMarkdownParser.parse(sample)
        XCTAssertTrue(blocks.contains(where: {
            if case .heading(3, let runs) = $0 { return runs.first?.text == "核心矛盾" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .paragraph(let runs) = $0 {
                return runs.contains(where: { $0.text == "《庆余年》" && $0.style.contains(.bold) })
                    && runs.contains(where: { $0.text == "监察院" && $0.style.contains(.code) })
                    && runs.contains(where: { $0.text == "旧约" && $0.style.contains(.strikethrough) })
                    && runs.contains(where: { $0.text == "百科" && $0.linkURL == "https://example.com" })
            }
            return false
        }))
        XCTAssertTrue(blocks.contains(.divider))
        XCTAssertTrue(blocks.contains(where: {
            if case .blockquote(let paras) = $0 { return !paras.isEmpty }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(_, "1.", nil, let runs) = $0 { return runs.first?.text == "紧接中文的有序列表" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(_, "•", true, let runs) = $0 { return runs.first?.text == "已完成伏笔" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .table(let headers, let rows) = $0 {
                return headers.count == 2 && rows.count == 1
            }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .codeBlock("swift", let code) = $0 { return code == "let x = 1" }
            return false
        }))
    }

    func testRelationAliasCanonicalizationMergesSamePersonAndGuardsAmbiguousAliases() async throws {
        // 1. 同人多称谓归并（如「刘娥 · 戒备」与「刘皇后 · 政敌」）+ 自环剔除 + 泛称/多人物歧义别名保护
        let liuE = PureReadCharacterProfile(
            name: "刘娥",
            aliases: ["刘皇后", "刘妃", "皇后"],
            roleTitle: "皇后",
            faction: "大宋朝廷",
            summary: "执掌后宫、渐涉朝政的皇后。",
            firstSeenChapterIndex: 10,
            lastUpdatedChapterIndex: 372,
            appearanceChapterIndices: [10, 120, 372],
            relations: []
        )
        let kouZhun = PureReadCharacterProfile(
            name: "寇准",
            aliases: ["宰相", "寇相", "寇公", "岳丈", "祖父", "老爷", "清河公"],
            roleTitle: "宰辅",
            faction: "大宋朝廷",
            summary: "大宋名相，刚直敢言。",
            firstSeenChapterIndex: 0,
            lastUpdatedChapterIndex: 372,
            appearanceChapterIndices: [0, 1, 2],
            relations: [
                PureReadCharacterRelation(targetName: "刘娥", label: "戒备"),
                PureReadCharacterRelation(targetName: "刘皇后", label: "政敌"),
                PureReadCharacterRelation(targetName: "寇相", label: "自省"),
                PureReadCharacterRelation(targetName: "宰相", label: "同列"),
                PureReadCharacterRelation(targetName: "清河公", label: "旧交")
            ]
        )
        let xiangMinZhong = PureReadCharacterProfile(
            name: "向敏中",
            aliases: ["宰相", "祖父", "清河公"],
            roleTitle: "同平章事",
            faction: "大宋朝廷",
            summary: "沉稳练达的同僚。",
            firstSeenChapterIndex: 5,
            lastUpdatedChapterIndex: 372,
            appearanceChapterIndices: [5, 20],
            relations: [
                PureReadCharacterRelation(targetName: "刘妃", label: "忌惮"),
                PureReadCharacterRelation(targetName: "寇公", label: "朝廷同僚")
            ]
        )

        var wiki = PureReadBookWiki(
            bookUrl: "book://song-court",
            analyzedChapterIndices: [0, 10, 372],
            characters: [kouZhun, liuE, xiangMinZhong]
        )

        // 渲染期 canonicalizedRelations 立即生效，不依赖先落盘
        let previewRels = PureReadBookWiki.canonicalizedRelations(for: kouZhun, within: wiki.characters)
        XCTAssertEqual(previewRels.filter { $0.targetName == "刘娥" }.count, 1)
        XCTAssertEqual(previewRels.first(where: { $0.targetName == "刘娥" })?.label, "戒备/政敌")
        XCTAssertFalse(previewRels.contains { $0.targetName == "刘皇后" }, "别名目标必须归一至主名刘娥")
        XCTAssertFalse(previewRels.contains { $0.targetName == "寇准" || $0.targetName == "寇相" }, "指向自身别名的自环必须剔除")
        XCTAssertTrue(previewRels.contains { $0.targetName == "宰相" }, "泛称不得被误映射为寇准导致自环剔除或误合并")
        XCTAssertTrue(previewRels.contains { $0.targetName == "清河公" }, "多人物共用的歧义别名不得被武断改写")

        // resolveCharacter 同样遵循「主名优先 + 无歧义非泛称别名」规则
        XCTAssertEqual(PureReadBookWiki.resolveCharacter(named: "刘皇后", within: wiki.characters)?.name, "刘娥")
        XCTAssertNil(PureReadBookWiki.resolveCharacter(named: "宰相", within: wiki.characters), "泛称不得误跳到某个人物卡")
        XCTAssertNil(PureReadBookWiki.resolveCharacter(named: "清河公", within: wiki.characters), "多人共有歧义别名不得误跳")

        // 2. 模拟历史已落盘的旧 Wiki JSON（未经 normalize），通过 loadWiki 读取后自动自愈
        let (dir, stack) = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawLegacyData = try JSONEncoder().encode(wiki)
        let wikiStorageKey = SHA256.hash(data: Data(wiki.bookUrl.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
        try await stack.kv.writeValue(rawLegacyData, forKey: wikiStorageKey, namespace: "ai_book_wiki")

        let service = PureReadAIService(kvStore: stack.kv, session: makeMockSession())
        let healedWiki = await service.loadWiki(bookUrl: wiki.bookUrl)
        let healedKou = try XCTUnwrap(healedWiki.characters.first { $0.name == "寇准" })
        XCTAssertEqual(healedKou.relations.filter { $0.targetName == "刘娥" }.count, 1)
        XCTAssertEqual(healedKou.relations.first(where: { $0.targetName == "刘娥" })?.label, "戒备/政敌")
        XCTAssertFalse(healedKou.relations.contains { $0.targetName == "刘皇后" })
        let healedXiang = try XCTUnwrap(healedWiki.characters.first { $0.name == "向敏中" })
        XCTAssertEqual(healedXiang.relations.first(where: { $0.targetName == "刘娥" })?.label, "忌惮")
        XCTAssertEqual(healedXiang.relations.first(where: { $0.targetName == "寇准" })?.label, "朝廷同僚")

        // 3. 批量 merge：新批次出现共用泛称「宰相/老爷」的不同人物不得误合并，且同人别名关系自动归一
        let batchJSON = """
        {
          "digests": [],
          "characters": [
            {
              "name": "丁谓",
              "aliases": ["宰相", "老爷"],
              "roleTitle": "参知政事",
              "faction": "大宋朝廷",
              "summary": "机敏多智、擅长权谋的朝臣。",
              "chapterIndices": [373],
              "relations": [
                {"targetName": "刘娥", "label": "依附"},
                {"targetName": "刘皇后", "label": "盟友"}
              ]
            }
          ]
        }
        """
        let payload = try PureReadAIJobManager.parseExtractionJSONStrict(batchJSON, chapterIndices: [373])
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: payload)
        XCTAssertEqual(wiki.characters.count, 4, "共用泛称「宰相/老爷」的不同人物不得被误合并为同一人")
        let dingWei = try XCTUnwrap(wiki.characters.first { $0.name == "丁谓" })
        XCTAssertEqual(dingWei.relations.count, 1)
        XCTAssertEqual(dingWei.relations.first?.targetName, "刘娥")
        XCTAssertEqual(dingWei.relations.first?.label, "依附/盟友")
    }
}
