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
    public let followUps: [String]

    public static let sectionMarker = "【引用】"
    public static let followUpMarker = "【追问】"

    public init(body: String, citations: [Citation], followUps: [String] = []) {
        self.body = body
        self.citations = citations
        self.followUps = followUps
    }

    public static func parse(_ raw: String, linkMarkers: Bool = false) -> PureReadCitedAnswer {
        let citationRange = raw.range(of: sectionMarker)
        let followUpRange = raw.range(of: followUpMarker)

        let bodyEnd: String.Index
        if let c = citationRange, let f = followUpRange {
            bodyEnd = min(c.lowerBound, f.lowerBound)
        } else if let c = citationRange {
            bodyEnd = c.lowerBound
        } else if let f = followUpRange {
            bodyEnd = f.lowerBound
        } else {
            bodyEnd = raw.endIndex
        }

        var body = String(raw[..<bodyEnd])
        var citations: [Citation] = []
        var followUps: [String] = []
        var rescuedWebFooters: [String] = []

        if let c = citationRange {
            let sectionEnd: String.Index = (followUpRange != nil && followUpRange!.lowerBound > c.upperBound)
                ? followUpRange!.lowerBound
                : raw.endIndex
            let citationBlock = String(raw[c.upperBound..<sectionEnd])
            for line in citationBlock.components(separatedBy: "\n") {
                if isWebFooterLine(line) {
                    let footer = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rescuedWebFooters.contains(footer) { rescuedWebFooters.append(footer) }
                    continue
                }
                if let parsed = parseCitationLine(line) { citations.append(parsed) }
            }
        }

        if let f = followUpRange {
            let sectionEnd: String.Index = (citationRange != nil && citationRange!.lowerBound > f.upperBound)
                ? citationRange!.lowerBound
                : raw.endIndex
            let followUpBlock = String(raw[f.upperBound..<sectionEnd])
            var seenFollowUps: Set<String> = []
            for line in followUpBlock.components(separatedBy: "\n") {
                if isWebFooterLine(line) {
                    let footer = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rescuedWebFooters.contains(footer) { rescuedWebFooters.append(footer) }
                    continue
                }
                guard followUps.count < 3 else { continue }
                if let q = parseFollowUpLine(line), seenFollowUps.insert(q).inserted {
                    followUps.append(q)
                }
            }
        }

        if citationRange == nil && followUpRange == nil {
            // 流式输出中，标记可能只出现了一半（如「【引」「【追」），先隐藏，避免闪烁。
            body = trimPartialMarker(body)
        }
        // 流式中途的半截角标（如「[^」「[^1」）先隐藏。
        body = body.replacingOccurrences(of: #"\[\^*\d*$"#, with: "", options: .regularExpression)
        // 引用区还没出现（流式中）时保留全部角标，出现后只保留有对应引用的角标。
        let hasCitationSection = citationRange != nil
        var seen: Set<Int> = []
        citations = citations.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
        body = replaceMarkers(
            in: body,
            linkMarkers: linkMarkers && hasCitationSection,
            keep: hasCitationSection ? Set(citations.map(\.id)) : nil
        )
        var finalBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        for footer in rescuedWebFooters where !finalBody.contains(footer) {
            finalBody = finalBody.isEmpty ? footer : finalBody + "\n\n" + footer
        }
        return PureReadCitedAnswer(
            body: finalBody,
            citations: citations,
            followUps: followUps
        )
    }

    static func isWebFooterLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.hasPrefix("网页来源　")
            || trimmed.hasPrefix("网页来源 ")
            || trimmed.hasPrefix("网页来源：")
            || trimmed.hasPrefix("网页来源:")
            || trimmed == "联网检索 · 未找到可靠来源"
            || trimmed == "联网检索失败，未使用网页资料"
    }

    static func parseFollowUpLine(_ line: String) -> String? {
        let rawTrimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTrimmed.isEmpty, !isWebFooterLine(rawTrimmed) else { return nil }
        var text = rawTrimmed
        // 剥离常见列表前缀（- / • / * / 1. / 1、 / (1) / （1））
        text = text.replacingOccurrences(
            of: #"^(?:[-•*·]+|\(?\d+[.、)）]|\（\d+\）)\s*"#,
            with: "",
            options: .regularExpression
        )
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”「」『』"))
        guard !isWebFooterLine(text) else { return nil }
        guard text.count >= 2 && text.count <= 28 else { return nil }
        guard !text.hasPrefix("[^"), !text.hasPrefix("【") else { return nil }
        return text
    }

    static func parseCitationLine(_ line: String) -> Citation? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[^"), let close = trimmed.firstIndex(of: "]") else { return nil }
        let idText = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close]
        guard let id = Int(idText.drop(while: { $0 == "^" })) else { return nil }
        let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }

        // 从右侧查找最后一个「｜」或「|」，兼容章节标题本身含竖线的原始或历史引用行。
        var searchEnd = rest.endIndex
        while let sep = rest[..<searchEnd].lastIndex(where: { $0 == "｜" || $0 == "|" }) {
            let quotePart = rest[rest.index(after: sep)...].trimmingCharacters(in: .whitespaces)
            if !quotePart.isEmpty {
                let label = rest[..<sep].trimmingCharacters(in: .whitespaces)
                if label.hasPrefix("[C"), let end = label.firstIndex(of: "]"),
                   let index = Int(label[..<end].dropFirst(2)), index >= 0 {
                    let title = label[label.index(after: end)...].trimmingCharacters(in: .whitespaces)
                    return Citation(id: id, chapter: title, quote: quotePart, chapterIndex: index)
                }
                return Citation(id: id, chapter: label, quote: quotePart)
            }
            searchEnd = sep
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
        for marker in [sectionMarker, followUpMarker] {
            for length in stride(from: marker.count - 1, through: 1, by: -1) {
                if text.hasSuffix(String(marker.prefix(length))) {
                    return String(text.dropLast(length))
                }
            }
        }
        return text
    }
}
