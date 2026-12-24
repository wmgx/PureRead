import Foundation
import XCTest
@testable import PureReadModels
@testable import PureReadStorage
@testable import PureReadTTS

final class PureReadTTSTests: XCTestCase {
    func testEndpointNormalizationAndLiteralReplacement() {
        XCTAssertEqual(PureReadHttpTTSService.normalizeEndpoint("tts.wmgx.top"), "https://tts.wmgx.top")
        XCTAssertEqual(PureReadHttpTTSService.normalizeEndpoint("https://tts.wmgx.top/"), "https://tts.wmgx.top")
        XCTAssertEqual(PureReadHttpTTSService.normalizeEndpoint("http://127.0.0.1:8080/"), "http://127.0.0.1:8080")

        let template = "https://old.example.com/v1/speech?voice=xiaoxiao&text={{speakText}}"
        let updated = PureReadHttpTTSService.replacingEndpointLiteral(
            in: template,
            oldEndpoint: "old.example.com",
            newEndpoint: "tts.wmgx.top"
        )
        XCTAssertEqual(updated, "https://tts.wmgx.top/v1/speech?voice=xiaoxiao&text={{speakText}}")
    }

    func testRejectsHTTP200JSONAndHTMLWithBriefReason() {
        let jsonErr = Data(#"{"code":401,"message":"API Key 无效或已过期","detail":"long stack trace..."}"#.utf8)
        XCTAssertThrowsError(try PureReadHttpTTSService.validateAudioPayload(data: jsonErr, contentType: "application/json")) { err in
            XCTAssertTrue(err.localizedDescription.contains("API Key 无效或已过期"))
            XCTAssertFalse(err.localizedDescription.contains("stack trace"))
        }

        let htmlErr = Data("<html><body>502 Bad Gateway</body></html>".utf8)
        XCTAssertThrowsError(try PureReadHttpTTSService.validateAudioPayload(data: htmlErr, contentType: "text/html"))

        // 合法 ID3 MP3 头应通过校验
        let validMP3 = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20])
        XCTAssertNoThrow(try PureReadHttpTTSService.validateAudioPayload(data: validMP3, contentType: "audio/mpeg"))
    }

    func testVoiceParsingAndDialogueSplitting() {
        let payload = Data(#"{"voices":[{"id":"zh-CN-XiaoxiaoNeural","localName":"晓晓（温柔女声）","locale":"zh-CN","gender":"Female"}]}"#.utf8)
        let voices = PureReadHttpTTSService.parseVoicesJSON(payload)
        XCTAssertEqual(voices.count, 1)
        XCTAssertEqual(voices[0].displayName, "晓晓（温柔女声）")

        let segments = PureReadDialogueSplitter.split(text: "刘盈笑道：“阿父莫急，此事我自有计较。”\n众人皆惊。")
        XCTAssertEqual(segments.count, 3)
        XCTAssertFalse(segments[0].isDialogue)
        XCTAssertTrue(segments[1].isDialogue)
        XCTAssertEqual(segments[1].inferredSpeaker, "刘盈")
        XCTAssertEqual(segments[1].text, "阿父莫急，此事我自有计较。")
    }

    func testTTSConfigStorePersistsEngineAndSecretSeparately() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadTTSTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("tts.sqlite"))
        let store = PureReadTTSConfigStore(kvStore: stack.kv)
        let cfg = PureReadTTSEngineConfig(
            id: 1001,
            name: "自建语音",
            urlTemplate: "https://tts.wmgx.top",
            voiceID: "zh-CN-XiaoxiaoNeural",
            isDefault: true
        )
        try await store.saveEngine(cfg, setAsDefault: true)
        try await store.saveAPIKey("secret-demo-token", forEngineId: cfg.id)

        let loaded = await store.loadEngines()
        let key = await store.loadAPIKey(forEngineId: cfg.id)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.voiceID, "zh-CN-XiaoxiaoNeural")
        XCTAssertEqual(key, "secret-demo-token")
    }

    func testTTSConfigStoreThrowsOnCancelledTaskAndPreservesPersistedEngines() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadTTSCancelTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("tts.sqlite"))
        defer { stack.pool.close() }
        let store = PureReadTTSConfigStore(kvStore: stack.kv)

        let engine1 = PureReadTTSEngineConfig(
            id: 2001,
            name: "主自建 TTS",
            urlTemplate: "https://tts.wmgx.top",
            voiceID: "zh-CN-YunxiNeural",
            isDefault: true
        )
        try await store.saveEngine(engine1, setAsDefault: true)

        // 在已取消的 Task 中读取必须抛错，绝不能返回空数组误判为“没有配置”
        let cancelledRead = Task { () async -> Result<[PureReadTTSEngineConfig], Error> in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                return .success(try await store.loadEnginesThrowing())
            } catch {
                return .failure(error)
            }
        }
        let readResult = await cancelledRead.value
        switch readResult {
        case .success:
            XCTFail("Expected loadEnginesThrowing() to throw CancellationError inside cancelled Task")
        case .failure(let error):
            XCTAssertTrue(error is CancellationError)
        }

        // 在已取消的 Task 中写入也必须失败且绝不覆写磁盘上已有的引擎配置
        let engine2 = PureReadTTSEngineConfig(
            id: 2002,
            name: "临时引擎",
            urlTemplate: "https://tts2.example.com",
            isDefault: false
        )
        let cancelledSave = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.saveEngine(engine2, setAsDefault: false)
        }
        do {
            try await cancelledSave.value
            XCTFail("Expected saveEngine() to throw inside cancelled Task")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        // 正常任务再次读取时，原有自定义 TTS 配置完整保留
        let intact = try await store.loadEnginesThrowing()
        XCTAssertEqual(intact.count, 1)
        XCTAssertEqual(intact.first?.id, 2001)
        XCTAssertEqual(intact.first?.name, "主自建 TTS")
    }

    func testSentenceSplitterChineseQuotesEllipsisAndDecimals() {
        let text = "……他推开木门。院子里一片寂静！“真的吗？”她问道。圆周率约等于3.14，服务地址在tts.wmgx.top。Next sentence."
        let spans = PureReadSentenceSplitter.split(segmentText: text)
        XCTAssertEqual(spans.map(\.text), [
            "……他推开木门。",
            "院子里一片寂静！",
            "“真的吗？”",
            "她问道。",
            "圆周率约等于3.14，服务地址在tts.wmgx.top。",
            "Next sentence."
        ])
        XCTAssertEqual(spans.first?.startFraction ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(spans.last?.endFraction ?? -1, 1.0, accuracy: 0.0001)
        for idx in 1..<spans.count {
            XCTAssertGreaterThan(spans[idx].utf16Location, spans[idx - 1].utf16Location)
            XCTAssertEqual(spans[idx].startFraction, spans[idx - 1].endFraction, accuracy: 0.0001)
        }
    }

    func testSentenceSplitterSubSplitsLongRunOnClauseAndMapsLocationsAndTimes() {
        let runOn = "青石巷口暮色四合，微风吹动檐角铜铃叮当作响，远处灯火次第亮起，行人脚步渐缓，唯有茶肆里还飘出一缕淡淡的龙井清香，令人心神宁静，流连忘返。"
        let spans = PureReadSentenceSplitter.split(segmentText: runOn, maxSentenceChars: 40)
        XCTAssertGreaterThanOrEqual(spans.count, 2)
        for span in spans {
            XCTAssertLessThanOrEqual(span.text.count, 45)
        }

        // 验证系统语音字符位置映射（AVSpeechSynthesizerDelegate）
        for (idx, span) in spans.enumerated() {
            let midLoc = span.utf16Location + span.utf16Length / 2
            XCTAssertEqual(PureReadSentenceSplitter.sentenceIndex(atUTF16Location: midLoc, in: spans), idx)
        }

        // 验证在线 TTS 时间轴单调推进（AVAudioPlayer）
        let duration: TimeInterval = 12.0
        var prevIdx = 0
        for step in 0...24 {
            let t = duration * Double(step) / 24.0
            let idx = PureReadSentenceSplitter.sentenceIndex(atTime: t, duration: duration, in: spans)
            XCTAssertGreaterThanOrEqual(idx, prevIdx)
            prevIdx = idx
        }
        XCTAssertEqual(prevIdx, spans.count - 1)
    }
}
