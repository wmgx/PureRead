import Foundation

/// 章节原文来源，由 App 层提供（本地书、书源缓存等）。
public struct PureReadChapterSource: Sendable {
    public let bookTitle: String
    public let chapterTitles: [String]
    /// 阅读器有逐章记录时，跳过的章节不参与问答或回顾。
    public var readChapters: Set<Int>?
    /// 返回本地索引候选章。上限为已读整章，按相关度或章节顺序排列。
    public var indexedChapters: (@Sendable (_ query: String, _ through: Int, _ ranked: Bool) async -> [Int])?

    public func isRead(_ index: Int, at anchor: PureReadReadingAnchor) -> Bool {
        chapterTitles.indices.contains(index) && (index == anchor.chapterIndex
            || (index < anchor.chapterIndex && (readChapters?.contains(index) ?? true)))
    }

    public let loadText: @Sendable (Int) async -> String?

    public init(bookTitle: String, chapterTitles: [String], loadText: @escaping @Sendable (Int) async -> String?) {
        self.bookTitle = bookTitle
        self.chapterTitles = chapterTitles
        self.loadText = loadText
    }

    public func title(_ index: Int) -> String {
        chapterTitles.indices.contains(index) ? chapterTitles[index] : "第\(index + 1)章"
    }

    func readText(_ index: Int, at anchor: PureReadReadingAnchor, current: String?) async -> String {
        guard !Task.isCancelled, isRead(index, at: anchor) else { return "" }
        if index != anchor.chapterIndex { return await loadText(index) ?? "" }
        guard anchor.charOffset > 0 else { return "" }
        let full: String
        if let current { full = current } else { full = await loadText(index) ?? "" }
        return PureReadAnchoredContext.readPrefix(full, offset: anchor.charOffset)
    }

    /// 索引只用于定位。当前章始终从排版正文截取，索引未覆盖时仅补查最近几章。
    func candidates(for query: String, at anchor: PureReadReadingAnchor, ranked: Bool) async -> [Int] {
        guard isRead(anchor.chapterIndex, at: anchor), !query.isEmpty else { return [] }
        let end = anchor.chapterIndex
        guard end > 0 else { return [end] }
        let indexed = await indexedChapters?(query, end - 1, ranked) ?? []
        let eligible = indexed.lazy.filter { $0 < end && isRead($0, at: anchor) }
        let recent = (0..<end).reversed().lazy.filter { isRead($0, at: anchor) }.prefix(8)
        var seen: Set<Int> = []
        let hits = ranked ? Array(eligible.prefix(16)) : Array(eligible.prefix(4)) + Array(eligible.suffix(4))
        return ([end] + hits + recent).filter { seen.insert($0).inserted }
    }

    public func mentions(of name: String, at anchor: PureReadReadingAnchor,
                         current: String?) async -> [PureReadAnchoredContext.Segment] {
        let indices = await candidates(for: name, at: anchor, ranked: false)
        var result: [PureReadAnchoredContext.Segment] = []
        for index in indices.sorted() {
            if Task.isCancelled { break }
            let text = await readText(index, at: anchor, current: current)
            if let sentence = PureReadAnchoredContext.sentence(containing: name, in: text, fromEnd: !result.isEmpty) {
                result.append(.init(chapterIndex: index, chapterTitle: title(index), text: sentence))
            }
        }
        return result
    }
}

/// 以进度锚点为中心构造"已读原文"上下文，锚点之后的内容绝不进入。
public enum PureReadAnchoredContext {
    public struct Segment: Sendable, Hashable {
        public let chapterIndex: Int
        public let chapterTitle: String
        public let text: String
    }

    /// 取锚点之前最近的 `budget` 个字，由近及远跨章节回溯；返回按阅读顺序排列的片段。
    public static func recentText(
        source: PureReadChapterSource,
        anchor: PureReadReadingAnchor,
        budget: Int,
        currentChapterText: String? = nil
    ) async -> [Segment] {
        var remaining = max(0, budget)
        var segments: [Segment] = []
        var index = anchor.chapterIndex
        var remainingChapters = 12
        while remaining > 0, index >= 0, remainingChapters > 0 {
            guard !Task.isCancelled else { break }
            guard source.isRead(index, at: anchor) else { index -= 1; continue }
            remainingChapters -= 1
            let text = await source.readText(index, at: anchor, current: currentChapterText)
            let piece = String(text.suffix(remaining))
            if !piece.isEmpty {
                segments.append(Segment(chapterIndex: index, chapterTitle: source.title(index), text: piece))
                remaining -= piece.count
            }
            index -= 1
        }
        return segments.reversed()
    }

