import Foundation

public enum HighlightColor: String, Codable, CaseIterable, Hashable, Sendable {
    case amber
    case mint
    case sky
    case rose
    case lavender

    public var displayName: String {
        switch self {
        case .amber: "暖黄"
        case .mint: "薄荷绿"
        case .sky: "晴空蓝"
        case .rose: "浅玫红"
        case .lavender: "淡紫"
        }
    }

    public var lightRGB: UInt32 {
        switch self {
        case .amber: 0xF5C242
        case .mint: 0x4EC286
        case .sky: 0x52A5F2
        case .rose: 0xEE7A8A
        case .lavender: 0xA67FEE
        }
    }

    public var darkRGB: UInt32 {
        switch self {
        case .amber: 0xE0A532
        case .mint: 0x42A874
        case .sky: 0x4992D8
        case .rose: 0xD66777
        case .lavender: 0x926FD6
        }
    }

    public func rgbHex(isDark: Bool) -> UInt32 {
        isDark ? darkRGB : lightRGB
    }

    public func rgb(isDark: Bool) -> (red: Double, green: Double, blue: Double) {
        let hex = rgbHex(isDark: isDark)
        return (
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

public enum HighlightStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case marker
    case underline
    case wavy

    public var displayName: String {
        switch self {
        case .marker: "荧光高亮"
        case .underline: "实线下划线"
        case .wavy: "波浪线"
        }
    }

    public var shortName: String {
        switch self {
        case .marker: "荧光"
        case .underline: "下划线"
        case .wavy: "波浪线"
        }
    }

    public var renderCode: Int {
        switch self {
        case .marker: 0
        case .underline: 1
        case .wavy: 2
        }
    }

    public init(renderCode: Int) {
        switch renderCode {
        case 1: self = .underline
        case 2: self = .wavy
        default: self = .marker
        }
    }
}

public struct ReadingHighlight: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var bookUrl: String
    public var bookName: String
    public var bookAuthor: String
    public var chapterIndex: Int
    public var chapterTitle: String
    public var startOffset: Int
    public var length: Int
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var note: String
    public var tags: [String]
    public var color: HighlightColor
    public var style: HighlightStyle
    public var epubLocator: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func normalizedTags(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawTags {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") { cleaned.removeFirst() }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    public init(
        id: String = UUID().uuidString,
        bookUrl: String,
        bookName: String,
        bookAuthor: String = "",
        chapterIndex: Int,
        chapterTitle: String = "",
        startOffset: Int,
        length: Int,
        quote: String,
        prefix: String = "",
        suffix: String = "",
        note: String = "",
        tags: [String] = [],
        color: HighlightColor = .amber,
        style: HighlightStyle = .marker,
        epubLocator: String? = nil,
        createdAt: Int64? = nil,
        updatedAt: Int64? = nil
    ) {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        self.id = id
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.bookAuthor = bookAuthor
        self.chapterIndex = max(chapterIndex, 0)
        self.chapterTitle = chapterTitle
        self.startOffset = max(startOffset, 0)
        self.length = max(length, 0)
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.note = note
        self.tags = Self.normalizedTags(tags)
        self.color = color
        self.style = style
        self.epubLocator = epubLocator
        let created = createdAt ?? now
        self.createdAt = created
        self.updatedAt = updatedAt ?? created
    }

    private enum CodingKeys: String, CodingKey {
        case id, bookUrl, bookName, bookAuthor, chapterIndex, chapterTitle
        case startOffset, length, quote, prefix, suffix, note, tags, color, style, epubLocator
        case createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        id = try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        bookUrl = try values.decodeIfPresent(String.self, forKey: .bookUrl) ?? ""
        bookName = try values.decodeIfPresent(String.self, forKey: .bookName) ?? ""
        bookAuthor = try values.decodeIfPresent(String.self, forKey: .bookAuthor) ?? ""
        chapterIndex = max(try values.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0, 0)
        chapterTitle = try values.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        startOffset = max(try values.decodeIfPresent(Int.self, forKey: .startOffset) ?? 0, 0)
        length = max(try values.decodeIfPresent(Int.self, forKey: .length) ?? 0, 0)
        quote = try values.decodeIfPresent(String.self, forKey: .quote) ?? ""
        prefix = try values.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        suffix = try values.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        tags = Self.normalizedTags(try values.decodeIfPresent([String].self, forKey: .tags) ?? [])
        color = try values.decodeIfPresent(HighlightColor.self, forKey: .color) ?? .amber
        style = try values.decodeIfPresent(HighlightStyle.self, forKey: .style) ?? .marker
        epubLocator = try values.decodeIfPresent(String.self, forKey: .epubLocator)
        let created = try values.decodeIfPresent(Int64.self, forKey: .createdAt) ?? now
        createdAt = created
        updatedAt = try values.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? created
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(bookUrl, forKey: .bookUrl)
        try values.encode(bookName, forKey: .bookName)
        try values.encode(bookAuthor, forKey: .bookAuthor)
        try values.encode(chapterIndex, forKey: .chapterIndex)
        try values.encode(chapterTitle, forKey: .chapterTitle)
        try values.encode(startOffset, forKey: .startOffset)
        try values.encode(length, forKey: .length)
        try values.encode(quote, forKey: .quote)
        if !prefix.isEmpty { try values.encode(prefix, forKey: .prefix) }
        if !suffix.isEmpty { try values.encode(suffix, forKey: .suffix) }
        try values.encode(note, forKey: .note)
        if !tags.isEmpty { try values.encode(tags, forKey: .tags) }
        try values.encode(color, forKey: .color)
        try values.encode(style, forKey: .style)
        try values.encodeIfPresent(epubLocator, forKey: .epubLocator)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(updatedAt, forKey: .updatedAt)
    }

    /// Captures short context anchors around a UTF-16 range so highlights survive
    /// offset drift after source switches, replace rules, or chapter edits.
    public static func contextAnchors(in text: String, range: NSRange, radius: Int = 24) -> (prefix: String, suffix: String) {
        let ns = text as NSString
        guard ns.length > 0, range.location >= 0, NSMaxRange(range) <= ns.length else { return ("", "") }
        let prefixStart = max(0, range.location - radius)
        let prefixRange = NSRange(location: prefixStart, length: range.location - prefixStart)
        let suffixStart = NSMaxRange(range)
        let suffixLength = min(radius, ns.length - suffixStart)
        let suffixRange = NSRange(location: suffixStart, length: suffixLength)
        let prefix = prefixRange.length > 0 ? ns.substring(with: prefixRange) : ""
        let suffix = suffixRange.length > 0 ? ns.substring(with: suffixRange) : ""
        return (prefix, suffix)
    }

    /// Resolves the highlight's UTF-16 range in `text`, relocating via `quote` and
    /// `prefix`/`suffix` anchors when offsets drifted.
    public func resolvedRange(in text: String) -> NSRange? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Fast path: stored UTF-16 offset still matches quote.
        if startOffset >= 0, length > 0, startOffset + length <= ns.length {
            let direct = NSRange(location: startOffset, length: length)
            if trimmedQuote.isEmpty { return direct }
            let slice = ns.substring(with: direct)
            if slice == quote || slice.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedQuote {
                return direct
            }
        }

        guard !trimmedQuote.isEmpty else { return nil }

        // 2. Exact quote search ranked by prefix/suffix context and offset proximity.
        var candidates: [NSRange] = []
        var searchStart = 0
        while searchStart < ns.length {
            let found = ns.range(
                of: trimmedQuote,
                options: [],
                range: NSRange(location: searchStart, length: ns.length - searchStart)
            )
            guard found.location != NSNotFound else { break }
            candidates.append(found)
            searchStart = found.location + max(found.length, 1)
        }
        if let best = bestCandidate(candidates, in: ns) {
            return best
        }

        // 3. Whitespace-tolerant fallback when replace rules or line breaks shifted spacing.
        let compactQuote = trimmedQuote.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        guard !compactQuote.isEmpty else { return nil }
        var compactChars: [unichar] = []
        var originalIndices: [Int] = []
        compactChars.reserveCapacity(ns.length)
        originalIndices.reserveCapacity(ns.length)
        let whitespace = CharacterSet.whitespacesAndNewlines
        for idx in 0..<ns.length {
            let codeUnit = ns.character(at: idx)
            if let scalar = UnicodeScalar(codeUnit), whitespace.contains(scalar) { continue }
            compactChars.append(codeUnit)
            originalIndices.append(idx)
        }
        let compactText = NSString(characters: compactChars, length: compactChars.count)
        let foundCompact = compactText.range(of: compactQuote)
        if foundCompact.location != NSNotFound,
           foundCompact.location < originalIndices.count,
           NSMaxRange(foundCompact) - 1 < originalIndices.count {
            let start = originalIndices[foundCompact.location]
            let end = originalIndices[NSMaxRange(foundCompact) - 1] + 1
            return NSRange(location: start, length: max(end - start, 1))
        }

        // 4. Simplified <-> Traditional length-preserving fallback when `chineseConversion` toggles.
        let foldedQuote = Self.foldSimplifiedLengthPreserving(trimmedQuote)
        let foldedBody = Self.foldSimplifiedLengthPreserving(text)
        let nsFolded = foldedBody as NSString
        if nsFolded.length == ns.length, !foldedQuote.isEmpty {
            var foldedCandidates: [NSRange] = []
            var fSearch = 0
            while fSearch < nsFolded.length {
                let found = nsFolded.range(
                    of: foldedQuote,
                    options: [.caseInsensitive],
                    range: NSRange(location: fSearch, length: nsFolded.length - fSearch)
                )
                guard found.location != NSNotFound else { break }
                foldedCandidates.append(found)
                fSearch = found.location + max(found.length, 1)
            }
            if !foldedCandidates.isEmpty {
                let foldedPrefix = Self.foldSimplifiedLengthPreserving(prefix.trimmingCharacters(in: .whitespacesAndNewlines))
                let foldedSuffix = Self.foldSimplifiedLengthPreserving(suffix.trimmingCharacters(in: .whitespacesAndNewlines))
                if foldedCandidates.count == 1 {
                    return foldedCandidates[0]
                }
                let best = foldedCandidates.max { lhs, rhs in
                    let ls = anchorScore(for: lhs, in: nsFolded, wantedPrefix: foldedPrefix, wantedSuffix: foldedSuffix)
                    let rs = anchorScore(for: rhs, in: nsFolded, wantedPrefix: foldedPrefix, wantedSuffix: foldedSuffix)
                    if ls != rs { return ls < rs }
                    return abs(lhs.location - startOffset) > abs(rhs.location - startOffset)
                }
                if let best { return best }
            }
        }

        return nil
    }

    /// Maps Traditional CJK characters to Simplified 1-for-1 while strictly preserving UTF-16 code-unit length.
    public static func foldSimplifiedLengthPreserving(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let transform = StringTransform(rawValue: "Traditional-Simplified")
        var output = ""
        output.reserveCapacity(raw.utf8.count)
        for ch in raw {
            let s = String(ch)
            if s.unicodeScalars.first?.isASCII == true {
                output.append(ch)
                continue
            }
            if let mapped = s.applyingTransform(transform, reverse: false),
               mapped.utf16.count == s.utf16.count {
                output += mapped
            } else {
                output.append(ch)
            }
        }
        return output
    }

    /// Produces a canonical chapter identity key so `"第002章 隔壁家的太子"`, `"第2章 隔壁家的太子"`,
    /// and `"第二章 隔壁家的太子"` match seamlessly after source switches or Traditional/Simplified toggles.
    public static func normalizedChapterTitleKey(_ raw: String) -> String {
        let folded = foldSimplifiedLengthPreserving(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return "" }
        let pattern = #"^(?:正文\s*)?第\s*([0-9零〇一二两三四五六七八九十百千万]+)\s*[章节回卷集部篇]\s*[：:、.·\-—\s]*(.*)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: folded, range: NSRange(location: 0, length: (folded as NSString).length)),
           match.numberOfRanges >= 3 {
            let ns = folded as NSString
            let numToken = ns.substring(with: match.range(at: 1))
            let tail = compactChapterCore(ns.substring(with: match.range(at: 2)))
            if let number = parseChapterNumber(numToken) {
                return tail.isEmpty ? "#\(number)" : "#\(number)|\(tail)"
            }
        }
        let dotPattern = #"^0*([0-9]{1,5})\s*[.、：:\-—\s]+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: dotPattern),
           let match = regex.firstMatch(in: folded, range: NSRange(location: 0, length: (folded as NSString).length)),
           match.numberOfRanges >= 3 {
            let ns = folded as NSString
            if let number = Int(ns.substring(with: match.range(at: 1))) {
                let tail = compactChapterCore(ns.substring(with: match.range(at: 2)))
                return tail.isEmpty ? "#\(number)" : "#\(number)|\(tail)"
            }
        }
        return compactChapterCore(folded)
    }

    private static func compactChapterCore(_ raw: String) -> String {
        String(raw.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
                && !CharacterSet.punctuationCharacters.contains($0)
                && !CharacterSet.symbols.contains($0)
        }).lowercased()
    }

