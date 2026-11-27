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
        let plan = planCache.compile(rawRule)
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

    private func evaluateBranch(
        _ branch: PureReadRuleBranch,
        input: String,
        context: PureReadJSContext
    ) async throws -> [String] {
        var current: [String] = [input]
        var mutableContext = context

        for step in branch.steps {
            switch step {
            case .cssSelector(let selector, let attribute, let index):
                var next: [String] = []
                for fragment in current {
                    let matched = try Self.evalCSS(
                        html: fragment,
                        selector: selector,
                        attribute: attribute,
                        index: index
                    )
                    next.append(contentsOf: matched)
                }
                current = next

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
                let regex = try NSRegularExpression(pattern: pattern, options: [])
                current = current.map { fragment in
                    let nsRange = NSRange(fragment.startIndex..., in: fragment)
                    if firstOnly, let match = regex.firstMatch(in: fragment, range: nsRange),
                       let range = Range(match.range, in: fragment) {
                        let replaced = regex.replacementString(for: match, in: fragment, offset: 0, template: replacement)
                        var copy = fragment
                        copy.replaceSubrange(range, with: replaced)
                        return copy
                    }
                    return regex.stringByReplacingMatches(in: fragment, range: nsRange, withTemplate: replacement)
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
        return current
    }

    private static func evalCSS(
        html: String,
        selector: String,
        attribute: String?,
        index: Int?
    ) throws -> [String] {
        let doc = try SwiftSoup.parse(html)
        let elements = try doc.select(selector).array()
        guard !elements.isEmpty else { return [] }

        let chosen: [Element]
        if let index {
            let resolved = index < 0 ? elements.count + index : index
            guard resolved >= 0, resolved < elements.count else { return [] }
            chosen = [elements[resolved]]
        } else {
            chosen = elements
        }

        return try chosen.compactMap { element in
            guard let attribute else {
                return try element.outerHtml()
            }
            switch attribute.lowercased() {
            case "text":
                return try element.text()
            case "owntext":
                return element.ownText()
            case "textnodes":
                return element.textNodes().map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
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
