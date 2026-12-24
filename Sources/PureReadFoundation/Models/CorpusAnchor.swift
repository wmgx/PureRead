import Foundation

// MARK: - 5 级容错抗漂移原文锚点

/// 跨源、跨净化规则抗漂移的 5 级容错原文证据锚点。
public struct CorpusAnchor: Hashable, Codable, Sendable {
    public let ord: Int32
    public let seq: Int16
    public let para: Int16
    public let quote: String          // 24..64 字章内唯一扩展引文
    public let prefix8: String
    public let suffix8: String
    public let u16Hint: Int32
    public let footnoteLabel: String? // 非空时代表 EPUB 脚注锚点

    public init(
        ord: Int32,
        seq: Int16 = 0,
        para: Int16 = 0,
        quote: String,
        prefix8: String = "",
        suffix8: String = "",
        u16Hint: Int32 = 0,
        footnoteLabel: String? = nil
    ) {
        self.ord = ord
        self.seq = seq
        self.para = para
        self.quote = quote
        self.prefix8 = prefix8
        self.suffix8 = suffix8
        self.u16Hint = u16Hint
        self.footnoteLabel = footnoteLabel
    }

    /// 序列化为内联 Markdown 链接协议：`pureread://cite?ord={ord}&seq={seq}&q={urlEncodedUniqueQuote}`
    /// 或 EPUB 脚注：`pureread://cite?ord={ord}&fn={label}`。
    public var citeURLString: String {
        var comps = URLComponents()
        comps.scheme = "pureread"
        comps.host = "cite"
        var items: [URLQueryItem] = [URLQueryItem(name: "ord", value: String(ord))]
        if let fn = footnoteLabel, !fn.isEmpty {
            items.append(URLQueryItem(name: "fn", value: fn))
        } else {
            items.append(URLQueryItem(name: "seq", value: String(seq)))
            items.append(URLQueryItem(name: "para", value: String(para)))
            items.append(URLQueryItem(name: "q", value: quote))
        }
        comps.queryItems = items
        return comps.string ?? "pureread://cite?ord=\(ord)&seq=\(seq)"
    }

    /// 从 `pureread://cite?...` URL 解析锚点骨架。
    public init?(citeURL: URL) {
        guard citeURL.scheme?.lowercased() == "pureread",
              citeURL.host?.lowercased() == "cite",
              let comps = URLComponents(url: citeURL, resolvingAgainstBaseURL: false),
              let items = comps.queryItems,
              let ordStr = items.first(where: { $0.name == "ord" })?.value,
              let ordVal = Int32(ordStr) else {
            return nil
        }
        let fn = items.first(where: { $0.name == "fn" })?.value
        let seqVal = items.first(where: { $0.name == "seq" })?.value.flatMap(Int16.init) ?? 0
        let paraVal = items.first(where: { $0.name == "para" })?.value.flatMap(Int16.init) ?? 0
        let qVal = items.first(where: { $0.name == "q" })?.value ?? ""
        self.init(
            ord: ordVal,
            seq: seqVal,
            para: paraVal,
            quote: qVal,
            prefix8: "",
            suffix8: "",
            u16Hint: 0,
            footnoteLabel: fn?.isEmpty == true ? nil : fn
        )
    }

