import CryptoKit
import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 自研中文 + 拉丁混合 FTS5 分词器（静态 1-to-1 繁简表 + UTF-16 栈缓冲零 ICU 开销）：
/// - 统一繁转简、去零宽字符、大小写与全半角归一化；
/// - 新增 `tokenizeDualColumn` 将有序连续 CJK Bigram + 拉丁词流放入 `bi` 列、去重单字放入 `uni` 列，彻底根除单字污染短语位置；
/// - 保持 `tokenizeForIndex` 与 `buildMatchExpression` 兼容旧主库 `PureReadFTSStore`。
public enum PureReadFTSTokenizer {
    public static let currentTokenizerVersion: Int = 3

    public static func bookScopeToken(for bookUrl: String) -> String {
        SHA256.hash(data: Data(bookUrl.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// 双列分离分词（面向 `pr_chunk_fts(bk, bi, uni)`）：
    /// - `bi`: 有序连续 CJK Bigram（含 Extension B+ 辅助平面汉字）+ 多语种字母/数字词流（覆盖带重音拉丁、希腊文、西里尔文）；
    /// - `uni`: 块内去重 CJK 单字（供单字查询与兜底检索）；
    /// - `version <= 2` 走历史 UTF-16 BMP + ASCII 分词器，确保旧版本语料执行 Contentless FTS5 `'delete'` 时逐字节精确匹配。
    public static func tokenizeDualColumn(
        _ rawText: String,
        version: Int = currentTokenizerVersion
    ) -> (bi: String, uni: String) {
        if version <= 2 {
            return tokenizeDualColumnV2(rawText)
        }
        return tokenizeDualColumnV3(rawText)
    }

    private static func tokenizeDualColumnV3(_ rawText: String) -> (bi: String, uni: String) {
        guard !rawText.isEmpty else { return ("", "") }
        let folded = PureReadCJKFolder.foldSearchScalarString(rawText)
        guard !folded.isEmpty else { return ("", "") }

        let space = UnicodeScalar(UInt8(0x20))
        var biScalars = String.UnicodeScalarView()
        var uniScalars = String.UnicodeScalarView()
        let srcCount = folded.unicodeScalars.count
        biScalars.reserveCapacity(srcCount * 3)
        uniScalars.reserveCapacity(min(srcCount * 2, 1024))

        var seenUnigrams = Set<UnicodeScalar>()
        seenUnigrams.reserveCapacity(min(srcCount, 256))
        var cjkRun: [UnicodeScalar] = []
        cjkRun.reserveCapacity(64)
        var wordRun: [UnicodeScalar] = []
        wordRun.reserveCapacity(32)

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            for s in cjkRun where seenUnigrams.insert(s).inserted {
                if !uniScalars.isEmpty { uniScalars.append(space) }
                uniScalars.append(s)
            }
            if cjkRun.count >= 2 {
                for idx in 0..<(cjkRun.count - 1) {
                    if !biScalars.isEmpty { biScalars.append(space) }
                    biScalars.append(cjkRun[idx])
                    biScalars.append(cjkRun[idx + 1])
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordRun.isEmpty else { return }
            if !biScalars.isEmpty { biScalars.append(space) }
            biScalars.append(contentsOf: wordRun)
            wordRun.removeAll(keepingCapacity: true)
        }

        for scalar in folded.unicodeScalars {
            if PureReadCJKFolder.isCJKScalar(scalar) {
                flushWord()
                cjkRun.append(scalar)
            } else if PureReadCJKFolder.isWordLetterOrDigitScalar(scalar) {
                flushCJK()
                wordRun.append(scalar)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()

        return (String(biScalars), String(uniScalars))
    }

    private static func tokenizeDualColumnV2(_ rawText: String) -> (bi: String, uni: String) {
        guard !rawText.isEmpty else { return ("", "") }

        var biUnits = ContiguousArray<UInt16>()
        var uniUnits = ContiguousArray<UInt16>()
        let srcLen = rawText.utf16.count
        biUnits.reserveCapacity(srcLen * 3)
        uniUnits.reserveCapacity(min(srcLen * 2, 1024))

        var seenUnigrams = Set<UInt16>()
        seenUnigrams.reserveCapacity(min(srcLen, 256))
        var cjkRun = ContiguousArray<UInt16>()
        cjkRun.reserveCapacity(64)
        var latinRun = ContiguousArray<UInt16>()
        latinRun.reserveCapacity(32)

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            for u in cjkRun where seenUnigrams.insert(u).inserted {
                if !uniUnits.isEmpty { uniUnits.append(0x0020) }
                uniUnits.append(u)
            }
            if cjkRun.count >= 2 {
                for idx in 0..<(cjkRun.count - 1) {
                    if !biUnits.isEmpty { biUnits.append(0x0020) }
                    biUnits.append(cjkRun[idx])
                    biUnits.append(cjkRun[idx + 1])
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushLatin() {
            guard !latinRun.isEmpty else { return }
            if !biUnits.isEmpty { biUnits.append(0x0020) }
            biUnits.append(contentsOf: latinRun)
            latinRun.removeAll(keepingCapacity: true)
        }

        for rawU in rawText.utf16 {
            if PureReadCJKFolder.isZeroWidth(rawU) { continue }
            let u = PureReadCJKFolder.normalizeCodeUnit(rawU)
            if PureReadCJKFolder.isCJKCodeUnit(u) {
                flushLatin()
                cjkRun.append(u)
            } else if PureReadCJKFolder.isASCIILetterOrDigit(u) {
                flushCJK()
                latinRun.append(u)
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()

        let biString: String = biUnits.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, buf.count > 0 else { return "" }
            return String(utf16CodeUnits: base, count: buf.count)
        }
        let uniString: String = uniUnits.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, buf.count > 0 else { return "" }
            return String(utf16CodeUnits: base, count: buf.count)
        }
        return (biString, uniString)
    }

    public static func tokenizeForIndex(_ rawText: String) -> String {
        let dual = tokenizeDualColumn(rawText)
        if dual.bi.isEmpty { return dual.uni }
        if dual.uni.isEmpty { return dual.bi }
        return dual.bi + " " + dual.uni
    }

    /// 提取单个词条对应的 FTS5 短语或词项匹配片段（供 L0 多级 Query Planner 使用）。
    public static func extractBigramsAndLatin(from term: String) -> (bigrams: [String], unigrams: [String], latin: [String]) {
        guard !term.isEmpty else { return ([], [], []) }
        let folded = PureReadCJKFolder.foldSearchScalarString(term)
        guard !folded.isEmpty else { return ([], [], []) }

        var bigrams: [String] = []
        var unigrams: [String] = []
        var latin: [String] = []
        var seenUni = Set<UnicodeScalar>()
        var cjkRun: [UnicodeScalar] = []
        var wordRun: [UnicodeScalar] = []

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            for s in cjkRun where seenUni.insert(s).inserted {
                unigrams.append(String(s))
            }
            if cjkRun.count >= 2 {
                for i in 0..<(cjkRun.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkRun[i])
                    pair.append(cjkRun[i + 1])
                    bigrams.append(String(pair))
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordRun.isEmpty else { return }
            let word = String(String.UnicodeScalarView(wordRun))
            if !word.isEmpty { latin.append(word) }
            wordRun.removeAll(keepingCapacity: true)
        }

        for scalar in folded.unicodeScalars {
            if PureReadCJKFolder.isCJKScalar(scalar) {
                flushWord()
                cjkRun.append(scalar)
            } else if PureReadCJKFolder.isWordLetterOrDigitScalar(scalar) {
                flushCJK()
                wordRun.append(scalar)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()
        return (bigrams, unigrams, latin)
    }

    public static func buildMatchExpression(for rawQuery: String) -> String? {
        let normalized = normalize(rawQuery)
        guard !normalized.isEmpty else { return nil }

        var clauses: [String] = []
        var seen = Set<String>()
        var cjkBuffer: [UnicodeScalar] = []
        var wordBuffer: [UnicodeScalar] = []

        func appendClause(_ clause: String) {
            if seen.insert(clause).inserted {
                clauses.append(clause)
            }
        }

        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            if cjkBuffer.count == 1 {
                let single = String(cjkBuffer[0]).replacingOccurrences(of: "\"", with: "")
                if !single.isEmpty {
                    appendClause("\"\(single)\"")
                }
            } else {
                for idx in 0..<(cjkBuffer.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkBuffer[idx])
                    pair.append(cjkBuffer[idx + 1])
                    let bi = String(pair).replacingOccurrences(of: "\"", with: "")
                    if !bi.isEmpty {
                        appendClause("\"\(bi)\"")
                    }
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordBuffer.isEmpty else { return }
            let word = String(String.UnicodeScalarView(wordBuffer)).replacingOccurrences(of: "\"", with: "")
            if !word.isEmpty {
                appendClause("\"\(word)\"*")
            }
            wordBuffer.removeAll(keepingCapacity: true)
        }

        for scalar in normalized.unicodeScalars {
            if PureReadCJKFolder.isCJKScalar(scalar) {
                flushWord()
                cjkBuffer.append(scalar)
            } else if PureReadCJKFolder.isWordLetterOrDigitScalar(scalar) {
                flushCJK()
                wordBuffer.append(scalar)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()

        return clauses.isEmpty ? nil : clauses.joined(separator: " AND ")
    }

    public static func normalize(_ text: String) -> String {
        PureReadCJKFolder.normalizeForSearch(text)
    }
}
