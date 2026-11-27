import CryptoKit
import Foundation

/// PureRead 自研中文 + 拉丁混合 FTS5 分词器（零上游代码）：
/// - 统一繁转简、去零宽字符、大小写与全半角归一化；
/// - 中日韩文字生成重叠二元组（Bigram）并追加去重单字（Unigram），同时兼容单字、词组与中英混排检索；
/// - 拉丁/数字连续片段保留整词并支持前缀匹配。
public enum PureReadFTSTokenizer {
    private static let traditionalToSimplified = StringTransform("Traditional-Simplified")

    public static func bookScopeToken(for bookUrl: String) -> String {
        SHA256.hash(data: Data(bookUrl.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public static func tokenizeForIndex(_ rawText: String) -> String {
        let normalized = normalize(rawText)
        guard !normalized.isEmpty else { return "" }

        var tokens: [String] = []
        tokens.reserveCapacity(normalized.count)
        var seenUnigrams = Set<Character>()
        var unigramOrder: [Character] = []
        var cjkBuffer: [Character] = []
        var latinBuffer: [Character] = []

        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            for ch in cjkBuffer where seenUnigrams.insert(ch).inserted {
                unigramOrder.append(ch)
            }
            if cjkBuffer.count >= 2 {
                for idx in 0..<(cjkBuffer.count - 1) {
                    tokens.append(String([cjkBuffer[idx], cjkBuffer[idx + 1]]))
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushLatin() {
            guard !latinBuffer.isEmpty else { return }
            tokens.append(String(latinBuffer))
            latinBuffer.removeAll(keepingCapacity: true)
        }

        for ch in normalized {
            if isCJK(ch) {
                flushLatin()
                cjkBuffer.append(ch)
            } else if ch.isLetter || ch.isNumber {
                flushCJK()
                latinBuffer.append(ch)
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()

        for ch in unigramOrder {
            tokens.append(String(ch))
        }
        return tokens.joined(separator: " ")
    }

    public static func buildMatchExpression(for rawQuery: String) -> String? {
        let normalized = normalize(rawQuery)
        guard !normalized.isEmpty else { return nil }

        var clauses: [String] = []
        var seen = Set<String>()
        var cjkBuffer: [Character] = []
        var latinBuffer: [Character] = []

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
                    appendClause("\"\(String([cjkBuffer[idx], cjkBuffer[idx + 1]]))\"")
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushLatin() {
            guard !latinBuffer.isEmpty else { return }
            let word = String(latinBuffer).replacingOccurrences(of: "\"", with: "")
            if !word.isEmpty {
                appendClause("\"\(word)\"*")
            }
            latinBuffer.removeAll(keepingCapacity: true)
        }

        for ch in normalized {
            if isCJK(ch) {
                flushLatin()
                cjkBuffer.append(ch)
            } else if ch.isLetter || ch.isNumber {
                flushCJK()
                latinBuffer.append(ch)
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()

        return clauses.isEmpty ? nil : clauses.joined(separator: " AND ")
    }

    public static func normalize(_ text: String) -> String {
        let stripped = text
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{2060}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        let simplified: String
        if stripped.unicodeScalars.contains(where: { !$0.isASCII }) {
            simplified = stripped.applyingTransform(traditionalToSimplified, reverse: false) ?? stripped
        } else {
            simplified = stripped
        }
        return simplified
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        if scalar.properties.isIdeographic { return true }
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x323AF, 0xF900...0xFAFF,
             0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}