    /// 写入时唯一引文自扩展：从核心 24 字起步，若在规范化本章文本中出现 > 1 次，
    /// 向左右对称扩展至多 64 字直至章内唯一，并采集前后各 8 字 `prefix8 / suffix8`、段落号与 `u16Hint`。
    public static func buildUnique(
        ord: Int32,
        seq: Int16,
        chapterText: String,
        targetRange: NSRange,
        paragraphs: [String]? = nil,
        footnoteLabel: String? = nil
    ) -> CorpusAnchor {
        let ns = chapterText as NSString
        let totalLen = ns.length
        guard totalLen > 0, targetRange.location >= 0, targetRange.location < totalLen else {
            return CorpusAnchor(ord: ord, seq: seq, para: 0, quote: "", footnoteLabel: footnoteLabel)
        }
        let clampedStart = min(max(0, targetRange.location), totalLen - 1)
        let clampedEnd = min(totalLen, max(clampedStart + 1, NSMaxRange(targetRange)))
        var start = clampedStart
        var end = clampedEnd

        // 保证初始引文至少 ~24 码元（不超过段落边界）
        let paraBounds = paragraphBounds(in: ns, containing: clampedStart)
        if end - start < 24 {
            let need = 24 - (end - start)
            let rightAdd = min(need, paraBounds.end - end)
            end += rightAdd
            let leftAdd = min(need - rightAdd, start - paraBounds.start)
            start -= leftAdd
        }
        if end - start > 64 {
            end = start + 64
        }

        // 若章内不唯一，对称扩展至最多 64 字直至唯一
        func countOccurrences(of sub: String) -> Int {
            guard !sub.isEmpty else { return 0 }
            var count = 0
            var pos = 0
            while pos < totalLen {
                let r = ns.range(of: sub, options: [], range: NSRange(location: pos, length: totalLen - pos))
                guard r.location != NSNotFound else { break }
                count += 1
                if count > 1 { return count }
                pos = r.location + max(1, r.length)
            }
            return count
        }

        // 对齐到合法字符序列边界
        func alignStart(_ idx: Int) -> Int {
            guard idx > 0 && idx < totalLen else { return idx }
            return ns.rangeOfComposedCharacterSequence(at: idx).location
        }
        func alignEnd(_ idx: Int) -> Int {
            guard idx > 0 && idx < totalLen else { return idx }
            let seqR = ns.rangeOfComposedCharacterSequence(at: idx - 1)
            return NSMaxRange(seqR)
        }

        start = alignStart(start)
        end = alignEnd(end)
        var quote = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while countOccurrences(of: quote) > 1 && (end - start) < 64 {
            let canLeft = start > paraBounds.start
            let canRight = end < paraBounds.end
            guard canLeft || canRight else { break }
            if canLeft { start = alignStart(max(paraBounds.start, start - 6)) }
            if canRight && (end - start) < 64 { end = alignEnd(min(paraBounds.end, end + 6)) }
            let candidate = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate == quote { break }
            quote = candidate
        }

        let prefStart = alignStart(max(0, start - 8))
        let prefix8 = start > prefStart
            ? ns.substring(with: NSRange(location: prefStart, length: start - prefStart))
            : ""
        let suffEnd = alignEnd(min(totalLen, end + 8))
        let suffix8 = suffEnd > end
            ? ns.substring(with: NSRange(location: end, length: suffEnd - end))
            : ""

        let paraIndex: Int16
        if let paragraphs, !paragraphs.isEmpty {
            paraIndex = Int16(clamping: estimateParagraphIndex(utf16Offset: start, in: ns, paragraphs: paragraphs))
        } else {
            paraIndex = Int16(clamping: countNewlinesBefore(offset: start, in: ns))
        }

        return CorpusAnchor(
            ord: ord,
            seq: seq,
            para: paraIndex,
            quote: quote,
            prefix8: prefix8,
            suffix8: suffix8,
            u16Hint: Int32(clamping: start),
            footnoteLabel: footnoteLabel
        )
    }

    private static func paragraphBounds(in ns: NSString, containing offset: Int) -> (start: Int, end: Int) {
        let len = ns.length
        var s = min(max(0, offset), len)
        while s > 0 {
            let ch = ns.character(at: s - 1)
            if ch == 0x0A || ch == 0x0D { break }
            s -= 1
        }
        var e = min(max(0, offset), len)
        while e < len {
            let ch = ns.character(at: e)
            if ch == 0x0A || ch == 0x0D { break }
            e += 1
        }
        return (s, max(s, e))
    }

    private static func countNewlinesBefore(offset: Int, in ns: NSString) -> Int {
        var count = 0
        var prevNewline = true
        let limit = min(offset, ns.length)
        for i in 0..<limit {
            let ch = ns.character(at: i)
            if ch == 0x0A {
                if !prevNewline {
                    count += 1
                    prevNewline = true
                }
            } else if ch != 0x0D && ch != 0x20 && ch != 0x09 && ch != 0x3000 {
                prevNewline = false
            }
        }
        return count
    }

