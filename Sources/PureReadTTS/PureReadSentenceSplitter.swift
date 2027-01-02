import Foundation

/// 单个朗读切片内的句子级跨度（用于实时句子高亮、跨页跟随与在线 TTS 时间轴对齐）。
public struct PureReadSentenceSpan: Equatable, Hashable, Sendable {
    /// 句子在父切片字符串中的 UTF-16 起始偏移。
    public let utf16Location: Int
    /// 句子在父切片字符串中的 UTF-16 长度。
    public let utf16Length: Int
    /// 句子文本（已去除首尾空白）。
    public let text: String
    /// 相对朗读耗时权重（结合可读字符与标点停顿）。
    public let speechWeight: Double
    /// 在父切片总时长中的归一化起始比例 `[0, 1]`。
    public let startFraction: Double
    /// 在父切片总时长中的归一化结束比例 `[0, 1]`。
    public let endFraction: Double

    public init(
        utf16Location: Int,
        utf16Length: Int,
        text: String,
        speechWeight: Double,
        startFraction: Double,
        endFraction: Double
    ) {
        self.utf16Location = utf16Location
        self.utf16Length = utf16Length
        self.text = text
        self.speechWeight = speechWeight
        self.startFraction = startFraction
        self.endFraction = endFraction
    }

    public var nsRange: NSRange {
        NSRange(location: utf16Location, length: utf16Length)
    }
}

/// 朗读定位锚点：同时携带当前句原文、所属段落/切片原文、切片内偏移与全章进度提示，
/// 彻底消除短句（如“好。”、“怎么了？”）在同章内多次出现时的错位高亮与误跳页。
public struct PureReadSpokenAnchor: Equatable, Hashable, Sendable {
    public let sentenceText: String
    public let segmentText: String
    public let sentenceUTF16OffsetInSegment: Int
    public let progressHint: Double

    public init(
        sentenceText: String,
        segmentText: String,
        sentenceUTF16OffsetInSegment: Int = 0,
        progressHint: Double = 0
    ) {
        self.sentenceText = sentenceText
        self.segmentText = segmentText
        self.sentenceUTF16OffsetInSegment = max(0, sentenceUTF16OffsetInSegment)
        self.progressHint = min(1, max(0, progressHint))
    }
}

/// 朗读片段结束后的逻辑边界类型（用于驱动自然停顿节奏，彻底消除段内误加长停顿与场景分隔漏停顿）。
public enum PureReadSpeechBreakKind: String, Equatable, Hashable, Sendable {
    /// 说话人引导语后紧接对白（如“刘盈笑道：”后接对白），音频本身已带冒号停顿，无需额外延时。
    case dialogueLeadIn
    /// 超长单句在逗号/顿号/空白处切分后的半句衔接，无需额外延时。
    case clauseContinuation
    /// 同自然段内两个完整句子之间的分片边界（轻微句间停顿）。
    case sentenceBoundary
    /// 自然段结尾（遵循用户“段间停顿”配置）。
    case paragraphEnd
    /// 场景切换分隔线（如 `***`、`———`、`===`）前的自然段结尾（明显加长停顿）。
    case sceneBreak
}

/// 长段智能分片产出：保证 `text` 为原文精确子串（不破坏阅读器跟读定位），并携带精确段号与边界停顿语义。
public struct PureReadSpeechChunk: Equatable, Hashable, Sendable {
    public let text: String
    public let isDialogue: Bool
    public let inferredSpeaker: String?
    public let paragraphIndex: Int
    public let chapterFraction: Double
    public let breakAfter: PureReadSpeechBreakKind
    /// 是否为同一段超长叙述/对白被 `packLongSegment` 拆出的后续片段（pieceIdx > 0）。
    public let isContinuation: Bool

    public var isParagraphEnd: Bool {
        breakAfter == .paragraphEnd || breakAfter == .sceneBreak
    }

    public init(
        text: String,
        isDialogue: Bool,
        inferredSpeaker: String? = nil,
        paragraphIndex: Int,
        chapterFraction: Double,
        breakAfter: PureReadSpeechBreakKind,
        isContinuation: Bool = false
    ) {
        self.text = text
        self.isDialogue = isDialogue
        self.inferredSpeaker = inferredSpeaker
        self.paragraphIndex = paragraphIndex
        self.chapterFraction = chapterFraction
        self.breakAfter = breakAfter
        self.isContinuation = isContinuation
    }
}