    private static func parseChapterNumber(_ token: String) -> Int? {
        if let arabic = Int(token) { return arabic }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1_000, "万": 10_000]
        if token.allSatisfy({ digits[$0] != nil }) {
            var positional = 0
            for ch in token { positional = positional * 10 + (digits[ch] ?? 0) }
            return positional
        }
        var total = 0
        var section = 0
        var current = 0
        var matchedAny = false
        for ch in token {
            if let d = digits[ch] {
                current = d
                matchedAny = true
            } else if let u = units[ch] {
                matchedAny = true
                if u == 10_000 {
                    section = (section + (current == 0 ? 1 : current)) * u
                    total += section
                    section = 0
                    current = 0
                } else {
                    let mult = (current == 0 && u == 10 && section == 0) ? 1 : current
                    section += mult * u
                    current = 0
                }
            } else {
                return nil
            }
        }
        return matchedAny ? (total + section + current) : nil
    }

    private func bestCandidate(_ candidates: [NSRange], in ns: NSString) -> NSRange? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let wantedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidates.max { lhs, rhs in
            let leftScore = anchorScore(for: lhs, in: ns, wantedPrefix: wantedPrefix, wantedSuffix: wantedSuffix)
            let rightScore = anchorScore(for: rhs, in: ns, wantedPrefix: wantedPrefix, wantedSuffix: wantedSuffix)
            if leftScore != rightScore { return leftScore < rightScore }
            return abs(lhs.location - startOffset) > abs(rhs.location - startOffset)
        }
    }

    private func anchorScore(for range: NSRange, in ns: NSString, wantedPrefix: String, wantedSuffix: String) -> Int {
        var score = 0
        if !wantedPrefix.isEmpty {
            let len = min(wantedPrefix.utf16.count + 8, range.location)
            if len > 0 {
                let actual = ns.substring(with: NSRange(location: range.location - len, length: len))
                if actual.hasSuffix(wantedPrefix) {
                    score += wantedPrefix.count * 4
                } else {
                    score += commonSuffixLength(actual, wantedPrefix) * 2
                }
            }
        }
        if !wantedSuffix.isEmpty {
            let after = NSMaxRange(range)
            let len = min(wantedSuffix.utf16.count + 8, ns.length - after)
            if len > 0 {
                let actual = ns.substring(with: NSRange(location: after, length: len))
                if actual.hasPrefix(wantedSuffix) {
                    score += wantedSuffix.count * 4
                } else {
                    score += commonPrefixLength(actual, wantedSuffix) * 2
                }
            }
        }
        return score
    }

    private func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b { count += 1 } else { break }
        }
        return count
    }

    private func commonSuffixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs.reversed(), rhs.reversed()) {
            if a == b { count += 1 } else { break }
        }
        return count
    }

    public func matches(book: some PureReadBookIdentity) -> Bool {
        if !bookUrl.isEmpty, bookUrl == book.bookUrl { return true }
        return !bookName.isEmpty && bookName == book.name && bookAuthor == book.author
    }

    public func matches(book: some PureReadBookIdentity, chapterIndex: Int, chapterTitle: String) -> Bool {
        guard matches(book: book) else { return false }
        let normalizedSelf = self.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedSelf.isEmpty, !normalizedTarget.isEmpty {
            if normalizedSelf == normalizedTarget { return true }
            let keySelf = Self.normalizedChapterTitleKey(normalizedSelf)
            let keyTarget = Self.normalizedChapterTitleKey(normalizedTarget)
            if !keySelf.isEmpty, keySelf == keyTarget { return true }
            // When both titles carry explicit chapter numbers that disagree, do not match a shifted chapter index.
            if keySelf.hasPrefix("#"), keyTarget.hasPrefix("#") {
                return false
            }
        }
        if !bookUrl.isEmpty, bookUrl == book.bookUrl, self.chapterIndex == chapterIndex {
            return true
        }
        if normalizedSelf.isEmpty || normalizedTarget.isEmpty {
            return self.chapterIndex == chapterIndex
        }
        return false
    }
}

