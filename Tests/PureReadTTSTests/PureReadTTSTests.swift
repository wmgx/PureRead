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

    func testBuiltInPolyphoneLexiconEveryEntryMatchesICUPinyin() {
        XCTAssertGreaterThanOrEqual(PureReadBuiltInPolyphoneLexicon.verifiedItems.count, 150)
        for item in PureReadBuiltInPolyphoneLexicon.verifiedItems {
            XCTAssertEqual(item.word.count, item.replacement.count, "Length mismatch for \(item.word)")
            if item.word == item.replacement { continue } // 恒等保护词跳过单字校验
            let wholeActual = (item.replacement.applyingTransform(.mandarinToLatin, reverse: false) ?? "")
                .precomposedStringWithCanonicalMapping
                .lowercased()
                .filter { !$0.isWhitespace }
            let wholeExpected = item.reading
                .precomposedStringWithCanonicalMapping
                .lowercased()
                .filter { !$0.isWhitespace }
            XCTAssertEqual(wholeActual, wholeExpected, "ICU mismatch for \(item.word) -> \(item.replacement)")

            let wChars = Array(item.word)
            let rChars = Array(item.replacement)
            let syllables = item.reading.split(separator: " ").map { String($0).precomposedStringWithCanonicalMapping.lowercased() }
            XCTAssertEqual(syllables.count, rChars.count, "Syllable count mismatch for \(item.word)")
            for i in 0..<wChars.count where wChars[i] != rChars[i] {
                let singleActual = (String(rChars[i]).applyingTransform(.mandarinToLatin, reverse: false) ?? "")
                    .precomposedStringWithCanonicalMapping
                    .lowercased()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertEqual(singleActual, syllables[i], "Single-char mismatch for \(item.word)[\(i)] \(rChars[i])")
            }
        }
    }

    func testPronunciationEnginePriorityNonOverlappingAndGuards() {
        // 1. 内置防误伤保护词：“不单于此”保留，“匈奴单于”替换为“匈奴蝉于”
        let guardText = "此举不单于此，连匈奴单于也大惊失色。"
        let guardOut = PureReadPronunciationEngine.apply(to: guardText, enableBuiltInLexicon: true)
        XCTAssertEqual(guardOut, "此举不单于此，连匈奴蝉于也大惊失色。")

        // 2. 四级优先级：手动规则 > 本章 AI > 本书继承 > 内置词典，且已替换区间绝不被低级规则二次串改
        let sample = "重瞳少年拜见尉迟恭，随后去见行长，又遇星宿老仙。"
        let out = PureReadPronunciationEngine.apply(
            to: sample,
            manualRules: [
                // 手动恒等规则屏蔽“重瞳”不被内置词典改写
                PureReadPronunciationEntry(original: "重瞳", replacement: "重瞳"),
                // 手动规则把“行长”改为“航掌”，且后续规则若匹配“航”或“掌”绝不能二次篡改
                PureReadPronunciationEntry(original: "行长", replacement: "航掌")
            ],
            chapterAIRules: [
                PureReadPronunciationEntry(original: "重瞳", replacement: "虫瞳"),
                PureReadPronunciationEntry(original: "航掌", replacement: "错掌"),
                PureReadPronunciationEntry(original: "尉迟恭", replacement: "御池公")
            ],
            bookAIRules: [
                PureReadPronunciationEntry(original: "尉迟恭", replacement: "玉池恭")
            ],
            enableBuiltInLexicon: true
        )
        XCTAssertEqual(out, "重瞳少年拜见御池公，随后去见航掌，又遇星秀老仙。")

        // 3. 手动正则规则锁区后不被内置词典覆盖
        let regexOut = PureReadPronunciationEngine.apply(
            to: "天生重瞳",
            manualRules: [PureReadPronunciationEntry(original: "重(瞳)", replacement: "冲$1", isRegex: true)],
            enableBuiltInLexicon: true
        )
        XCTAssertEqual(regexOut, "天生冲瞳")

        // 4. 关闭内置词典时仅保留手动与 AI 规则
        let noBuiltIn = PureReadPronunciationEngine.apply(
            to: "匈奴单于拜见星宿。",
            chapterAIRules: [PureReadPronunciationEntry(original: "单于", replacement: "蝉于")],
            enableBuiltInLexicon: false
        )
        XCTAssertEqual(noBuiltIn, "匈奴蝉于拜见星宿。")
    }

    func testSpeechTextNormalizerCleansArtifactsAndCJKSpaces() {
        // 零宽字符清理后仍能命中多音字
        let zw = "匈奴单\u{200B}于大惊......---★☆。。"
        let normalized = PureReadSpeechTextNormalizer.normalizeForSpeech(zw)
        XCTAssertEqual(normalized, "匈奴单于大惊……——。")
        XCTAssertEqual(
            PureReadPronunciationEngine.apply(to: normalized, enableBuiltInLexicon: true),
            "匈奴蝉于大惊……——。"
        )

        // 引号与方头/书名括号剥离：彻底消除『不行』、“玄铁令”、【系统】、《道德经》在 TTS 中造成的莫名空拍
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他说『不行』，但我还是去了。"),
            "他说不行，但我还是去了。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("「他说『不行』，但我还是去了。」"),
            "他说不行，但我还是去了。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他拿起那块“玄铁令”仔细端详，又想起“九霄剑诀”。"),
            "他拿起那块玄铁令仔细端详，又想起九霄剑诀。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("只听“砰”的一声，大门被踹开了。"),
            "只听砰的一声，大门被踹开了。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他启动了【九霄剑阵】迎敌。"),
            "他启动了九霄剑阵迎敌。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("【系统提示】恭喜宿主突破境界！"),
            "系统提示，恭喜宿主突破境界！"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他捧着那卷《道德经》缓缓走出大殿。"),
            "他捧着那卷道德经缓缓走出大殿。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("刘盈笑道：“阿父莫急，此事我自有计较。”"),
            "刘盈笑道：阿父莫急，此事我自有计较。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他听到那句“这怎么可能？”，愣住了。"),
            "他听到那句这怎么可能？愣住了。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("“走吧”“好”"),
            "走吧，好"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("It’s John’s “book”."),
            "It's John's book."
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("他说 『不行』 ，但我还是去了。"),
            "他说不行，但我还是去了。"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("“我来了”他说道。"),
            "我来了，他说道。"
        )

        // 章节标题空格与长中文分句空格补逗号；短空格姓名与英文混排不误插逗号
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("第一章 风起云涌"),
            "第一章，风起云涌"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("清晨的阳光洒在青石板上 远处传来一阵马蹄声"),
            "清晨的阳光洒在青石板上，远处传来一阵马蹄声"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("张 三 使用 iPhone 手机"),
            "张 三 使用 iPhone 手机"
        )
        XCTAssertEqual(
            PureReadSpeechTextNormalizer.normalizeForSpeech("，随后转身离去。"),
            "随后转身离去。"
        )
    }

    func testDialogueSplitterPreservesInlineTermsAndNestedQuotes() {
        // 叙述中的专名、拟声、定语引号与嵌入逗号引号绝不误拆为孤立对话
        let inline1 = PureReadDialogueSplitter.split(text: "他拿起那块“玄铁令”仔细端详，又想起师父提过的“九霄剑诀”。")
        XCTAssertEqual(inline1.count, 1)
        XCTAssertFalse(inline1[0].isDialogue)

        let inline2 = PureReadDialogueSplitter.split(text: "只听“砰”的一声，大门被踹开了。")
        XCTAssertEqual(inline2.count, 1)
        XCTAssertFalse(inline2[0].isDialogue)

        let inline3 = PureReadDialogueSplitter.split(text: "他冷笑一声，说着“你以为这样就能逃得掉吗？”，随即拔剑出鞘。")
        XCTAssertEqual(inline3.count, 1)
        XCTAssertFalse(inline3[0].isDialogue)

        let inline4 = PureReadDialogueSplitter.split(text: "牌匾上写着：“青云宗”三个大字。")
        XCTAssertEqual(inline4.count, 1)
        XCTAssertFalse(inline4[0].isDialogue)

        let inline5 = PureReadDialogueSplitter.split(text: "他心里想：『不行』，这件事不能做。")
        XCTAssertEqual(inline5.count, 1)
        XCTAssertFalse(inline5[0].isDialogue)

        // 嵌套引号完整保留，不被正则错误截断
        let nested = PureReadDialogueSplitter.split(text: "「他说『不行』，但我还是去了。」")
        XCTAssertEqual(nested.count, 1)
        XCTAssertTrue(nested[0].isDialogue)
        XCTAssertEqual(nested[0].text, "他说『不行』，但我还是去了。")

        // 经典夹叙夹议对白（“……”他道，“……”）正确切分并传递说话人
        let splitDlg = PureReadDialogueSplitter.split(text: "“走吧！”韩立挥手道，“别让大人久等了。”")
        XCTAssertEqual(splitDlg.count, 3)
        XCTAssertTrue(splitDlg[0].isDialogue)
        XCTAssertFalse(splitDlg[1].isDialogue)
        XCTAssertTrue(splitDlg[2].isDialogue)
        XCTAssertEqual(splitDlg[2].inferredSpeaker, "韩立")
    }

    func testSentenceSplitterAbbreviationsEmbeddedQuotesStuttersAndMinorPauses() {
        let eng = "Mr. Smith and Dr. Li met J. K. Rowling at No. 3 St. Paul. Then they left."
        let engSpans = PureReadSentenceSplitter.split(segmentText: eng)
        XCTAssertEqual(engSpans.map(\.text), [
            "Mr. Smith and Dr. Li met J. K. Rowling at No. 3 St. Paul.",
            "Then they left."
        ])

        // 句中嵌入引号后接逗号不拆出前导逗号
        let embedded = "他听到那句“这怎么可能？”，愣住了。随后转身离去。"
        let embSpans = PureReadSentenceSplitter.split(segmentText: embedded)
        XCTAssertEqual(embSpans.map(\.text), [
            "他听到那句“这怎么可能？”，愣住了。",
            "随后转身离去。"
        ])

        // 短结巴省略号不劈开
        let stutter = "他……他居然死了！众人皆惊。"
        let stutterSpans = PureReadSentenceSplitter.split(segmentText: stutter)
        XCTAssertEqual(stutterSpans.map(\.text), [
            "他……他居然死了！",
            "众人皆惊。"
        ])

        // 仅含顿号的超长枚举按顿号自然细分，不把词切两半
        let enumList = "殿中陈列着青铜古鼎、玄铁重剑、紫金葫芦、九霄玉佩、沧海明珠、赤焰灵符、碧玉长笛、千年灵芝等无数珍宝。"
        let enumSpans = PureReadSentenceSplitter.split(segmentText: enumList, maxSentenceChars: 28)
        XCTAssertGreaterThanOrEqual(enumSpans.count, 2)
        XCTAssertTrue(enumSpans[0].text.hasSuffix("、"))
    }

    func testSpeechChunkerSceneBreaksDialogueLeadInAndBalancedLongParagraph() {
        // 1. 在线 TTS（splitDialogue: false）整段保留对白，并识别 *** 场景分隔线升级前段停顿
        let chapter = """
        刘盈笑道：“阿父莫急，此事我自有计较。”
        ***
        三日之后，长安城外春风拂面。
        """
        let onlineChunks = PureReadSpeechChunker.chunk(text: chapter, maxChars: 160, splitDialogue: false)
        XCTAssertEqual(onlineChunks.count, 2)
        XCTAssertEqual(onlineChunks[0].text, "刘盈笑道：“阿父莫急，此事我自有计较。”")
        XCTAssertEqual(onlineChunks[0].paragraphIndex, 0)
        XCTAssertEqual(onlineChunks[0].breakAfter, .sceneBreak)
        XCTAssertGreaterThanOrEqual(
            PureReadSpeechChunker.recommendedPause(after: onlineChunks[0].breakAfter, text: onlineChunks[0].text, userParagraphPause: 0.25),
            0.85
        )
        // 第二段索引仍为 2（与 PureReadSpeechPlanner.paragraphs 对齐，*** 占索引 1）
        XCTAssertEqual(onlineChunks[1].paragraphIndex, 2)
        XCTAssertEqual(onlineChunks[1].breakAfter, .paragraphEnd)

        // 2. 系统语音开启对白变调（splitDialogue: true）时，说话人引导语停顿为 0，仅段尾为 .paragraphEnd
        let sysChunks = PureReadSpeechChunker.chunk(text: "刘盈笑道：“阿父莫急，此事我自有计较。”", maxChars: 160, splitDialogue: true)
        XCTAssertEqual(sysChunks.count, 2)
        XCTAssertEqual(sysChunks[0].breakAfter, .dialogueLeadIn)
        XCTAssertEqual(
            PureReadSpeechChunker.recommendedPause(after: sysChunks[0].breakAfter, text: sysChunks[0].text, userParagraphPause: 0.4),
            0.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(sysChunks[1].breakAfter, .paragraphEnd)

        // 3. 超长多句段落只在完整句末分片，绝不撕裂闭合引号或省略号，并自动平衡尾段防止极短孤立尾
        let longPara = "第一句讲述清晨的山谷云雾缭绕，山风穿过松林发出低沉呜咽，远处的钟声缓缓回荡在青石小径之上。第二句描写主角推开古老的木门，看到院中石桌上摆着一只残破的青铜香炉，炉内还残留着淡淡檀香。第三句说他轻轻拂去灰尘，发现炉底刻着一行微小的古篆铭文，似乎记载着失传已久的剑诀。第四句收尾，他点了点头。"
        let packed = PureReadSpeechChunker.chunk(text: longPara, maxChars: 120, splitDialogue: false)
        XCTAssertGreaterThanOrEqual(packed.count, 2)
        for chunk in packed {
            XCTAssertLessThanOrEqual(chunk.text.count, 120)
            XCTAssertTrue(longPara.contains(chunk.text), "Chunk must remain exact substring of original text")
            XCTAssertTrue(chunk.text.hasSuffix("。"), "Every chunk should end cleanly at sentence boundary: \(chunk.text)")
        }
        XCTAssertGreaterThanOrEqual(packed.last?.text.count ?? 0, 20, "Balanced packing should avoid tiny orphan tail")
        XCTAssertEqual(packed.first?.breakAfter, .sentenceBoundary)
        XCTAssertEqual(packed.last?.breakAfter, .paragraphEnd)

        // 4. 超长无句号连句在子句逗号切分，绝不词中硬截断，且半句衔接不额外停顿
        let longRunOn = "青石巷口暮色四合，微风吹动檐角铜铃叮当作响，远处灯火次第亮起，行人脚步渐缓，唯有茶肆里还飘出一缕淡淡的龙井清香，老板娘站在门廊下轻轻摇着蒲扇，看着巷尾缓缓走来的青衫书生，忍不住微微一笑"
        let runOnChunks = PureReadSpeechChunker.chunk(text: longRunOn, maxChars: 60, splitDialogue: false)
        XCTAssertGreaterThanOrEqual(runOnChunks.count, 2)
        XCTAssertEqual(runOnChunks[0].breakAfter, .clauseContinuation)
        XCTAssertTrue(runOnChunks[0].text.hasSuffix("，"))
        XCTAssertEqual(
            PureReadSpeechChunker.recommendedPause(after: runOnChunks[0].breakAfter, text: runOnChunks[0].text, userParagraphPause: 0.3),
            0.0,
            accuracy: 0.0001
        )
    }

    func testHttpTTSGETTemplateEncodesSpecialCharactersInTextAndVoice() async throws {
        let template = "https://tts.example.com/speak?voice={{voice}}&speed={{speakSpeed}}&text={{speakText}}"
        let text = "A&B=1+2#章节?x/y%20 朗读测试"
        let voice = "晓晓 & 男声+1=测试#v2/a?b"

        let resolved = try XCTUnwrap(
            PureReadHttpTTSService.resolveGETURL(
                template: template,
                text: text,
                speechRate: 1.2,
                voice: voice
            )
        )
        XCTAssertNil(resolved.fragment, "Unencoded '#' must not split URL into a fragment")
        let resolvedComponents = try XCTUnwrap(URLComponents(url: resolved, resolvingAgainstBaseURL: false))
        let rawQuery = try XCTUnwrap(resolvedComponents.percentEncodedQuery)
        XCTAssertTrue(rawQuery.contains("%26"), "Expected '&' to be percent-encoded")
        XCTAssertTrue(rawQuery.contains("%3D"), "Expected '=' to be percent-encoded")
        XCTAssertTrue(rawQuery.contains("%2B"), "Expected '+' to be percent-encoded")
        XCTAssertTrue(rawQuery.contains("%23"), "Expected '#' to be percent-encoded")

        let items = resolvedComponents.queryItems ?? []
        let queryDict = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryDict["text"], text)
        XCTAssertEqual(queryDict["voice"], voice)
        XCTAssertEqual(queryDict["speed"], "12")

        // 端到端验证 synthesize() 实际发出的 GET URLRequest
        CapturingTTSURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CapturingTTSURLProtocol.self]
        let service = PureReadHttpTTSService(session: URLSession(configuration: sessionConfig))
        let engineConfig = PureReadTTSEngineConfig(
            id: 3001,
            name: "GET 编码测试",
            urlTemplate: "https://tts.example.com/api?text={{text}}&voice={{voice}}",
            voiceID: voice
        )
        let audio = try await service.synthesize(config: engineConfig, text: text, speechRate: 1.0)
        XCTAssertFalse(audio.isEmpty)

        let capturedURL = try XCTUnwrap(CapturingTTSURLProtocol.lastCapturedURL())
        XCTAssertNil(capturedURL.fragment)
        let capturedItems = URLComponents(url: capturedURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let capturedDict = Dictionary(uniqueKeysWithValues: capturedItems.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(capturedDict["text"], text)
        XCTAssertEqual(capturedDict["voice"], voice)
    }

    func testSpeechTextSanitizerAppliesScopedReplaceRulesAndStripsImageTokens() {
        let rules = [
            PureReadReplaceRule(
                id: 1,
                name: "清理广告",
                pattern: #"（本章完.*?）"#,
                replacement: "",
                isRegex: true,
                scope: nil,
                scopeTitle: false,
                scopeContent: true,
                isEnabled: true
            ),
            PureReadReplaceRule(
                id: 2,
                name: "仅限剑来",
                pattern: "错别字",
                replacement: "正字",
                isRegex: false,
                scope: "剑来",
                scopeTitle: false,
                scopeContent: true,
                isEnabled: true
            ),
            PureReadReplaceRule(
                id: 3,
                name: "仅作用于标题",
                pattern: "正文保留",
                replacement: "不应替换",
                isRegex: false,
                scope: nil,
                scopeTitle: true,
                scopeContent: false,
                isEnabled: true
            ),
            PureReadReplaceRule(
                id: 4,
                name: "已禁用规则",
                pattern: "保持原样",
                replacement: "被误改",
                isRegex: false,
                scope: nil,
                scopeTitle: false,
                scopeContent: true,
                isEnabled: false
            )
        ]

        let raw = """
        [[IMG:cover.jpg|插图一]]
        正文保留，错别字，保持原样。（本章完，求月票）
        [[PR_IMG:figure_2.png|插图二]]
        """

        let cleanedForMatchedBook = PureReadSpeechTextSanitizer.sanitize(
            raw,
            bookName: "剑来",
            sourceUrl: "https://source.example.com",
            replaceRules: rules,
            enableReplaceRules: true
        )
        XCTAssertEqual(cleanedForMatchedBook, "正文保留，正字，保持原样。")

        let cleanedForOtherBook = PureReadSpeechTextSanitizer.sanitize(
            raw,
            bookName: "雪中悍刀行",
            sourceUrl: "https://other.example.com",
            replaceRules: rules,
            enableReplaceRules: true
        )
        XCTAssertEqual(cleanedForOtherBook, "正文保留，错别字，保持原样。")

        let rulesDisabled = PureReadSpeechTextSanitizer.sanitize(
            raw,
            bookName: "剑来",
            sourceUrl: "https://source.example.com",
            replaceRules: rules,
            enableReplaceRules: false
        )
        XCTAssertEqual(rulesDisabled, "正文保留，错别字，保持原样。（本章完，求月票）")
    }
}

private final class CapturingTTSRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lastURL: URL?

    func reset() {
        lock.lock()
        lastURL = nil
        lock.unlock()
    }

    func record(_ url: URL?) {
        lock.lock()
        lastURL = url
        lock.unlock()
    }

    func latestURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return lastURL
    }
}

private final class CapturingTTSURLProtocol: URLProtocol {
    private static let box = CapturingTTSRequestBox()

    static func reset() {
        box.reset()
    }

    static func lastCapturedURL() -> URL? {
        box.latestURL()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.box.record(request.url)
        let url = request.url ?? URL(string: "https://tts.example.com")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "audio/mpeg"]
        )!
        let validMP3 = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20])
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: validMP3)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
