import Foundation
#if SWIFT_PACKAGE
import PureReadModels
#endif

/// 同名书源归一化匹配模式。
public enum PureReadSourceNameMatchMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// 仅做空白、大小写与全半角归一化（如 `顶点小说` 与 ` 顶 点 小 说 `）。
    case exactNormalized
    /// 智能去标签同名：进一步剥离括号标注（如 `（优）`、`【精品】`、`[备]`）、尾缀序号（如 `-1`、`#2`）与装饰符号/emoji。
    case smartNormalized
}

/// 书源重复维度。
public enum PureReadSourceDuplicateKind: String, Codable, CaseIterable, Hashable, Sendable {
    /// 同站重复：规范化站点根域一致（合并 `www.`/`m.`/`wap.`、`http`/`https`、尾斜杠与 `#备注`）。
    case sameSite
    /// 同名重复：书源名称归一化一致（涵盖不同域名撞名或带质量标签变体）。
    case sameName
}

/// 参与重复书源择优排序的评估快照。
public struct PureReadSourceDuplicateEvaluation: Hashable, Sendable {
    public var sourceURL: String
    public var healthGrade: PureReadSourceEffectiveHealthGrade
    public var priorityScore: Double
    public var isInUse: Bool
    public var customOrder: Int

    public init(
        sourceURL: String,
        healthGrade: PureReadSourceEffectiveHealthGrade = .unassessed,
        priorityScore: Double = 0,
        isInUse: Bool = false,
        customOrder: Int = 0
    ) {
        self.sourceURL = sourceURL
        self.healthGrade = healthGrade
        self.priorityScore = priorityScore
        self.isInUse = isInUse
        self.customOrder = customOrder
    }

    /// 是否可视为已确认可用的保留锚点（书架在用、健康或偏慢但可用）。
    public var isConfirmedAnchor: Bool {
        isInUse || healthGrade == .healthy || healthGrade == .slow
    }
}

/// 一组重复书源（成员按推荐优先级从高到低排序）。
public struct PureReadSourceDuplicateGroup: Identifiable, Hashable, Sendable {
    public var id: String { "\(kind.rawValue):\(key)" }
    public var kind: PureReadSourceDuplicateKind
    public var key: String
    public var displayTitle: String
    public var sourceURLs: [String]

    public init(
        kind: PureReadSourceDuplicateKind,
        key: String,
        displayTitle: String,
        sourceURLs: [String]
    ) {
        self.kind = kind
        self.key = key
        self.displayTitle = displayTitle
        self.sourceURLs = sourceURLs
    }
}

/// 重复书源一键择优停用执行计划（纯计算结果，便于提前预览与二次确认）。
public struct PureReadSourceDuplicatePlan: Hashable, Sendable {
    public var kind: PureReadSourceDuplicateKind
    public var keepPerGroup: Int
    public var totalDuplicateGroupCount: Int
    public var totalDuplicateSourceCount: Int
    public var groupsAffected: Int
    public var urlsToDisable: [String]
    public var keptURLs: [String]
    public var skippedInUseCount: Int
    public var skippedUnassessedGroupCount: Int
    public var unassessedURLsToCheck: [String]

    public init(
        kind: PureReadSourceDuplicateKind,
        keepPerGroup: Int,
        totalDuplicateGroupCount: Int,
        totalDuplicateSourceCount: Int,
        groupsAffected: Int,
        urlsToDisable: [String],
        keptURLs: [String],
        skippedInUseCount: Int,
        skippedUnassessedGroupCount: Int,
        unassessedURLsToCheck: [String]
    ) {
        self.kind = kind
        self.keepPerGroup = keepPerGroup
        self.totalDuplicateGroupCount = totalDuplicateGroupCount
        self.totalDuplicateSourceCount = totalDuplicateSourceCount
        self.groupsAffected = groupsAffected
        self.urlsToDisable = urlsToDisable
        self.keptURLs = keptURLs
        self.skippedInUseCount = skippedInUseCount
        self.skippedUnassessedGroupCount = skippedUnassessedGroupCount
        self.unassessedURLsToCheck = unassessedURLsToCheck
    }
}

/// PureRead 书源去重、域名消歧与同名择优治理引擎（无 IO 纯函数，供 UI、管理器与单元测试共用）。
public enum PureReadSourceDeduplication {
    private static let twoPartPublicSuffixes: Set<String> = [
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "co.uk", "org.uk", "ac.uk",
        "com.hk", "org.hk", "edu.hk",
        "com.tw", "org.tw", "net.tw", "idv.tw",
        "co.jp", "ne.jp", "or.jp", "ac.jp",
        "com.sg", "com.au", "co.kr", "com.br", "com.my"
    ]

