import Foundation
import PureReadFoundation

/// 单条搜索结果相对查询词的关联度档位（数值越小越相关）。
public enum PureReadSearchRelevanceTier: Int, Comparable, Sendable {
    /// 书名归一化精确匹配（含繁简、全半角、大小写、去标点，或「书名+作者」精确组合）
    case exactTitle = 0
    /// 作者归一化精确匹配
    case exactAuthor = 1
    /// 书名前缀命中完整关键词
    case titlePrefix = 2
    /// 书名包含完整关键词，或多词全部命中书名
    case titleContains = 3
    /// 作者包含完整关键词，或多词全部跨（书名+作者）命中
    case authorOrCombinedExact = 4
    /// 书名强关联模糊匹配（全字符有序子序列、反包含、高 Bigram 重合或单字容错）
    case titleStrongPartial = 5
    /// 书名或作者部分关联匹配（有效中文词组 Bigram 重合、多词部分命中等）
    case titleOrAuthorPartial = 6
    /// 简介完整命中关键词（或多词全部跨书名/作者/简介命中）
    case introMatch = 7
    /// 无有效关联（如失效书源或搜不到书时返回的首页推荐/热门榜噪声）
    case unrelated = 8

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// 是否属于有效关联结果（用于过滤完全不相关的书源推荐噪声）。
    public var isRelevant: Bool {
        self != .unrelated
    }

    /// 是否满足「精准搜索」严格标准（书名或作者完整命中关键词，或多词全部命中书名/作者）。
    public var isPreciseMatch: Bool {
        self <= .authorOrCombinedExact
    }
}

/// 单条搜索结果的关联度评估快照。
public struct PureReadSearchRelevance: Hashable, Sendable {
    public let tier: PureReadSearchRelevanceTier
    /// 同档位内的细分相关分（0...10_000，越大越相关）。
    public let detailScore: Int

    public init(tier: PureReadSearchRelevanceTier, detailScore: Int = 0) {
        self.tier = tier
        self.detailScore = detailScore
    }

    public var isRelevant: Bool { tier.isRelevant }
    public var isPreciseMatch: Bool { tier.isPreciseMatch }

    /// 判断当前结果是否比另一结果关联度更高。
    public func ranksBefore(_ other: Self) -> Bool {
        if tier != other.tier {
            return tier < other.tier
        }
        return detailScore > other.detailScore
    }
}

/// 按关联度切分并完成排序的多源搜索结果分区。
public struct PureReadRankedSearchPartition<Hit: PureReadMergeableSearchHit>: Sendable {
    /// 与关键词存在有效关联、且已按相关性与多源热度排序的主结果列表。
    public let relevant: [Hit]
    /// 书源返回但与关键词无有效关联的低关联/推荐噪声结果。
    public let unrelated: [Hit]

    public init(relevant: [Hit], unrelated: [Hit]) {
        self.relevant = relevant
        self.unrelated = unrelated
    }
}

/// 可聚合搜索命中项协议（不依赖具体书源模型）。
public protocol PureReadMergeableSearchHit: Sendable {
    var title: String { get }
    var author: String { get }
    var sourceID: String { get }
    var coverURL: String? { get set }
    var intro: String? { get set }
    var latestChapter: String? { get set }
    var originCount: Int { get set }
}

/// 预编译的搜索查询对象：可跨多条结果复用归一化文本、分词与中文 Bigram 集合，避免流式检索时重复解析。
public struct PureReadSearchQuery: Sendable {
    public let rawTrimmed: String
    public let normalized: String
    let scalars: [UnicodeScalar]
    let hasCJK: Bool
    let tokens: [String]
    let significantPartialTokens: [String]
    let cjkBigrams: Set<UInt64>