public actor HighlightStore {
    public let fileURL: URL
    private var cached: [ReadingHighlight]?

    public init(fileURL: URL = HighlightStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PureRead", isDirectory: true)
            .appendingPathComponent("highlights.json")
    }

    public func load() throws -> [ReadingHighlight] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cached = []
            return []
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else {
            cached = []
            return []
        }
        let decoded = try JSONDecoder().decode([ReadingHighlight].self, from: data)
        let sorted = Self.sorted(decoded)
        cached = sorted
        return sorted
    }

    public func save(_ highlights: [ReadingHighlight]) throws {
        let sorted = Self.sorted(highlights)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sorted)
        try data.write(to: fileURL, options: .atomic)
        cached = sorted
    }

    @discardableResult
    public func add(_ highlight: ReadingHighlight) throws -> [ReadingHighlight] {
        var current = try loadCurrent()
        if let index = current.firstIndex(where: { $0.id == highlight.id }) {
            current[index] = highlight
        } else {
            current.append(highlight)
        }
        try save(current)
        return cached ?? Self.sorted(current)
    }

    @discardableResult
    public func update(_ highlight: ReadingHighlight) throws -> [ReadingHighlight] {
        try add(highlight)
    }

    @discardableResult
    public func remove(id: String) throws -> [ReadingHighlight] {
        var current = try loadCurrent()
        current.removeAll { $0.id == id }
        try save(current)
        return cached ?? Self.sorted(current)
    }

    @discardableResult
    public func removeAll(forBookUrl bookUrl: String) throws -> [ReadingHighlight] {
        var current = try loadCurrent()
        current.removeAll { $0.bookUrl == bookUrl }
        try save(current)
        return cached ?? Self.sorted(current)
    }

    @discardableResult
    public func merge(incoming: [ReadingHighlight], overwrite: Bool) throws -> [ReadingHighlight] {
        var byID: [String: ReadingHighlight] = [:]
        if !overwrite {
            let existing = try loadCurrent()
            for item in existing {
                if let current = byID[item.id] {
                    if item.updatedAt > current.updatedAt {
                        byID[item.id] = item
                    }
                } else {
                    byID[item.id] = item
                }
            }
        }
        for item in incoming {
            if let current = byID[item.id] {
                if item.updatedAt > current.updatedAt {
                    byID[item.id] = item
                }
            } else {
                byID[item.id] = item
            }
        }
        let merged = Self.sorted(Array(byID.values))
        try save(merged)
        return merged
    }

    public nonisolated func exportMarkdown(for bookName: String?, highlights: [ReadingHighlight], preFiltered: Bool = false) -> String {
        Self.exportMarkdown(for: bookName, highlights: highlights, preFiltered: preFiltered)
    }

    public static func exportMarkdown(for bookName: String?, highlights: [ReadingHighlight], preFiltered: Bool = false) -> String {
        let filtered: [ReadingHighlight]
        if !preFiltered, let bookName, !bookName.isEmpty {
            let matched = highlights.filter { $0.bookName == bookName }
            filtered = matched.isEmpty && highlights.allSatisfy({ $0.bookName.isEmpty }) ? highlights : matched
        } else {
            filtered = highlights
        }

        let ordered = sorted(filtered)
        var lines: [String] = []

        if let bookName, !bookName.isEmpty {
            lines.append("# 《\(bookName)》划线与笔记")
            if let author = ordered.first(where: { !$0.bookAuthor.isEmpty })?.bookAuthor {
                lines.append("")
                lines.append("作者：\(author) · 共 \(ordered.count) 条记录")
            } else if !ordered.isEmpty {
                lines.append("")
                lines.append("共 \(ordered.count) 条记录")
            }
            lines.append("")
            if ordered.isEmpty {
                lines.append("暂无划线与笔记。")
                return lines.joined(separator: "\n") + "\n"
            }
            appendChapterSections(for: ordered, headingPrefix: "##", to: &lines)
        } else {
            lines.append("# 全部划线与笔记")
            lines.append("")
            if ordered.isEmpty {
                lines.append("暂无划线与笔记。")
                return lines.joined(separator: "\n") + "\n"
            }
            lines.append("共 \(ordered.count) 条记录")
            lines.append("")

            var bookOrder: [String] = []
            var byBook: [String: [ReadingHighlight]] = [:]
            for item in ordered {
                let key = item.bookName.isEmpty ? "未命名书籍" : item.bookName
                if byBook[key] == nil { bookOrder.append(key) }
                byBook[key, default: []].append(item)
            }
            for title in bookOrder {
                let items = byBook[title] ?? []
                let author = items.first(where: { !$0.bookAuthor.isEmpty })?.bookAuthor ?? ""
                let heading = author.isEmpty ? "## 《\(title)》" : "## 《\(title)》 · \(author)"
                lines.append(heading)
                lines.append("")
                appendChapterSections(for: items, headingPrefix: "###", to: &lines)
            }
        }

        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
        case markdown
        case obsidian
        case readwiseCSV
        case flomo
        case html
        case ankiClozeCSV

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .markdown: "标准 Markdown"
            case .obsidian: "Obsidian（含 YAML + Callout）"
            case .readwiseCSV: "Readwise / Notion (CSV)"
            case .flomo: "Flomo 卡片格式"
            case .html: "精美独立 HTML"
            case .ankiClozeCSV: "Anki 挖空卡片 (CSV)"
            }
        }

        public var fileExtension: String {
            switch self {
            case .markdown, .obsidian: "md"
            case .readwiseCSV, .ankiClozeCSV: "csv"
            case .flomo: "txt"
            case .html: "html"
            }
        }
    }

    public nonisolated func export(
        format: ExportFormat,
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool = false
    ) -> String {
        switch format {
        case .markdown:
            return exportMarkdown(for: bookName, highlights: highlights, preFiltered: preFiltered)
        case .obsidian:
            return Self.exportObsidian(for: bookName, highlights: highlights, preFiltered: preFiltered)
        case .readwiseCSV:
            return Self.exportReadwiseCSV(for: bookName, highlights: highlights, preFiltered: preFiltered)
        case .flomo:
            return Self.exportFlomo(for: bookName, highlights: highlights, preFiltered: preFiltered)
        case .html:
            return Self.exportHTML(for: bookName, highlights: highlights, preFiltered: preFiltered)
        case .ankiClozeCSV:
            return Self.exportAnkiClozeCSV(for: bookName, highlights: highlights, preFiltered: preFiltered)
        }
    }

    private static func csvEscape(_ value: String) -> String {
        let needsQuote = value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuote ? "\"\(escaped)\"" : escaped
    }

    private static func exportAnkiClozeCSV(
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> String {
        let ordered = filteredOrdered(bookName: bookName, highlights: highlights, preFiltered: preFiltered)
        var rows = ["Text,Back Extra,Tags"]
        for item in ordered {
            let trimmedQuote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedQuote.isEmpty else { continue }
            let chapter = item.chapterTitle.isEmpty ? "第\(item.chapterIndex + 1)章" : item.chapterTitle
            let prefixText = item.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffixText = item.suffix.trimmingCharacters(in: .whitespacesAndNewlines)
            let clozeBody: String
            if !prefixText.isEmpty || !suffixText.isEmpty {
                clozeBody = "\(prefixText){{c1::\(trimmedQuote)}}\(suffixText)"
            } else {
                clozeBody = "{{c1::\(trimmedQuote)}}"
            }

            var backParts: [String] = []
            if item.hasNote {
                backParts.append(item.note.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let sourceParts = [
                item.bookName.isEmpty ? nil : "《\(item.bookName)》",
                item.bookAuthor.isEmpty ? nil : item.bookAuthor,
                chapter
            ].compactMap { $0 }
            if !sourceParts.isEmpty {
                backParts.append("—— " + sourceParts.joined(separator: " · "))
            }

            var tagTokens: [String] = ["纯阅"]
            let sanitizedBook = item.bookName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\s+"#, with: "_", options: .regularExpression)
            if !sanitizedBook.isEmpty { tagTokens.append(sanitizedBook) }
            for tag in item.tags {
                let sanitized = tag.replacingOccurrences(of: #"\s+"#, with: "_", options: .regularExpression)
                if !sanitized.isEmpty && !tagTokens.contains(sanitized) {
                    tagTokens.append(sanitized)
                }
            }

            let cols = [
                csvEscape(clozeBody),
                csvEscape(backParts.joined(separator: "\n")),
                csvEscape(tagTokens.joined(separator: " "))
            ]
            rows.append(cols.joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private static func filteredOrdered(
        bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> [ReadingHighlight] {
        let filtered: [ReadingHighlight]
        if let bookName, !bookName.isEmpty, !preFiltered {
            filtered = highlights.filter { $0.bookName == bookName }
        } else {
            filtered = highlights
        }
        return Self.sorted(filtered)
    }

    private static func exportObsidian(
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> String {
        let ordered = filteredOrdered(bookName: bookName, highlights: highlights, preFiltered: preFiltered)
        let title = bookName?.isEmpty == false ? bookName! : "全部读书笔记"
        let author = ordered.first(where: { !$0.bookAuthor.isEmpty })?.bookAuthor ?? ""
        let isoDate = ISO8601DateFormatter().string(from: Date())
        var lines: [String] = [
            "---",
            "title: \"\(title.replacingOccurrences(of: "\"", with: "\\\""))\"",
            "author: \"\(author.replacingOccurrences(of: "\"", with: "\\\""))\"",
            "source: \"纯阅\"",
            "highlights_count: \(ordered.count)",
            "updated: \(isoDate)",
            "tags:",
            "  - 读书笔记",
            "  - 纯阅",
            "---",
            "",
            "# 《\(title)》读书笔记",
            ""
        ]
        var currentChapter = ""
        for item in ordered {
            let chapter = item.chapterTitle.isEmpty ? "第 \(item.chapterIndex + 1) 章" : item.chapterTitle
            if chapter != currentChapter {
                currentChapter = chapter
                lines.append("## \(chapter)")
                lines.append("")
            }
            lines.append("> [!quote] \(item.color.displayName)")
            for line in item.quote.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines) {
                lines.append("> \(line)")
            }
            if item.hasNote {
                lines.append(">")
                lines.append("> > [!note] 想法")
                for line in item.note.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines) {
                    lines.append("> > \(line)")
                }
            }
            if !item.tags.isEmpty {
                lines.append(">")
                lines.append("> " + item.tags.map { "#\($0)" }.joined(separator: " "))
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func exportReadwiseCSV(
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> String {
        let ordered = filteredOrdered(bookName: bookName, highlights: highlights, preFiltered: preFiltered)
        let iso = ISO8601DateFormatter()
        func csvEscape(_ value: String) -> String {
            let needsQuote = value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return needsQuote ? "\"\(escaped)\"" : escaped
        }
        var rows = ["Highlight,Title,Author,URL,Note,Location,Date"]
        for item in ordered {
            let date = iso.string(from: Date(timeIntervalSince1970: Double(item.createdAt) / 1_000))
            let location = item.chapterTitle.isEmpty ? "Ch \(item.chapterIndex + 1)" : item.chapterTitle
            let cols = [
                csvEscape(item.quote.trimmingCharacters(in: .whitespacesAndNewlines)),
                csvEscape(item.bookName),
                csvEscape(item.bookAuthor),
                csvEscape(item.bookUrl),
                csvEscape(item.note.trimmingCharacters(in: .whitespacesAndNewlines)),
                csvEscape(location),
                csvEscape(date)
            ]
            rows.append(cols.joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private static func exportFlomo(
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> String {
        let ordered = filteredOrdered(bookName: bookName, highlights: highlights, preFiltered: preFiltered)
        guard !ordered.isEmpty else { return "#读书笔记 暂无划线与想法\n" }
        var cards: [String] = []
        for item in ordered {
            let cleanBook = item.bookName.replacingOccurrences(of: " ", with: "")
            let chapter = item.chapterTitle.isEmpty ? "第\(item.chapterIndex + 1)章" : item.chapterTitle
            var block = "#读书笔记/\(cleanBook.isEmpty ? "未命名" : cleanBook)\n"
            block += "「\(item.quote.trimmingCharacters(in: .whitespacesAndNewlines))」\n"
            if item.hasNote {
                block += "想法：\(item.note.trimmingCharacters(in: .whitespacesAndNewlines))\n"
            }
            if !item.tags.isEmpty {
                block += item.tags.map { "#\($0)" }.joined(separator: " ") + "\n"
            }
            block += "—— \(chapter)"
            cards.append(block)
        }
        return cards.joined(separator: "\n\n---\n\n") + "\n"
    }

    private static func exportHTML(
        for bookName: String?,
        highlights: [ReadingHighlight],
        preFiltered: Bool
    ) -> String {
        let ordered = filteredOrdered(bookName: bookName, highlights: highlights, preFiltered: preFiltered)
        func escapeHTML(_ raw: String) -> String {
            raw.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let title = escapeHTML(bookName?.isEmpty == false ? "《\(bookName!)》读书笔记" : "全部读书笔记")
        var body = ""
        for item in ordered {
            let chapter = escapeHTML(item.chapterTitle.isEmpty ? "第 \(item.chapterIndex + 1) 章" : item.chapterTitle)
            let quote = escapeHTML(item.quote.trimmingCharacters(in: .whitespacesAndNewlines)).replacingOccurrences(of: "\n", with: "<br>")
            body += "<article class=\"card\">"
            body += "<div class=\"meta\">\(escapeHTML(item.bookName)) · \(chapter) · \(escapeHTML(item.color.displayName))</div>"
            body += "<blockquote>\(quote)</blockquote>"
            if item.hasNote {
                let note = escapeHTML(item.note.trimmingCharacters(in: .whitespacesAndNewlines)).replacingOccurrences(of: "\n", with: "<br>")
                body += "<p class=\"note\">\(note)</p>"
            }
            body += "</article>\n"
        }
        return """
        <!doctype html>
        <html lang="zh-Hans">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title>
        <style>
        :root { color-scheme: light dark; --bg: #faf8f4; --card: #ffffff; --ink: #222; --muted: #666; --accent: #b8860b; }
        @media (prefers-color-scheme: dark) { :root { --bg: #141416; --card: #1e1e22; --ink: #eaeaea; --muted: #999; --accent: #e0b44a; } }
        body { font-family: -apple-system, "PingFang SC", sans-serif; background: var(--bg); color: var(--ink); max-width: 760px; margin: 0 auto; padding: 32px 20px; line-height: 1.7; }
        h1 { font-size: 1.6rem; margin-bottom: 24px; }
        .card { background: var(--card); border-radius: 12px; padding: 18px 20px; margin-bottom: 16px; box-shadow: 0 2px 10px rgba(0,0,0,.05); }
        .meta { font-size: 0.82rem; color: var(--muted); margin-bottom: 8px; }
        blockquote { margin: 0; padding-left: 14px; border-left: 3px solid var(--accent); font-size: 1.02rem; }
        .note { margin: 12px 0 0; padding-top: 10px; border-top: 1px solid rgba(128,128,128,.18); font-size: 0.95rem; }
        </style>
        </head>
        <body>
        <h1>\(title)</h1>
        \(body.isEmpty ? "<p class=\"meta\">暂无划线与笔记。</p>" : body)
        </body>
        </html>
        """
    }

    public static func sorted(_ highlights: [ReadingHighlight]) -> [ReadingHighlight] {
        highlights.sorted { lhs, rhs in
            if lhs.bookName != rhs.bookName {
                return lhs.bookName.localizedStandardCompare(rhs.bookName) == .orderedAscending
            }
            if lhs.chapterIndex != rhs.chapterIndex {
                return lhs.chapterIndex < rhs.chapterIndex
            }
            if lhs.startOffset != rhs.startOffset {
                return lhs.startOffset < rhs.startOffset
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }

    private func loadCurrent() throws -> [ReadingHighlight] {
        if let cached { return cached }
        return try load()
    }

    private static func appendChapterSections(
        for items: [ReadingHighlight],
        headingPrefix: String,
        to lines: inout [String]
    ) {
        var chapterKeys: [String] = []
        var byChapter: [String: (title: String, items: [ReadingHighlight])] = [:]
        for item in items {
            let title = item.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = title.isEmpty ? "第 \(item.chapterIndex + 1) 章" : title
            let key = "\(item.chapterIndex)\u{0}\(displayTitle)"
            if byChapter[key] == nil {
                chapterKeys.append(key)
                byChapter[key] = (displayTitle, [])
            }
            byChapter[key]?.items.append(item)
        }

        for key in chapterKeys {
            guard let section = byChapter[key] else { continue }
            lines.append("\(headingPrefix) \(section.title)")
            lines.append("")
            for item in section.items {
                let trimmedQuote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                let quoteLines = trimmedQuote.components(separatedBy: .newlines)
                for quoteLine in quoteLines {
                    lines.append("> \(quoteLine)")
                }
                if item.hasNote {
                    let trimmedNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    lines.append("")
                    lines.append("- **想法**：\(trimmedNote)")
                }
                if !item.tags.isEmpty {
                    lines.append("- **标签**：\(item.tags.map { "#\($0)" }.joined(separator: " "))")
                }
                lines.append("- *\(item.color.displayName) · \(item.style.displayName)*")
                lines.append("")
            }
        }
    }
}

public typealias HighlightExportFormat = HighlightStore.ExportFormat