    /// 章内已读部分（偏移之前）。偏移超出时视为整章已读。
    public static func readPrefix(_ text: String, offset: Int) -> String {
        guard offset < text.count else { return text }
        return String(text.prefix(max(0, offset)))
    }

    public static func render(_ segments: [Segment]) -> String {
        segments.map { "[C\($0.chapterIndex)]【\($0.chapterTitle)】\n\($0.text)" }.joined(separator: "\n\n")
    }

    /// 已读章节笔记的紧凑渲染，超过预算时优先保留最近的章节。
    public static func renderInsights(_ insights: [PureReadChapterInsight], budget: Int, includeEvents: Bool) -> String {
        var lines: [String] = []
        var used = 0
        for insight in insights.reversed() {
            var line = "【\(insight.chapterTitle)】\(insight.summary)"
            if includeEvents, !insight.events.isEmpty {
                line += "（事件：\(insight.events.joined(separator: "；"))）"
            }
            if includeEvents, !insight.openThreads.isEmpty {
                line += "（悬念：\(insight.openThreads.joined(separator: "；"))）"
            }
            if used + line.count > budget { break }
            lines.append(line)
            used += line.count
        }
        return lines.reversed().joined(separator: "\n")
    }

    /// 返回包含关键词的完整句子（以句末标点或换行为界，不跨段落、不带章节标记）。
    public static func sentence(containing keyword: String, in text: String, fromEnd: Bool = false, maxLength: Int = 120) -> String? {
        guard !keyword.isEmpty else { return nil }
        let found = fromEnd ? text.range(of: keyword, options: .backwards) : text.range(of: keyword)
        guard let range = found else { return nil }
        let starts: Set<Character> = ["。", "！", "？", "!", "?", "\n", "】"]
        let ends: Set<Character> = ["。", "！", "？", "!", "?", "\n"]
        var lower = range.lowerBound
        while lower > text.startIndex {
            let prev = text.index(before: lower)
            if starts.contains(text[prev]) { break }
            lower = prev
        }
        // 起点若落在引号内的问号/叹号之后，会残留右引号，跳过。
        while lower < range.lowerBound, "”」』）) \u{3000}".contains(text[lower]) {
            lower = text.index(after: lower)
        }
        var upper = range.upperBound
        while upper < text.endIndex {
            let ch = text[upper]
            upper = text.index(after: upper)
            if ch == "\n" {
                // 原文硬换行：若下一行以句末标点开头，把标点并入本句。
                let rest = text[upper...].drop { $0 == " " || $0 == "\u{3000}" }
                if let next = rest.first, ["。", "！", "？", "」", "”"].contains(next) {
                    upper = text.index(after: rest.startIndex)
                }
                break
            }
            if ends.contains(ch) { break }
        }
        // 长句以命中词为中心截取。保持连续原文，卡片可用整段文字跳转。
        let length = max(maxLength, keyword.count)
        if text.distance(from: lower, to: upper) > length {
            lower = text.index(range.lowerBound, offsetBy: -(length - keyword.count) / 2, limitedBy: lower) ?? lower
            upper = text.index(lower, offsetBy: length, limitedBy: upper) ?? upper
            lower = text.index(upper, offsetBy: -length)
        }
        return String(text[lower..<upper]).replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 在文本中找到包含关键词的句子附近片段。
    public static func snippets(of keyword: String, in text: String, radius: Int = 240, limit: Int = 2, fromEnd: Bool = false) -> [String] {
        guard !keyword.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while let r = text.range(of: keyword, range: searchStart..<text.endIndex) {
            ranges.append(r)
            searchStart = r.upperBound
        }
        let picked = fromEnd ? Array(ranges.suffix(limit)) : Array(ranges.prefix(limit))
        return picked.map { r in
            let lower = text.index(r.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
            let upper = text.index(r.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
            return String(text[lower..<upper]).replacingOccurrences(of: "\n", with: " ")
        }
    }
}
