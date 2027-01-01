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

    func testBackupV3RoundTripPreservesSubscriptionsAndSanitizesSourceCookies() throws {
        let source = PureReadBookSource(
            bookSourceUrl: "https://cookie.example",
            bookSourceName: "需登录源",
            header: #"{"Cookie":"session=secret999","User-Agent":"PureReadTest"}"#
        )
        let sub = PureReadSourceSubscription(
            id: "sub-v3",
            name: "主力订阅",
            url: "https://repo.example/main.json",
            syncInterval: .daily,
            wifiOnly: true,
            autoEnableNewSources: true,
            removedSourcePolicy: .disable
        )
        let membership = PureReadSubscriptionMembership(
            subscriptionID: sub.id,
            sourceURL: source.bookSourceUrl,
            remoteRuleHash: source.remoteSyncFingerprint()
        )
        let localState = PureReadSourceLocalState(
            sourceURL: source.bookSourceUrl,
            isStandaloneLocal: false,
            userEnabled: true,
            customGroupOverride: "我的精选",
            isWeightLocked: true,
            isRuleLocallyModified: false,
            lastSyncedRuleHash: source.remoteSyncFingerprint()
        )

        let payload = PureReadBackupPayload(
            books: [],
            sources: [source],
            sourceSubscriptions: [sub],
            sourceSubscriptionMemberships: [membership],
            sourceLocalStates: [localState],
            replaceRules: [],
            ttsEngines: [],
            highlights: [],
            readingSessions: []
        )

        let zip = try PureReadBackupArchiver.exportZIP(payload: payload)
        let restored = try PureReadBackupArchiver.importZIP(zip)

        XCTAssertEqual(restored.manifest.schemaVersion, 3)
        XCTAssertEqual(restored.sourceSubscriptions.count, 1)
        XCTAssertEqual(restored.sourceSubscriptions.first?.name, "主力订阅")
        XCTAssertEqual(restored.sourceSubscriptionMemberships.count, 1)
        XCTAssertEqual(restored.sourceLocalStates.first?.customGroupOverride, "我的精选")

        let restoredHeader = restored.sources.first?.header ?? ""
        XCTAssertFalse(restoredHeader.contains("secret999"))
        XCTAssertTrue(restoredHeader.contains("PureReadTest"))
    }

    func testLegacyV2BackupWithoutSubscriptionFilesImportsCleanly() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyManifestJSON = """
        {
          "app": "PureRead",
          "schemaVersion": 2,
          "exportedAt": "2026-01-01T00:00:00Z",
          "bookCount": 0,
          "sourceCount": 1,
          "highlightCount": 0
        }
        """
        let src = PureReadBookSource(bookSourceUrl: "https://legacy.example", bookSourceName: "老版本源")
        let files: [(String, Data)] = [
            ("manifest.json", Data(legacyManifestJSON.utf8)),
            ("books.json", Data("[]".utf8)),
            ("sources.json", try encoder.encode([src])),
            ("replace_rules.json", Data("[]".utf8)),
            ("tts_engines.json", Data("[]".utf8)),
            ("highlights.json", Data("[]".utf8)),
            ("reading_sessions.json", Data("[]".utf8))
        ]
        let zip = try PureReadZipArchive.createArchive(files: files, compress: true)
        let restored = try PureReadBackupArchiver.importZIP(zip)

        XCTAssertEqual(restored.manifest.schemaVersion, 2)
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertTrue(restored.sourceSubscriptions.isEmpty)
        XCTAssertTrue(restored.sourceLocalStates.isEmpty)
    }

    func testWebDAVSubDirectoryResolutionAndEnsureDirectory() async throws {
        final class RecordingTransport: HTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _requests: [(method: String, url: String)] = []
            private var _statusByMethodAndPath: [String: Int] = [:]

            var requests: [(method: String, url: String)] {
                lock.lock(); defer { lock.unlock() }
                return _requests
            }

            func setStatus(_ code: Int, method: String, path: String) {
                lock.lock()
                _statusByMethodAndPath["\(method) \(path)"] = code
                lock.unlock()
            }

            func data(for request: URLRequest) async throws -> HTTPResponse {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://invalid.local")!
                let status: Int = lock.withLock {
                    _requests.append((method, url.absoluteString))
                    return _statusByMethodAndPath["\(method) \(url.path)"] ?? 201
                }
                return HTTPResponse(data: Data(), statusCode: status, headers: [:], finalURL: url)
            }
        }

        let transport = RecordingTransport()
        let client = WebDAVClient(transport: transport)
        let jianguo = WebDAVAccount(
            url: "https://dav.jianguoyun.com/dav/",
            username: "user@example.com",
            password: "app-password",
            subDirectory: "pureread"
        )

        let fileURL = try client.resolvedURL(account: jianguo, relativePath: "backup.zip", isDirectory: false)
        XCTAssertEqual(fileURL.absoluteString, "https://dav.jianguoyun.com/dav/pureread/backup.zip")

        let dirURL = try client.resolvedURL(account: jianguo, relativePath: "", isDirectory: true)
        XCTAssertEqual(dirURL.absoluteString, "https://dav.jianguoyun.com/dav/pureread/")

        try await client.ensureDirectory(account: jianguo, relativePath: "")
        try await client.upload(account: jianguo, relativePath: "backup.zip", data: Data("zip".utf8))

        let nested = WebDAVAccount(
            url: "https://dav.jianguoyun.com/dav/",
            username: "u",
            password: "p",
            subDirectory: "/apps/pureread/"
        )
        try await client.ensureDirectory(account: nested, relativePath: "v3")

        let recorded = transport.requests
        XCTAssertEqual(recorded[0].method, "MKCOL")
        XCTAssertEqual(recorded[0].url, "https://dav.jianguoyun.com/dav/pureread/")
        XCTAssertEqual(recorded[1].method, "PUT")
        XCTAssertEqual(recorded[1].url, "https://dav.jianguoyun.com/dav/pureread/backup.zip")
        XCTAssertEqual(recorded[2].url, "https://dav.jianguoyun.com/dav/apps/")
        XCTAssertEqual(recorded[3].url, "https://dav.jianguoyun.com/dav/apps/pureread/")
        XCTAssertEqual(recorded[4].url, "https://dav.jianguoyun.com/dav/apps/pureread/v3/")

        // 未建子目录前测试连接应能平滑回退验证根目录，不因 404 误报失败
        transport.setStatus(404, method: "PROPFIND", path: "/dav/pureread")
        transport.setStatus(404, method: "PROPFIND", path: "/dav/pureread/")
        transport.setStatus(207, method: "PROPFIND", path: "/dav")
        transport.setStatus(207, method: "PROPFIND", path: "/dav/")
        try await client.testConnection(account: jianguo)
    }

    func testBackupRoundTripPreservesBookmarksSettingsAndSecretsToggle() throws {
        let bookmark = PureReadBookmark(
            bookUrl: "https://example.com/book/1",
            bookName: "测试书",
            bookAuthor: "作者甲",
            chapterIndex: 7,
            chapterPosition: 128,
            chapterTitle: "第八章 重逢",
            excerpt: "月色如水",
            note: "名场面"
        )
        let source = PureReadBookSource(
            bookSourceUrl: "https://secret.example",
            bookSourceName: "凭据测试源",
            header: #"{"Cookie":"sid=secret_cookie_val","User-Agent":"PureRead"}"#
        )
        let tts = PureReadTTSEngineConfig(
            id: 42,
            name: "私有语音",
            urlTemplate: "https://tts.example/v1/speech",
            headerJSON: #"{"Authorization":"Bearer secret_header_tok","Accept":"audio/mpeg"}"#,
            voiceID: "xiaoxiao",
            isDefault: true
        )
        let settings = PureReadRestoredSettings(
            fontSize: 20,
            lineSpacing: 12,
            readerTheme: "羊皮",
            defaultTTSEngineID: 42,
            aiBaseURL: "https://api.example/v1",
            aiModel: "gpt-4o-mini"
        )
        let groupsJSON = #"[{"id":1,"name":"历史","sortOrder":0}]"#
        let pronJSON = #"[{"id":"00000000-0000-0000-0000-000000000001","original":"重","replacement":"chóng","isRegex":false,"bookScope":"","isEnabled":true}]"#

        // 1. 默认脱敏导出（includeSecrets: false）
        let sanitizedPayload = PureReadBackupPayload(
            books: [],
            sources: [source],
            replaceRules: [],
            ttsEngines: [tts],
            highlights: [],
            bookmarks: [bookmark],
            readingSessions: [],
            restoredSettings: settings,
            bookGroupsJSON: groupsJSON,
            pronunciationRulesJSON: pronJSON,
            ttsSecrets: [42: "sk-tts-secret-key"],
            includeSecrets: false
        )
        let sanitizedZip = try PureReadBackupArchiver.exportZIP(payload: sanitizedPayload)
        let restoredSanitized = try PureReadBackupArchiver.importZIP(sanitizedZip)

        XCTAssertEqual(restoredSanitized.bookmarks.count, 1)
        XCTAssertEqual(restoredSanitized.bookmarks.first?.id, bookmark.id)
        XCTAssertEqual(restoredSanitized.bookmarks.first?.chapterPosition, 128)
        XCTAssertEqual(restoredSanitized.bookGroupsJSON, groupsJSON)
        XCTAssertEqual(restoredSanitized.pronunciationRulesJSON, pronJSON)
        XCTAssertEqual(restoredSanitized.restoredSettings?.fontSize, 20)
        XCTAssertEqual(restoredSanitized.restoredSettings?.readerTheme, "羊皮")
        XCTAssertFalse(restoredSanitized.sources.first?.header?.contains("secret_cookie_val") ?? false)
        XCTAssertFalse(restoredSanitized.ttsEngines.first?.headerJSON?.contains("secret_header_tok") ?? false)
        XCTAssertTrue(restoredSanitized.ttsSecrets.isEmpty)

        // 2. 开启包含服务凭据（includeSecrets: true）
        let fullPayload = PureReadBackupPayload(
            books: [],
            sources: [source],
            replaceRules: [],
            ttsEngines: [tts],
            highlights: [],
            bookmarks: [bookmark],
            readingSessions: [],
            restoredSettings: settings,
            bookGroupsJSON: groupsJSON,
            pronunciationRulesJSON: pronJSON,
            ttsSecrets: [42: "sk-tts-secret-key"],
            includeSecrets: true
        )
        let fullZip = try PureReadBackupArchiver.exportZIP(payload: fullPayload)
        let restoredFull = try PureReadBackupArchiver.importZIP(fullZip)

        XCTAssertEqual(restoredFull.bookmarks.count, 1)
        XCTAssertTrue(restoredFull.sources.first?.header?.contains("secret_cookie_val") ?? false)
        XCTAssertTrue(restoredFull.ttsEngines.first?.headerJSON?.contains("secret_header_tok") ?? false)
        XCTAssertEqual(restoredFull.ttsSecrets[42], "sk-tts-secret-key")
    }

    func testLosslessLocalBookAssetsAIInsightsSourceAuthAndCrossDeviceLocalProgressMerge() throws {
        // 1. 本地书在不同设备上随机 UUID 不同，按规范化书名+作者无冲突合并最新进度
        let iPhoneBook = PureReadBook(
            bookUrl: "pureread-local://epub/11111111-1111-1111-1111-111111111111",
            origin: "local",
            kind: .localEPUB,
            name: "北宋风华",
            author: "张三",
            currentChapterIndex: 5,
            currentChapterPosition: 2,
            lastReadAt: Date(timeIntervalSince1970: 1_000)
        )
        let iPadBook = PureReadBook(
            bookUrl: "pureread-local://epub/22222222-2222-2222-2222-222222222222",
            origin: "local",
            kind: .localEPUB,
            name: "北宋风华",
            author: "张三",
            currentChapterIndex: 12,
            currentChapterPosition: 4,
            lastReadAt: Date(timeIntervalSince1970: 2_000)
        )
        let mergedProgress = PureReadSyncCoordinator.mergeProgressRecords(
            local: PureReadSyncCoordinator.makeProgressRecords(from: [iPhoneBook]),
            remote: PureReadSyncCoordinator.makeProgressRecords(from: [iPadBook])
        )
        XCTAssertEqual(mergedProgress.count, 1)
        XCTAssertEqual(mergedProgress[0].chapterIndex, 12)
        XCTAssertTrue(mergedProgress[0].matchesBook(iPhoneBook))
        XCTAssertTrue(mergedProgress[0].matchesBook(iPadBook))

        // 2. 完整备份无损往返：本地书章节、本地书实体文件、AI 伴读笔记与书源登录凭证（脱敏 vs 完整）
        let ch = PureReadChapter(bookUrl: iPhoneBook.bookUrl, url: "\(iPhoneBook.bookUrl)#0", title: "第一章", index: 0)
        let localFiles: [String: Data] = [
            "tok1/chapter-0.txt": Data("正文内容".utf8),
            "tok1/images/map.png": Data([0x89, 0x50, 0x4E, 0x47])
        ]
        let aiFiles: [String: Data] = [
            "b-123/genre.json": Data(#"{"genre":"historical_novel","isManual":false}"#.utf8),
            "b-123/ch-0.json": Data(#"{"summary":"第一章摘要"}"#.utf8)
        ]
        let authBlob = Data(#"{"https://src.test":{"loginInfo":{"user":"u1"},"updatedAt":0}}"#.utf8)

        let sanitized = try PureReadBackupArchiver.importZIP(
            PureReadBackupArchiver.exportZIP(
                payload: PureReadBackupPayload(
                    books: [iPhoneBook],
                    sources: [],
                    replaceRules: [],
                    ttsEngines: [],
                    highlights: [],
                    readingSessions: [],
                    localBookChapters: [ch],
                    localBookFiles: localFiles,
                    aiInsightFiles: aiFiles,
                    sourceAuthData: authBlob,
                    includeSecrets: false
                )
            )
        )
        XCTAssertEqual(sanitized.localBookChapters.count, 1)
        XCTAssertEqual(sanitized.localBookFiles["tok1/chapter-0.txt"], Data("正文内容".utf8))
        XCTAssertEqual(sanitized.localBookFiles["tok1/images/map.png"], Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(sanitized.aiInsightFiles.count, 2)
        XCTAssertNil(sanitized.sourceAuthData)

        let withSecrets = try PureReadBackupArchiver.importZIP(
            PureReadBackupArchiver.exportZIP(
                payload: PureReadBackupPayload(
                    books: [iPhoneBook],
                    sources: [],
                    replaceRules: [],
                    ttsEngines: [],
                    highlights: [],
                    readingSessions: [],
                    localBookChapters: [ch],
                    localBookFiles: localFiles,
                    aiInsightFiles: aiFiles,
                    sourceAuthData: authBlob,
                    includeSecrets: true
                )
            )
        )
        XCTAssertEqual(withSecrets.sourceAuthData, authBlob)
    }
}
