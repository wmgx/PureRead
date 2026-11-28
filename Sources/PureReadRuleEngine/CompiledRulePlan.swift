import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 规则解析引擎错误定义。
public enum PureReadRuleError: Error, LocalizedError, Equatable, Sendable {
    case emptyRule
    case malformedRule(String)
    case invalidJSON(String)
    case scriptFailed(String)
    case scriptTimeout(seconds: TimeInterval)
    case unsupportedInput(String)

    public var errorDescription: String? {
        switch self {
        case .emptyRule: return "规则为空"
        case .malformedRule(let detail): return "规则语法无效：\(detail)"
        case .invalidJSON(let detail): return "JSON 解析失败：\(detail)"
        case .scriptFailed(let detail): return "脚本执行失败：\(detail)"
        case .scriptTimeout(let seconds): return "脚本执行超时（>\(Int(seconds))s）"
        case .unsupportedInput(let detail): return "输入格式不匹配：\(detail)"
        }
    }
}

/// 规则组合操作符：`&&` 合并、`||` 首个非空兜底、`%%` 交叉交错合并。
public enum PureReadRuleCombinator: Sendable, Equatable {
    case and
    case or
    case interleave
}

/// 元素列表下标筛选规则：支持单下标（`.0`、`.-1`）、多下标（`.0:2`）、排除（`!0:1:2`）与切片（`[0:5]`、`[!0:3]`）。
public enum PureReadIndexFilter: Sendable, Equatable {
    case includeIndices([Int])
    case excludeIndices([Int])
    case slice(start: Int?, end: Int?, step: Int, exclude: Bool)

    public func apply<T>(to items: [T]) -> [T] {
        guard !items.isEmpty else { return [] }
        let count = items.count

        func resolve(_ raw: Int) -> Int? {
            let idx = raw < 0 ? count + raw : raw
            return (idx >= 0 && idx < count) ? idx : nil
        }

        switch self {
        case .includeIndices(let indices):
            return indices.compactMap { resolve($0) }.map { items[$0] }
        case .excludeIndices(let indices):
            let excluded = Set(indices.compactMap { resolve($0) })
            return items.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
        case .slice(let start, let end, let step, let exclude):
            let resolvedStep = step == 0 ? 1 : step
            let s = start.map { $0 < 0 ? max(0, count + $0) : min(count - 1, $0) } ?? 0
            let e = end.map { $0 < 0 ? max(0, count + $0) : min(count - 1, $0) } ?? (count - 1)
            var selected: [Int] = []
            if resolvedStep > 0, s <= e {
                var i = s
                while i <= e && i < count {
                    selected.append(i)
                    i += resolvedStep
                }
            } else if resolvedStep < 0, s >= e {
                var i = s
                while i >= e && i >= 0 {
                    selected.append(i)
                    i += resolvedStep
                }
            }
            if exclude {
                let excluded = Set(selected)
                return items.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
            }
            return selected.map { items[$0] }
        }
    }
}

/// 单个规则步骤的编译后 AST 节点。
public enum PureReadRuleStep: Sendable, Equatable {
    case cssSelector(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)
    case xpath(expression: String)
    case jsonPath(path: String)
    case regexExtract(pattern: String, groupIndex: Int)
    case regexReplace(pattern: String, replacement: String, firstOnly: Bool)
    case javascript(script: String)
}

/// 单条分支：由顺序管道步骤与可选末尾正则替换组成。
public struct PureReadRuleBranch: Sendable, Equatable {
    public var steps: [PureReadRuleStep]
    public var reverseOutput: Bool

    public init(steps: [PureReadRuleStep], reverseOutput: Bool = false) {
        self.steps = steps
        self.reverseOutput = reverseOutput
    }
}

/// 编译完成的可缓存规则执行计划。
public struct PureReadCompiledRulePlan: Sendable, Equatable {
    public var rawRule: String
    public var combinator: PureReadRuleCombinator
    public var branches: [PureReadRuleBranch]
    public var postScripts: [String]

    public init(
        rawRule: String,
        combinator: PureReadRuleCombinator = .and,
        branches: [PureReadRuleBranch],
        postScripts: [String] = []
    ) {
        self.rawRule = rawRule
        self.combinator = combinator
        self.branches = branches
        self.postScripts = postScripts
    }
}

