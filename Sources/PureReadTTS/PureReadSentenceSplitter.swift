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

/// 零依赖中英文句子级切分与朗读时间轴估算器：
/// - 优先按句末标点（`。！？；!?;…` 及非小数/域名的英文句号 `.`）切分，保留连用标点与紧随其后的闭合引号/括号；
/// - 若单句超过 `maxSentenceChars`（如无句号的超长逗号连句），自动在子句标点（`，、：:` / 破折号）处二次细分；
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
        var hasReadableInCurrent = false
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if isReadable(s) {
                hasReadableInCurrent = true
            }

            let isEndPunct: Bool
            if strongEndScalars.contains(s.value) {
                isEndPunct = true
            } else if s.value == 0x002E { // '.'
                isEndPunct = isEnglishSentencePeriod(at: i, in: scalars)
            } else {
                isEndPunct = false
            }

            if isEndPunct && hasReadableInCurrent {
                var endIdx = i + 1
                // 吞并连续句末标点（如“？！”，“……”，“...”）
                while endIdx < scalars.count && (strongEndScalars.contains(scalars[endIdx].value) || scalars[endIdx].value == 0x002E) {
                    endIdx += 1
                }
                // 吞并紧贴句末的闭合引号与括号（如 `。”`、`！”）`）
                while endIdx < scalars.count && closingWrappers.contains(scalars[endIdx].value) {
                    endIdx += 1
                }
                let rangeLoc = utf16Offsets[startScalarIdx]
                let rangeEnd = utf16Offsets[endIdx]
                if let trimmed = trimmedNSRange(in: ns, range: NSRange(location: rangeLoc, length: rangeEnd - rangeLoc)) {
                    rawRanges.append(trimmed)
                }
                startScalarIdx = endIdx
                hasReadableInCurrent = false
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

        // 2. 对超长无句号连句按子句标点（，：——）二次细分，避免单次高亮跨度过大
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

        let minChunk = max(16, maxChars / 3)
        var result: [NSRange] = []
        var chunkStart = 0
        var lastClauseCut: Int? = nil
        var i = 0

        while i < scalars.count {
            let s = scalars[i]
            let countInChunk = i - chunkStart + 1
            if clauseScalars.contains(s.value) {
                var endIdx = i + 1
                while endIdx < scalars.count && (clauseScalars.contains(scalars[endIdx].value) || closingWrappers.contains(scalars[endIdx].value)) {
                    endIdx += 1
                }
                if endIdx - chunkStart >= minChunk {
                    lastClauseCut = endIdx
                }
                if endIdx - chunkStart >= maxChars - 8 {
                    let cut = endIdx
                    let r = NSRange(location: utf16Offsets[chunkStart], length: utf16Offsets[cut] - utf16Offsets[chunkStart])
                    if let trimmed = trimmedNSRange(in: ns, range: r) {
                        result.append(trimmed)
                    }
                    chunkStart = cut
                    lastClauseCut = nil
                    i = cut
                    continue
                }
            } else if countInChunk >= maxChars {
                let cut = lastClauseCut ?? (i + 1)
                let r = NSRange(location: utf16Offsets[chunkStart], length: utf16Offsets[cut] - utf16Offsets[chunkStart])
                if let trimmed = trimmedNSRange(in: ns, range: r) {
                    result.append(trimmed)
                }
                chunkStart = cut
                lastClauseCut = nil
                i = cut
                continue
            }
            i += 1
        }

        if chunkStart < scalars.count {
            let r = NSRange(location: utf16Offsets[chunkStart], length: NSMaxRange(range) - utf16Offsets[chunkStart])
            if let trimmed = trimmedNSRange(in: ns, range: r) {
                if !result.isEmpty && ns.substring(with: trimmed).count < 6 {
                    let prev = result.removeLast()
                    result.append(NSRange(location: prev.location, length: NSMaxRange(trimmed) - prev.location))
                } else {
                    result.append(trimmed)
                }
            }
        }
        return result.isEmpty ? [range] : result
    }

    private static func isEnglishSentencePeriod(at idx: Int, in scalars: [UnicodeScalar]) -> Bool {
        let prevIsDigit = idx > 0 && (0x30...0x39).contains(scalars[idx - 1].value)
        let nextIsDigit = (idx + 1) < scalars.count && (0x30...0x39).contains(scalars[idx + 1].value)
        if prevIsDigit && nextIsDigit { return false }
        if idx + 1 >= scalars.count { return true }
        let next = scalars[idx + 1]
        if CharacterSet.whitespacesAndNewlines.contains(next) || closingWrappers.contains(next.value) {
            return true
        }
        if isCJK(next) { return true }
        if next.value == 0x002E { return true } // "..."
        return false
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