    private static func estimateParagraphIndex(utf16Offset: Int, in ns: NSString, paragraphs: [String]) -> Int {
        var cursor = 0
        for (idx, p) in paragraphs.enumerated() {
            let pLen = (p as NSString).length
            if utf16Offset <= cursor + pLen {
                return idx
            }
            cursor += pLen + 1
        }
        return max(0, paragraphs.count - 1)
    }

    /// 5 级容错重定位结果（含命中的降级层级 1..5，供诊断与测试校验）。
    public struct ResolutionResult: Hashable, Sendable {
        public let range: NSRange
        public let tier: Int
        public let similarity: Double

        public init(range: NSRange, tier: Int, similarity: Double = 1.0) {
            self.range = range
            self.tier = tier
            self.similarity = similarity
        }
    }

    /// 5 级容错定位协议（免疫净化规则排版/空格/繁简/改字偏移漂移）：
    /// - Tier 1: `u16Hint` 直接切片精确命中；
    /// - Tier 2: 全章精确查找 `quote`，按 `prefix8/suffix8` 打分 + `para / totalParas * ns.length` 比例映射决胜；
    /// - Tier 3: 去空白标点紧凑流映射定位；
    /// - Tier 4: 基于静态 1-to-1 繁简码位表的等长折叠定位；
    /// - Tier 5: 在比例定位对应的 `para ± 2` 窗口内执行 UTF-16 最长公共子串 / 编辑相似度匹配（阈值 >= 0.60）。
    public func resolve(in text: String, totalParagraphs: Int? = nil) -> ResolutionResult? {
        let ns = text as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return nil }
        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuote.isEmpty else { return nil }
        let quoteLen = (trimmedQuote as NSString).length

        // 计算目标段比例偏移估计值
        let splitParagraphs = Self.splitParagraphSpans(in: ns)
        let effectiveTotalParas = max(1, totalParagraphs ?? splitParagraphs.count)
        let proportionalHint: Int = {
            if u16Hint > 0 && Int(u16Hint) < totalLen {
                return Int(u16Hint)
            }
            let ratio = Double(max(0, Int(para))) / Double(effectiveTotalParas)
            return min(totalLen - 1, max(0, Int(ratio * Double(totalLen))))
        }()

        // Tier 1: u16Hint 直接切片精确命中
        if u16Hint >= 0, quoteLen > 0, Int(u16Hint) + quoteLen <= totalLen {
            let direct = NSRange(location: Int(u16Hint), length: quoteLen)
            if ns.substring(with: direct) == trimmedQuote {
                return ResolutionResult(range: direct, tier: 1, similarity: 1.0)
            }
        }

        // Tier 2: 全章精确查找 quote + prefix8/suffix8 打分 + proportionalHint 决胜
        let exactCandidates = Self.allExactRanges(of: trimmedQuote, in: ns)
        if let best = Self.pickBestCandidate(
            exactCandidates,
            in: ns,
            wantedPrefix: prefix8,
            wantedSuffix: suffix8,
            hintOffset: proportionalHint
        ) {
            return ResolutionResult(range: best, tier: 2, similarity: 1.0)
        }

        // Tier 3: 去空白标点紧凑流映射定位
        let compactQuote = Self.compactStripWhitespaceAndPunct(trimmedQuote)
        if !compactQuote.isEmpty {
            let (compactStr, indexMap) = Self.buildCompactStream(from: ns, foldSimplified: false)
            let cRanges = Self.allExactRanges(of: compactQuote, in: compactStr)
            if !cRanges.isEmpty {
                let mapped: [NSRange] = cRanges.compactMap { cr in
                    guard cr.location < indexMap.count, NSMaxRange(cr) - 1 < indexMap.count else { return nil }
                    let s = indexMap[cr.location]
                    let e = indexMap[NSMaxRange(cr) - 1] + 1
                    return NSRange(location: s, length: max(1, e - s))
                }
                if let best = Self.pickBestCandidate(
                    mapped,
                    in: ns,
                    wantedPrefix: prefix8,
                    wantedSuffix: suffix8,
                    hintOffset: proportionalHint
                ) {
                    return ResolutionResult(range: best, tier: 3, similarity: 0.95)
                }
            }
        }

