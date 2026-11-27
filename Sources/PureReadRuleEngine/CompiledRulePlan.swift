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

/// 单个规则步骤的编译后 AST 节点。
public enum PureReadRuleStep: Sendable, Equatable {
    case cssSelector(selector: String, attribute: String?, index: Int?)
    case xpath(expression: String)
    case jsonPath(path: String)
    case regexExtract(pattern: String, groupIndex: Int)
    case regexReplace(pattern: String, replacement: String, firstOnly: Bool)
    case javascript(script: String)
}

/// 单条分支：由顺序管道步骤与可选末尾正则替换组成。
public struct PureReadRuleBranch: Sendable, Equatable {
    public var steps: [PureReadRuleStep]

    public init(steps: [PureReadRuleStep]) {
        self.steps = steps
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

/// PureRead 规则编译器：将常见书源规则语法一次性编译为 `PureReadCompiledRulePlan`。
public enum PureReadRuleCompiler {
    public static func compile(_ raw: String) -> PureReadCompiledRulePlan {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PureReadCompiledRulePlan(rawRule: raw, branches: [])
        }

        // 提取尾随 `@js:` 或 `<js>...</js>` 后处理脚本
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

        let (combinator, rawBranches) = splitCombinator(body)
        let branches = rawBranches.compactMap { compileBranch($0) }
        return PureReadCompiledRulePlan(
            rawRule: raw,
            combinator: combinator,
            branches: branches,
            postScripts: postScripts
        )
    }

    private static func splitCombinator(_ expr: String) -> (PureReadRuleCombinator, [String]) {
        if expr.contains("%%") {
            return (.interleave, expr.components(separatedBy: "%%").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }
        if expr.contains("||") {
            return (.or, expr.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }
        if expr.contains("&&") {
            return (.and, expr.components(separatedBy: "&&").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }
        return (.and, [expr])
    }

    private static func compileBranch(_ rawBranch: String) -> PureReadRuleBranch? {
        var expr = rawBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return nil }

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
        } else if expr.hasPrefix("@json:") {
            steps.append(.jsonPath(path: String(expr.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)))
        } else if expr.hasPrefix("$.") || expr.hasPrefix("$[") {
            steps.append(.jsonPath(path: expr))
        } else if expr.hasPrefix(":") {
            steps.append(.regexExtract(pattern: String(expr.dropFirst()), groupIndex: 1))
        } else if expr.hasPrefix("@css:") {
            let cssBody = String(expr.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            let (selector, attr) = splitTrailingAttribute(cssBody)
            steps.append(.cssSelector(selector: selector, attribute: attr, index: nil))
        } else if !expr.isEmpty {
            // 默认 JSoup / CSS 链式语法（用 `@` 分隔级联与末尾属性）
            steps.append(contentsOf: compileCSSChain(expr))
        }

        if let trailingReplace {
            steps.append(trailingReplace)
        }
        return steps.isEmpty ? nil : PureReadRuleBranch(steps: steps)
    }

    private static func compileCSSChain(_ expr: String) -> [PureReadRuleStep] {
        let tokens = expr.split(separator: "@", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !tokens.isEmpty else { return [] }

        let knownAttributes: Set<String> = [
            "text", "textnodes", "owntext", "html", "all",
            "href", "src", "data-src", "data-original", "title", "content", "value", "alt"
        ]
        var steps: [PureReadRuleStep] = []
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let isLast = idx == tokens.count - 1
            if isLast, knownAttributes.contains(token.lowercased()), !steps.isEmpty {
                if case .cssSelector(let sel, nil, let elemIdx) = steps.removeLast() {
                    steps.append(.cssSelector(selector: sel, attribute: token, index: elemIdx))
                } else {
                    steps.append(.cssSelector(selector: "*", attribute: token, index: nil))
                }
                break
            }
            let (cssSelector, elemIdx) = translateShortSelector(token)
            let nextIsAttr = (idx + 1 == tokens.count - 1) && knownAttributes.contains(tokens[idx + 1].lowercased())
            if nextIsAttr {
                steps.append(.cssSelector(selector: cssSelector, attribute: tokens[idx + 1], index: elemIdx))
                break
            } else {
                steps.append(.cssSelector(selector: cssSelector, attribute: nil, index: elemIdx))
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

    /// 兼容常见简写选择器：`class.foo.0` → `.foo` + idx 0、`id.bar` → `#bar`、`tag.a.1` → `a` + idx 1。
    private static func translateShortSelector(_ token: String) -> (String, Int?) {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return (token, nil) }
        let prefix = parts[0].lowercased()
        switch prefix {
        case "class":
            let name = parts[1]
            let index = parts.count >= 3 ? Int(parts[2]) : nil
            return (".\(name)", index)
        case "id":
            let name = parts[1]
            let index = parts.count >= 3 ? Int(parts[2]) : nil
            return ("#\(name)", index)
        case "tag":
            let name = parts[1]
            let index = parts.count >= 3 ? Int(parts[2]) : nil
            return (name, index)
        default:
            return (token, nil)
        }
    }
}
