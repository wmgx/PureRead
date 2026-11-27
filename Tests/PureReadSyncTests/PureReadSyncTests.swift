import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadModels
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
}