        // Tier 4: 基于静态 1-to-1 繁简码位表的等长折叠定位（<0.2ms）
        let foldedQuote = PureReadCJKFolder.foldSimplifiedLengthPreserving(trimmedQuote)
        let foldedBody = PureReadCJKFolder.foldSimplifiedLengthPreserving(text)
        let nsFolded = foldedBody as NSString
        if nsFolded.length == totalLen, !foldedQuote.isEmpty {
            let fCandidates = Self.allExactRanges(of: foldedQuote, in: nsFolded, caseInsensitive: true)
            if let best = Self.pickBestCandidate(
                fCandidates,
                in: nsFolded,
                wantedPrefix: PureReadCJKFolder.foldSimplifiedLengthPreserving(prefix8),
                wantedSuffix: PureReadCJKFolder.foldSimplifiedLengthPreserving(suffix8),
                hintOffset: proportionalHint
            ) {
                return ResolutionResult(range: best, tier: 4, similarity: 0.92)
            }
            // Tier 4b: 紧凑流 + 繁转简组合
            let compactFoldedQuote = Self.compactStripWhitespaceAndPunct(foldedQuote)
            if !compactFoldedQuote.isEmpty {
                let (compactFoldedStr, indexMap) = Self.buildCompactStream(from: ns, foldSimplified: true)
                let cfRanges = Self.allExactRanges(of: compactFoldedQuote, in: compactFoldedStr)
                let mapped: [NSRange] = cfRanges.compactMap { cr in
                    guard cr.location < indexMap.count, NSMaxRange(cr) - 1 < indexMap.count else { return nil }
                    let s = indexMap[cr.location]
                    let e = indexMap[NSMaxRange(cr) - 1] + 1
                    return NSRange(location: s, length: max(1, e - s))
                }
                if let best = Self.pickBestCandidate(
                    mapped,
                    in: nsFolded,
                    wantedPrefix: PureReadCJKFolder.foldSimplifiedLengthPreserving(prefix8),
                    wantedSuffix: PureReadCJKFolder.foldSimplifiedLengthPreserving(suffix8),
                    hintOffset: proportionalHint
                ) {
                    return ResolutionResult(range: best, tier: 4, similarity: 0.90)
                }
            }
        }

