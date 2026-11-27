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
}
