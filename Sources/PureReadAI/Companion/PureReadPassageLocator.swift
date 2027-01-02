import Foundation

/// 书内找位置的单条已校验候选结果（必在阅读锚点以内且经原文校验）。
public struct PureReadLocatedPassage: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let chapterIndex: Int
    public let chapterTitle: String
    /// 卡片展示用的原文摘录。
    public let excerpt: String
    /// 跳回阅读器正文定位用的单段原文（与 `PureReadCitedAnswerView.loadPassage` 一致，不含跨段拼接空格）。
    public let jumpText: String
    public let reason: String

    public init(
        chapterIndex: Int,
        chapterTitle: String,
        excerpt: String,
        jumpText: String? = nil,
        reason: String = ""
    ) {
        let resolvedJump = jumpText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalJump = (resolvedJump?.isEmpty == false) ? resolvedJump! : excerpt
        self.id = "\(chapterIndex):\(PureReadTextFingerprint.of(finalJump)):\(PureReadTextFingerprint.of(excerpt))"
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.jumpText = finalJump
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case id, chapterIndex, chapterTitle, excerpt, jumpText, reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let chapterIndex = try c.decode(Int.self, forKey: .chapterIndex)
        let chapterTitle = try c.decode(String.self, forKey: .chapterTitle)
        let excerpt = try c.decode(String.self, forKey: .excerpt)
        let jumpText = (try? c.decodeIfPresent(String.self, forKey: .jumpText)) ?? excerpt
        let reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? ""
        self.id = (try? c.decode(String.self, forKey: .id))
            ?? "\(chapterIndex):\(PureReadTextFingerprint.of(jumpText)):\(PureReadTextFingerprint.of(excerpt))"
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.jumpText = jumpText
        self.reason = reason
    }
}

/// 书内找位置：复用 `PureReadCompanionTools` 在已读范围内检索，并对候选逐条做锚点边界与原文校验。
public enum PureReadPassageLocator {
    public struct RawCandidate: Hashable, Sendable {
        public let chapterIndex: Int
        public let quote: String
        public let reason: String
        /// 可选的章内字符偏移（由 `search_text`/`read_passage` 返回），用于在章内重复短句中定位命中的那一处段落。
        public let offset: Int?

        public init(chapterIndex: Int, quote: String, reason: String = "", offset: Int? = nil) {
            self.chapterIndex = chapterIndex
            self.quote = quote
            self.reason = reason
            self.offset = offset
        }
    }

    public static let maxCandidates = 5

    public static func parseCandidates(from response: String) -> [RawCandidate] {
        guard let obj = PureReadLooseJSON.object(in: response) else { return [] }
        return PureReadLooseJSON.objects(obj["candidates"]).compactMap { item in
            guard let chapterIndex = parseInt(item["chapter_index"] ?? item["chapterIndex"]),
                  chapterIndex >= 0 else { return nil }
            let quote = PureReadLooseJSON.string(item["quote"] ?? item["excerpt"])
            guard !quote.isEmpty else { return nil }
            let reason = PureReadLooseJSON.string(item["reason"])
            let offset = parseInt(item["offset"] ?? item["start"]).flatMap { $0 >= 0 ? $0 : nil }
            return RawCandidate(chapterIndex: chapterIndex, quote: quote, reason: reason, offset: offset)
        }
    }

    /// 严格校验每条候选：
    /// 1. 章节必须在已读范围内（<= anchor.chapterIndex 且属于 readChapters）；
    /// 2. 摘录必须真实存在于锚点之前的已读原文中（同章锚点之后也会被 `readText` 截断并丢弃）；
    /// 3. 展示用 `excerpt`，跳转用命中处所在单段原文 `jumpText`（与 `PureReadCitedAnswerView.loadPassage` 一致）；
    /// 4. 同一摘录在章内重复出现时，按 `offset` 锁定最接近的命中处所在段落。
    public static func verifyCandidates(
        _ candidates: [RawCandidate],
        source: PureReadChapterSource,
        anchor: PureReadReadingAnchor,
        currentChapterText: String?,
        limit: Int = maxCandidates
    ) async -> [PureReadLocatedPassage] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        var verified: [PureReadLocatedPassage] = []
        var seen: Set<String> = []
        var textCache: [Int: String] = [:]