        // Tier 5: 在比例定位对应的 para ± 2 窗口内执行 UTF-16 最长公共子串 / 编辑相似度匹配（阈值 >= 0.60）
        return Self.tier5FuzzyResolve(
            quote: trimmedQuote,
            in: ns,
            paragraphSpans: splitParagraphs,
            targetPara: Int(para),
            totalParagraphs: effectiveTotalParas,
            minSimilarity: 0.60
        )
    }

    /// 便捷静态入口，同时供 `ReadingHighlight.resolvedRange` 复用 Tier 5 模糊回退。
    public static func tier5FuzzyResolve(
        quote: String,
        in ns: NSString,
        paragraphSpans: [NSRange]? = nil,
        targetPara: Int? = nil,
        totalParagraphs: Int? = nil,
        hintUTF16Offset: Int? = nil,
        minSimilarity: Double = 0.60
    ) -> ResolutionResult? {
        let spans = paragraphSpans ?? splitParagraphSpans(in: ns)
        guard !spans.isEmpty else { return nil }
        let foldedQuote = compactStripWhitespaceAndPunct(PureReadCJKFolder.foldSimplifiedLengthPreserving(quote))
        let qUnits = Array(foldedQuote.utf16)
        guard qUnits.count >= 4 else { return nil }

        let centerPara: Int
        if let targetPara, targetPara >= 0 {
            if let totalParagraphs, totalParagraphs > 0, totalParagraphs != spans.count {
                let ratio = Double(targetPara) / Double(max(1, totalParagraphs))
                centerPara = min(spans.count - 1, max(0, Int((ratio * Double(spans.count)).rounded())))
            } else {
                centerPara = min(spans.count - 1, targetPara)
            }
        } else if let hint = hintUTF16Offset {
            centerPara = spans.firstIndex(where: { NSMaxRange($0) >= hint }) ?? max(0, spans.count - 1)
        } else {
            centerPara = 0
        }

        // 先搜 para ± 2 窗口；若未传入明确 para（如外部调用），回退至全章扫描
        let searchRanges: ClosedRange<Int>
        if targetPara != nil || hintUTF16Offset != nil {
            searchRanges = max(0, centerPara - 2)...min(spans.count - 1, centerPara + 2)
        } else {
            searchRanges = 0...(spans.count - 1)
        }

        var bestResult: ResolutionResult?
        func scanParagraphIndices(_ range: ClosedRange<Int>) {
            for pIdx in range {
                let span = spans[pIdx]
                guard span.length > 0 else { continue }
                let paraText = ns.substring(with: span)
                let (compactStr, idxMap) = buildCompactStream(from: paraText as NSString, foldSimplified: true)
                let cUnits = Array((compactStr as String).utf16)
                guard !cUnits.isEmpty else { continue }

                // 1) 最长公共子串（LCS substring）定位锚核
                let lcs = longestCommonSubstringUTF16(qUnits, cUnits)
                let lcsRatio = Double(lcs.length) / Double(qUnits.count)

                // 2) 基于锚核扩展到 quote 同宽窗口计算双端 Bigram / LCS subsequence 综合相似度
                let estStart = max(0, lcs.bStart - lcs.aStart)
                let estEnd = min(cUnits.count, estStart + qUnits.count)
                let windowSlice = Array(cUnits[estStart..<estEnd])
                let subseqLen = longestCommonSubsequenceLength(qUnits, windowSlice)
                let subseqRatio = Double(subseqLen) / Double(max(qUnits.count, windowSlice.count))
                let combinedSim = max(lcsRatio, subseqRatio)

                if combinedSim >= minSimilarity,
                   estStart < idxMap.count,
                   estEnd > estStart,
                   estEnd - 1 < idxMap.count {
                    let origStart = span.location + idxMap[estStart]
                    let origEnd = span.location + idxMap[estEnd - 1] + 1
                    let resolved = NSRange(location: origStart, length: max(1, origEnd - origStart))
                    if bestResult == nil || combinedSim > bestResult!.similarity {
                        bestResult = ResolutionResult(range: resolved, tier: 5, similarity: combinedSim)
                    }
                }
            }
        }

        scanParagraphIndices(searchRanges)
        // 若 para ± 2 未命中且章节段落数合理（<= 120），做一次全章安全扫描（防止换源删插空段导致段号偏移超过 2）
        if bestResult == nil && spans.count <= 120 && (searchRanges.lowerBound > 0 || searchRanges.upperBound < spans.count - 1) {
            scanParagraphIndices(0...(spans.count - 1))
        }
        return bestResult
    }

    private static func splitParagraphSpans(in ns: NSString) -> [NSRange] {
        var spans: [NSRange] = []
        let len = ns.length
        var pos = 0
        while pos < len {
            while pos < len && (ns.character(at: pos) == 0x0A || ns.character(at: pos) == 0x0D) {
                pos += 1
            }
            if pos >= len { break }
            let start = pos
            while pos < len && ns.character(at: pos) != 0x0A && ns.character(at: pos) != 0x0D {
                pos += 1
            }
            let r = NSRange(location: start, length: pos - start)
            if !ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                spans.append(r)
            }
        }
        return spans
    }

    private static func allExactRanges(of needle: String, in haystack: NSString, caseInsensitive: Bool = false) -> [NSRange] {
        var results: [NSRange] = []
        let options: NSString.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        var searchStart = 0
        while searchStart < haystack.length {
            let found = haystack.range(
                of: needle,
                options: options,
                range: NSRange(location: searchStart, length: haystack.length - searchStart)
            )
            guard found.location != NSNotFound else { break }
            results.append(found)
            searchStart = found.location + max(1, found.length)
        }
        return results
    }

    private static func pickBestCandidate(
        _ candidates: [NSRange],
        in ns: NSString,
        wantedPrefix: String,
        wantedSuffix: String,
        hintOffset: Int
    ) -> NSRange? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let pClean = wantedPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let sClean = wantedSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidates.max { lhs, rhs in
            let lScore = contextScore(for: lhs, in: ns, prefix: pClean, suffix: sClean)
            let rScore = contextScore(for: rhs, in: ns, prefix: pClean, suffix: sClean)
            if lScore != rScore { return lScore < rScore }
            return abs(lhs.location - hintOffset) > abs(rhs.location - hintOffset)
        }
    }

    private static func contextScore(for range: NSRange, in ns: NSString, prefix: String, suffix: String) -> Int {
        var score = 0
        if !prefix.isEmpty {
            let len = min(prefix.utf16.count + 4, range.location)
            if len > 0 {
                let actual = ns.substring(with: NSRange(location: range.location - len, length: len))
                if actual.hasSuffix(prefix) {
                    score += prefix.count * 4
                } else {
                    for (a, b) in zip(actual.reversed(), prefix.reversed()) {
                        if a == b { score += 2 } else { break }
                    }
                }
            }
        }
        if !suffix.isEmpty {
            let after = NSMaxRange(range)
            let len = min(suffix.utf16.count + 4, ns.length - after)
            if len > 0 {
                let actual = ns.substring(with: NSRange(location: after, length: len))
                if actual.hasPrefix(suffix) {
                    score += suffix.count * 4
                } else {
                    for (a, b) in zip(actual, suffix) {
                        if a == b { score += 2 } else { break }
                    }
                }
            }
        }
        return score
    }

    private static func isIgnoredCompactCodeUnit(_ u: UInt16) -> Bool {
        if u <= 0x0020 || u == 0x3000 || PureReadCJKFolder.isZeroWidth(u) { return true }
        guard let scalar = UnicodeScalar(u) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
            || CharacterSet.punctuationCharacters.contains(scalar)
            || CharacterSet.symbols.contains(scalar)
    }

    private static func compactStripWhitespaceAndPunct(_ s: String) -> String {
        var out = ContiguousArray<UInt16>()
        out.reserveCapacity(s.utf16.count)
        for u in s.utf16 {
            let norm = PureReadCJKFolder.normalizeCodeUnit(u)
            if !isIgnoredCompactCodeUnit(norm) {
                out.append(norm)
            }
        }
        guard !out.isEmpty else { return "" }
        return out.withUnsafeBufferPointer { String(utf16CodeUnits: $0.baseAddress!, count: $0.count) }
    }

    private static func buildCompactStream(from ns: NSString, foldSimplified: Bool) -> (NSString, [Int]) {
        let len = ns.length
        var chars = ContiguousArray<UInt16>()
        var map: [Int] = []
        chars.reserveCapacity(len)
        map.reserveCapacity(len)
        for i in 0..<len {
            let raw = ns.character(at: i)
            let u = foldSimplified ? PureReadCJKFolder.normalizeCodeUnit(raw) : raw
            if isIgnoredCompactCodeUnit(u) { continue }
            chars.append(u)
            map.append(i)
        }
        let str = chars.withUnsafeBufferPointer { buf -> NSString in
            guard let base = buf.baseAddress, buf.count > 0 else { return "" }
            return NSString(characters: base, length: buf.count)
        }
        return (str, map)
    }

    private static func longestCommonSubstringUTF16(_ a: [UInt16], _ b: [UInt16]) -> (length: Int, aStart: Int, bStart: Int) {
        let m = a.count
        let n = b.count
        guard m > 0 && n > 0 else { return (0, 0, 0) }
        var prev = [Int](repeating: 0, count: n + 1)
        var curr = [Int](repeating: 0, count: n + 1)
        var bestLen = 0
        var bestAEnd = 0
        var bestBEnd = 0
        for i in 1...m {
            let ai = a[i - 1]
            for j in 1...n {
                if ai == b[j - 1] {
                    let v = prev[j - 1] + 1
                    curr[j] = v
                    if v > bestLen {
                        bestLen = v
                        bestAEnd = i
                        bestBEnd = j
                    }
                } else {
                    curr[j] = 0
                }
            }
            swap(&prev, &curr)
        }
        return (bestLen, bestAEnd - bestLen, bestBEnd - bestLen)
    }

    private static func longestCommonSubsequenceLength(_ a: [UInt16], _ b: [UInt16]) -> Int {
        let m = a.count
        let n = b.count
        guard m > 0 && n > 0 else { return 0 }
        // 限制最大比对窗口防极长异常文本耗时
        let aCap = min(m, 96)
        let bCap = min(n, 96)
        var prev = [Int](repeating: 0, count: bCap + 1)
        var curr = [Int](repeating: 0, count: bCap + 1)
        for i in 1...aCap {
            let ai = a[i - 1]
            for j in 1...bCap {
                if ai == b[j - 1] {
                    curr[j] = prev[j - 1] + 1
                } else {
                    curr[j] = max(prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[bCap]
    }
}

// MARK: - 纯净归一化清洗器

/// L0 纯净语料规范化清洗器：
/// - 绝不运行用户可变的 `replaceRules`（防止偏移随规则开关漂移）；
/// - 剥离 `[[IMG:...]]` 插图标记与可选 PDF 高频页眉页脚；
/// - 统一换行并按非空自然段切分，计算 64-bit FNV-1a 内容校验和与对话引号占比。
public enum CanonicalTextNormalizer {
    private static let imageTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]"#)

    public struct NormalizedChapter: Sendable {
        public let canonicalText: String
        public let paragraphs: [String]
        public let contentHash: Int64
        public let charCount: Int
        public let dialogRatio: Double

        public init(
            canonicalText: String,
            paragraphs: [String],
            contentHash: Int64,
            charCount: Int,
            dialogRatio: Double
        ) {
            self.canonicalText = canonicalText
            self.paragraphs = paragraphs
            self.contentHash = contentHash
            self.charCount = charCount
            self.dialogRatio = dialogRatio
        }
    }

    public static func stripImageTokens(_ text: String) -> String {
        guard text.contains("[[IMG:"), let regex = imageTokenRegex else { return text }
        let ns = text as NSString
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
    }

    /// 剥离 PDF 整书各章/页中在 >30% 页面重复出现的固定短页眉/页脚行。
    public static func stripRepeatedPDFHeadersAndFooters(pages: [String]) -> [String] {
        guard pages.count >= 4 else { return pages }
        let threshold = max(2, Int(Double(pages.count) * 0.30))
        var edgeCounts: [String: Int] = [:]

        func edgeCandidates(for page: String) -> Set<String> {
            let lines = page
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return [] }
            var set = Set<String>()
            if let first = lines.first, first.count <= 48 { set.insert(first) }
            if let last = lines.last, last.count <= 48 { set.insert(last) }
            return set
        }

        for page in pages {
            for cand in edgeCandidates(for: page) {
                edgeCounts[cand, default: 0] += 1
            }
        }
        let noisyEdges = Set(edgeCounts.filter { $0.value >= threshold }.keys)
        guard !noisyEdges.isEmpty else { return pages }

        return pages.map { page in
            var lines = page
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            if let firstIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
               noisyEdges.contains(lines[firstIdx].trimmingCharacters(in: .whitespacesAndNewlines)) {
                lines.remove(at: firstIdx)
            }
            if let lastIdx = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
               noisyEdges.contains(lines[lastIdx].trimmingCharacters(in: .whitespacesAndNewlines)) {
                lines.remove(at: lastIdx)
            }
            return lines.joined(separator: "\n")
        }
    }

    public static func normalizeChapter(_ rawBody: String) -> NormalizedChapter {
        let stripped = stripImageTokens(rawBody)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = stripped
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let canonical = paragraphs.joined(separator: "\n")
        let hash = fnv1a64(canonical)
        let ratio = computeDialogRatio(canonical)
        return NormalizedChapter(
            canonicalText: canonical,
            paragraphs: paragraphs,
            contentHash: hash,
            charCount: canonical.count,
            dialogRatio: ratio
        )
    }

    public static func computeDialogRatio(_ text: String) -> Double {
        let total = text.count
        guard total > 0 else { return 0 }
        var inQuote = false
        var quoteChars = 0
        for ch in text {
            switch ch {
            case "“", "「", "『":
                inQuote = true
            case "”", "」", "』":
                inQuote = false
            case "\"":
                inQuote.toggle()
            default:
                if inQuote { quoteChars += 1 }
            }
        }
        return min(1.0, Double(quoteChars) / Double(total))
    }

    public static func fnv1a64(_ text: String) -> Int64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int64(bitPattern: hash)
    }
}