/// 线程安全有界 LRU 规则编译缓存：同一书源的解析计划只编译一次，大幅降低搜书与翻页 CPU 开销。
public final class PureReadRulePlanCache: @unchecked Sendable {
    public static let shared = PureReadRulePlanCache()

    private struct Storage {
        var plans: [String: PureReadCompiledRulePlan] = [:]
        var lruOrder: [String] = []
        var hits: Int = 0
        var misses: Int = 0
    }

    private let capacity: Int
    private let storage = LockedBox(Storage())

    public init(capacity: Int = 1_024) {
        self.capacity = max(16, capacity)
    }

    public func compile(_ rawRule: String) -> PureReadCompiledRulePlan {
        let key = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached: PureReadCompiledRulePlan = storage.withLock({ box in
            guard let plan = box.plans[key] else { return nil }
            box.hits += 1
            if let idx = box.lruOrder.firstIndex(of: key), idx != box.lruOrder.count - 1 {
                box.lruOrder.remove(at: idx)
                box.lruOrder.append(key)
            }
            return plan
        }) {
            return cached
        }

        let compiled = PureReadRuleCompiler.compile(key)
        storage.withLock { box in
            box.misses += 1
            if box.plans.count >= capacity, let oldest = box.lruOrder.first {
                box.lruOrder.removeFirst()
                box.plans.removeValue(forKey: oldest)
            }
            box.plans[key] = compiled
            box.lruOrder.append(key)
        }
        return compiled
    }

    public var metrics: (hits: Int, misses: Int, count: Int) {
        storage.withLock { ($0.hits, $0.misses, $0.plans.count) }
    }

    public func clear() {
        storage.withLock {
            $0.plans.removeAll()
            $0.lruOrder.removeAll()
            $0.hits = 0
            $0.misses = 0
        }
    }
}

/// PureRead 规则编译器：将公开标准书源规则语法编译为 `PureReadCompiledRulePlan`。
public enum PureReadRuleCompiler {
    private static let knownAttributes: Set<String> = [
        "text", "textnodes", "owntext", "html", "all",
        "href", "src", "data-src", "data-original", "title", "content", "value", "alt"
    ]

    public static func compile(_ raw: String) -> PureReadCompiledRulePlan {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PureReadCompiledRulePlan(rawRule: raw, branches: [])
        }

        var body = trimmed
        var postScripts: [String] = []

