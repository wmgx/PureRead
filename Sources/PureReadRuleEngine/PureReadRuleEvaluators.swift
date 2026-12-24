import Foundation
import Kanna
import SwiftSoup
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
#endif

/// PureRead 统一规则求值引擎（基于编译计划缓存 + SwiftSoup + Kanna + 原生 JSONPath + 池化 JS VM）。
public final class PureReadRuleEngine: Sendable {
    private let planCache: PureReadRulePlanCache
    private let jsEvaluator: PureReadJSEvaluator

    public init(
        planCache: PureReadRulePlanCache = .shared,
        jsEvaluator: PureReadJSEvaluator = PureReadJSEvaluator()
    ) {
        self.planCache = planCache
        self.jsEvaluator = jsEvaluator
    }

    /// 求值并返回字符串结果列表（常用于提取书单、目录项或单一文本字段）。
    public func evaluateList(
        rule rawRule: String,
        input: String,
        context: PureReadJSContext = .init()
    ) async throws -> [String] {
        // 先处理 `@get:{key}` 变量替换与简单 `{{...}}` 内联模板
        let resolvedRule = expandInlineVariables(in: rawRule, context: context)
        let plan = planCache.compile(resolvedRule)
        guard !plan.branches.isEmpty else { return [] }

        var branchOutputs: [[String]] = []
        for branch in plan.branches {
            let items = try await evaluateBranch(branch, input: input, context: context)
            if plan.combinator == .or, !items.isEmpty {
                branchOutputs = [items]
                break
            }
            branchOutputs.append(items)
        }

        var combined: [String]
        switch plan.combinator {
        case .and, .or:
            combined = branchOutputs.flatMap { $0 }
        case .interleave:
            combined = Self.interleave(branchOutputs)
        }

        if !plan.postScripts.isEmpty {
            var current: PureJSONValue = combined.count == 1
                ? .string(combined[0])
                : .array(combined.map { .string($0) })
            var mutableContext = context
            for script in plan.postScripts {
                let output = try await jsEvaluator.evaluate(script: script, input: current, context: mutableContext)
                current = output.value
                mutableContext.variables = output.variables
            }
            switch current {
            case .array(let items):
                combined = items.map(\.stringValue).filter { !$0.isEmpty }
            case .null:
                combined = []
            default:
                let str = current.stringValue
                combined = str.isEmpty ? [] : [str]
            }
        }

        return combined
    }