/// 零依赖中英文句子级切分与朗读时间轴估算器：
/// - 优先按句末标点（`。！？；!?;…` 及非小数/域名/英文缩写的英文句号 `.`）切分，保留连用标点与紧随其后的闭合引号/括号；
/// - 自动保护句中嵌入引号（如 `听到“不可能？”，他愣住了。` 不在逗号前硬断）与短结巴省略号（如 `他……他死了！`）；
/// - 若单句超过 `maxSentenceChars`（如无句号的超长逗号连句），按 `，：——` > `、` > 空白 > 词边界分层平衡细分；
/// - 为每个句子计算“可读字符 + 停顿标点”加权时长占比，供在线 HTTP TTS（无字级时间戳）平滑同步句子高亮，
///   同时支持系统 `AVSpeechSynthesizer` 通过 `willSpeakRangeOfSpeechString` 精确映射当前句。
public enum PureReadSentenceSplitter {
    private static let strongEndScalars: Set<UInt32> = [
        0x3002, // 。
        0xFF01, // ！
        0xFF1F, // ？
        0xFF1B, // ；
        0x0021, // !
        0x003F, // ?
        0x003B, // ;
        0x2026  // …
    ]

    private static let clauseScalars: Set<UInt32> = [
        0xFF0C, // ，
        0x002C, // ,
        0xFF1A, // ：
        0x003A, // :
        0x2014, // —
        0x2013  // –
    ]

    private static let minorPauseScalars: Set<UInt32> = [
        0x3001  // 、
    ]

    private static let closingWrappers: Set<UInt32> = [
        0x201D, // ”
        0x2019, // ’
        0x300D, // 」
        0x300F, // 』
        0x0022, // "
        0x0027, // '
        0xFF09, // ）
        0x0029, // )
        0x3011, // 】
        0x005D, // ]
        0x300B, // 》
        0x003E  // >
    ]

    private static let closingQuoteScalars: Set<UInt32> = [
        0x201D, // ”
        0x2019, // ’
        0x300D, // 」
        0x300F, // 』
        0x0022  // "
    ]

    private static let embeddedQuoteFollowScalars: Set<UInt32> = [
        0xFF0C, // ，
        0x002C, // ,
        0x3001, // 、
        0x7684, // 的
        0x4E4B  // 之
    ]