        for candidate in candidates {
            guard source.isRead(candidate.chapterIndex, at: anchor) else { continue }
            let readable: String
            if let cached = textCache[candidate.chapterIndex] {
                readable = cached
            } else {
                let loaded = await source.readText(candidate.chapterIndex, at: anchor, current: currentChapterText)
                textCache[candidate.chapterIndex] = loaded
                readable = loaded
            }
            guard !readable.isEmpty,
                  let range = bestQuoteRange(candidate.quote, in: readable, nearOffset: candidate.offset) else { continue }
            let excerpt = readable[range]
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { continue }

            // 取命中起点所在的单个自然段原文作为跳转定位文本，避免跨段空格拼接失配，并区分章内重复短句。
            let anchorPos = readable[range].firstIndex(where: { !$0.isNewline }) ?? range.lowerBound
            let paragraphRange = readable.paragraphRange(for: anchorPos..<anchorPos)
            let jumpText = String(readable[paragraphRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !jumpText.isEmpty else { continue }

            let dedupKey = "\(candidate.chapterIndex)\n\(jumpText)\n\(excerpt)"
            guard seen.insert(dedupKey).inserted else { continue }
            verified.append(PureReadLocatedPassage(
                chapterIndex: candidate.chapterIndex,
                chapterTitle: source.title(candidate.chapterIndex),
                excerpt: excerpt,
                jumpText: jumpText,
                reason: String(candidate.reason.prefix(60))
            ))
            if verified.count >= limit { break }
        }
        return verified
    }

    private static func bestQuoteRange(
        _ quote: String,
        in text: String,
        nearOffset offset: Int?
    ) -> Range<String.Index>? {
        guard let targetOffset = offset, targetOffset >= 0 else {
            return PureReadCitedAnswer.quoteRange(quote, in: text)
        }
        var matches: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let found = text.range(of: quote, options: .literal, range: cursor..<text.endIndex) {
            matches.append(found)
            cursor = found.upperBound > found.lowerBound ? found.upperBound : text.index(after: found.lowerBound)
        }
        if matches.isEmpty {
            cursor = text.startIndex
            while cursor < text.endIndex {
                let slice = String(text[cursor...])
                guard let localRange = PureReadCitedAnswer.quoteRange(quote, in: slice) else { break }
                let localStart = slice.distance(from: slice.startIndex, to: localRange.lowerBound)
                let localLen = slice.distance(from: localRange.lowerBound, to: localRange.upperBound)
                guard let globalStart = text.index(cursor, offsetBy: localStart, limitedBy: text.endIndex),
                      let globalEnd = text.index(globalStart, offsetBy: localLen, limitedBy: text.endIndex) else { break }
                matches.append(globalStart..<globalEnd)
                cursor = globalEnd > globalStart ? globalEnd : text.index(after: globalStart)
            }
        }
        guard !matches.isEmpty else { return nil }
        return matches.min { lhs, rhs in
            let lDist = abs(text.distance(from: text.startIndex, to: lhs.lowerBound) - targetOffset)
            let rDist = abs(text.distance(from: text.startIndex, to: rhs.lowerBound) - targetOffset)
            return lDist < rDist
        }
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if let num = raw as? NSNumber { return num.intValue }
        if let str = raw as? String { return Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

public extension PureReadCompanionEngine {
    /// 书内找位置：复用伴读工具集检索已读正文与笔记，再经锚点与原文双校验返回最多 5 条候选。
    func locatePassages(
        bookKey: String,
        query: String,
        source: PureReadChapterSource,
        anchor: PureReadReadingAnchor,
        currentChapterText: String?,
        onProgress: PureReadCompanionTools.Progress? = nil
    ) async throws -> [PureReadLocatedPassage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let insights = await store.insights(bookKey: bookKey, upToChapter: anchor.chapterIndex)
        let recentEvidence = await PureReadAnchoredContext.recentText(
            source: source, anchor: anchor, budget: 3_000, currentChapterText: currentChapterText
        )
        let tools = PureReadCompanionTools(
            source: source, anchor: anchor, currentChapterText: currentChapterText, insights: insights
        )
        let system = """
        你是书内原文定位助手。根据读者的模糊描述，在已读范围内检索最匹配的原句位置。
        规则：
        - 必须使用 search_notes、search_text、read_passage、chapter_notes、character_trail 等工具查书并核对原文，严禁编造原文或猜测未读章节。
        - 只输出一个 JSON 对象，不要输出任何其他文字：
          {"candidates":[{"chapter_index":0,"offset":120,"quote":"原文逐字摘录（10~60字）","reason":"一句简短说明"}]}
        - offset 为工具返回的字符偏移（若未知可省略）。
        - 最多返回 5 条，按相关度从高到低排序；找不到可靠原文时输出 {"candidates":[]}。
        - quote 必须是工具返回或已读原文中的连续逐字片段，不可改写、不可拼接、不可使用省略号。
        """
        let user = """
        书名：《\(source.bookTitle)》
        当前阅读锚点：第 \(anchor.chapterIndex + 1) 章（零基索引 \(anchor.chapterIndex)，本章已读 \(anchor.charOffset) 字）
        读者想找的位置描述：\(trimmed)

        【最近读过的原文】
        \(PureReadAnchoredContext.render(recentEvidence))
        """
        let stream = try await service.streamCustomMessages(
            system: system,
            user: user,
            taskKind: "书内找位置",
            temperature: 0,
            bookUrl: bookKey,
            bookTitle: source.bookTitle,
            companionTools: tools,
            initialEvidence: recentEvidence,
            onToolProgress: onProgress
        )
        var rawOutput = ""
        for try await chunk in stream {
            rawOutput += chunk
        }
        let parsed = PureReadPassageLocator.parseCandidates(from: rawOutput)
        return await PureReadPassageLocator.verifyCandidates(
            parsed,
            source: source,
            anchor: anchor,
            currentChapterText: currentChapterText,
            limit: PureReadPassageLocator.maxCandidates
        )
    }
}
