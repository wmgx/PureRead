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
        let (items, _) = try await evaluateListWithVariables(
            rule: rawRule,
            input: input,
            context: context,
            preferStringJSInput: false
        )
        return items
    }

    /// 求值并合并为单个字符串（自动以换行拼接多段结果）。
    public func evaluateString(
        rule rawRule: String,
        input: String,
        context: PureReadJSContext = .init(),
        separator: String = "\n"
    ) async throws -> String {
        let (items, _) = try await evaluateListWithVariables(
            rule: rawRule,
            input: input,
            context: context,
            preferStringJSInput: true
        )
        return items.joined(separator: separator).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 求值并返回更新后的变量上下文（支持 `@put:{...}` 与 `java.put(...)` 跨字段传递）。
    public func evaluateListWithVariables(
        rule rawRule: String,
        input: String,
        context: PureReadJSContext = .init(),
        preferStringJSInput: Bool = false
    ) async throws -> (items: [String], variables: [String: String]) {
        var mutableContext = context

        // 1. 先解析并执行规则中的 `@put:{key:rule, ...}` 变量捕获指令
        let (ruleWithoutPut, putDirectives) = Self.extractPutDirectives(from: rawRule)
        for directive in putDirectives {
            for (varKey, varRule) in directive {
                let captured = try await evaluateString(rule: varRule, input: input, context: mutableContext)
                mutableContext.variables[varKey] = captured
            }
        }

        let trimmedRule = ruleWithoutPut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRule.isEmpty else {
            return ([], mutableContext.variables)
        }

        // 2. 编译为有序阶段计划（严格保留 `<js>...</js>` / `@js:` 与规则段的原始顺序）
        let plan = planCache.compile(trimmedRule)
        guard !plan.stages.isEmpty else {
            return ([], mutableContext.variables)
        }

        var current: [String] = [input]

        for (stageIndex, stage) in plan.stages.enumerated() {
            switch stage {
            case .rule(let combinator, let branches):
                // 检查原始规则段是否包含内联模板/变量，先按顶层组合符（`%%`/`||`/`&&`）拆分再逐支判定，
                // 避免 `.title@href||https://host/book/{{$.id}}` 整串被当成单个字面量模板。
                var nextOutput: [String] = []
                let stageText = Self.extractRawRuleStageText(from: trimmedRule, stageIndex: stageIndex)
                for fragment in current {
                    if let stageText, Self.containsDynamicPlaceholders(stageText) {
                        let (items, updatedVars) = try await evaluateDynamicRuleStage(
                            stageText,
                            input: fragment,
                            context: mutableContext
                        )
                        mutableContext.variables = updatedVars
                        nextOutput.append(contentsOf: items)
                    } else {
                        let items = try await evaluateRuleBranches(
                            branches,
                            combinator: combinator,
                            input: fragment,
                            context: mutableContext
                        )
                        nextOutput.append(contentsOf: items)
                    }
                }
                current = nextOutput

            case .javascript(let rawScript):
                // Legado 支持在 `@js:` / `<js>` 内部嵌入 `{{$.id}}` / `{{@@css}}` / `{{@get:{k}}}` 模板
                let (script, updatedVars) = try await expandRuleMustachesInScript(
                    rawScript,
                    input: current.first ?? input,
                    context: mutableContext
                )
                mutableContext.variables = updatedVars

                let jsInput: PureJSONValue
                if current.isEmpty {
                    jsInput = preferStringJSInput ? .string("") : .array([])
                } else if current.count == 1 {
                    jsInput = .string(current[0])
                } else if preferStringJSInput {
                    jsInput = .string(current.joined(separator: "\n"))
                } else {
                    jsInput = .array(current.map { .string($0) })
                }

                var jsCtx = mutableContext
                jsCtx.originalContent = input
                let out = try await jsEvaluator.evaluate(script: script, input: jsInput, context: jsCtx)
                mutableContext.variables = out.variables
                switch out.value {
                case .array(let arr):
                    current = arr.map(\.stringValue).filter { !$0.isEmpty }
                case .null:
                    current = []
                default:
                    let str = out.value.stringValue
                    current = str.isEmpty ? [] : [str]
                }
            }
        }

        if plan.reverseOutput {
            current.reverse()
        }
        return (current, mutableContext.variables)
    }

    /// 供 JS 宿主桥接（`java.getString` / `java.getStringList`）使用的同步无 JS 规则求值入口，避免在 JS 线程阻塞协程池。
    public static func evaluateNonJSSync(
        rule rawRule: String,
        input: String,
        variables: [String: String] = [:],
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil
    ) -> [String] {
        let trimmed = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let expanded = expandGetVariablesStatic(in: trimmed, variables: variables, book: book, chapter: chapter)
        if isSingleGetOnly(trimmed) {
            return expanded.isEmpty ? [] : [expanded]
        }
        // 同步展开 `{$.xxx}` 与 `{{$.xxx}}` / `{{@@...}}` 规则内联插值
        if isInlineTemplateStage(expanded) {
            let rendered = expandNonJSTemplateSync(expanded, input: input, variables: variables, book: book, chapter: chapter)
            return rendered.isEmpty ? [] : [rendered]
        }
        let plan = PureReadRulePlanCache.shared.compile(expanded)
        var current: [String] = [input]
        for stage in plan.stages {
            guard case .rule(let combinator, let branches) = stage else { continue }
            var next: [String] = []
            for fragment in current {
                let items = evaluateRuleBranchesSync(branches, combinator: combinator, input: fragment)
                next.append(contentsOf: items)
            }
            current = next
        }
        if plan.reverseOutput { current.reverse() }
        return current
    }

    /// 供 `java.getElements(rule)` 使用的同步 CSS / XPath 节点 HTML 提取入口。
    public static func evaluateElementsHTMLSync(rule rawRule: String, html: String) -> [String] {
        let trimmed = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return evaluateNonJSSync(rule: trimmed, input: html)
    }

    /// 求值单个规则段（多分支 + 组合符）。
    private func evaluateRuleBranches(
        _ branches: [PureReadRuleBranch],
        combinator: PureReadRuleCombinator,
        input: String,
        context: PureReadJSContext
    ) async throws -> [String] {
        var branchOutputs: [[String]] = []
        for branch in branches {
            let items = try await evaluateBranch(branch, input: input, context: context)
            if combinator == .or, !items.isEmpty {
                return items
            }
            branchOutputs.append(items)
        }
        switch combinator {
        case .and, .or:
            return branchOutputs.flatMap { $0 }
        case .interleave:
            return Self.interleave(branchOutputs)
        }
    }

    private static func evaluateRuleBranchesSync(
        _ branches: [PureReadRuleBranch],
        combinator: PureReadRuleCombinator,
        input: String
    ) -> [String] {
        var branchOutputs: [[String]] = []
        for branch in branches {
            let items = evaluateBranchSync(branch, input: input)
            if combinator == .or, !items.isEmpty {
                return items
            }
            branchOutputs.append(items)
        }
        switch combinator {
        case .and, .or:
            return branchOutputs.flatMap { $0 }
        case .interleave:
            return interleave(branchOutputs)
        }
    }

    // MARK: - `@put:{...}`、`@get:{...}`、`{$.xxx}` 与 `{{...}}` 内联模板引擎

    private static func extractPutDirectives(from rawRule: String) -> (String, [[(String, String)]]) {
        guard rawRule.range(of: "@put:{", options: .caseInsensitive) != nil else {
            return (rawRule, [])
        }
        var out = ""
        var directives: [[(String, String)]] = []
        var idx = rawRule.startIndex
        var inJSTag = false

        while idx < rawRule.endIndex {
            if !inJSTag {
                if rawRule[idx...].lowercased().hasPrefix("@js:") {
                    out.append(contentsOf: rawRule[idx...])
                    break
                }
                if rawRule[idx...].lowercased().hasPrefix("<js>") {
                    inJSTag = true
                    let endTag = rawRule.index(idx, offsetBy: 4)
                    out.append(contentsOf: rawRule[idx..<endTag])
                    idx = endTag
                    continue
                }
                if rawRule[idx...].lowercased().hasPrefix("@put:{") {
                    let braceStart = rawRule.index(idx, offsetBy: 5)
                    if let braceEnd = findMatchingBrace(in: rawRule, from: braceStart) {
                        let jsonSlice = String(rawRule[braceStart...braceEnd])
                        let pairs = parsePutDirectiveBody(jsonSlice)
                        if !pairs.isEmpty { directives.append(pairs) }
                        idx = rawRule.index(after: braceEnd)
                        continue
                    }
                }
            } else if rawRule[idx...].lowercased().hasPrefix("</js>") {
                inJSTag = false
                let endTag = rawRule.index(idx, offsetBy: 5)
                out.append(contentsOf: rawRule[idx..<endTag])
                idx = endTag
                continue
            }
            out.append(rawRule[idx])
            idx = rawRule.index(after: idx)
        }
        return (out, directives)
    }

    /// 宽容解析 `@put:{key:rule, key2:rule2}`，既支持标准 JSON 也支持 Legado 常见的无引号键和无引号规则值（如 `@put:{bid:id}`、`@put:{bid:$.bookId}`）。
    private static func parsePutDirectiveBody(_ slice: String) -> [(String, String)] {
        if let parsed = PureReadURLTemplateEngine.parseLenientJSONObject(slice) {
            let pairs = parsed.map { ($0.key, $0.value.stringValue) }.filter { !$0.0.isEmpty }
            if !pairs.isEmpty { return pairs }
        }
        let trimmed = slice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return [] }
        let inner = String(trimmed.dropFirst().dropLast())
        var entries: [String] = []
        var current = ""
        var quote: Character? = nil
        var escaped = false
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0

        for ch in inner {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                current.append(ch)
                escaped = true
                continue
            }
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
                continue
            }
            switch ch {
            case "(": parenDepth += 1; current.append(ch)
            case ")": parenDepth = max(0, parenDepth - 1); current.append(ch)
            case "[": bracketDepth += 1; current.append(ch)
            case "]": bracketDepth = max(0, bracketDepth - 1); current.append(ch)
            case "{": braceDepth += 1; current.append(ch)
            case "}": braceDepth = max(0, braceDepth - 1); current.append(ch)
            case "," where parenDepth == 0 && bracketDepth == 0 && braceDepth == 0:
                entries.append(current)
                current = ""
            default:
                current.append(ch)
            }
        }
        if !current.isEmpty { entries.append(current) }

        func unquote(_ raw: String) -> String {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
                return String(t.dropFirst().dropLast())
            }
            return t
        }

        var result: [(String, String)] = []
        for entry in entries {
            var q: Character? = nil
            var esc = false
            var colonIndex: String.Index? = nil
            for idx in entry.indices {
                let c = entry[idx]
                if esc { esc = false; continue }
                if c == "\\" { esc = true; continue }
                if let activeQ = q {
                    if c == activeQ { q = nil }
                    continue
                }
                if c == "\"" || c == "'" { q = c; continue }
                if c == ":" {
                    colonIndex = idx
                    break
                }
            }
            guard let colonIndex else { continue }
            let key = unquote(String(entry[..<colonIndex]))
            let val = unquote(String(entry[entry.index(after: colonIndex)...]))
            if !key.isEmpty, !val.isEmpty {
                result.append((key, val))
            }
        }
        return result
    }

    private static func findMatchingBrace(in text: String, from openBrace: String.Index) -> String.Index? {
        var depth = 0
        var quote: Character? = nil
        var escaped = false
        var i = openBrace
        while i < text.endIndex {
            let c = text[i]
            if escaped {
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func extractRawRuleStageText(from rawRule: String, stageIndex: Int) -> String? {
        // 与编译器一致地按 `<js>...</js>` 与 `@js:` 切分，取对应 stageIndex 的原始规则文本
        var cursor = rawRule.startIndex
        var currentStage = 0

        var working = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        if working.hasPrefix("-"), !working.hasPrefix("--") {
            let rest = String(working.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.lowercased().hasPrefix("<js>") || rest.lowercased().hasPrefix("@js:") {
                working = rest
            }
        } else if working.hasPrefix("+") {
            let rest = String(working.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.lowercased().hasPrefix("<js>") || rest.lowercased().hasPrefix("@js:") {
                working = rest
            }
        }
        cursor = working.startIndex

        while cursor < working.endIndex {
            let jsTag = working.range(of: "<js>", options: .caseInsensitive, range: cursor..<working.endIndex)
            let atJS = working.range(of: "@js:", options: .caseInsensitive, range: cursor..<working.endIndex)
            let pickAtJS: Bool
            if let a = atJS, let j = jsTag { pickAtJS = a.lowerBound < j.lowerBound }
            else { pickAtJS = atJS != nil }

            if pickAtJS, let a = atJS {
                let before = String(working[cursor..<a.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty {
                    if currentStage == stageIndex { return before }
                    currentStage += 1
                }
                return nil
            }
            if let j = jsTag,
               let close = working.range(of: "</js>", options: .caseInsensitive, range: j.upperBound..<working.endIndex) {
                let before = String(working[cursor..<j.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty {
                    if currentStage == stageIndex { return before }
                    currentStage += 1
                }
                let script = String(working[j.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !script.isEmpty {
                    currentStage += 1
                }
                cursor = close.upperBound
                continue
            }
            let tail = String(working[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty, currentStage == stageIndex {
                return tail
            }
            break
        }
        return nil
    }

    private static func containsDynamicPlaceholders(_ text: String) -> Bool {
        text.contains("{{") || text.contains("{$.") || text.contains("{$[")
            || text.range(of: "@get:{", options: .caseInsensitive) != nil
    }

    private static func isSingleGetOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("@get:{"), trimmed.hasSuffix("}") else { return false }
        return findMatchingBrace(in: trimmed, from: trimmed.index(trimmed.startIndex, offsetBy: 5)) == trimmed.index(before: trimmed.endIndex)
    }

    private func evaluateDynamicRuleStage(
        _ stageText: String,
        input: String,
        context: PureReadJSContext
    ) async throws -> ([String], [String: String]) {
        var mutableContext = context
        let (combinator, rawBranches) = Self.splitTopLevelCombinatorPreservingMustaches(stageText)
        var branchOutputs: [[String]] = []

        for rawBranch in rawBranches {
            let trimmedBranch = rawBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBranch.isEmpty else { continue }
            let items: [String]
            if Self.isInlineTemplateStage(trimmedBranch) {
                let (rendered, updatedVars) = try await evaluateInlineTemplate(
                    trimmedBranch,
                    input: input,
                    context: mutableContext
                )
                mutableContext.variables = updatedVars
                items = rendered.isEmpty ? [] : [rendered]
            } else {
                let expandedRule = expandGetVariables(in: trimmedBranch, context: mutableContext)
                let dynamicPlan = planCache.compile(expandedRule)
                var collected: [String] = []
                for dynStage in dynamicPlan.stages {
                    if case .rule(let dynComb, let dynBranches) = dynStage {
                        collected.append(contentsOf: try await evaluateRuleBranches(
                            dynBranches,
                            combinator: dynComb,
                            input: input,
                            context: mutableContext
                        ))
                    }
                }
                items = collected
            }

            if combinator == .or, !items.isEmpty {
                return (items, mutableContext.variables)
            }
            branchOutputs.append(items)
        }

        switch combinator {
        case .and, .or:
            return (branchOutputs.flatMap { $0 }, mutableContext.variables)
        case .interleave:
            return (Self.interleave(branchOutputs), mutableContext.variables)
        }
    }

    private static func splitTopLevelCombinatorPreservingMustaches(_ expr: String) -> (PureReadRuleCombinator, [String]) {
        for (comb, delim) in [(PureReadRuleCombinator.interleave, "%%"), (.or, "||"), (.and, "&&")] {
            if let parts = splitOutsideDelimiters(expr, delimiter: delim), parts.count > 1 {
                return (comb, parts)
            }
        }
        return (.and, [expr])
    }

    private static func splitOutsideDelimiters(_ expr: String, delimiter: String) -> [String]? {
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
            if escaped { current.append(c); escaped = false; i += 1; continue }
            if c == "\\" { current.append(c); escaped = true; i += 1; continue }
            if let q = quote { current.append(c); if c == q { quote = nil }; i += 1; continue }
            if c == "\"" || c == "'" { quote = c; current.append(c); i += 1; continue }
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

    private static func isInlineTemplateStage(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSingleGetOnly(trimmed) { return true }
        if trimmed.contains("{{") && trimmed.contains("}}") { return true }
        if (trimmed.contains("{$.") || trimmed.contains("{$[")) && trimmed.contains("}") { return true }
        // 若以 `@get:{...}` 开头且不含 CSS/XPath/正则规则分隔符，也视为模板字面量（如 `@get:{host}/book/1`）
        if trimmed.lowercased().hasPrefix("@get:{"), !trimmed.contains("##") {
            return true
        }
        return false
    }

    private func evaluateInlineTemplate(
        _ template: String,
        input: String,
        context: PureReadJSContext
    ) async throws -> (String, [String: String]) {
        var mutableContext = context

        // 1. 先展开 `@get:{key}`
        var working = expandGetVariables(in: template, context: mutableContext)

        // 2. 展开单大括号 JSONPath `{$.xxx}` / `{$[...]}`（排除 `{{`）
        working = Self.expandSingleBraceJSONPath(in: working, input: input)

        // 3. 展开双大括号 `{{...}}`（支持内嵌规则与 JS 表达式）
        var out = ""
        var cursor = working.startIndex
        while cursor < working.endIndex {
            guard let open = working.range(of: "{{", range: cursor..<working.endIndex),
                  let close = working.range(of: "}}", range: open.upperBound..<working.endIndex) else {
                out.append(contentsOf: working[cursor...])
                break
            }
            out.append(contentsOf: working[cursor..<open.lowerBound])
            let expr = String(working[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let (value, updatedVars) = try await evaluateMustacheExpression(
                expr,
                input: input,
                context: mutableContext
            )
            mutableContext.variables = updatedVars
            out.append(value)
            cursor = close.upperBound
        }

        // 若模板末尾附带 `##pattern##replacement` 正则替换，继续应用
        if let hashRange = out.range(of: "##") {
            let before = String(out[..<hashRange.lowerBound])
            let suffix = String(out[hashRange.upperBound...])
            let parts = suffix.components(separatedBy: "##")
            if let pattern = parts.first, !pattern.isEmpty,
               let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let replacement = parts.count > 1 ? parts[1] : ""
                let firstOnly = parts.count > 2 && !parts[2].isEmpty
                let nsRange = NSRange(before.startIndex..., in: before)
                if firstOnly {
                    if let match = regex.firstMatch(in: before, range: nsRange) {
                        out = regex.replacementString(for: match, in: before, offset: 0, template: replacement)
                    } else {
                        out = ""
                    }
                } else {
                    out = regex.stringByReplacingMatches(in: before, range: nsRange, withTemplate: replacement)
                }
            }
        }

        return (out.trimmingCharacters(in: .whitespacesAndNewlines), mutableContext.variables)
    }

    private func evaluateMustacheExpression(
        _ expr: String,
        input: String,
        context: PureReadJSContext
    ) async throws -> (String, [String: String]) {
        guard !expr.isEmpty else { return ("", context.variables) }
        var mutableContext = context

        // 显式规则前缀优先走规则引擎
        if expr.hasPrefix("@@") {
            let subRule = String(expr.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let (items, vars) = try await evaluateListWithVariables(rule: subRule, input: input, context: mutableContext, preferStringJSInput: true)
            return (items.joined(separator: "\n"), vars)
        }
        if expr.hasPrefix("$.") || expr.hasPrefix("$[") || expr.lowercased().hasPrefix("@json:") {
            let path = expr.lowercased().hasPrefix("@json:") ? String(expr.dropFirst(6)) : expr
            let items = (try? Self.evalJSONPath(jsonText: input, path: path)) ?? []
            return (items.joined(separator: ","), mutableContext.variables)
        }
        if expr.hasPrefix("//") || expr.hasPrefix("./") || expr.lowercased().hasPrefix("@xpath:") {
            let xp = expr.lowercased().hasPrefix("@xpath:") ? String(expr.dropFirst(7)) : expr
            let items = Self.evalXPath(html: input, expression: xp)
            return (items.joined(separator: "\n"), mutableContext.variables)
        }
        if expr.lowercased().hasPrefix("@css:") {
            let (items, vars) = try await evaluateListWithVariables(rule: expr, input: input, context: mutableContext, preferStringJSInput: true)
            return (items.joined(separator: "\n"), vars)
        }
        if expr.lowercased().hasPrefix("@get:{") {
            return (expandGetVariables(in: expr, context: mutableContext), mutableContext.variables)
        }

        // 若像 CSS 规则链（含 `@` 但不含 JS 运算符/括号）
        if expr.contains("@"), !expr.contains("("), !expr.contains(";"), !expr.contains("=") {
            let (items, vars) = try await evaluateListWithVariables(rule: expr, input: input, context: mutableContext, preferStringJSInput: true)
            if !items.isEmpty { return (items.joined(separator: "\n"), vars) }
        }

        // 默认按 JS 表达式在池化 JSC 中求值（兼容 `page-1`、`source.getKey()`、`cookie.removeCookie(...)`、`java.put(...)` 等）
        if let jsOut = try? await jsEvaluator.evaluate(script: expr, input: .string(input), context: mutableContext) {
            mutableContext.variables = jsOut.variables
            switch jsOut.value {
            case .null:
                return ("", mutableContext.variables)
            default:
                return (jsOut.value.stringValue, mutableContext.variables)
            }
        }

        // JS 失败时尝试按裸 JSON 字段或规则求值兜底
        let syncFallback = Self.evaluateNonJSSync(
            rule: expr,
            input: input,
            variables: mutableContext.variables,
            book: mutableContext.book,
            chapter: mutableContext.chapter
        )
        return (syncFallback.joined(separator: "\n"), mutableContext.variables)
    }

    /// 在 `@js:` / `<js>` 源码执行前，仅展开明确的规则插值占位符（`{{$.xxx}}` / `{{@@...}}` / `{{@get:{...}}}` / `{{@css:...}}` / `{{//...}}`），
    /// 避免误伤合法 JS 语法中的双大括号。
    private func expandRuleMustachesInScript(
        _ script: String,
        input: String,
        context: PureReadJSContext
    ) async throws -> (String, [String: String]) {
        guard script.contains("{{") && script.contains("}}") else {
            return (script, context.variables)
        }
        var mutableContext = context
        var out = ""
        var cursor = script.startIndex
        while cursor < script.endIndex {
            guard let open = script.range(of: "{{", range: cursor..<script.endIndex),
                  let close = script.range(of: "}}", range: open.upperBound..<script.endIndex) else {
                out.append(contentsOf: script[cursor...])
                break
            }
            let inner = String(script[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = inner.lowercased()
            let isExplicitRulePlaceholder =
                inner.hasPrefix("$.") || inner.hasPrefix("$[")
                || inner.hasPrefix("@@")
                || lower.hasPrefix("@json:")
                || lower.hasPrefix("@css:")
                || lower.hasPrefix("@xpath:")
                || lower.hasPrefix("@get:{")
                || inner.hasPrefix("//")
            if isExplicitRulePlaceholder {
                out.append(contentsOf: script[cursor..<open.lowerBound])
                let (rendered, vars) = try await evaluateMustacheExpression(inner, input: input, context: mutableContext)
                mutableContext.variables = vars
                out.append(rendered)
                cursor = close.upperBound
            } else {
                out.append(contentsOf: script[cursor..<open.upperBound])
                cursor = open.upperBound
            }
        }
        return (out, mutableContext.variables)
    }

    private static func expandSingleBraceJSONPath(in text: String, input: String) -> String {
        guard text.contains("{$.") || text.contains("{$[") else { return text }
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "{" {
                let isDouble = (i > text.startIndex && text[text.index(before: i)] == "{")
                    || (text.index(after: i) < text.endIndex && text[text.index(after: i)] == "{")
                if !isDouble {
                    let next = text.index(after: i)
                    if next < text.endIndex, text[next] == "$" {
                        let afterDollar = text.index(after: next)
                        if afterDollar < text.endIndex, (text[afterDollar] == "." || text[afterDollar] == "["),
                           let close = text[afterDollar...].firstIndex(of: "}") {
                            let jp = String(text[next..<close])
                            let vals = (try? evalJSONPath(jsonText: input, path: jp)) ?? []
                            out.append(vals.first ?? "")
                            i = text.index(after: close)
                            continue
                        }
                    }
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    private static func expandNonJSTemplateSync(
        _ template: String,
        input: String,
        variables: [String: String],
        book: PureReadBook?,
        chapter: PureReadChapter?
    ) -> String {
        let working = expandSingleBraceJSONPath(in: template, input: input)
        var out = ""
        var cursor = working.startIndex
        while cursor < working.endIndex {
            guard let open = working.range(of: "{{", range: cursor..<working.endIndex),
                  let close = working.range(of: "}}", range: open.upperBound..<working.endIndex) else {
                out.append(contentsOf: working[cursor...])
                break
            }
            out.append(contentsOf: working[cursor..<open.lowerBound])
            let inner = String(working[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let subRule = inner.hasPrefix("@@") ? String(inner.dropFirst(2)) : inner
            let vals = evaluateNonJSSync(rule: subRule, input: input, variables: variables, book: book, chapter: chapter)
            out.append(vals.joined(separator: "\n"))
            cursor = close.upperBound
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func expandGetVariables(in rule: String, context: PureReadJSContext) -> String {
        Self.expandGetVariablesStatic(
            in: rule,
            variables: context.variables,
            book: context.book,
            chapter: context.chapter
        )
    }

    private static func expandGetVariablesStatic(
        in rule: String,
        variables: [String: String],
        book: PureReadBook?,
        chapter: PureReadChapter?
    ) -> String {
        guard rule.range(of: "@get:{", options: .caseInsensitive) != nil else { return rule }
        guard let regex = try? NSRegularExpression(pattern: #"(?i)@get:\{([^}]+)\}"#) else { return rule }
        var out = rule
        let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
        for m in matches {
            guard let fullRange = Range(m.range, in: out),
                  let keyRange = Range(m.range(at: 1), in: out) else { continue }
            let key = String(out[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String
            switch key {
            case "bookName": value = book?.name ?? variables[key] ?? ""
            case "title": value = chapter?.title ?? variables[key] ?? ""
            default: value = variables[key] ?? ""
            }
            out.replaceSubrange(fullRange, with: value)
        }
        return out
    }

    // MARK: - 单分支求值

    private func evaluateBranch(
        _ branch: PureReadRuleBranch,
        input: String,
        context: PureReadJSContext
    ) async throws -> [String] {
        var current: [String] = [input]
        var mutableContext = context
        var stepIdx = 0

        while stepIdx < branch.steps.count {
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
                current = Self.applyRegexReplace(pattern: pattern, replacement: replacement, firstOnly: firstOnly, to: current)

            case .javascript(let script):
                let jsInput: PureJSONValue = current.count == 1
                    ? .string(current[0])
                    : .array(current.map { .string($0) })
                var jsCtx = mutableContext
                jsCtx.originalContent = input
                let out = try await jsEvaluator.evaluate(script: script, input: jsInput, context: jsCtx)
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

    private static func evaluateBranchSync(_ branch: PureReadRuleBranch, input: String) -> [String] {
        var current: [String] = [input]
        var stepIdx = 0
        while stepIdx < branch.steps.count {
            if case .cssSelector = branch.steps[stepIdx] {
                var cssRun: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)] = []
                while stepIdx < branch.steps.count,
                      case .cssSelector(let sel, let attr, let filter) = branch.steps[stepIdx] {
                    cssRun.append((sel, attr, filter))
                    stepIdx += 1
                }
                var next: [String] = []
                for fragment in current {
                    if let jsonValues = evalBareJSONFieldIfApplicable(fragment: fragment, chain: cssRun) {
                        next.append(contentsOf: jsonValues)
                        continue
                    }
                    if let matched = try? evalCSSChain(html: fragment, chain: cssRun) {
                        next.append(contentsOf: matched)
                    }
                }
                current = next
                if current.isEmpty { break }
                continue
            }

            let step = branch.steps[stepIdx]
            stepIdx += 1
            switch step {
            case .cssSelector, .javascript:
                break
            case .xpath(let expression):
                current = current.flatMap { evalXPath(html: $0, expression: expression) }
            case .jsonPath(let path):
                current = current.flatMap { (try? evalJSONPath(jsonText: $0, path: path)) ?? [] }
            case .regexExtract(let pattern, let groupIndex):
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
                    current = []
                    break
                }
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
                current = applyRegexReplace(pattern: pattern, replacement: replacement, firstOnly: firstOnly, to: current)
            }
            if current.isEmpty { break }
        }
        return branch.reverseOutput ? Array(current.reversed()) : current
    }

    private static func applyRegexReplace(
        pattern: String,
        replacement: String,
        firstOnly: Bool,
        to items: [String]
    ) -> [String] {
        if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
            return items.map { fragment in
                let nsRange = NSRange(fragment.startIndex..., in: fragment)
                if firstOnly {
                    guard let match = regex.firstMatch(in: fragment, range: nsRange) else { return "" }
                    return regex.replacementString(for: match, in: fragment, offset: 0, template: replacement)
                }
                return regex.stringByReplacingMatches(in: fragment, range: nsRange, withTemplate: replacement)
            }
        }
        return items.map { $0.replacingOccurrences(of: pattern, with: replacement) }
    }

    // MARK: - DOM / CSS / XPath / JSONPath 求值实现

    private static func parseHTMLFragmentPreservingTableTags(_ html: String) throws -> [Element] {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let headPrefix = String(trimmed.prefix(2048)).lowercased()
        let lower = headPrefix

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

        // 完整 HTML 文档保留 `Document` 根节点，确保 `meta[...]`、`head title`、`tag.html` 等规则正常命中
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") || lower.contains("<html") || lower.contains("<head") {
            let doc = try SwiftSoup.parse(trimmed)
            return [doc]
        }

        let doc = try SwiftSoup.parseBodyFragment(trimmed)
        if let body = doc.body() {
            let kids = body.children().array()
            return kids.isEmpty ? [body] : kids
        }
        return [doc]
    }

    /// 兼容 Legado JSON 书源裸字段名（如 `name`、`data.books`、`data[0].content`、`result`）：
    /// 当输入本身为 JSON 对象/数组且规则为单步裸键名或 JSONPath 简写时，直接按 JSON 取值并自动展开数组。
    private static func evalBareJSONFieldIfApplicable(
        fragment: String,
        chain: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)]
    ) -> [String]? {
        guard chain.count == 1 else { return nil }
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) else { return nil }
        guard let root = try? PureJSONValue.decode(string: trimmed) else { return nil }

        let candidateKey: String
        if chain[0].selector.isEmpty, let attr = chain[0].attribute, !attr.isEmpty {
            candidateKey = attr
        } else if chain[0].attribute == nil, !chain[0].selector.isEmpty {
            candidateKey = chain[0].selector
        } else {
            return nil
        }

        if chain[0].indexFilter == nil, case .object(let dict) = root, let direct = dict[candidateKey] {
            return flattenJSONValues([direct])
        }

        // 显式 JSONPath 过滤或通配符简写（如 `data.data[?(@.volume == false)]`、`data[*].directory[*]`）直接交由 JSONPath 求值
        if candidateKey.contains("[?(") || candidateKey.contains("[*]") {
            return (try? evalJSONPath(jsonText: trimmed, path: "$." + candidateKey)) ?? []
        }

        let forbiddenChars = CharacterSet(charactersIn: " \t\n\r>+~#:,()=\"'")
        guard candidateKey.rangeOfCharacter(from: forbiddenChars) == nil else { return nil }

        // 支持 `data.books`、`data[0].content` 以及被编译器拆成 `indexFilter` 的 `data[0]`
        var jsonPath = "$." + candidateKey
        if let filter = chain[0].indexFilter {
            switch filter {
            case .includeIndices(let idxs) where idxs.count == 1:
                jsonPath += "[\(idxs[0])]"
            default:
                break
            }
        }
        return (try? evalJSONPath(jsonText: trimmed, path: jsonPath)) ?? []
    }

    private static func evalCSSChain(
        html: String,
        chain: [(selector: String, attribute: String?, indexFilter: PureReadIndexFilter?)]
    ) throws -> [String] {
        var nodes = try parseHTMLFragmentPreservingTableTags(html)
        guard !nodes.isEmpty else { return [] }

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
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lower = trimmed.lowercased()
        let wrappedHTML: String
        if lower.hasPrefix("<tr") {
            wrappedHTML = "<table><tbody>\(trimmed)</tbody></table>"
        } else if lower.hasPrefix("<td") || lower.hasPrefix("<th") {
            wrappedHTML = "<table><tbody><tr>\(trimmed)</tr></tbody></table>"
        } else {
            wrappedHTML = trimmed
        }
        guard let doc = try? Kanna.HTML(html: wrappedHTML, encoding: .utf8) else { return [] }
        return doc.xpath(expression).compactMap { node in
            // 文本节点（`/text()`）或属性节点（`/@href`）返回纯文本；HTML 元素节点返回 `toHTML`，确保列表规则下游可继续解析子标签
            if node.tagName == "text" {
                return node.text
            }
            if let renderedHTML = node.toHTML, renderedHTML.hasPrefix("<") {
                return renderedHTML
            }
            if let text = node.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            return node.toHTML
        }
    }

    /// 原生 JSONPath 求值器（支持 `$.a.b`、`$.list[*].name`、`$.list` 自动数组展开、`$.list[0:5]`、`$.list[?(@.k==v)]`、`$..title`）。
    public static func evalJSONPath(jsonText: String, path: String) throws -> [String] {
        let root = try PureJSONValue.decode(string: jsonText)
        let tokens = tokenizeJSONPath(path)
        var current: [PureJSONValue] = [root]

        for token in tokens {
            var next: [PureJSONValue] = []
            switch token {
            case .field(let name):
                for node in current {
                    switch node {
                    case .object(let dict):
                        if let child = dict[name] { next.append(child) }
                    case .array(let arr):
                        // 容错：若上游数组未显式写 `[*]`，继续对数组元素按字段投影
                        for item in arr {
                            if case .object(let dict) = item, let child = dict[name] {
                                next.append(child)
                            }
                        }
                    default:
                        break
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
            case .slice(let start, let end):
                for node in current {
                    if case .array(let arr) = node, !arr.isEmpty {
                        let count = arr.count
                        let s = start.map { $0 < 0 ? max(0, count + $0) : min(count, $0) } ?? 0
                        let e = end.map { $0 < 0 ? max(0, count + $0) : min(count, $0) } ?? count
                        if s < e {
                            next.append(contentsOf: arr[s..<e])
                        }
                    }
                }
            case .filter(let field, let op, let expected):
                for node in current {
                    if case .array(let arr) = node {
                        for item in arr where matchesJSONFilter(item, field: field, op: op, expected: expected) {
                            next.append(item)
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

        return flattenJSONValues(current)
    }

    private static func flattenJSONValues(_ nodes: [PureJSONValue]) -> [String] {
        var output: [String] = []
        output.reserveCapacity(nodes.count)
        for node in nodes {
            if case .array(let items) = node {
                for item in items {
                    let s = item.stringValue
                    if !s.isEmpty { output.append(s) }
                }
            } else {
                let s = node.stringValue
                if !s.isEmpty { output.append(s) }
            }
        }
        return output
    }

    private enum JSONPathToken {
        case field(String)
        case wildcard
        case index(Int)
        case slice(Int?, Int?)
        case filter(field: String, op: String?, expected: String?)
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
                guard let close = findClosingBracket(in: path, from: i) else { break }
                let inside = String(path[i..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                i = path.index(after: close)
                if inside == "*" {
                    tokens.append(.wildcard)
                } else if inside.hasPrefix("?(") && inside.hasSuffix(")") {
                    let body = String(inside.dropFirst(2).dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let parsed = parseJSONFilter(body) {
                        tokens.append(.filter(field: parsed.field, op: parsed.op, expected: parsed.expected))
                    }
                } else if inside.contains(":") {
                    let parts = inside.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    let s = parts.indices.contains(0) && !parts[0].isEmpty ? Int(parts[0]) : nil
                    let e = parts.indices.contains(1) && !parts[1].isEmpty ? Int(parts[1]) : nil
                    tokens.append(.slice(s, e))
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

    private static func findClosingBracket(in text: String, from start: String.Index) -> String.Index? {
        var depth = 1
        var quote: Character? = nil
        var i = start
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "[" {
                depth += 1
            } else if c == "]" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func parseJSONFilter(_ body: String) -> (field: String, op: String?, expected: String?)? {
        let operators = ["==", "!=", ">=", "<=", ">", "<"]
        for op in operators {
            if let range = body.range(of: op) {
                var left = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(body[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if left.hasPrefix("@.") { left = String(left.dropFirst(2)) }
                return (left, op, right)
            }
        }
        var field = body
        if field.hasPrefix("@.") { field = String(field.dropFirst(2)) }
        guard !field.isEmpty else { return nil }
        return (field, nil, nil)
    }

    private static func matchesJSONFilter(_ item: PureJSONValue, field: String, op: String?, expected: String?) -> Bool {
        guard case .object(let dict) = item, let val = dict[field] else { return false }
        guard let op, let expected else {
            return val != .null && !val.stringValue.isEmpty && val.boolValue != false
        }
        let actualStr = val.stringValue
        switch op {
        case "==": return actualStr == expected
        case "!=": return actualStr != expected
        case ">": return (val.doubleValue ?? 0) > (Double(expected) ?? 0)
        case "<": return (val.doubleValue ?? 0) < (Double(expected) ?? 0)
        case ">=": return (val.doubleValue ?? 0) >= (Double(expected) ?? 0)
        case "<=": return (val.doubleValue ?? 0) <= (Double(expected) ?? 0)
        default: return false
        }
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
