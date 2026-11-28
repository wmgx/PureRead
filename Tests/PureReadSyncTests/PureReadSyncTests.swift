import CryptoKit
import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadLocalBook
@testable import PureReadModels
@testable import PureReadNetwork
@testable import PureReadRuleEngine
@testable import PureReadStorage
@testable import PureReadSync

final class PureReadSyncTests: XCTestCase {
    func testBackupZIPRoundTripPreservesAllDomainEntities() throws {
        let book = PureReadBook(
            bookUrl: "https://example.com/b/1",
            name: "资治通鉴",
            author: "司马光",
            currentChapterIndex: 5,
            currentChapterTitle: "周纪一"
        )
        let source = PureReadBookSource(
            bookSourceUrl: "https://example.com",
            bookSourceName: "示例书源"
        )
        let rule = PureReadReplaceRule(name: "去广告", pattern: "广告", replacement: "")
        let tts = PureReadTTSEngineConfig(id: 1, name: "自建语音", urlTemplate: "https://tts.wmgx.top", voiceID: "xiaoxiao", isDefault: true)
        let hl = ReadingHighlight(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: 5,
            chapterTitle: "周纪一",
            startOffset: 0,
            length: 10,
            quote: "夫以铜为镜，可以正衣冠",
            note: "经典",
            tags: ["历史"],
            color: .amber,
            style: .marker
        )
        let session = PureReadReadingSession(bookUrl: book.bookUrl, bookTitle: book.name, durationSeconds: 600, wordsRead: 3000)

        let payload = PureReadBackupPayload(
            books: [book],
            sources: [source],
            replaceRules: [rule],
            ttsEngines: [tts],
            highlights: [hl],
            readingSessions: [session]
        )

        let zipData = try PureReadBackupArchiver.exportZIP(payload: payload)
        XCTAssertGreaterThan(zipData.count, 100)

        let restored = try PureReadBackupArchiver.importZIP(zipData)
        XCTAssertEqual(restored.books.count, 1)
        XCTAssertEqual(restored.books.first?.name, "资治通鉴")
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertEqual(restored.replaceRules.count, 1)
        XCTAssertEqual(restored.ttsEngines.count, 1)
        XCTAssertEqual(restored.highlights.count, 1)
        XCTAssertEqual(restored.readingSessions.count, 1)
    }

    func testProgressSyncMergePrefersNewerTimestamp() {
        let older = Date(timeIntervalSince1970: 1000)
        let newer = Date(timeIntervalSince1970: 2000)
        let local = [
            PureReadProgressSyncRecord(bookUrl: "b1", bookName: "书一", chapterIndex: 3, chapterPosition: 0, chapterTitle: "第三章", updatedAt: older),
            PureReadProgressSyncRecord(bookUrl: "b2", bookName: "书二", chapterIndex: 10, chapterPosition: 0, chapterTitle: "第十章", updatedAt: newer)
        ]
        let remote = [
            PureReadProgressSyncRecord(bookUrl: "b1", bookName: "书一", chapterIndex: 8, chapterPosition: 0, chapterTitle: "第八章", updatedAt: newer),
            PureReadProgressSyncRecord(bookUrl: "b2", bookName: "书二", chapterIndex: 2, chapterPosition: 0, chapterTitle: "第二章", updatedAt: older)
        ]

        let merged = PureReadSyncCoordinator.mergeProgressRecords(local: local, remote: remote)
        let map = Dictionary(uniqueKeysWithValues: merged.map { ($0.bookUrl, $0) })
        XCTAssertEqual(map["b1"]?.chapterIndex, 8)
        XCTAssertEqual(map["b2"]?.chapterIndex, 10)
    }

