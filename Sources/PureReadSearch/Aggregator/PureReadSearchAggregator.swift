import Foundation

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

/// PureRead 自研多源搜索增量聚合器：
/// - 按归一化 `(书名, 作者)` 合并多书源重复结果；
/// - 依据书源质量分自动择优为主条目，并从备选条目补齐封面、更长简介与最新章节；
/// - 支持按关键词精准命中度（精确书名 > 精确作者 > 前缀命中 > 多源热度）稳定排序。
public struct PureReadSearchAggregator<Hit: PureReadMergeableSearchHit>: Sendable {
    private struct Bucket {
        var primary: Hit
        var origins: Set<String>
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

    /// 输出按关键词相关性 + 多源聚合数 + 质量分排序后的结果列表。
    public func rankedResults(for keyword: String) -> [Hit] {
        let normKeyword = Self.normalize(keyword)
        return buckets.enumerated().sorted { lhs, rhs in
            let lRank = Self.relevanceRank(hit: lhs.element.primary, normalizedKeyword: normKeyword)
            let rRank = Self.relevanceRank(hit: rhs.element.primary, normalizedKeyword: normKeyword)
            if lRank != rRank { return lRank < rRank }

            if lhs.element.origins.count != rhs.element.origins.count {
                return lhs.element.origins.count > rhs.element.origins.count
            }
            let lScore = qualityScores[lhs.element.primary.sourceID] ?? 0
            let rScore = qualityScores[rhs.element.primary.sourceID] ?? 0
            if lScore != rScore { return lScore > rScore }
            return lhs.offset < rhs.offset
        }.map(\.element.primary)
    }

    private static func relevanceRank(hit: Hit, normalizedKeyword: String) -> Int {
        guard !normalizedKeyword.isEmpty else { return 3 }
        let title = normalize(hit.title)
        let author = normalize(hit.author)
        if title == normalizedKeyword { return 0 }
        if author == normalizedKeyword { return 1 }
        if title.hasPrefix(normalizedKeyword) { return 2 }
        if title.contains(normalizedKeyword) || author.contains(normalizedKeyword) { return 3 }
        return 4
    }

    private static func isBlank(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private static func normalize(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars
            .filter {
                !CharacterSet.whitespacesAndNewlines.contains($0)
                    && !CharacterSet.punctuationCharacters.contains($0)
            }
            .map(String.init)
            .joined()
    }
}