    public init(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawTrimmed = trimmed
        let norm = PureReadSearchTextNormalizer.normalize(trimmed)
        self.normalized = norm
        let sc = Array(norm.unicodeScalars)
        self.scalars = sc
        self.hasCJK = sc.contains(where: PureReadCJKFolder.isCJKScalar)

        let rawTokens = PureReadSearchTextNormalizer.extractTokens(from: trimmed)
        self.tokens = rawTokens
        self.significantPartialTokens = rawTokens.filter { token in
            let tokenScalars = Array(token.unicodeScalars)
            let tokenHasCJK = tokenScalars.contains(where: PureReadCJKFolder.isCJKScalar)
            return tokenHasCJK ? tokenScalars.count >= 2 : tokenScalars.count >= 3
        }

        var bigrams = Set<UInt64>()
        if sc.count >= 2 {
            bigrams.reserveCapacity(sc.count - 1)
            for idx in 0..<(sc.count - 1) {
                let a = sc[idx]
                let b = sc[idx + 1]
                if PureReadCJKFolder.isCJKScalar(a) && PureReadCJKFolder.isCJKScalar(b) {
                    bigrams.insert((UInt64(a.value) << 32) | UInt64(b.value))
                }
            }
        }
        self.cjkBigrams = bigrams
    }
}

enum PureReadSearchTextNormalizer {
    static func extractTokens(from raw: String) -> [String] {
        let simplified = PureReadCJKFolder.foldSimplifiedLengthPreserving(raw)
        let folded = simplified.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        var tokens: [String] = []
        var seen: Set<String> = []
        var current: [UnicodeScalar] = []

        func flush() {
            guard !current.isEmpty else { return }
            let token = String(String.UnicodeScalarView(current))
            current.removeAll(keepingCapacity: true)
            if seen.insert(token).inserted {
                tokens.append(token)
            }
        }

        for scalar in folded.unicodeScalars {
            if PureReadCJKFolder.isZeroWidthScalar(scalar) {
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar) {
                flush()
            } else {
                current.append(scalar)
            }
        }
        flush()
        return tokens
    }