    private static let englishAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "no", "vol",
        "ch", "fig", "inc", "ltd", "co", "gen", "col", "capt", "lt", "sgt",
        "rev", "hon", "pres", "gov", "dept", "est", "approx", "eg", "ie",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]

    public static func split(
        segmentText: String,
        maxSentenceChars: Int = 64
    ) -> [PureReadSentenceSpan] {
        let ns = segmentText as NSString
        let totalUTF16 = ns.length
        guard totalUTF16 > 0 else { return [] }

        // 1. 按句末标点切分原始句子范围
        var rawRanges: [NSRange] = []
        let scalars = Array(segmentText.unicodeScalars)
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(scalars.count + 1)
        var cursorUTF16 = 0
        for s in scalars {
            utf16Offsets.append(cursorUTF16)
            cursorUTF16 += s.utf16.count
        }
        utf16Offsets.append(cursorUTF16)

        var startScalarIdx = 0
        var readableCountInCurrent = 0
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if isReadable(s) {
                readableCountInCurrent += 1
            }

            let isEndPunct: Bool
            let isEllipsisCandidate: Bool
            if strongEndScalars.contains(s.value) {
                isEndPunct = true
                isEllipsisCandidate = (s.value == 0x2026)
            } else if s.value == 0x002E { // '.'
                let isDotEllipsis = (i + 1 < scalars.count && scalars[i + 1].value == 0x002E)
                isEndPunct = isEnglishSentencePeriod(at: i, in: scalars)
                isEllipsisCandidate = isDotEllipsis
            } else {
                isEndPunct = false
                isEllipsisCandidate = false
            }

            if isEndPunct && readableCountInCurrent > 0 {
                var endIdx = i + 1
                // 吞并连续句末标点（如“？！”，“……”，“...”）
                while endIdx < scalars.count && (strongEndScalars.contains(scalars[endIdx].value) || scalars[endIdx].value == 0x002E) {
                    endIdx += 1
                }
                let punctEndIdx = endIdx
                var swallowedClosingQuote = false
                // 吞并紧贴句末的闭合引号与括号（如 `。”`、`！”）`）
                while endIdx < scalars.count && closingWrappers.contains(scalars[endIdx].value) {
                    if closingQuoteScalars.contains(scalars[endIdx].value) {
                        swallowedClosingQuote = true
                    }
                    endIdx += 1
                }

                // 保护短结巴/停顿省略号（如“他……他死了！”“我……不知道。”），避免 1~3 字被强行劈开
                if isEllipsisCandidate && readableCountInCurrent <= 3 && !swallowedClosingQuote {
                    let hasMoreReadable = endIdx < scalars.count && scalars[endIdx...].contains(where: isReadable)
                    if hasMoreReadable {
                        i = punctEndIdx
                        continue
                    }
                }

                // 保护句中嵌入引号（如“听到那句‘不可能？’，他愣住了。”），避免在下句开头残留逗号/“的”
                if swallowedClosingQuote && endIdx < scalars.count
                    && embeddedQuoteFollowScalars.contains(scalars[endIdx].value) {
                    i = endIdx
                    continue
                }

                let rangeLoc = utf16Offsets[startScalarIdx]
                let rangeEnd = utf16Offsets[endIdx]
                if let trimmed = trimmedNSRange(in: ns, range: NSRange(location: rangeLoc, length: rangeEnd - rangeLoc)) {
                    rawRanges.append(trimmed)
                }
                startScalarIdx = endIdx
                readableCountInCurrent = 0
                i = endIdx
                continue
            }
            i += 1
        }

        if startScalarIdx < scalars.count {
            let rangeLoc = utf16Offsets[startScalarIdx]
            let tailRange = NSRange(location: rangeLoc, length: totalUTF16 - rangeLoc)
            if let trimmed = trimmedNSRange(in: ns, range: tailRange) {
                let tailText = ns.substring(with: trimmed)
                if containsReadableScalar(tailText) || rawRanges.isEmpty {
                    rawRanges.append(trimmed)
                } else if let last = rawRanges.popLast() {
                    // 尾部仅剩纯标点/引号时并入上一句
                    rawRanges.append(NSRange(location: last.location, length: NSMaxRange(trimmed) - last.location))
                }
            }
        }

        if rawRanges.isEmpty {
            if let fallback = trimmedNSRange(in: ns, range: NSRange(location: 0, length: totalUTF16)) {
                rawRanges = [fallback]
            } else {
                return []
            }
        }

        // 2. 对超长无句号连句按子句标点（，：—— > 、 > 空白 > 词边界）二次细分，避免单次高亮或合成跨度过大
        let effectiveMax = max(24, maxSentenceChars)
        var finalRanges: [NSRange] = []
        for range in rawRanges {
            let sub = ns.substring(with: range)
            if sub.count <= effectiveMax {
                finalRanges.append(range)
            } else {
                finalRanges.append(contentsOf: splitLongClauseRange(in: ns, range: range, maxChars: effectiveMax))
            }
        }

        // 3. 计算每句语音权重并归一化时间轴比例
        var weights: [Double] = []
        weights.reserveCapacity(finalRanges.count)
        for (idx, r) in finalRanges.enumerated() {
            let txt = ns.substring(with: r)
            let isLast = idx == finalRanges.count - 1
            weights.append(estimateSpeechWeight(for: txt, isTrailingSpan: isLast))
        }
        let totalWeight = max(0.001, weights.reduce(0, +))

        var spans: [PureReadSentenceSpan] = []
        spans.reserveCapacity(finalRanges.count)
        var acc = 0.0
        for (idx, r) in finalRanges.enumerated() {
            let w = weights[idx]
            let startFrac = acc / totalWeight
            acc += w
            let endFrac = (idx == finalRanges.count - 1) ? 1.0 : min(1.0, acc / totalWeight)
            spans.append(PureReadSentenceSpan(
                utf16Location: r.location,
                utf16Length: r.length,
                text: ns.substring(with: r),
                speechWeight: w,
                startFraction: startFrac,
                endFraction: endFrac
            ))
        }
        return spans
    }

    /// 根据 `AVSpeechSynthesizer` 回调的 UTF-16 字符偏移映射当前句子索引。
    public static func sentenceIndex(
        atUTF16Location location: Int,
        in spans: [PureReadSentenceSpan]
    ) -> Int {
        guard !spans.isEmpty else { return 0 }
        if location <= spans[0].utf16Location { return 0 }
        for (idx, span) in spans.enumerated() {
            let end = span.utf16Location + span.utf16Length
            if location >= span.utf16Location && location < end {
                return idx
            }
        }
        if let lastBefore = spans.lastIndex(where: { $0.utf16Location <= location }) {
            return lastBefore
        }
        return 0
    }

    /// 根据 `AVAudioPlayer` 当前播放时间与总时长映射当前句子索引。
    public static func sentenceIndex(
        atTime currentTime: TimeInterval,
        duration: TimeInterval,
        in spans: [PureReadSentenceSpan]
    ) -> Int {
        guard !spans.isEmpty else { return 0 }
        guard duration > 0.05 else { return 0 }
        let fraction = min(1.0, max(0.0, currentTime / duration))
        for (idx, span) in spans.enumerated() {
            if fraction < span.endFraction {
                return idx
            }
        }
        return spans.count - 1
    }

    /// 将发声文本的句子索引安全映射回展示文本的句子索引（兼容多音字规则替换前后句数微差）。
    public static func mapSentenceIndex(
        spokenIndex: Int,
        spokenSpans: [PureReadSentenceSpan],
        displaySpans: [PureReadSentenceSpan]
    ) -> Int {
        guard !displaySpans.isEmpty else { return 0 }
        let clamped = min(max(0, spokenIndex), max(0, spokenSpans.count - 1))
        if spokenSpans.count == displaySpans.count {
            return clamped
        }
        guard spokenSpans.indices.contains(clamped) else { return 0 }
        let mid = (spokenSpans[clamped].startFraction + spokenSpans[clamped].endFraction) * 0.5
        for (idx, span) in displaySpans.enumerated() {
            if mid <= span.endFraction {
                return idx
            }
        }
        return displaySpans.count - 1
    }

    // MARK: - Helpers

    private static func splitLongClauseRange(
        in ns: NSString,
        range: NSRange,
        maxChars: Int
    ) -> [NSRange] {
        let text = ns.substring(with: range)
        let scalars = Array(text.unicodeScalars)
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(scalars.count + 1)
        var acc = range.location
        for s in scalars {
            utf16Offsets.append(acc)
            acc += s.utf16.count
        }
        utf16Offsets.append(acc)

        let minChunk = max(12, maxChars / 3)
        var result: [NSRange] = []
        var chunkStart = 0

        while chunkStart < scalars.count {
            let remaining = scalars.count - chunkStart
            if remaining <= maxChars {
                let r = NSRange(location: utf16Offsets[chunkStart], length: NSMaxRange(range) - utf16Offsets[chunkStart])
                if let trimmed = trimmedNSRange(in: ns, range: r) {
                    if !result.isEmpty && ns.substring(with: trimmed).count < 6 {
                        let prev = result.removeLast()
                        result.append(NSRange(location: prev.location, length: NSMaxRange(trimmed) - prev.location))
                    } else {
                        result.append(trimmed)
                    }
                }
                break
            }

            // 若剩余长度在 (maxChars, maxChars * 2] 之间，优先选择靠近中点的子句标点，避免切出极短残尾
            let preferBalanced = remaining <= maxChars * 2
            let idealTarget = preferBalanced ? (remaining / 2) : (maxChars - 6)
            let searchLimit = min(scalars.count, chunkStart + maxChars)

            var bestClauseCut: Int?
            var bestClauseScore = Int.max
            var bestMinorCut: Int?
            var bestMinorScore = Int.max
            var lastSpaceCut: Int?

            var i = chunkStart
            while i < searchLimit {
                let s = scalars[i]
                if clauseScalars.contains(s.value) {
                    var endIdx = i + 1
                    while endIdx < scalars.count
                        && (clauseScalars.contains(scalars[endIdx].value) || closingWrappers.contains(scalars[endIdx].value)) {
                        endIdx += 1
                    }
                    let len = endIdx - chunkStart
                    if len >= minChunk && len <= maxChars + 4 {
                        let remainingAfter = scalars.count - endIdx
                        if remainingAfter == 0 || remainingAfter >= 6 {
                            let score = preferBalanced ? abs(len - idealTarget) : (maxChars - len)
                            if score < bestClauseScore {
                                bestClauseScore = score
                                bestClauseCut = endIdx
                            }
                        }
                    }
                    i = endIdx
                    continue
                } else if minorPauseScalars.contains(s.value) {
                    var endIdx = i + 1
                    while endIdx < scalars.count && closingWrappers.contains(scalars[endIdx].value) {
                        endIdx += 1
                    }
                    let len = endIdx - chunkStart
                    if len >= minChunk && len <= maxChars + 2 {
                        let remainingAfter = scalars.count - endIdx
                        if remainingAfter == 0 || remainingAfter >= 6 {
                            let score = preferBalanced ? abs(len - idealTarget) : (maxChars - len)
                            if score < bestMinorScore {
                                bestMinorScore = score
                                bestMinorCut = endIdx
                            }
                        }
                    }
                    i = endIdx
                    continue
                } else if CharacterSet.whitespaces.contains(s) {
                    var endIdx = i + 1
                    while endIdx < scalars.count && CharacterSet.whitespaces.contains(scalars[endIdx]) {
                        endIdx += 1
                    }
                    if endIdx - chunkStart >= minChunk {
                        lastSpaceCut = endIdx
                    }
                    i = endIdx
                    continue
                }
                i += 1
            }

            let cut: Int
            if let c = bestClauseCut {
                cut = c
            } else if let m = bestMinorCut {
                cut = m
            } else if let sp = lastSpaceCut {
                cut = sp
            } else {
                // 极端无标点无空格长串：回退避开英文单词/数字中间，避免把“HTTP200”切两半
                var fallbackCut = searchLimit
                if fallbackCut < scalars.count && isASCIIAlnum(scalars[fallbackCut]) {
                    var back = fallbackCut
                    while back > chunkStart + minChunk && isASCIIAlnum(scalars[back - 1]) {
                        back -= 1
                    }
                    if back > chunkStart + minChunk && !isASCIIAlnum(scalars[back - 1]) {
                        fallbackCut = back
                    }
                }
                cut = max(chunkStart + 1, fallbackCut)
            }

            let r = NSRange(location: utf16Offsets[chunkStart], length: utf16Offsets[cut] - utf16Offsets[chunkStart])
            if let trimmed = trimmedNSRange(in: ns, range: r) {
                result.append(trimmed)
            }
            chunkStart = cut
        }

        return result.isEmpty ? [range] : result
    }

    private static func isASCIIAlnum(_ s: UnicodeScalar) -> Bool {
        (0x30...0x39).contains(s.value)
            || (0x41...0x5A).contains(s.value)
            || (0x61...0x7A).contains(s.value)
    }

    private static func isASCIILetter(_ s: UnicodeScalar) -> Bool {
        (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func isEnglishSentencePeriod(at idx: Int, in scalars: [UnicodeScalar]) -> Bool {
        let prevIsDigit = idx > 0 && (0x30...0x39).contains(scalars[idx - 1].value)
        let nextIsDigit = (idx + 1) < scalars.count && (0x30...0x39).contains(scalars[idx + 1].value)
        if prevIsDigit && nextIsDigit { return false }
        if idx + 1 >= scalars.count { return true }
        let next = scalars[idx + 1]
        if next.value == 0x002E { return true } // "..."

        // 检查常见英文缩写（Mr. / Dr. / No. / St.）及人名首字母缩写（J. K. Rowling）
        if idx > 0 && isASCIILetter(scalars[idx - 1]) {
            var start = idx - 1
            while start > 0 && isASCIILetter(scalars[start - 1]) {
                start -= 1
            }
            let tokenLen = idx - start
            if tokenLen == 1 {
                // 单字母缩写（如 J. K. Rowling / U.S.A.），后接空格+字母或直接接字母时不断句
                let scalarVal = scalars[start].value
                if (0x41...0x5A).contains(scalarVal) {
                    if isASCIILetter(next) { return false }
                    if CharacterSet.whitespaces.contains(next) {
                        var k = idx + 1
                        while k < scalars.count && CharacterSet.whitespaces.contains(scalars[k]) { k += 1 }
                        if k < scalars.count && (0x41...0x5A).contains(scalars[k].value) {
                            return false
                        }
                    }
                }
            } else if tokenLen <= 6 {
                let token = String(String.UnicodeScalarView(scalars[start..<idx])).lowercased()
                if englishAbbreviations.contains(token) {
                    if CharacterSet.whitespaces.contains(next) || (0x30...0x39).contains(next.value) || isCJK(next) {
                        return false
                    }
                }
            }
        }

        if CharacterSet.whitespacesAndNewlines.contains(next) || closingWrappers.contains(next.value) {
            return true
        }
        if isCJK(next) { return true }
        return false
    }

    static func endsWithStrongSentenceEnd(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        var i = scalars.count - 1
        while i >= 0 && (CharacterSet.whitespacesAndNewlines.contains(scalars[i]) || closingWrappers.contains(scalars[i].value)) {
            i -= 1
        }
        guard i >= 0 else { return false }
        return strongEndScalars.contains(scalars[i].value) || scalars[i].value == 0x002E
    }

    static func endsWithDialogueLeadIn(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        return "：:，,".contains(last)
    }

    private static func isCJK(_ s: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(s.value)
            || (0x3400...0x4DBF).contains(s.value)
            || (0x3040...0x30FF).contains(s.value)
            || (0xAC00...0xD7AF).contains(s.value)
    }

    private static func isReadable(_ s: UnicodeScalar) -> Bool {
        isCJK(s) || CharacterSet.alphanumerics.contains(s)
    }

    private static func containsReadableScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isReadable)
    }

    private static func trimmedNSRange(in ns: NSString, range: NSRange) -> NSRange? {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
        var start = range.location
        var end = NSMaxRange(range)
        let ws = CharacterSet.whitespacesAndNewlines
        while start < end {
            let codeUnit = ns.character(at: start)
            if let scalar = UnicodeScalar(codeUnit), ws.contains(scalar) {
                start += 1
            } else {
                break
            }
        }
        while end > start {
            let codeUnit = ns.character(at: end - 1)
            if let scalar = UnicodeScalar(codeUnit), ws.contains(scalar) {
                end -= 1
            } else {
                break
            }
        }
        let len = end - start
        return len > 0 ? NSRange(location: start, length: len) : nil
    }

    private static func estimateSpeechWeight(for text: String, isTrailingSpan: Bool) -> Double {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return 1.0 }
        var weight = 0.0
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if isCJK(s) {
                weight += 1.0
                i += 1
            } else if (0x30...0x39).contains(s.value) {
                weight += 1.15
                i += 1
            } else if CharacterSet.letters.contains(s) {
                // 英文词按约 3 字符 ≈ 1 音节折算，更贴合中文 TTS 语速节奏
                weight += 0.42
                i += 1
            } else if strongEndScalars.contains(s.value) || s.value == 0x002E {
                var j = i + 1
                while j < scalars.count && (strongEndScalars.contains(scalars[j].value) || scalars[j].value == 0x002E) {
                    j += 1
                }
                let isAtVeryEnd = j >= scalars.count || scalars[j...].allSatisfy { closingWrappers.contains($0.value) || CharacterSet.whitespacesAndNewlines.contains($0) }
                let runLen = j - i
                if isTrailingSpan && isAtVeryEnd {
                    weight += 1.2
                } else {
                    weight += (runLen > 1 ? 4.0 : 3.4)
                }
                i = j
            } else if clauseScalars.contains(s.value) {
                var j = i + 1
                while j < scalars.count && clauseScalars.contains(scalars[j].value) {
                    j += 1
                }
                weight += (j - i > 1 ? 2.4 : 1.8)
                i = j
            } else if minorPauseScalars.contains(s.value) {
                weight += 1.1
                i += 1
            } else {
                weight += 0.1
                i += 1
            }
        }
        return max(1.0, weight)
    }
}