    func testBackupSanitizesSensitiveTTSHeaders() throws {
        let tts = PureReadTTSEngineConfig(
            id: 99,
            name: "测试语音",
            urlTemplate: "https://tts.wmgx.top",
            headerJSON: #"{"Authorization":"Bearer secret-token-123","X-API-Key":"abc12345","Accept":"audio/mpeg"}"#,
            voiceID: "xiaoxiao"
        )
        let payload = PureReadBackupPayload(
            books: [],
            sources: [],
            replaceRules: [],
            ttsEngines: [tts],
            highlights: [],
            readingSessions: []
        )
        let zip = try PureReadBackupArchiver.exportZIP(payload: payload)
        let restored = try PureReadBackupArchiver.importZIP(zip)
        let header = restored.ttsEngines.first?.headerJSON ?? ""
        XCTAssertFalse(header.contains("secret-token-123"))
        XCTAssertFalse(header.contains("abc12345"))
        XCTAssertTrue(header.contains("Accept"))
    }

    func testGenericCrossAppBackupZIPWithNestedFolderRestoresAllEntities() throws {
        let bookshelfJSON = """
        [
          {
            "bookUrl": "https://book.example/sample-journey",
            "tocUrl": "https://book.example/sample-journey/toc",
            "origin": "https://source.example",
            "originName": "测试源",
            "name": "青山行记",
            "author": "云川散人",
            "durChapterIndex": 12,
            "durChapterTitle": "第十三章 云川夜渡",
            "totalChapterNum": 950
          }
        ]
        """
        let bookSourceJSON = """
        [
          {
            "bookSourceUrl": "https://source.example",
            "bookSourceName": "测试源",
            "bookSourceType": 0,
            "enabled": true
          }
        ]
        """
        let replaceRuleJSON = """
        [
          {
            "name": "去除广告",
            "pattern": "请收藏本站",
            "replacement": "",
            "isEnabled": true
          }
        ]
        """
        let httpTTSJSON = """
        [
          {
            "id": 1001,
            "name": "自建 TTS",
            "url": "https://tts.wmgx.top/v1/audio/speech",
            "header": "{\\"Authorization\\":\\"Bearer leak-me\\",\\"Content-Type\\":\\"application/json\\"}"
          }
        ]
        """
        let readRecordJSON = """
        [
          {
            "bookName": "青山行记",
            "readTime": 1800000,
            "lastRead": 1730000000000
          }
        ]
        """

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadBackupTest-\(UUID().uuidString)", isDirectory: true)
        let innerDir = tmpDir.appendingPathComponent("backup_20261128", isDirectory: true)
        try FileManager.default.createDirectory(at: innerDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try Data(bookshelfJSON.utf8).write(to: innerDir.appendingPathComponent("bookshelf.json"))
        try Data(bookSourceJSON.utf8).write(to: innerDir.appendingPathComponent("bookSource.json"))
        try Data(replaceRuleJSON.utf8).write(to: innerDir.appendingPathComponent("replaceRule.json"))
        try Data(httpTTSJSON.utf8).write(to: innerDir.appendingPathComponent("httpTTS.json"))
        try Data(readRecordJSON.utf8).write(to: innerDir.appendingPathComponent("readRecord.json"))

        let zipURL = tmpDir.appendingPathComponent("standard-backup.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = tmpDir
        proc.arguments = ["-rq", zipURL.path, "backup_20261128"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let zipData = try Data(contentsOf: zipURL)
        XCTAssertTrue(PureReadBackupArchiver.isBackupArchive(zipData))

        let restored = try PureReadBackupArchiver.importZIP(zipData)
        XCTAssertEqual(restored.books.count, 1)
        XCTAssertEqual(restored.books.first?.name, "青山行记")
        XCTAssertEqual(restored.books.first?.currentChapterIndex, 12)
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertEqual(restored.replaceRules.count, 1)
        XCTAssertEqual(restored.ttsEngines.count, 1)
        XCTAssertFalse(restored.ttsEngines.first?.headerJSON?.contains("leak-me") ?? false)
        XCTAssertEqual(restored.readingSessions.count, 1)
        XCTAssertEqual(restored.readingSessions.first?.durationSeconds, 1800)
    }

    func testNonBackupZIPThrowsClearErrorOnRestore() throws {
        let plainZip = try PureReadZipArchive.createArchive(files: [("readme.txt", Data("hello".utf8))])
        XCTAssertFalse(PureReadBackupArchiver.isBackupArchive(plainZip))
        XCTAssertThrowsError(try PureReadBackupArchiver.importZIP(plainZip))
    }

    func testRichMultiFileBackupRestoresDailyStatsBookmarksScriptTTSRulesSettingsAndAIWiki() async throws {
        let bookUrl = "https://novel.example/book/99"
        let bookshelfJSON = """
        [
          {
            "bookUrl": "\(bookUrl)",
            "name": "汉末风云录",
            "author": "测试作者",
            "origin": "https://source.example",
            "originName": "示例书源",
            "kind": "历史军事\\n2026-11-01",
            "durChapterIndex": 120,
            "durChapterPos": 420,
            "durChapterTime": 1795800000000,
            "durChapterTitle": "第一百二十一章 官渡前夜",
            "totalChapterNum": 500
          }
        ]
        """
        // 包含 1 条坏书源与 1 条正常书源，验证逐条容错解码
        let bookSourceJSON = """
        [
          {"bookSourceName": "缺地址坏源"},
          {"bookSourceUrl": "https://source.example", "bookSourceName": "示例书源", "enabled": true}
        ]
        """
        // 3 条净化规则均不带冲突，含 isRegex=false
        let replaceRuleJSON = """
        [
          {"id": -100, "name": "规则A", "group": "内置", "pattern": "广告A", "replacement": "", "isRegex": false, "isEnabled": true},
          {"id": -101, "name": "规则B", "group": "内置", "pattern": "广告B", "replacement": "", "isRegex": true, "isEnabled": true},
          {"name": "规则C", "pattern": "广告C", "replacement": "", "isRegex": false, "isEnabled": true}
        ]
        """
        let bookmarkJSON = """
        [
          {
            "bookName": "汉末风云录",
            "bookAuthor": "作 者：测试作者",
            "chapterIndex": 88,
            "chapterName": "第八十九章 许都夜话",
            "chapterPos": 128,
            "bookText": "天下大势，分久必合。",
            "content": "精彩段落",
            "time": 1795292002245
          }
        ]
        """
        let rootReadRecordJSON = """
        [{"bookName": "汉末风云录", "readTime": 7200000, "lastRead": 1795811668735}]
        """
        let dailyReadRecordJSON = """
        [
          {
            "bookName": "汉末风云录",
            "readTime": 7200000,
            "lastRead": 1795811668735,
            "dailyReadTimes": {
              "2026-11-26": 1800000,
              "2026-11-27": 3600000,
              "2026-11-28": 1800000
            }
          }
        ]
        """
        let httpTTSJSON = """
        [
          {
            "id": 90001,
            "name": "自建 TTS",
            "url": "@js:var info = source.getLoginInfoMap();\\n\\"https:\\\\/\\\\/tts.example.top\\\\/v1\\\\/audio\\\\/speech,\\" + JSON.stringify({method:\\"POST\\",body:{voice:info.get(\\"voice\\") || \\"zh-CN-YunxiNeural\\"}});",
            "header": "@js:var info = source.getLoginInfoMap(); JSON.stringify({Authorization: info.get('apiKey')})",
            "loginUi": "[{\\"name\\":\\"voice\\",\\"default\\":\\"zh-CN-YunxiNeural\\"}]",
            "contentType": "audio/mpeg"
          }
        ]
        """
        let loginJSON = """
        {
          "httpTts:90001": {
            "loginInfo": "{\\"apiKey\\":\\"secret-demo-key\\",\\"voice\\":\\"zh-CN-XiaoxiaoNeural\\"}"
          }
        }
        """
        // base64 binary plist values matching {"value": ...}
        func bplistB64(_ value: Any) throws -> String {
            let data = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
            return data.base64EncodedString()
        }
        let settingsDict: [String: String] = [
            "textSize": try bplistB64(24.0),
            "lineSpacingExtra": try bplistB64(13.0),
            "readerTheme": try bplistB64("pureBlack"),
            "appTtsEngine": try bplistB64("90001"),
            "speechDialogueAIAddress": try bplistB64("https://ai.example.top/v1"),
            "speechDialogueAIModel": try bplistB64("demo-model")
        ]
        let settingsData = try JSONSerialization.data(withJSONObject: settingsDict)

        let bookHash = CryptoKit.SHA256.hash(data: Data(bookUrl.utf8)).map { String(format: "%02x", $0) }.joined()
        let aiJSON = """
        {
          "version": 1,
          "books": [
            {
              "bookHash": "\(bookHash)",
              "profiles": [
                {
                  "name": "曹操",
                  "aliases": ["孟德"],
                  "factionOrRole": "丞相",
                  "bio": "挟天子以令诸侯。",
                  "firstSeenChapterIndex": 1,
                  "appearanceChapterIndices": [1, 10, 88],
                  "relationships": [{"targetName": "荀彧", "relation": "谋主"}]
                }
              ],
              "recaps": [
                {
                  "toChapterIndex": 88,
                  "chapterRangeLabel": "第85章 至 第89章",
                  "summary": "官渡大战将起。"
                }
              ]
            }
          ]
        }
        """

        let zipData = try PureReadZipArchive.createArchive(files: [
            ("bookshelf.json", Data(bookshelfJSON.utf8)),
            ("bookSource.json", Data(bookSourceJSON.utf8)),
            ("replaceRule.json", Data(replaceRuleJSON.utf8)),
            ("bookmark.json", Data(bookmarkJSON.utf8)),
            ("readRecord.json", Data(rootReadRecordJSON.utf8)),
            ("ext/readRecord.json", Data(dailyReadRecordJSON.utf8)),
            ("httpTTS.json", Data(httpTTSJSON.utf8)),
            ("ext/login.json", Data(loginJSON.utf8)),
            ("ext/settings.json", settingsData),
            ("ext/ai-assistant.json", Data(aiJSON.utf8))
        ])

        let restored = try PureReadBackupArchiver.importZIP(zipData)

        // 1. 书籍状态、分类与上次阅读时间
        XCTAssertEqual(restored.books.count, 1)
        XCTAssertEqual(restored.books[0].status, .reading)
        XCTAssertEqual(restored.books[0].category, "历史军事")
        XCTAssertNotNil(restored.books[0].lastReadAt)
        // 2. 书源逐条容错
        XCTAssertEqual(restored.sources.count, 1)
        // 3. 3 条净化规则 ID 均不冲突且保留 isRegex
        XCTAssertEqual(restored.replaceRules.count, 3)
        XCTAssertEqual(Set(restored.replaceRules.map(\.id)).count, 3)
        XCTAssertEqual(restored.replaceRules.first(where: { $0.name == "规则A" })?.isRegex, false)
        // 4. 书签正确关联真实 bookUrl 与作者清洗
        XCTAssertEqual(restored.highlights.count, 1)
        XCTAssertEqual(restored.highlights[0].bookUrl, bookUrl)
        XCTAssertEqual(restored.highlights[0].bookAuthor, "测试作者")
        // 5. 按日阅读统计展开为 3 天（非全堆在 1 天），且关联真实 bookUrl
        XCTAssertEqual(restored.readingSessions.count, 3)
        XCTAssertTrue(restored.readingSessions.allSatisfy { $0.bookUrl == bookUrl })
        XCTAssertEqual(restored.readingSessions.reduce(0) { $0 + $1.durationSeconds }, 7200)
        // 6. TTS 脚本 URL 清洗 + login.json 音色/密钥分离 + 默认引擎
        XCTAssertEqual(restored.ttsEngines.count, 1)
        XCTAssertEqual(restored.ttsEngines[0].urlTemplate, "https://tts.example.top/v1/audio/speech")
        XCTAssertEqual(restored.ttsEngines[0].voiceID, "zh-CN-XiaoxiaoNeural")
        XCTAssertTrue(restored.ttsEngines[0].isDefault)
        XCTAssertNil(restored.ttsEngines[0].headerJSON)
        XCTAssertEqual(restored.ttsSecrets[90001], "secret-demo-key")
        // 7. 阅读设置 & AI 配置
        XCTAssertEqual(restored.restoredSettings?.fontSize, 24.0)
        XCTAssertEqual(restored.restoredSettings?.readerTheme, "OLED 纯黑")
        XCTAssertEqual(restored.restoredSettings?.aiBaseURL, "https://ai.example.top/v1")
        XCTAssertEqual(restored.restoredSettings?.aiModel, "demo-model")
        // 8. AI 人物小传与前情提要
        XCTAssertEqual(restored.bookWikis.count, 1)
        XCTAssertEqual(restored.bookWikis[0].bookUrl, bookUrl)
        XCTAssertEqual(restored.bookWikis[0].characters.first?.name, "曹操")
        XCTAssertEqual(restored.bookWikis[0].characters.first?.relations.first?.targetName, "荀彧")
        XCTAssertEqual(restored.bookWikis[0].digests.first?.chapterIndex, 88)

        // 9. 验证重复导入阅读记录 100% 幂等（不会翻倍）
        let tmpDB = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }
        let pool = try PureReadSQLitePool(url: tmpDB, migrations: [PureReadKeyValueEngine.schemaMigration])
        let kv = PureReadKeyValueEngine(pool: pool)
        let statsStore = PureReadReadingStatsStore(kvStore: kv)
        await statsStore.mergeImportedSessions(restored.readingSessions)
        await statsStore.mergeImportedSessions(restored.readingSessions)
        let loaded = await statsStore.loadSessions()
        XCTAssertEqual(loaded.count, 3)
        XCTAssertEqual(loaded.reduce(0) { $0 + $1.durationSeconds }, 7200)
    }

    func testOptionalExternalBackupZIPFromEnv() async throws {
        guard let zipPath = ProcessInfo.processInfo.environment["PUREREAD_VERIFY_BACKUP_ZIP"],
              !zipPath.isEmpty else {
            return
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: zipPath))
        XCTAssertTrue(PureReadBackupArchiver.isBackupArchive(data))
        let payload = try PureReadBackupArchiver.importZIP(data)
        XCTAssertGreaterThan(payload.books.count, 0)
        XCTAssertGreaterThan(payload.sources.count, 0)
        XCTAssertGreaterThan(payload.replaceRules.count, 0)
        print("REAL_BACKUP_VERIFY books=\(payload.books.count) sources=\(payload.sources.count) rules=\(payload.replaceRules.count)")

        if ProcessInfo.processInfo.environment["PUREREAD_LIVE_FETCH"] == "1" {
            let net = PureReadNetworkStack()
            let service = PureReadBookSourceService(transport: net.pipeline)
            for b in payload.books {
                guard let src = payload.sources.first(where: { $0.bookSourceUrl == b.origin }) else {
                    XCTFail("未匹配到书源：\(b.name) -> \(b.origin)")
                    continue
                }
                let chapters = try await service.fetchChapters(book: b, source: src)
                print("  LIVE_TOC \(b.name) [\(src.bookSourceName)]: count=\(chapters.count) first=\(chapters.first?.title ?? "nil")")
                XCTAssertGreaterThan(chapters.count, 100, "\(b.name) 目录章节数异常")
                let targetIdx = min(max(0, b.currentChapterIndex), chapters.count - 1)
                let body = try await service.fetchChapterContent(
                    chapter: chapters[targetIdx],
                    book: b,
                    source: src,
                    replaceRules: payload.replaceRules
                )
                print("  LIVE_BODY \(b.name) ch[\(targetIdx)]=\(chapters[targetIdx].title) len=\(body.count) preview=\(body.prefix(80).replacingOccurrences(of: "\n", with: " "))")
                XCTAssertGreaterThan(body.count, 200, "\(b.name) 正文过短或拉取失败")
                XCTAssertFalse(body.contains("<br"), "正文残留原始 HTML 标签")
            }
        }
    }
}