    static func normalize(_ raw: String) -> String {
        let simplified = PureReadCJKFolder.foldSimplifiedLengthPreserving(raw)
        let folded = simplified.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        let stripped = String(folded.unicodeScalars.filter { scalar in
            !PureReadCJKFolder.isZeroWidthScalar(scalar)
                && !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        })
        if !stripped.isEmpty {
            return stripped
        }
        return folded.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// PureRead 自研多源搜索增量聚合器：
/// - 按繁简/全半角/去标点归一化 `(书名, 作者)` 合并多书源重复结果；
/// - 依据书源质量分自动择优为主条目，并从备选条目补齐封面、更长简介与最新章节；
/// - 基于多级关联度模型（精确 > 前缀 > 包含 > 强模糊/Bigram/子序列 > 部分命中 > 简介命中 > 噪声分离）稳定排序。
public struct PureReadSearchAggregator<Hit: PureReadMergeableSearchHit>: Sendable {
    private struct Bucket: Sendable {
        var primary: Hit
        var origins: Set<String>
    }

    private struct ScoredEntry {
        let offset: Int
        let hit: Hit
        let originCount: Int
        let qualityScore: Int
        let relevance: PureReadSearchRelevance
    }

    private var buckets: [Bucket] = []
    private var keyToIndex: [String: Int] = [:]
    private var qualityScores: [String: Int]

    public init(qualityScores: [String: Int] = [:]) {
        self.qualityScores = qualityScores
    }

    public var count: Int {
        buckets.count
    }

    public static func mergeKey(title: String, author: String) -> String {
        let normalizedTitle = normalize(title)
        let normalizedAuthor = normalize(author)
        return "\(normalizedTitle)\u{001F}\(normalizedAuthor)"
    }

    public mutating func ingest(
        _ incoming: [Hit],
        updatedQualityScores: [String: Int]? = nil
    ) {
        if let updatedQualityScores {
            qualityScores.merge(updatedQualityScores) { _, newer in newer }
        }
        for var item in incoming {
            let key = Self.mergeKey(title: item.title, author: item.author)
            if let index = keyToIndex[key] {
                var existing = buckets[index]
                existing.origins.insert(item.sourceID)
                let incomingScore = qualityScores[item.sourceID] ?? 0
                let currentScore = qualityScores[existing.primary.sourceID] ?? 0
                let promoteIncoming = incomingScore > currentScore
                var primary = promoteIncoming ? item : existing.primary
                let secondary = promoteIncoming ? existing.primary : item

                if Self.isBlank(primary.coverURL), !Self.isBlank(secondary.coverURL) {
                    primary.coverURL = secondary.coverURL
                }
                if (secondary.intro?.count ?? 0) > (primary.intro?.count ?? 0) {
                    primary.intro = secondary.intro
                }
                if Self.isBlank(primary.latestChapter), !Self.isBlank(secondary.latestChapter) {
                    primary.latestChapter = secondary.latestChapter
                }
                primary.originCount = existing.origins.count
                existing.primary = primary
                buckets[index] = existing
            } else {
                item.originCount = max(1, item.originCount)
                keyToIndex[key] = buckets.count
                buckets.append(Bucket(primary: item, origins: [item.sourceID]))
            }
        }
    }

    /// 评估单条搜索结果相对关键词的关联度。
    public static func evaluateRelevance(hit: Hit, keyword: String) -> PureReadSearchRelevance {
        evaluateRelevance(hit: hit, query: PureReadSearchQuery(keyword: keyword))
    }

    /// 输出按关联度分区后的排序结果：有效关联结果在前，完全不相关的书源噪声单独分离。
    public func rankedPartition(for keyword: String) -> PureReadRankedSearchPartition<Hit> {
        rankedPartition(for: PureReadSearchQuery(keyword: keyword))
    }

    /// 使用预编译查询对象输出按关联度分区后的排序结果。
    public func rankedPartition(for query: PureReadSearchQuery) -> PureReadRankedSearchPartition<Hit> {
        var relevantEntries: [ScoredEntry] = []
        var unrelatedEntries: [ScoredEntry] = []
        relevantEntries.reserveCapacity(buckets.count)

        for (offset, bucket) in buckets.enumerated() {
            let rel = Self.evaluateRelevance(hit: bucket.primary, query: query)
            let entry = ScoredEntry(
                offset: offset,
                hit: bucket.primary,
                originCount: bucket.origins.count,
                qualityScore: qualityScores[bucket.primary.sourceID] ?? 0,
                relevance: rel
            )
            if rel.isRelevant {
                relevantEntries.append(entry)
            } else {
                unrelatedEntries.append(entry)
            }
        }

        relevantEntries.sort { lhs, rhs in
            if lhs.relevance.tier != rhs.relevance.tier {
                return lhs.relevance.tier < rhs.relevance.tier
            }
            // 模糊/部分匹配档位内，显著相似度差距优先于源数，避免弱关联热门书借多源盖过高匹配候选；
            // 精确/包含档位内，多源共识优先于标题长度细分分。
            if lhs.relevance.tier == .titleStrongPartial || lhs.relevance.tier == .titleOrAuthorPartial {
                let lBand = lhs.relevance.detailScore / 1_000
                let rBand = rhs.relevance.detailScore / 1_000
                if lBand != rBand { return lBand > rBand }
            }
            if lhs.originCount != rhs.originCount {
                return lhs.originCount > rhs.originCount
            }
            if lhs.relevance.detailScore != rhs.relevance.detailScore {
                return lhs.relevance.detailScore > rhs.relevance.detailScore
            }
            if lhs.qualityScore != rhs.qualityScore {
                return lhs.qualityScore > rhs.qualityScore
            }
            return lhs.offset < rhs.offset
        }

        unrelatedEntries.sort { lhs, rhs in
            if lhs.originCount != rhs.originCount {
                return lhs.originCount > rhs.originCount
            }
            if lhs.qualityScore != rhs.qualityScore {
                return lhs.qualityScore > rhs.qualityScore
            }
            return lhs.offset < rhs.offset
        }

        return PureReadRankedSearchPartition(
            relevant: relevantEntries.map(\.hit),
            unrelated: unrelatedEntries.map(\.hit)
        )
    }

    /// 输出按关键词相关性 + 多源聚合数 + 质量分排序后的结果列表（默认自动过滤完全不相关噪声）。
    public func rankedResults(
        for keyword: String,
        includeUnrelated: Bool = false
    ) -> [Hit] {
        let partition = rankedPartition(for: keyword)
        if includeUnrelated {
            return partition.relevant + partition.unrelated
        }
        return partition.relevant
    }

    // MARK: - 关联度评估核心

    /// 使用预编译查询对象评估单条搜索结果相对关键词的关联度。
    public static func evaluateRelevance(hit: Hit, query: PureReadSearchQuery) -> PureReadSearchRelevance {
        let q = query.normalized
        guard !q.isEmpty else {
            return PureReadSearchRelevance(tier: .titleContains, detailScore: 0)
        }

        let title = normalize(hit.title)
        let author = normalize(hit.author)
        let qLen = query.scalars.count
        let tScalars = Array(title.unicodeScalars)
        let tLen = tScalars.count
        let aLen = author.unicodeScalars.count

        // 0. 书名精确匹配
        if !title.isEmpty && title == q {
            let exactRaw = hit.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(query.rawTrimmed) == .orderedSame
            return PureReadSearchRelevance(tier: .exactTitle, detailScore: exactRaw ? 10_000 : 9_900)
        }

        // 0b. 多词查询精确命中「书名 + 作者」组合（例如「庆余年 猫腻」）
        if query.tokens.count >= 2 && !title.isEmpty && !author.isEmpty {
            if isExactTitleAuthorTokenCombination(tokens: query.tokens, title: title, author: author) {
                return PureReadSearchRelevance(tier: .exactTitle, detailScore: 9_500)
            }
        }

        // 1. 作者精确匹配
        if !author.isEmpty && author == q {
            return PureReadSearchRelevance(tier: .exactAuthor, detailScore: 10_000)
        }

        // 2. 书名前缀命中
        if !title.isEmpty && title.hasPrefix(q) {
            let closeness = Int((Double(qLen) / Double(max(1, tLen))) * 10_000.0)
            return PureReadSearchRelevance(tier: .titlePrefix, detailScore: min(10_000, closeness))
        }

        // 3. 书名完整包含关键词
        if !title.isEmpty && title.contains(q) {
            let closeness = Int((Double(qLen) / Double(max(1, tLen))) * 5_000.0)
            return PureReadSearchRelevance(tier: .titleContains, detailScore: 5_000 + min(5_000, closeness))
        }

        // 3b. 多词查询：所有词均命中书名（例如「大唐 逆孙」命中「大唐之贞观逆孙」）
        if query.tokens.count >= 2 && !title.isEmpty && query.tokens.allSatisfy({ title.contains($0) }) {
            let matchedLen = query.tokens.reduce(0) { $0 + $1.unicodeScalars.count }
            let closeness = Int((Double(min(matchedLen, tLen)) / Double(max(1, tLen))) * 4_900.0)
            return PureReadSearchRelevance(tier: .titleContains, detailScore: min(4_900, closeness))
        }

        // 4. 作者前缀 / 包含完整关键词
        if !author.isEmpty && author.contains(q) {
            let isPrefix = author.hasPrefix(q)
            let closeness = Int((Double(qLen) / Double(max(1, aLen))) * 3_000.0)
            return PureReadSearchRelevance(
                tier: .authorOrCombinedExact,
                detailScore: (isPrefix ? 7_000 : 4_000) + min(3_000, closeness)
            )
        }

        // 4b. 多词查询：所有词跨（书名 + 作者）完整命中（例如「诡秘之主 乌贼」）
        if query.tokens.count >= 2 && (!title.isEmpty || !author.isEmpty) {
            let allInTitleOrAuthor = query.tokens.allSatisfy { token in
                title.contains(token) || author.contains(token)
            }
            if allInTitleOrAuthor {
                let titleHits = query.tokens.filter { title.contains($0) }.count
                let bonus = Int((Double(titleHits) / Double(query.tokens.count)) * 3_000.0)
                return PureReadSearchRelevance(tier: .authorOrCombinedExact, detailScore: 6_000 + bonus)
            }
        }

        // 5 & 6. 模糊 / 部分关联匹配（针对多字中文查询与英文多词/容错）
        if let partial = evaluatePartialTitleOrAuthor(
            title: title,
            titleScalars: tScalars,
            rawTitle: hit.title,
            author: author,
            query: query
        ) {
            return partial
        }

        // 7. 简介完整命中（仅对长度 >= 2 的查询启用，防止单字简介大面积误命中）
        if qLen >= 2, let rawIntro = hit.intro, !Self.isBlank(rawIntro) {
            let intro = normalize(rawIntro)
            if !intro.isEmpty {
                if intro.contains(q) {
                    return PureReadSearchRelevance(tier: .introMatch, detailScore: 7_000)
                }
                if query.tokens.count >= 2 {
                    let allCovered = query.tokens.allSatisfy { token in
                        title.contains(token) || author.contains(token) || intro.contains(token)
                    }
                    if allCovered {
                        return PureReadSearchRelevance(tier: .introMatch, detailScore: 4_500)
                    }
                }
            }
        }

        // 8. 无有效关联
        return PureReadSearchRelevance(tier: .unrelated, detailScore: 0)
    }

    private static func isExactTitleAuthorTokenCombination(
        tokens: [String],
        title: String,
        author: String
    ) -> Bool {
        // 常见两段式：「书名 作者」或「作者 书名」
        if tokens.count == 2 {
            return (tokens[0] == title && tokens[1] == author)
                || (tokens[1] == title && tokens[0] == author)
        }
        // 多段式：最后一个或第一个 token 精确等于作者，其余拼接等于书名
        if tokens.last == author && tokens.dropLast().joined() == title {
            return true
        }
        if tokens.first == author && tokens.dropFirst().joined() == title {
            return true
        }
        return false
    }

    private static func evaluatePartialTitleOrAuthor(
        title: String,
        titleScalars: [UnicodeScalar],
        rawTitle: String,
        author: String,
        query: PureReadSearchQuery
    ) -> PureReadSearchRelevance? {
        let q = query.normalized
        let qLen = query.scalars.count
        let tLen = titleScalars.count

        if query.hasCJK {
            // 1~2 字中文查询不做拆单字模糊匹配，避免「大」「人」等高频单字把无关书拉入列表
            guard qLen >= 3 else { return nil }

            if !title.isEmpty {
                let lcs = lcsLength(query.scalars, titleScalars)
                let lcsRatio = Double(lcs) / Double(qLen)
                let bigramHits = countMatchedBigrams(in: titleScalars, queryBigrams: query.cjkBigrams)
                let bigramCount = max(1, query.cjkBigrams.count)
                let bigramRatio = Double(bigramHits) / Double(bigramCount)
                let lengthCloseness = Double(min(qLen, tLen)) / Double(max(1, max(qLen, tLen)))

                // 5a. 书名包含查询词全部字符且保持顺序（如「大唐之贞观逆孙」「大唐：开局贞观逆孙」）
                if lcs == qLen {
                    let score = 8_500 + Int((bigramRatio * 0.65 + lengthCloseness * 0.35) * 1_500.0)
                    return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: min(10_000, score))
                }

                // 5b. 查询词反包含较长书名（如搜「大唐贞观逆孙小说」命中「大唐贞观逆孙」，或搜「大唐贞观逆孙」命中「贞观逆孙」）
                if tLen >= 2 && q.contains(title) {
                    let coverage = Double(tLen) / Double(qLen)
                    if coverage >= 0.45 || tLen >= 4 {
                        let score = 7_500 + Int(coverage * 2_000.0)
                        return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: min(9_500, score))
                    }
                }

                // 5c. 单字错别字/漏字/邻位颠倒容错（如「诡密之主」->「诡秘之主」、「庆于年」->「庆余年」）
                if abs(tLen - qLen) <= 1 && isEditOrSwapDistanceAtMostOne(query.scalars, titleScalars) {
                    return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: 7_200)
                }

                // 5d. 多组中文二字词（Bigram）重合且有序覆盖率 >= 50%（如「大唐逆孙」「大唐贞观第一纨绔」）
                if bigramHits >= 2 && lcsRatio >= 0.50 {
                    let score = 5_500 + Int((bigramRatio * 0.50 + lcsRatio * 0.35 + lengthCloseness * 0.15) * 3_500.0)
                    return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: min(9_000, score))
                }

                // 5e. 3~4 字短书名：至少命中 1 组中文 Bigram 且有序覆盖率 >= 65%（如搜「庆余年」命中「庆余传」）
                if bigramHits >= 1 && lcsRatio >= 0.65 {
                    let score = 5_000 + Int((bigramRatio * 0.40 + lcsRatio * 0.45 + lengthCloseness * 0.15) * 3_000.0)
                    return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: min(8_000, score))
                }