/// 面向听书合成队列的句子级智能长段分片器：
/// - 保持与 `PureReadSpeechPlanner.paragraphs(in:)` 完全一致的自然段编号；
/// - 识别场景分隔线（`***`、`———`、`===`、`···` 等），不朗读符号并为前一段升级为 `.sceneBreak` 长停顿；
/// - 仅在需要按音高区分对白时启用 `PureReadDialogueSplitter`，在线单音色 TTS 整段保留以获得最自然的语流；
/// - 超长段落基于 `PureReadSentenceSplitter` 在完整句末打包，并自动均衡尾段消除孤立短尾，绝不在词中硬截断。
public enum PureReadSpeechChunker {
    private static let dividerChars = Set("*＊-—–=·…~～_#◆◇★☆■□●○═─━┄┈• \t\u{3000}")

    public static func isSceneDivider(_ paragraph: String) -> Bool {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        let hasReadable = trimmed.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value)
                || (0x3400...0x4DBF).contains(s.value)
                || CharacterSet.alphanumerics.contains(s)
        }
        guard !hasReadable else { return false }
        return trimmed.allSatisfy { dividerChars.contains($0) }
    }

    public static func chunk(
        text: String,
        maxChars: Int = 160,
        splitDialogue: Bool = false
    ) -> [PureReadSpeechChunk] {
        let paragraphs = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return [] }

        let effectiveMax = max(32, maxChars)
        let totalRawChars = max(1, paragraphs.reduce(0) { $0 + $1.count })
        var chunks: [PureReadSpeechChunk] = []
        var consumedChars = 0

        for (paraIndex, para) in paragraphs.enumerated() {
            let paraOffset = consumedChars
            consumedChars += para.count

            if isSceneDivider(para) {
                // 场景分隔线本身不朗读，但给前一段落末尾升级为场景切换停顿
                if let last = chunks.popLast() {
                    chunks.append(PureReadSpeechChunk(
                        text: last.text,
                        isDialogue: last.isDialogue,
                        inferredSpeaker: last.inferredSpeaker,
                        paragraphIndex: last.paragraphIndex,
                        chapterFraction: last.chapterFraction,
                        breakAfter: .sceneBreak,
                        isContinuation: last.isContinuation
                    ))
                }
                continue
            }

            let rawSegments: [PureReadDialogueSegment]
            if splitDialogue {
                rawSegments = PureReadDialogueSplitter.split(text: para)
            } else {
                rawSegments = [PureReadDialogueSegment(id: 0, text: para, isDialogue: false)]
            }
            let readableSegments = rawSegments.filter { hasReadableContent($0.text) }
            guard !readableSegments.isEmpty else { continue }

            var segCursor = paraOffset
            for (segIdx, seg) in readableSegments.enumerated() {
                let originalTrimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let segStartOffset = segCursor
                segCursor += originalTrimmed.count

                let isLastSegInPara = (segIdx == readableSegments.count - 1)
                let segEndBreak: PureReadSpeechBreakKind
                if isLastSegInPara {
                    segEndBreak = .paragraphEnd
                } else if !seg.isDialogue && readableSegments[segIdx + 1].isDialogue
                            && PureReadSentenceSplitter.endsWithDialogueLeadIn(originalTrimmed) {
                    segEndBreak = .dialogueLeadIn
                } else if PureReadSentenceSplitter.endsWithStrongSentenceEnd(originalTrimmed) {
                    segEndBreak = .sentenceBoundary
                } else {
                    segEndBreak = .clauseContinuation
                }

                if originalTrimmed.count <= effectiveMax {
                    chunks.append(PureReadSpeechChunk(
                        text: originalTrimmed,
                        isDialogue: seg.isDialogue,
                        inferredSpeaker: seg.inferredSpeaker,
                        paragraphIndex: paraIndex,
                        chapterFraction: min(1, max(0, Double(segStartOffset) / Double(totalRawChars))),
                        breakAfter: segEndBreak
                    ))
                } else {
                    let pieces = packLongSegment(originalTrimmed, maxChars: effectiveMax)
                    var pieceOffset = segStartOffset
                    for (pieceIdx, piece) in pieces.enumerated() {
                        let isLastPiece = (pieceIdx == pieces.count - 1)
                        let breakKind: PureReadSpeechBreakKind
                        if isLastPiece {
                            breakKind = segEndBreak
                        } else if PureReadSentenceSplitter.endsWithStrongSentenceEnd(piece) {
                            breakKind = .sentenceBoundary
                        } else {
                            breakKind = .clauseContinuation
                        }
                        chunks.append(PureReadSpeechChunk(
                            text: piece,
                            isDialogue: seg.isDialogue,
                            inferredSpeaker: seg.inferredSpeaker,
                            paragraphIndex: paraIndex,
                            chapterFraction: min(1, max(0, Double(pieceOffset) / Double(totalRawChars))),
                            breakAfter: breakKind,
                            isContinuation: pieceIdx > 0
                        ))
                        pieceOffset += piece.count
                    }
                }
            }
        }
        return chunks
    }

    /// 依据边界语义与用户「段间停顿」设置计算实际附加停顿时长（秒）。
    public static func recommendedPause(
        after breakKind: PureReadSpeechBreakKind,
        text: String,
        userParagraphPause: TimeInterval
    ) -> TimeInterval {
        let basePause = min(1.2, max(0.0, userParagraphPause))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch breakKind {
        case .dialogueLeadIn, .clauseContinuation:
            return 0.0
        case .sentenceBoundary:
            guard basePause > 0.01 else { return 0.0 }
            if trimmed.hasSuffix("……") || trimmed.hasSuffix("——") {
                return min(0.24, max(0.14, basePause * 0.7))
            }
            return min(0.10, max(0.06, basePause * 0.35))
        case .paragraphEnd:
            guard basePause > 0.01 else { return 0.0 }
            if trimmed.hasSuffix("”") || trimmed.hasSuffix("」") || trimmed.hasSuffix("』")
                || trimmed.hasSuffix("……") || trimmed.hasSuffix("——") {
                return min(1.2, basePause + 0.06)
            }
            return basePause
        case .sceneBreak:
            return max(0.85, min(1.4, basePause + 0.65))
        }
    }

    // MARK: - Sentence-Aware Balanced Packing

    private static func packLongSegment(_ text: String, maxChars: Int) -> [String] {
        let spans = PureReadSentenceSplitter.split(segmentText: text, maxSentenceChars: maxChars)
        guard spans.count > 1 else {
            return [text]
        }
        let ns = text as NSString

        // 每组记录覆盖的 span 下标区间 [startIdx...endIdx]
        var groups: [(start: Int, end: Int)] = []
        var groupStart = 0
        while groupStart < spans.count {
            var groupEnd = groupStart
            let originUTF16 = spans[groupStart].utf16Location
            while groupEnd + 1 < spans.count {
                let candidateEnd = spans[groupEnd + 1].utf16Location + spans[groupEnd + 1].utf16Length
                let candidateRange = NSRange(location: originUTF16, length: candidateEnd - originUTF16)
                if ns.substring(with: candidateRange).count <= maxChars {
                    groupEnd += 1
                } else {
                    break
                }
            }
            groups.append((groupStart, groupEnd))
            groupStart = groupEnd + 1
        }

        // 反孤立短尾均衡：若最后一段偏短且倒数第二段含多句，尝试将末尾若干句移入最后一段以平衡节奏
        if groups.count >= 2 {
            let minComfortableTail = min(28, maxChars / 4)
            var prev = groups[groups.count - 2]
            var last = groups[groups.count - 1]
            while prev.end > prev.start {
                let lastLen = slice(ns: ns, spans: spans, range: last).count
                let prevLen = slice(ns: ns, spans: spans, range: prev).count
                guard lastLen < minComfortableTail else { break }
                let candidatePrev = (prev.start, prev.end - 1)
                let candidateLast = (prev.end, last.end)
                let newPrevLen = slice(ns: ns, spans: spans, range: candidatePrev).count
                let newLastLen = slice(ns: ns, spans: spans, range: candidateLast).count
                if newLastLen <= maxChars && abs(newPrevLen - newLastLen) < abs(prevLen - lastLen) {
                    prev = candidatePrev
                    last = candidateLast
                } else {
                    break
                }
            }
            groups[groups.count - 2] = prev
            groups[groups.count - 1] = last
        }

        return groups.compactMap { group in
            let piece = slice(ns: ns, spans: spans, range: group).trimmingCharacters(in: .whitespacesAndNewlines)
            return piece.isEmpty ? nil : piece
        }
    }

    private static func slice(ns: NSString, spans: [PureReadSentenceSpan], range: (start: Int, end: Int)) -> String {
        let loc = spans[range.start].utf16Location
        let endUTF16 = spans[range.end].utf16Location + spans[range.end].utf16Length
        return ns.substring(with: NSRange(location: loc, length: max(0, endUTF16 - loc)))
    }

    private static func hasReadableContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || CharacterSet.alphanumerics.contains(scalar)
        }
    }
}