        if body.lowercased().hasPrefix("@js:") {
            let script = String(body.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            return PureReadCompiledRulePlan(
                rawRule: raw,
                branches: [PureReadRuleBranch(steps: [.javascript(script: script)])]
            )
        }

        if let jsRange = body.range(of: "@js:", options: .caseInsensitive) {
            let script = String(body[jsRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(body[..<jsRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !script.isEmpty { postScripts.append(script) }
        }

        while let startRange = body.range(of: "<js>", options: .caseInsensitive),
              let endRange = body.range(of: "</js>", options: .caseInsensitive, range: startRange.upperBound..<body.endIndex) {
            let script = String(body[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !script.isEmpty { postScripts.append(script) }
            body.replaceSubrange(startRange.lowerBound..<endRange.upperBound, with: "")
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if body.isEmpty, !postScripts.isEmpty {
            return PureReadCompiledRulePlan(
                rawRule: raw,
                branches: [PureReadRuleBranch(steps: postScripts.map { .javascript(script: $0) })]
            )
        }

        // 先按顶层 `##` 剥离全局尾随正则替换，避免正则中的 `|` / `&&` 干扰组合符切分
        var globalReplace: PureReadRuleStep?
        if let hashRange = body.range(of: "##") {
            let suffix = String(body[hashRange.upperBound...])
            let beforeHash = String(body[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = suffix.components(separatedBy: "##")
            if let pattern = parts.first, !pattern.isEmpty {
                let replacement = parts.count > 1 ? parts[1] : ""
                let firstOnly = parts.count > 2 && !parts[2].isEmpty
                globalReplace = .regexReplace(pattern: pattern, replacement: replacement, firstOnly: firstOnly)
                body = beforeHash
            }
        }

        if body.isEmpty, let globalReplace {
            return PureReadCompiledRulePlan(
                rawRule: raw,
                combinator: .and,
                branches: [PureReadRuleBranch(steps: [globalReplace])],
                postScripts: postScripts
            )
        }

        let (combinator, rawBranches) = splitCombinator(body)
        var branches = rawBranches.compactMap { compileBranch($0) }
        if let globalReplace {
            branches = branches.map { b in
                var copy = b
                copy.steps.append(globalReplace)
                return copy
            }
        }
        return PureReadCompiledRulePlan(
            rawRule: raw,
            combinator: combinator,
            branches: branches,
            postScripts: postScripts
        )
    }

    private static func splitCombinator(_ expr: String) -> (PureReadRuleCombinator, [String]) {
        if let parts = splitTopLevel(expr, delimiter: "%%"), parts.count > 1 {
            return (.interleave, parts)
        }
        if let parts = splitTopLevel(expr, delimiter: "||"), parts.count > 1 {
            return (.or, parts)
        }
        if let parts = splitTopLevel(expr, delimiter: "&&"), parts.count > 1 {
            return (.and, parts)
        }
        return (.and, [expr])
    }

    private static func splitTopLevel(_ expr: String, delimiter: String) -> [String]? {
        let chars = Array(expr)
        let delim = Array(delimiter)
        guard chars.count >= delim.count else { return nil }

        var parts: [String] = []
        var current = ""
        var quote: Character? = nil
        var escaped = false
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if escaped {
                current.append(c)
                escaped = false
                i += 1
                continue
            }
            if c == "\\" {
                current.append(c)
                escaped = true
                i += 1
                continue
            }
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "\"" || c == "'" {
                quote = c
                current.append(c)
                i += 1
                continue
            }
            switch c {
            case "(": parenDepth += 1
            case ")": parenDepth = max(0, parenDepth - 1)
            case "[": bracketDepth += 1
            case "]": bracketDepth = max(0, bracketDepth - 1)
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            default: break
            }

            if parenDepth == 0 && bracketDepth == 0 && braceDepth == 0,
               i + delim.count <= chars.count,
               Array(chars[i..<(i + delim.count)]) == delim {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { parts.append(piece) }
                current = ""
                i += delim.count
                continue
            }
            current.append(c)
            i += 1
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { parts.append(last) }
        return parts.count > 1 ? parts : nil
    }

    private static func compileBranch(_ rawBranch: String) -> PureReadRuleBranch? {
        var expr = rawBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return nil }

        // 支持前导 `-` 反转输出（常用于倒序目录）与 `+` 正序前缀
        var reverseOutput = false
        if expr.hasPrefix("-"), !expr.hasPrefix("--") {
            reverseOutput = true
            expr = String(expr.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if expr.hasPrefix("+") {
            expr = String(expr.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 剥离 `##pattern##replacement(##firstOnly)` 尾随正则替换
        var trailingReplace: PureReadRuleStep?
        if let firstHash = expr.range(of: "##") {
            let suffix = String(expr[firstHash.upperBound...])
            expr = String(expr[..<firstHash.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = suffix.components(separatedBy: "##")
            if let pattern = parts.first, !pattern.isEmpty {
                let replacement = parts.count > 1 ? parts[1] : ""
                let firstOnly = parts.count > 2 && !parts[2].isEmpty
                trailingReplace = .regexReplace(pattern: pattern, replacement: replacement, firstOnly: firstOnly)
            }
        }

        var steps: [PureReadRuleStep] = []
        if expr.hasPrefix("@XPath:") || expr.hasPrefix("@xpath:") {
            steps.append(.xpath(expression: String(expr.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)))
        } else if expr.hasPrefix("//") || expr.hasPrefix("./") {
            steps.append(.xpath(expression: expr))
        } else if expr.lowercased().hasPrefix("@json:") {
            steps.append(.jsonPath(path: String(expr.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)))
        } else if expr.hasPrefix("$.") || expr.hasPrefix("$[") {
            steps.append(.jsonPath(path: expr))
        } else if expr.hasPrefix(":") {
            steps.append(.regexExtract(pattern: String(expr.dropFirst()), groupIndex: 1))
        } else if expr.lowercased().hasPrefix("@css:") {
            let cssBody = String(expr.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            let (selector, attr) = splitTrailingAttribute(cssBody)
            let (cleanSel, filter) = extractIndexFilter(from: selector)
            steps.append(.cssSelector(selector: cleanSel, attribute: attr, indexFilter: filter))
        } else if expr.hasPrefix("@@") {
            let cssBody = String(expr.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            steps.append(contentsOf: compileCSSChain(cssBody))
        } else if !expr.isEmpty {
            steps.append(contentsOf: compileCSSChain(expr))
        }

        if let trailingReplace {
            steps.append(trailingReplace)
        }
        return steps.isEmpty ? nil : PureReadRuleBranch(steps: steps, reverseOutput: reverseOutput)
    }

    private static func compileCSSChain(_ expr: String) -> [PureReadRuleStep] {
        let tokens = expr.split(separator: "@", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        // 单步裸属性规则（如 "text"、"href"、"src"、"html"）直接作用于当前节点根元素
        if tokens.count == 1, knownAttributes.contains(tokens[0].lowercased()) {
            return [.cssSelector(selector: "", attribute: tokens[0], indexFilter: nil)]
        }

        var steps: [PureReadRuleStep] = []
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let isLast = idx == tokens.count - 1
            if isLast, knownAttributes.contains(token.lowercased()), !steps.isEmpty {
                if case .cssSelector(let sel, nil, let filter) = steps.removeLast() {
                    steps.append(.cssSelector(selector: sel, attribute: token, indexFilter: filter))
                } else {
                    steps.append(.cssSelector(selector: "", attribute: token, indexFilter: nil))
                }
                break
            }
            let (cssSelector, filter) = translateShortSelector(token)
            let nextIsAttr = (idx + 1 == tokens.count - 1) && knownAttributes.contains(tokens[idx + 1].lowercased())
            if nextIsAttr {
                steps.append(.cssSelector(selector: cssSelector, attribute: tokens[idx + 1], indexFilter: filter))
                break
            } else {
                steps.append(.cssSelector(selector: cssSelector, attribute: nil, indexFilter: filter))
            }
            idx += 1
        }
        return steps
    }

    private static func splitTrailingAttribute(_ css: String) -> (String, String?) {
        guard let lastAt = css.lastIndex(of: "@") else { return (css, nil) }
        let attr = String(css[css.index(after: lastAt)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let sel = String(css[..<lastAt]).trimmingCharacters(in: .whitespacesAndNewlines)
        return sel.isEmpty ? (css, nil) : (sel, attr.isEmpty ? nil : attr)
    }

    /// 完整兼容标准书源选择器简写与下标语法：
    /// - `class.foo.0` / `class.foo bar` / `id.list` / `tag.dd!0:1:2:3` / `text.下一页` / `children`
    /// - 普通 CSS 选择器带后缀下标或排除：`a.1`、`p.0`、`#chapterlist p!0`、`div.item[0:5]`、`li[!0:2]`
    private static func translateShortSelector(_ rawToken: String) -> (String, PureReadIndexFilter?) {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return ("", nil) }

        if token.lowercased() == "children" {
            return (":scope > *", nil)
        }

        // 先剥离尾随 `[...]` 切片或 `!0:1:2` 排除后缀
        let (baseExpr, suffixFilter) = extractIndexFilter(from: token)

        // 检查 `class.` / `id.` / `tag.` / `text.` 前缀
        if let dotIdx = baseExpr.firstIndex(of: ".") {
            let prefix = baseExpr[..<dotIdx].lowercased()
            let rest = String(baseExpr[baseExpr.index(after: dotIdx)...])
            switch prefix {
            case "class":
                let (namePart, dotFilter) = splitTrailingDotIndex(rest)
                let classes = namePart.split(whereSeparator: \.isWhitespace).map { ".\($0)" }.joined()
                return (classes.isEmpty ? baseExpr : classes, suffixFilter ?? dotFilter)
            case "id":
                let (namePart, dotFilter) = splitTrailingDotIndex(rest)
                return ("#\(namePart)", suffixFilter ?? dotFilter)
            case "tag":
                let (namePart, dotFilter) = splitTrailingDotIndex(rest)
                return (namePart, suffixFilter ?? dotFilter)
            case "text":
                let (textPart, dotFilter) = splitTrailingDotIndex(rest)
                let escaped = textPart.replacingOccurrences(of: "\"", with: "\\\"")
                return (":contains(\(escaped))", suffixFilter ?? dotFilter)
            default:
                break
            }
        }

        // 普通 CSS 选择器上的尾随数字下标（如 `a.1`、`.media-body.0`、`p.-1`）
        let (cleanSel, dotFilter) = splitTrailingDotIndex(baseExpr)
        return (cleanSel, suffixFilter ?? dotFilter)
    }

    /// 剥离尾随 `!0:1:2` 或 `[0:5]` / `[!0:2]` / `[0,2]` 下标筛选器。
    private static func extractIndexFilter(from expr: String) -> (String, PureReadIndexFilter?) {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 尾随方括号下标/切片：`selector[0:5]`、`selector[!0:2]`、`selector[0,2]`、`selector[-1]`
        if trimmed.hasSuffix("]"), let openIdx = trimmed.lastIndex(of: "[") {
            let inside = String(trimmed[trimmed.index(after: openIdx)..<trimmed.index(before: trimmed.endIndex)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let filter = parseBracketFilter(inside) {
                let head = String(trimmed[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (head, filter)
            }
        }

        // 2. 尾随感叹号排除下标：`tag.dd!0:1:2:3`、`#chapterlist p!0`、`li!-1`
        if let bangIdx = trimmed.lastIndex(of: "!") {
            let tail = String(trimmed[trimmed.index(after: bangIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let pieces = tail.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if !tail.isEmpty, pieces.count == tail.split(separator: ":").count {
                let head = String(trimmed[..<bangIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (head, .excludeIndices(pieces))
            }
        }

        return (trimmed, nil)
    }

    private static func parseBracketFilter(_ raw: String) -> PureReadIndexFilter? {
        guard !raw.isEmpty else { return nil }
        var body = raw
        var exclude = false
        if body.hasPrefix("!") {
            exclude = true
            body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // 仅当内容全部由数字、负号、冒号、逗号组成时才视为下标筛选器（避免误伤 CSS 属性选择器 `[href*=foo]`）
        let allowed = CharacterSet(charactersIn: "0123456789-:, ")
        guard body.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }

        if body.contains(",") {
            let nums = body.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !nums.isEmpty else { return nil }
            return exclude ? .excludeIndices(nums) : .includeIndices(nums)
        }
        if body.contains(":") {
            let parts = body.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let start = parts.indices.contains(0) && !parts[0].isEmpty ? Int(parts[0]) : nil
            let end = parts.indices.contains(1) && !parts[1].isEmpty ? Int(parts[1]) : nil
            let step = parts.indices.contains(2) && !parts[2].isEmpty ? (Int(parts[2]) ?? 1) : 1
            return .slice(start: start, end: end, step: step, exclude: exclude)
        }
        if let single = Int(body) {
            return exclude ? .excludeIndices([single]) : .includeIndices([single])
        }
        return nil
    }

    /// 剥离尾随 `.0`、`.-1` 或 `.0:2:4` 形式数字下标（不影响合法类名如 `.col-md-4`）。
    private static func splitTrailingDotIndex(_ expr: String) -> (String, PureReadIndexFilter?) {
        guard let lastDot = expr.lastIndex(of: ".") else { return (expr, nil) }
        let suffix = String(expr[expr.index(after: lastDot)...])
        guard !suffix.isEmpty else { return (expr, nil) }
        let tokens = suffix.split(separator: ":")
        let ints = tokens.compactMap { Int($0) }
        if !ints.isEmpty && ints.count == tokens.count {
            let head = String(expr[..<lastDot])
            guard !head.isEmpty else { return (expr, nil) }
            return (head, .includeIndices(ints))
        }
        return (expr, nil)
    }
}