                // 6a. 书名命中有效中文 Bigram（超长查询要求 >= 2 组 Bigram 或有序覆盖率 >= 30%，防止「重生/我的」等孤立泛词误命中）
                if bigramHits >= 2 || (bigramHits >= 1 && lcsRatio >= 0.30) {
                    let score = Int((bigramRatio * 0.50 + lcsRatio * 0.35 + lengthCloseness * 0.15) * 9_000.0)
                    return PureReadSearchRelevance(tier: .titleOrAuthorPartial, detailScore: max(1_000, min(9_000, score)))
                }
            }

            // 6b. 多词查询：部分有效词命中书名或作者
            if query.tokens.count >= 2 && !query.significantPartialTokens.isEmpty {
                let matchedTokens = query.significantPartialTokens.filter { token in
                    title.contains(token) || author.contains(token)
                }
                if !matchedTokens.isEmpty {
                    let ratio = Double(matchedTokens.count) / Double(query.significantPartialTokens.count)
                    return PureReadSearchRelevance(
                        tier: .titleOrAuthorPartial,
                        detailScore: Int(ratio * 8_000.0)
                    )
                }
            }

            // 6c. 作者名高相似度容错（如作者笔名少字/错字）
            if !author.isEmpty {
                let aScalars = Array(author.unicodeScalars)
                let aBigrams = countMatchedBigrams(in: aScalars, queryBigrams: query.cjkBigrams)
                let aLcsRatio = Double(lcsLength(query.scalars, aScalars)) / Double(qLen)
                if aBigrams >= 2 || (aBigrams >= 1 && aLcsRatio >= 0.65)
                    || (abs(aScalars.count - qLen) <= 1 && isEditOrSwapDistanceAtMostOne(query.scalars, aScalars)) {
                    let score = Int(aLcsRatio * 7_500.0)
                    return PureReadSearchRelevance(tier: .titleOrAuthorPartial, detailScore: max(1_500, score))
                }
            }

            return nil
        }

        // 非中文（纯英文/数字）查询：基于词边界、反包含与单字符容错，避免 2 字母英文组合误匹配
        if !title.isEmpty && tLen >= 4 && q.contains(title) {
            let coverage = Double(tLen) / Double(qLen)
            if coverage >= 0.50 {
                return PureReadSearchRelevance(
                    tier: .titleStrongPartial,
                    detailScore: 7_000 + Int(coverage * 2_000.0)
                )
            }
        }

        let titleTokens = extractTokens(from: rawTitle)
        if query.tokens.count == 1 && qLen >= 4 {
            if titleTokens.contains(where: { token in
                let tokenScalars = Array(token.unicodeScalars)
                return abs(tokenScalars.count - qLen) <= 1
                    && isEditOrSwapDistanceAtMostOne(query.scalars, tokenScalars)
            }) {
                return PureReadSearchRelevance(tier: .titleStrongPartial, detailScore: 7_000)
            }
        }

        if query.tokens.count >= 2 && !query.significantPartialTokens.isEmpty {
            let matchedInTitle = query.significantPartialTokens.filter { qToken in
                titleTokens.contains(where: { $0 == qToken || $0.hasPrefix(qToken) }) || title.contains(qToken)
            }
            if !matchedInTitle.isEmpty {
                let ratio = Double(matchedInTitle.count) / Double(query.significantPartialTokens.count)
                let tier: PureReadSearchRelevanceTier = ratio >= 0.75 ? .titleStrongPartial : .titleOrAuthorPartial
                return PureReadSearchRelevance(tier: tier, detailScore: Int(ratio * 8_500.0))
            }
            let matchedInAuthor = query.significantPartialTokens.filter { author.contains($0) }
            if !matchedInAuthor.isEmpty {
                let ratio = Double(matchedInAuthor.count) / Double(query.significantPartialTokens.count)
                return PureReadSearchRelevance(tier: .titleOrAuthorPartial, detailScore: Int(ratio * 6_500.0))
            }
        }

        return nil
    }

    private static func countMatchedBigrams(
        in scalars: [UnicodeScalar],
        queryBigrams: Set<UInt64>
    ) -> Int {
        guard scalars.count >= 2, !queryBigrams.isEmpty else { return 0 }
        var matched: Set<UInt64>?
        for idx in 0..<(scalars.count - 1) {
            let a = scalars[idx]
            let b = scalars[idx + 1]
            guard PureReadCJKFolder.isCJKScalar(a) && PureReadCJKFolder.isCJKScalar(b) else { continue }
            let key = (UInt64(a.value) << 32) | UInt64(b.value)
            if queryBigrams.contains(key) {
                if matched == nil {
                    matched = [key]
                } else {
                    matched?.insert(key)
                }
            }
        }
        return matched?.count ?? 0
    }

    /// 空间 O(min(n, 48)) 的最长公共子序列长度（上限截断确保单条评估在微秒级完成）。
    private static func lcsLength(_ lhs: [UnicodeScalar], _ rhs: [UnicodeScalar]) -> Int {
        let aCount = min(lhs.count, 32)
        let bCount = min(rhs.count, 48)
        guard aCount > 0, bCount > 0 else { return 0 }

        var prev = [Int](repeating: 0, count: bCount + 1)
        var curr = [Int](repeating: 0, count: bCount + 1)
        for i in 0..<aCount {
            let aChar = lhs[i]
            curr[0] = 0
            for j in 0..<bCount {
                if aChar == rhs[j] {
                    curr[j + 1] = prev[j] + 1
                } else {
                    curr[j + 1] = max(prev[j + 1], curr[j])
                }
            }
            swap(&prev, &curr)
        }
        return prev[bCount]
    }

    /// O(n) 零分配判断两个标量序列的编辑距离（含单次邻位颠倒）是否 <= 1。
    private static func isEditOrSwapDistanceAtMostOne(
        _ a: [UnicodeScalar],
        _ b: [UnicodeScalar]
    ) -> Bool {
        let diff = a.count - b.count
        if abs(diff) > 1 { return false }

        if diff == 0 {
            var firstMismatch: Int?
            var secondMismatch: Int?
            for idx in 0..<a.count where a[idx] != b[idx] {
                if firstMismatch == nil {
                    firstMismatch = idx
                } else if secondMismatch == nil {
                    secondMismatch = idx
                } else {
                    return false
                }
            }
            guard let i = firstMismatch else { return true }
            guard let j = secondMismatch else { return true }
            return j == i + 1 && a[i] == b[j] && a[j] == b[i]
        }

        let shorter = a.count < b.count ? a : b
        let longer = a.count < b.count ? b : a
        var si = 0
        var li = 0
        var skipped = false
        while si < shorter.count && li < longer.count {
            if shorter[si] == longer[li] {
                si += 1
                li += 1
            } else if !skipped {
                skipped = true
                li += 1
            } else {
                return false
            }
        }
        return true
    }

    private static func isBlank(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private static func extractTokens(from raw: String) -> [String] {
        PureReadSearchTextNormalizer.extractTokens(from: raw)
    }

    private static func normalize(_ raw: String) -> String {
        PureReadSearchTextNormalizer.normalize(raw)
    }
}