    private static let bracketAnnotationRegex = try? NSRegularExpression(
        pattern: #"(?:\([^()]*\)|\[[^\[\]]*\]|\{[^{}]*\}|【[^【】]*】|「[^「」]*」|『[^『』]*』|〔[^〔〕]*〕|〈[^〈〉]*〉)"#
    )

    private static let trailingVariantRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:[-_#|/·•+~]+)(?:\d+|优|精|精品|稳|快|备|备用|官|正版|书源|修|修复|测试|vip|new|pro)+$"#
    )

    // MARK: - 域名提取与站点根域归一化

    /// 从可能包含 Legado `#备注`、`,{"method":...}` 配置或模板变量的原始 URL 中提取干净的小写主机名。
    public static func extractHost(from rawURL: String) -> String {
        var cleaned = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        if let ruleOptionRange = cleaned.range(of: ",{") {
            cleaned = String(cleaned[..<ruleOptionRange.lowerBound])
        }
        if let hashIndex = cleaned.firstIndex(of: "#") {
            cleaned = String(cleaned[..<hashIndex])
        }
        if let templateRange = cleaned.range(of: "{{") {
            cleaned = String(cleaned[..<templateRange.lowerBound])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        if let parsed = URL(string: cleaned), let host = parsed.host, !host.isEmpty {
            return sanitizeHost(host)
        }

        if let schemeRange = cleaned.range(of: "://") {
            let afterScheme = cleaned[schemeRange.upperBound...]
            var authority = afterScheme
            if let slashIdx = authority.firstIndex(where: { $0 == "/" || $0 == "?" }) {
                authority = authority[..<slashIdx]
            }
            if let atIdx = authority.lastIndex(of: "@") {
                authority = authority[authority.index(after: atIdx)...]
            }
            let authStr = String(authority)
            if authStr.hasPrefix("["), let closeBracket = authStr.firstIndex(of: "]") {
                let ipv6 = String(authStr[authStr.index(after: authStr.startIndex)..<closeBracket])
                return sanitizeHost(ipv6)
            }
            if let colonIdx = authStr.firstIndex(of: ":") {
                return sanitizeHost(String(authStr[..<colonIdx]))
            }
            return sanitizeHost(authStr)
        }

        if !cleaned.hasPrefix("/"),
           !cleaned.contains(where: \.isWhitespace),
           cleaned.contains("."),
           let parsed = URL(string: "https://\(cleaned)"),
           let host = parsed.host,
           !host.isEmpty {
            return sanitizeHost(host)
        }

        return ""
    }

    /// 面向 UI 展示的干净域名（优先 `bookSourceUrl`，若其为非域名占位标识则尝试从绝对 `searchUrl` 补全）。
    public static func displayHost(for source: PureReadBookSource) -> String {
        let primary = extractHost(from: source.bookSourceUrl)
        if isDomainOrIPHost(primary) {
            return primary
        }
        if let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           searchUrl.lowercased().hasPrefix("http://") || searchUrl.lowercased().hasPrefix("https://") {
            let searchHost = extractHost(from: searchUrl)
            if isDomainOrIPHost(searchHost) {
                return searchHost
            }
        }
        if !primary.isEmpty {
            return primary
        }
        return source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 归一化站点标识：在保留独立子域（如 `user.github.io`）的前提下，合并 `www.`/`m.`/`wap.`/`mobile.`/`web.`/`pc.` 等同站变体。
    public static func normalizedSiteKey(for source: PureReadBookSource) -> String {
        let host = displayHost(for: source).lowercased()
        guard !host.isEmpty else { return "" }
        if isIPAddress(host) {
            return host
        }
        var labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else {
            return host
        }

        let suffix = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
        let minLabels = twoPartPublicSuffixes.contains(suffix) ? 3 : 2
        while labels.count > minLabels, isStrippableWebPrefix(labels[0]) {
            labels.removeFirst()
        }
        return labels.joined(separator: ".")
    }

    // MARK: - 书源名称归一化

    /// 计算用于同名归桶的规范化名称键。
    public static func normalizedNameKey(
        for rawName: String,
        mode: PureReadSourceNameMatchMode = .smartNormalized
    ) -> String {
        let exact = exactFoldedName(rawName)
        guard mode == .smartNormalized else { return exact }

        var working = rawName
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return "" }

        if let regex = bracketAnnotationRegex {
            for _ in 0..<4 {
                let nsRange = NSRange(working.startIndex..., in: working)
                let replaced = regex.stringByReplacingMatches(in: working, range: nsRange, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if replaced == working { break }
                if containsAlphanumericOrCJK(replaced) {
                    working = replaced
                } else {
                    break
                }
            }
        }

        if let regex = trailingVariantRegex {
            let nsRange = NSRange(working.startIndex..., in: working)
            let stripped = regex.stringByReplacingMatches(in: working, range: nsRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if containsAlphanumericOrCJK(stripped) {
                working = stripped
            }
        }

        let filteredScalars = working.unicodeScalars.filter { scalar in
            CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
        return cleaned.isEmpty ? exact : cleaned
    }

    // MARK: - 重复分组与择优停用规划

    /// 统计全部书源中每条书源所属同名桶的大小（用于列表消歧提示）。
    public static func duplicateNameCounts(
        for sources: [PureReadBookSource],
        mode: PureReadSourceNameMatchMode = .smartNormalized
    ) -> [String: Int] {
        var buckets: [String: [String]] = [:]
        for src in sources {
            let key = normalizedNameKey(for: src.bookSourceName, mode: mode)
            guard !key.isEmpty else { continue }
            buckets[key, default: []].append(src.bookSourceUrl)
        }
        var result: [String: Int] = [:]
        result.reserveCapacity(sources.count)
        for urls in buckets.values {
            let count = urls.count
            for url in urls {
                result[url] = count
            }
        }
        return result
    }

    /// 识别重复书源分组，并将每组内部按「书架在用 > 健康可用 > 智能评分 > 默认顺序」降序排列。
    public static func duplicateGroups(
        sources: [PureReadBookSource],
        kind: PureReadSourceDuplicateKind,
        enabledOnly: Bool = true,
        nameMode: PureReadSourceNameMatchMode = .smartNormalized,
        evaluations: [String: PureReadSourceDuplicateEvaluation] = [:]
    ) -> [PureReadSourceDuplicateGroup] {
        let candidates = enabledOnly ? sources.filter(\.enabled) : sources
        var buckets: [String: [PureReadBookSource]] = [:]
        for src in candidates {
            let key: String
            switch kind {
            case .sameSite:
                key = normalizedSiteKey(for: src)
            case .sameName:
                key = normalizedNameKey(for: src.bookSourceName, mode: nameMode)
            }
            guard !key.isEmpty else { continue }
            buckets[key, default: []].append(src)
        }

        var groups: [PureReadSourceDuplicateGroup] = []
        for (key, members) in buckets where members.count > 1 {
            let ranked = members.sorted { lhs, rhs in
                isHigherPriority(lhs, than: rhs, evaluations: evaluations)
            }
            let displayTitle: String
            switch kind {
            case .sameSite:
                displayTitle = key
            case .sameName:
                displayTitle = preferredDisplayTitle(for: ranked, fallbackKey: key)
            }
            groups.append(
                PureReadSourceDuplicateGroup(
                    kind: kind,
                    key: key,
                    displayTitle: displayTitle,
                    sourceURLs: ranked.map(\.bookSourceUrl)
                )
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.sourceURLs.count != rhs.sourceURLs.count {
                return lhs.sourceURLs.count > rhs.sourceURLs.count
            }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    /// 生成重复书源择优保留计划（每组保留前 `keepPerGroup` 条，其余待停用；支持书架在用保护与未测同名组守卫）。
    public static func planDuplicateDisable(
        sources: [PureReadBookSource],
        kind: PureReadSourceDuplicateKind,
        keepPerGroup: Int = 1,
        skipInUse: Bool = true,
        requireAssessedAnchor: Bool = false,
        nameMode: PureReadSourceNameMatchMode = .smartNormalized,
        evaluations: [String: PureReadSourceDuplicateEvaluation] = [:]
    ) -> PureReadSourceDuplicatePlan {
        let keepCount = max(1, keepPerGroup)
        let groups = duplicateGroups(
            sources: sources,
            kind: kind,
            enabledOnly: true,
            nameMode: nameMode,
            evaluations: evaluations
        )

        var urlsToDisable: [String] = []
        var keptURLs: [String] = []
        var groupsAffected = 0
        var skippedInUseCount = 0
        var skippedUnassessedGroupCount = 0
        var unassessedURLsToCheck: [String] = []
        var seenUnassessed = Set<String>()

        for group in groups {
            let evals = group.sourceURLs.map { url in
                evaluations[url] ?? PureReadSourceDuplicateEvaluation(sourceURL: url)
            }

            let hasAnchor = evals.contains(where: \.isConfirmedAnchor)
            let unassessedMembers = evals.filter { $0.healthGrade == .unassessed }

            // 安全守卫：若组内尚无已确认可用/在用源，且存在未体检源，默认跳过该组，防止盲关唯一可用站点。
            if requireAssessedAnchor && !hasAnchor && !unassessedMembers.isEmpty {
                skippedUnassessedGroupCount += 1
                keptURLs.append(contentsOf: group.sourceURLs)
                for member in unassessedMembers where seenUnassessed.insert(member.sourceURL).inserted {
                    unassessedURLsToCheck.append(member.sourceURL)
                }
                continue
            }

            let retained = Array(group.sourceURLs.prefix(keepCount))
            keptURLs.append(contentsOf: retained)

            var disabledInThisGroup = 0
            for url in group.sourceURLs.dropFirst(keepCount) {
                let eval = evaluations[url] ?? PureReadSourceDuplicateEvaluation(sourceURL: url)
                if skipInUse && eval.isInUse {
                    skippedInUseCount += 1
                    keptURLs.append(url)
                    continue
                }
                urlsToDisable.append(url)
                disabledInThisGroup += 1
            }
            if disabledInThisGroup > 0 {
                groupsAffected += 1
            }
        }

        let totalDuplicateSourceCount = groups.reduce(0) { $0 + $1.sourceURLs.count }

        return PureReadSourceDuplicatePlan(
            kind: kind,
            keepPerGroup: keepCount,
            totalDuplicateGroupCount: groups.count,
            totalDuplicateSourceCount: totalDuplicateSourceCount,
            groupsAffected: groupsAffected,
            urlsToDisable: urlsToDisable,
            keptURLs: keptURLs,
            skippedInUseCount: skippedInUseCount,
            skippedUnassessedGroupCount: skippedUnassessedGroupCount,
            unassessedURLsToCheck: unassessedURLsToCheck
        )
    }

    // MARK: - 私有辅助

    private static func sanitizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func isDomainOrIPHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        return host.contains(".") || host.contains(":")
    }

    private static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part) else { return false }
            return num >= 0 && num <= 255
        }
    }

    private static func isStrippableWebPrefix(_ label: String) -> Bool {
        switch label {
        case "www", "m", "wap", "mobile", "web", "pc":
            return true
        default:
            if label.hasPrefix("www") {
                let rest = label.dropFirst(3)
                return !rest.isEmpty && rest.allSatisfy(\.isNumber)
            }
            if label.hasPrefix("wap") {
                let rest = label.dropFirst(3)
                return !rest.isEmpty && rest.allSatisfy(\.isNumber)
            }
            if label.hasPrefix("m") {
                let rest = label.dropFirst(1)
                return !rest.isEmpty && rest.allSatisfy(\.isNumber)
            }
            return false
        }
    }

    private static func exactFoldedName(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func containsAlphanumericOrCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
        }
    }

    private static func healthRank(_ grade: PureReadSourceEffectiveHealthGrade) -> Int {
        switch grade {
        case .healthy: return 4
        case .slow: return 3
        case .unassessed: return 2
        case .flaky: return 1
        case .unhealthy: return 0
        }
    }

    private static func isHigherPriority(
        _ lhs: PureReadBookSource,
        than rhs: PureReadBookSource,
        evaluations: [String: PureReadSourceDuplicateEvaluation]
    ) -> Bool {
        let lEval = evaluations[lhs.bookSourceUrl] ?? PureReadSourceDuplicateEvaluation(
            sourceURL: lhs.bookSourceUrl,
            customOrder: lhs.customOrder
        )
        let rEval = evaluations[rhs.bookSourceUrl] ?? PureReadSourceDuplicateEvaluation(
            sourceURL: rhs.bookSourceUrl,
            customOrder: rhs.customOrder
        )

        if lEval.isInUse != rEval.isInUse {
            return lEval.isInUse
        }
        let lHealth = healthRank(lEval.healthGrade)
        let rHealth = healthRank(rEval.healthGrade)
        if lHealth != rHealth {
            return lHealth > rHealth
        }
        if abs(lEval.priorityScore - rEval.priorityScore) > 0.01 {
            return lEval.priorityScore > rEval.priorityScore
        }
        if lhs.customOrder != rhs.customOrder {
            return lhs.customOrder < rhs.customOrder
        }
        return lhs.bookSourceUrl < rhs.bookSourceUrl
    }

    private static func preferredDisplayTitle(for ranked: [PureReadBookSource], fallbackKey: String) -> String {
        let trimmedNames = ranked
            .map { $0.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // 优先选择与归一化键本身完全一致的原名（如「顶点小说」优先于「顶点小说（优）」），否则取最短的清晰原名。
        if let exact = trimmedNames.first(where: { exactFoldedName($0) == fallbackKey }) {
            return exact
        }
        if let shortest = trimmedNames.min(by: { $0.count < $1.count }) {
            return shortest
        }
        return fallbackKey
    }
}