    /// 求值并合并为单个字符串（自动以换行拼接多段结果）。
    public func evaluateString(
        rule rawRule: String,
        input: String,
        context: PureReadJSContext = .init(),
        separator: String = "\n"
    ) async throws -> String {
        let items = try await evaluateList(rule: rawRule, input: input, context: context)
        return items.joined(separator: separator).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func expandInlineVariables(in rule: String, context: PureReadJSContext) -> String {
        guard rule.contains("@get:{") || rule.contains("@GET:{") else { return rule }
        guard let regex = try? NSRegularExpression(pattern: #"(?i)@get:\{([^}]+)\}"#) else { return rule }
        var out = rule
        let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
        for m in matches {
            guard let fullRange = Range(m.range, in: out),
                  let keyRange = Range(m.range(at: 1), in: out) else { continue }
            let key = String(out[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String
            switch key {
            case "bookName": value = context.book?.name ?? context.variables[key] ?? ""
            case "title": value = context.chapter?.title ?? context.variables[key] ?? ""
            default: value = context.variables[key] ?? ""
            }
            out.replaceSubrange(fullRange, with: value)
        }
        return out
    }

    private func evaluateBranch(
        _ branch: PureReadRuleBranch,
        input: String,
        context: PureReadJSContext
    ) async throws -> [String] {
        var current: [String] = [input]
        var mutableContext = context
        var stepIdx = 0

        while stepIdx < branch.steps.count {
            // 连续的 CSS 选择器链直接在内存中按 DOM Element 流转并按节点身份去重，
            // 彻底消除嵌套容器（如 `id.all-chapter@div@a`）导致的重复章节与反复序列化开销。
            if case .cssSelector = branch.steps[stepIdx] {
                var cssRun: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)] = []
                while stepIdx < branch.steps.count,
                      case .cssSelector(let sel, let attr, let filter) = branch.steps[stepIdx] {
                    cssRun.append((sel, attr, filter))
                    stepIdx += 1
                }
                var next: [String] = []
                for fragment in current {
                    if let jsonValues = Self.evalBareJSONFieldIfApplicable(fragment: fragment, chain: cssRun) {
                        next.append(contentsOf: jsonValues)
                        continue
                    }
                    let matched = try Self.evalCSSChain(html: fragment, chain: cssRun)
                    next.append(contentsOf: matched)
                }
                current = next
                if current.isEmpty { break }
                continue
            }

            let step = branch.steps[stepIdx]
            stepIdx += 1

            switch step {
            case .cssSelector:
                break

            case .xpath(let expression):
                var next: [String] = []
                for fragment in current {
                    next.append(contentsOf: Self.evalXPath(html: fragment, expression: expression))
                }
                current = next

            case .jsonPath(let path):
                var next: [String] = []
                for fragment in current {
                    next.append(contentsOf: try Self.evalJSONPath(jsonText: fragment, path: path))
                }
                current = next

            case .regexExtract(let pattern, let groupIndex):
                let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
                var next: [String] = []
                for fragment in current {
                    let nsRange = NSRange(fragment.startIndex..., in: fragment)
                    for match in regex.matches(in: fragment, range: nsRange) {
                        let targetIdx = groupIndex < match.numberOfRanges ? groupIndex : 0
                        if let range = Range(match.range(at: targetIdx), in: fragment) {
                            next.append(String(fragment[range]))
                        }
                    }
                }
                current = next

            case .regexReplace(let pattern, let replacement, let firstOnly):
                if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                    current = current.map { fragment in
                        let nsRange = NSRange(fragment.startIndex..., in: fragment)
                        if firstOnly {
                            guard let match = regex.firstMatch(in: fragment, range: nsRange) else { return "" }
                            return regex.replacementString(for: match, in: fragment, offset: 0, template: replacement)
                        }
                        return regex.stringByReplacingMatches(in: fragment, range: nsRange, withTemplate: replacement)
                    }
                } else {
                    current = current.map { $0.replacingOccurrences(of: pattern, with: replacement) }
                }

            case .javascript(let script):
                let jsInput: PureJSONValue = current.count == 1
                    ? .string(current[0])
                    : .array(current.map { .string($0) })
                let out = try await jsEvaluator.evaluate(script: script, input: jsInput, context: mutableContext)
                mutableContext.variables = out.variables
                switch out.value {
                case .array(let arr):
                    current = arr.map(\.stringValue)
                case .null:
                    current = []
                default:
                    current = [out.value.stringValue]
                }
            }
            if current.isEmpty { break }
        }
        return branch.reverseOutput ? Array(current.reversed()) : current
    }

    private static func parseHTMLFragmentPreservingTableTags(_ html: String) throws -> [Element] {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lower = trimmed.lowercased()

        // 独立 `<tr>`/`<td>`/`<option>` 片段直接送入 body 会被 HTML5 解析器丢弃，需先包上合法父容器
        if lower.hasPrefix("<tr") {
            let doc = try SwiftSoup.parseBodyFragment("<table><tbody>\(trimmed)</tbody></table>")
            return try doc.select("tbody > tr").array()
        }
        if lower.hasPrefix("<td") || lower.hasPrefix("<th") {
            let doc = try SwiftSoup.parseBodyFragment("<table><tbody><tr>\(trimmed)</tr></tbody></table>")
            return try doc.select("tr > td, tr > th").array()
        }
        if lower.hasPrefix("<option") || lower.hasPrefix("<optgroup") {
            let doc = try SwiftSoup.parseBodyFragment("<select>\(trimmed)</select>")
            return try doc.select("select > *").array()
        }

        let doc = lower.hasPrefix("<!doctype") || lower.hasPrefix("<html")
            ? try SwiftSoup.parse(trimmed)
            : try SwiftSoup.parseBodyFragment(trimmed)
        if let body = doc.body() {
            let kids = body.children().array()
            return kids.isEmpty ? [body] : kids
        }
        return [doc]
    }

    /// 兼容 Legado JSON 书源裸字段名（如 `name`、`bookUrl`、`title`）：
    /// 当输入本身为 JSON 对象且规则为单步裸键名时，直接按 JSON 字段/路径取值，避免误走 HTML CSS 选择器。
    private static func evalBareJSONFieldIfApplicable(
        fragment: String,
        chain: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)]
    ) -> [String]? {
        guard chain.count == 1, chain[0].indexFilter == nil else { return nil }
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return nil }
        guard case .object(let dict) = try? PureJSONValue.decode(string: trimmed) else { return nil }

        let candidateKey: String
        if chain[0].selector.isEmpty, let attr = chain[0].attribute, !attr.isEmpty {
            candidateKey = attr
        } else if chain[0].attribute == nil, !chain[0].selector.isEmpty {
            candidateKey = chain[0].selector
        } else {
            return nil
        }

        if let direct = dict[candidateKey] {
            let val = direct.stringValue
            return val.isEmpty ? [] : [val]
        }

        let forbiddenChars = CharacterSet(charactersIn: " \t\n\r>+~[#:,()=*\"'")
        guard candidateKey.rangeOfCharacter(from: forbiddenChars) == nil else { return nil }
        if candidateKey.contains(".") {
            return (try? evalJSONPath(jsonText: trimmed, path: "$." + candidateKey)) ?? []
        }
        return []
    }

    private static func evalCSSChain(
        html: String,
        chain: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)]
    ) throws -> [String] {
        var nodes = try parseHTMLFragmentPreservingTableTags(html)
        guard !nodes.isEmpty else { return [] }

        // 合并连续无下标过滤的普通 CSS 步骤为单次后代选择器（如 `#all-chapter` + `div` + `a` -> `#all-chapter div a`），大幅提速目录解析
        var compacted: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)] = []
        for step in chain {
            if let last = compacted.last,
               last.indexFilter == nil,
               !last.selector.isEmpty,
               !step.selector.isEmpty,
               last.selector != ":scope > *",
               step.selector != ":scope > *",
               !last.selector.contains(","),
               !step.selector.contains(",") {
                compacted[compacted.count - 1] = (
                    selector: "\(last.selector) \(step.selector)",
                    attribute: step.attribute,
                    indexFilter: step.indexFilter
                )
            } else {
                compacted.append(step)
            }
        }

        var finalAttribute: String? = nil
        for (idx, step) in compacted.enumerated() {
            let isLast = idx == compacted.count - 1
            if isLast { finalAttribute = step.attribute }

            var nextNodes: [Element] = []
            var seen = Set<ObjectIdentifier>()

            if step.selector.isEmpty {
                let filtered = step.indexFilter?.apply(to: nodes) ?? nodes
                nextNodes = filtered
            } else if step.selector == ":scope > *" {
                for parent in nodes {
                    let kids = parent.children().array()
                    let chosen = step.indexFilter?.apply(to: kids) ?? kids
                    for el in chosen where seen.insert(ObjectIdentifier(el)).inserted {
                        nextNodes.append(el)
                    }
                }
            } else {
                for parent in nodes {
                    let matched: [Element]
                    do {
                        matched = try parent.select(step.selector).array()
                    } catch {
                        matched = []
                    }
                    let chosen = step.indexFilter?.apply(to: matched) ?? matched
                    for el in chosen where seen.insert(ObjectIdentifier(el)).inserted {
                        nextNodes.append(el)
                    }
                }
            }

            nodes = nextNodes
            if nodes.isEmpty { return [] }
        }

        return try nodes.compactMap { element in
            guard let attribute = finalAttribute else {
                return try element.outerHtml()
            }
            switch attribute.lowercased() {
            case "text":
                return try element.text()
            case "owntext":
                return element.ownText()
            case "textnodes":
                return element.textNodes()
                    .map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            case "html":
                return try element.html()
            case "all":
                return try element.outerHtml()
            default:
                let val = try element.attr(attribute)
                return val.isEmpty ? nil : val
            }
        }
    }

    private static func evalXPath(html: String, expression: String) -> [String] {
        guard let doc = try? Kanna.HTML(html: html, encoding: .utf8) else { return [] }
        return doc.xpath(expression).compactMap { node in
            if let text = node.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            return node.toHTML
        }
    }

    /// 轻量原生 JSONPath 求值器（支持 `$.a.b`、`$.list[*].name`、`$.list[0].url`、`$..title`）。
    public static func evalJSONPath(jsonText: String, path: String) throws -> [String] {
        let root = try PureJSONValue.decode(string: jsonText)
        let tokens = tokenizeJSONPath(path)
        var current: [PureJSONValue] = [root]

        for token in tokens {
            var next: [PureJSONValue] = []
            switch token {
            case .field(let name):
                for node in current {
                    if case .object(let dict) = node, let child = dict[name] {
                        next.append(child)
                    }
                }
            case .wildcard:
                for node in current {
                    switch node {
                    case .array(let arr): next.append(contentsOf: arr)
                    case .object(let dict): next.append(contentsOf: dict.values)
                    default: break
                    }
                }
            case .index(let idx):
                for node in current {
                    if case .array(let arr) = node {
                        let resolved = idx < 0 ? arr.count + idx : idx
                        if resolved >= 0, resolved < arr.count {
                            next.append(arr[resolved])
                        }
                    }
                }
            case .recursiveField(let name):
                for node in current {
                    collectRecursiveField(node, name: name, into: &next)
                }
            }
            current = next
            if current.isEmpty { break }
        }

        return current.map(\.stringValue).filter { !$0.isEmpty }
    }

    private enum JSONPathToken {
        case field(String)
        case wildcard
        case index(Int)
        case recursiveField(String)
    }

    private static func tokenizeJSONPath(_ raw: String) -> [JSONPathToken] {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("$") { path.removeFirst() }

        var tokens: [JSONPathToken] = []
        var i = path.startIndex
        while i < path.endIndex {
            let ch = path[i]
            if ch == "." {
                let nextIdx = path.index(after: i)
                if nextIdx < path.endIndex, path[nextIdx] == "." {
                    i = path.index(after: nextIdx)
                    let name = readIdentifier(in: path, from: &i)
                    if !name.isEmpty { tokens.append(.recursiveField(name)) }
                } else {
                    i = nextIdx
                    if i < path.endIndex, path[i] == "*" {
                        tokens.append(.wildcard)
                        i = path.index(after: i)
                    } else {
                        let name = readIdentifier(in: path, from: &i)
                        if !name.isEmpty { tokens.append(.field(name)) }
                    }
                }
            } else if ch == "[" {
                i = path.index(after: i)
                guard let close = path[i...].firstIndex(of: "]") else { break }
                let inside = String(path[i..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                i = path.index(after: close)
                if inside == "*" {
                    tokens.append(.wildcard)
                } else if let idx = Int(inside) {
                    tokens.append(.index(idx))
                } else {
                    let unquoted = inside.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    if !unquoted.isEmpty { tokens.append(.field(unquoted)) }
                }
            } else {
                let name = readIdentifier(in: path, from: &i)
                if !name.isEmpty {
                    tokens.append(.field(name))
                } else {
                    i = path.index(after: i)
                }
            }
        }
        return tokens
    }

    private static func readIdentifier(in text: String, from index: inout String.Index) -> String {
        let start = index
        while index < text.endIndex, text[index] != ".", text[index] != "[" {
            index = text.index(after: index)
        }
        return String(text[start..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collectRecursiveField(_ node: PureJSONValue, name: String, into out: inout [PureJSONValue]) {
        switch node {
        case .object(let dict):
            if let hit = dict[name] { out.append(hit) }
            for val in dict.values { collectRecursiveField(val, name: name, into: &out) }
        case .array(let arr):
            for item in arr { collectRecursiveField(item, name: name, into: &out) }
        default:
            break
        }
    }

    private static func interleave(_ lists: [[String]]) -> [String] {
        let maxLen = lists.map(\.count).max() ?? 0
        var output: [String] = []
        for idx in 0..<maxLen {
            for list in lists where idx < list.count {
                output.append(list[idx])
            }
        }
        return output
    }
}
