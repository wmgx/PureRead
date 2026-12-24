import Foundation

/// 带原文出处的回答：正文只保留角标，原句集中到末尾的引用区，界面按需显示。
///
/// 模型输出约定（见 `PureReadCompanionRules.citationRule`）：
/// ```
/// 董卓暗生废立之意[^1]。
/// 【引用】
/// [^1] 第三回｜卓曰：「吾見陳留王…」
/// ```
public struct PureReadCitedAnswer: Equatable, Sendable {
    public struct Citation: Equatable, Sendable, Identifiable {
        public let id: Int
        public let chapter: String
        public let quote: String
        public var chapterIndex: Int?
    }

    public let body: String
    public let citations: [Citation]

    public static let sectionMarker = "【引用】"

    public static func parse(_ raw: String, linkMarkers: Bool = false) -> PureReadCitedAnswer {
        let parts = raw.components(separatedBy: sectionMarker)
        var body = parts[0]
        var citations: [Citation] = []
        if parts.count > 1 {
            for line in parts.dropFirst().joined(separator: "\n").components(separatedBy: "\n") {
                if let c = parseCitationLine(line) { citations.append(c) }
            }
        } else {
            // 流式输出中，标记可能只出现了一半（如「【引」），先隐藏，避免闪烁。
            body = trimPartialMarker(body)
        }
        // 流式中途的半截角标（如「[^」「[^1」）先隐藏。
        body = body.replacingOccurrences(of: #"\[\^*\d*$"#, with: "", options: .regularExpression)
        // 引用区还没出现（流式中）时保留全部角标，出现后只保留有对应引用的角标。
        var seen: Set<Int> = []
        citations = citations.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
        body = replaceMarkers(in: body, linkMarkers: linkMarkers && parts.count > 1, keep: parts.count > 1 ? Set(citations.map(\.id)) : nil)
        return PureReadCitedAnswer(body: body.trimmingCharacters(in: .whitespacesAndNewlines), citations: citations)
    }

    static func parseCitationLine(_ line: String) -> Citation? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[^"), let close = trimmed.firstIndex(of: "]") else { return nil }
        let idText = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close]
        guard let id = Int(idText.drop(while: { $0 == "^" })) else { return nil }
        let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
        let pieces = rest.split(maxSplits: 1, whereSeparator: { $0 == "｜" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !rest.isEmpty else { return nil }
        if pieces.count == 2 {
            let label = pieces[0]
            if label.hasPrefix("[C"), let end = label.firstIndex(of: "]"),
               let index = Int(label[..<end].dropFirst(2)), index >= 0 {
                let title = label[label.index(after: end)...].trimmingCharacters(in: .whitespaces)
                return Citation(id: id, chapter: title, quote: pieces[1], chapterIndex: index)
            }
            return Citation(id: id, chapter: pieces[0], quote: pieces[1])
        }
        return Citation(id: id, chapter: "", quote: rest)
    }

    /// 只容忍空白和常见中文断句标点的差异，保留负号、小数点等可能改变含义的符号。
    public static func quoteRange(_ quote: String, in text: String) -> Range<String.Index>? {
        guard !quote.isEmpty else { return nil }
        if let exact = text.range(of: quote, options: .literal) { return exact }
        let unwrapped = quote.trimmingCharacters(in: CharacterSet(charactersIn: "“”「」『』\""))
        guard !unwrapped.isEmpty else { return nil }
        if let exact = text.range(of: unwrapped, options: .literal) { return exact }
        func significant(_ c: Character) -> Bool {
            !c.isWhitespace && !"，,。！？!?：:；;“”「」『』、".contains(c)
        }
        let needle = unwrapped.filter(significant)
        guard needle.count >= 6 else { return nil }
        let positions = text.indices.filter { significant(text[$0]) }
        let compact = String(positions.map { text[$0] })
        guard let match = compact.range(of: needle, options: .literal) else { return nil }
        let start = compact.distance(from: compact.startIndex, to: match.lowerBound)
        let end = start + needle.count - 1
        guard end < positions.count else { return nil }
        return positions[start]..<text.index(after: positions[end])
    }

    /// `[^1]` → 上标数字；没有对应引用的角标直接去掉。
    static func replaceMarkers(in text: String, linkMarkers: Bool, keep: Set<Int>?) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\[\^+(\d+)\]"#) else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let id = Int(ns.substring(with: match.range(at: 1))) ?? -1
            if keep?.contains(id) ?? true {
                let label = superscript(id)
                result += linkMarkers ? "[\(label)](pureread://answer-citation/\(id))" : label
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    public static func superscript(_ n: Int) -> String {
        let map: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return String(String(n).compactMap { map[$0] })
    }

    static func trimPartialMarker(_ text: String) -> String {
        for length in stride(from: sectionMarker.count - 1, through: 1, by: -1) {
            if text.hasSuffix(String(sectionMarker.prefix(length))) {
                return String(text.dropLast(length))
            }
        }
        return text
    }
}
