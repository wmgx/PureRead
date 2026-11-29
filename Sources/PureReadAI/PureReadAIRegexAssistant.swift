import Foundation

/// AI 正文净化正则建议及本地安全校验结果。
public struct PureReadAIRegexSuggestion: Hashable, Sendable {
    public let name: String
    public let pattern: String
    public let replacement: String
    public let explanation: String
    public let matchCount: Int
    public let matchedSamples: [String]
    public let removedChars: Int
    public let removedRatio: Double
    public let isHighRisk: Bool
    public let validationWarning: String?

    public init(
        name: String,
        pattern: String,
        replacement: String,
        explanation: String,
        matchCount: Int,
        matchedSamples: [String],
        removedChars: Int,
        removedRatio: Double,
        isHighRisk: Bool,
        validationWarning: String?
    ) {
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.explanation = explanation
        self.matchCount = max(0, matchCount)
        self.matchedSamples = matchedSamples
        self.removedChars = max(0, removedChars)
        self.removedRatio = max(0, min(1.0, removedRatio))
        self.isHighRisk = isHighRisk
        self.validationWarning = validationWarning
    }
}

/// 正文净化正则安全守卫：
/// - 拦截空正则、非法语法、可导致回溯爆炸（ReDoS）的嵌套量词与过于宽泛的全量匹配模式；
/// - 在 200 次命中上限与 40ms 墙钟时间预算内执行有界扫描，统计误删比例并采样命中片段；
/// - 当删除比例超过 30%、模式过宽、语法错误或存在 ReDoS 风险时一律标记 `isHighRisk = true`。
public enum PureReadAIRegexValidator {
    private static let maxHitLimit = 200
    private static let maxSampleCount = 5
    private static let maxScanBudgetSeconds: TimeInterval = 0.040
    private static let highRiskRemovalThreshold: Double = 0.30
    private static let maxPatternLength = 1024

    public static func evaluate(
        pattern: String,
        replacement: String,
        sampleText: String,
        name: String = "AI 净化规则",
        explanation: String = ""
    ) -> PureReadAIRegexSuggestion {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "AI 净化规则"
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExplanation = explanation.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 空正则检查
        if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return PureReadAIRegexSuggestion(
                name: cleanName,
                pattern: pattern,
                replacement: replacement,
                explanation: cleanExplanation,
                matchCount: 0,
                matchedSamples: [],
                removedChars: 0,
                removedRatio: 0,
                isHighRisk: true,
                validationWarning: "正则表达式为空，无法应用净化规则。"
            )
        }

        // 2. 过长正则保护
        if pattern.count > maxPatternLength {
            return PureReadAIRegexSuggestion(
                name: cleanName,
                pattern: pattern,
                replacement: replacement,
                explanation: cleanExplanation,
                matchCount: 0,
                matchedSamples: [],
                removedChars: 0,
                removedRatio: 0,
                isHighRisk: true,
                validationWarning: "正则表达式过长（超过 \(maxPatternLength) 字符），存在性能与维护风险。"
            )
        }

        // 3. 语法合法性检查
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            return PureReadAIRegexSuggestion(
                name: cleanName,
                pattern: pattern,
                replacement: replacement,
                explanation: cleanExplanation,
                matchCount: 0,
                matchedSamples: [],
                removedChars: 0,
                removedRatio: 0,
                isHighRisk: true,
                validationWarning: "正则表达式语法无效：\(error.localizedDescription)"
            )
        }

        // 4. ReDoS 嵌套量词 / 重叠分支安全检测（在执行匹配前阻断）
        if let redosReason = detectReDoSRisk(in: pattern) {
            return PureReadAIRegexSuggestion(
                name: cleanName,
                pattern: pattern,
                replacement: replacement,
                explanation: cleanExplanation,
                matchCount: 0,
                matchedSamples: [],
                removedChars: 0,
                removedRatio: 0,
                isHighRisk: true,
                validationWarning: redosReason
            )
        }

        // 5. 有界匹配扫描（上限 200 次命中，40ms 墙钟预算，启用 .reportProgress 实现真中断）
        let nsSample = sampleText as NSString
        let fullRange = NSRange(location: 0, length: nsSample.length)
        let startTime = CFAbsoluteTimeGetCurrent()

        var matchCount = 0
        var zeroWidthCount = 0
        var matchedSamples: [String] = []
        var removedChars = 0
        var timedOut = false

        regex.enumerateMatches(in: sampleText, options: [.reportProgress], range: fullRange) { match, flags, stop in
            if CFAbsoluteTimeGetCurrent() - startTime > maxScanBudgetSeconds {
                timedOut = true
                stop.pointee = true
                return
            }
            if flags.contains(.progress) {
                return
            }
            guard let match else { return }
            let matchRange = match.range
            guard matchRange.location != NSNotFound else { return }

            if matchRange.length == 0 {
                zeroWidthCount += 1
                if zeroWidthCount >= maxHitLimit {
                    stop.pointee = true
                }
                return
            }

            matchCount += 1
            let matched = nsSample.substring(with: matchRange)
            let replaced = regex.replacementString(for: match, in: sampleText, offset: 0, template: replacement)
            let removedDelta = matched.count - replaced.count
            if removedDelta > 0 {
                removedChars += removedDelta
            }
            if matchedSamples.count < maxSampleCount {
                matchedSamples.append(String(matched.prefix(80)))
            }
            if matchCount >= maxHitLimit {
                stop.pointee = true
            }
        }

        let totalChars = max(1, sampleText.count)
        let removedRatio = min(1.0, Double(removedChars) / Double(totalChars))
        let broad = isOverlyBroadPattern(pattern)

        var warnings: [String] = []
        var highRisk = false

        if broad {
            highRisk = true
            warnings.append("正则表达式过于宽泛（如 .* 或 .+），极易误删正常正文。")
        }
        if zeroWidthCount > 0 && !replacement.isEmpty {
            highRisk = true
            warnings.append("该规则命中了空位置，保存后会在大量行首或字间插入替换文本，请改用更具体的关键词")
        }
        if removedRatio > highRiskRemovalThreshold {
            highRisk = true
            let pct = Int((removedRatio * 100.0).rounded())
            warnings.append("预计删除本章约 \(pct)% 的正文内容（超过 30% 安全阈值），存在大面积误删风险。")
        }
        if timedOut {
            highRisk = true
            warnings.append("正则匹配耗时超出 40ms 安全预算，存在回溯卡顿风险。")
        }
        if matchCount == 0 && warnings.isEmpty {
            warnings.append("在当前章节正文中未命中任何内容，请确认表达式是否准确。")
        }

        return PureReadAIRegexSuggestion(
            name: cleanName,
            pattern: pattern,
            replacement: replacement,
            explanation: cleanExplanation,
            matchCount: matchCount,
            matchedSamples: matchedSamples,
            removedChars: removedChars,
            removedRatio: removedRatio,
            isHighRisk: highRisk,
            validationWarning: warnings.isEmpty ? nil : warnings.joined(separator: " ")
        )
    }

    /// 静态检测常见 ReDoS 危险模式：
    /// - 嵌套量词组：如 `(.+)+`、`(.*)*`、`(\w+)+`、`(a+)+`、`((a+))+`、`(a{1,5}){2,}`；
    /// - 量化组内的重叠分支、重叠字符类或全域互补分支：如 `(a|aa)+`、`(.|a)+`、`(\w|\d)+`、`([a-z]|[a-z0-9])+`、`(\s|\S)+`；
    /// - 紧邻重复的重叠无界量词（多项式回溯）：如 `.*.*`、`.+.+`、`\w+\w+`、`a*a*a*a*b`。
    public static func detectReDoSRisk(in pattern: String) -> String? {
        struct GroupFrame {
            var hasInnerQuantifier = false
            var hasAlternation = false
            var hasWildcard = false
            var currentBranch = ""
            var branches: [String] = []
            var singleAtomDomain: CharDomain? = nil
        }

        struct SeqScope {
            var prevUnbounded: CharDomain? = nil
            var lastAtom: CharDomain? = nil
            var lastAtomWasBranchStart = false
            var lastUnbounded: CharDomain? = nil
            var isStartOfBranch = true
            var leadingUnbounded: CharDomain? = nil
        }

        let chars = Array(pattern)
        var i = 0
        var stack: [GroupFrame] = []
        var seqStack: [SeqScope] = [SeqScope()]
        var lastClosedGroup: GroupFrame?

        func recordAtom(_ domain: CharDomain?) {
            let top = seqStack.count - 1
            seqStack[top].prevUnbounded = seqStack[top].lastUnbounded
            seqStack[top].lastUnbounded = nil
            seqStack[top].lastAtom = domain
            seqStack[top].lastAtomWasBranchStart = seqStack[top].isStartOfBranch
            seqStack[top].isStartOfBranch = false
        }

        func resetSequenceAnchor() {
            let top = seqStack.count - 1
            seqStack[top].prevUnbounded = nil
            seqStack[top].lastAtom = nil
            seqStack[top].lastAtomWasBranchStart = false
            seqStack[top].lastUnbounded = nil
            seqStack[top].isStartOfBranch = false
        }

        while i < chars.count {
            let ch = chars[i]

            // 转义字符 / 简写字符类
            if ch == "\\" {
                let parsed = parseEscapeAtom(chars, startingAt: i)
                let token = String(chars[i..<parsed.nextIndex])
                if !stack.isEmpty {
                    stack[stack.count - 1].currentBranch.append(token)
                }
                if parsed.isZeroWidthAnchor {
                    resetSequenceAnchor()
                } else {
                    recordAtom(parsed.domain)
                }
                lastClosedGroup = nil
                i = parsed.nextIndex
                continue
            }

            // 字符类 `[...]`
            if ch == "[" {
                if let parsed = parseCharClass(chars, startingAt: i) {
                    let rawClass = String(chars[i..<parsed.nextIndex])
                    if !stack.isEmpty {
                        stack[stack.count - 1].currentBranch.append(rawClass)
                    }
                    recordAtom(parsed.domain)
                    lastClosedGroup = nil
                    i = parsed.nextIndex
                    continue
                }
                if !stack.isEmpty {
                    stack[stack.count - 1].currentBranch.append(ch)
                }
                recordAtom(nil)
                lastClosedGroup = nil
                i += 1
                continue
            }

            if ch == "(" {
                stack.append(GroupFrame())
                let parentTop = seqStack.count - 1
                seqStack[parentTop].prevUnbounded = seqStack[parentTop].lastUnbounded
                seqStack[parentTop].lastUnbounded = nil
                seqStack[parentTop].lastAtom = nil
                seqStack[parentTop].lastAtomWasBranchStart = seqStack[parentTop].isStartOfBranch
                seqStack[parentTop].isStartOfBranch = false
                seqStack.append(SeqScope())
                lastClosedGroup = nil

                // 跳过非捕获/前瞻/命名组前缀，避免将 `(?:` 中的 `?` 误判为量词
                if i + 1 < chars.count && chars[i + 1] == "?" {
                    if i + 2 < chars.count {
                        let next = chars[i + 2]
                        if next == ":" || next == "=" || next == "!" || next == ">" {
                            i += 3
                            continue
                        }
                        if next == "<", i + 3 < chars.count {
                            let afterLT = chars[i + 3]
                            if afterLT == "=" || afterLT == "!" {
                                i += 4
                                continue
                            }
                            // 命名组 `(?<name>...)`
                            var j = i + 3
                            while j < chars.count && chars[j] != ">" { j += 1 }
                            i = (j < chars.count) ? (j + 1) : (i + 3)
                            continue
                        }
                        // 内联标志 `(?imxs-imxs:...)` 或 `(?i)`
                        var j = i + 2
                        while j < chars.count && ("imsxU-".contains(chars[j])) { j += 1 }
                        if j < chars.count && chars[j] == ":" {
                            i = j + 1
                            continue
                        }
                        if j < chars.count && chars[j] == ")" {
                            _ = stack.popLast()
                            _ = seqStack.popLast()
                            i = j + 1
                            continue
                        }
                    }
                }
                i += 1
                continue
            }

            if ch == ")" {
                let innerSeq = seqStack.count > 1 ? seqStack.removeLast() : SeqScope()
                let parentTop = seqStack.count - 1

                if var popped = stack.popLast() {
                    popped.branches.append(popped.currentBranch)
                    if popped.hasInnerQuantifier, !stack.isEmpty {
                        stack[stack.count - 1].hasInnerQuantifier = true
                    }
                    if popped.hasWildcard, !stack.isEmpty {
                        stack[stack.count - 1].hasWildcard = true
                    }
                    if !stack.isEmpty {
                        let serialized = "(\(popped.branches.joined(separator: "|")))"
                        stack[stack.count - 1].currentBranch.append(serialized)
                    }

                    // 计算单原子组的字符域（用于识别 `(?:\w)+(?:\w)+` 等连续重复无界量词）
                    let branchAtoms = popped.branches.compactMap { parseBranchAtoms($0) }
                    if branchAtoms.count == popped.branches.count,
                       !branchAtoms.isEmpty,
                       branchAtoms.allSatisfy({ $0.count == 1 }) {
                        popped.singleAtomDomain = branchAtoms.reduce(CharDomain()) { acc, atoms in
                            acc.union(atoms[0])
                        }
                    }

                    if !popped.hasAlternation {
                        if let lead = innerSeq.leadingUnbounded,
                           let prev = seqStack[parentTop].prevUnbounded,
                           prev.overlaps(lead) {
                            return "检测到连续重叠的无界量词（可能导致多项式回溯 / ReDoS），已拦截该规则。"
                        }
                        seqStack[parentTop].lastUnbounded = innerSeq.lastUnbounded
                    } else {
                        seqStack[parentTop].lastUnbounded = nil
                    }

                    lastClosedGroup = popped
                } else {
                    lastClosedGroup = nil
                    seqStack[parentTop].lastUnbounded = nil
                }
                i += 1
                continue
            }

            if ch == "|" {
                if !stack.isEmpty {
                    stack[stack.count - 1].hasAlternation = true
                    let branch = stack[stack.count - 1].currentBranch
                    stack[stack.count - 1].branches.append(branch)
                    stack[stack.count - 1].currentBranch = ""
                }
                let top = seqStack.count - 1
                seqStack[top] = SeqScope()
                lastClosedGroup = nil
                i += 1
                continue
            }

            // 解析量词：`+`、`*`、`?`、`{m,}`、`{m,n}`
            if let quant = parseQuantifier(chars, at: i) {
                let top = seqStack.count - 1
                if quant.isRepeating {
                    if let closed = lastClosedGroup {
                        if closed.hasInnerQuantifier {
                            return "检测到嵌套量词（可能导致正则回溯爆炸 / ReDoS），已拦截该规则。"
                        }
                        if closed.hasAlternation && (closed.hasWildcard || hasOverlappingBranches(closed.branches)) {
                            return "检测到量化分组内存在重叠或全覆盖字符类分支（可能导致回溯爆炸 / ReDoS），已拦截该规则。"
                        }
                    }
                    for idx in stack.indices {
                        stack[idx].hasInnerQuantifier = true
                    }
                }

                if quant.isUnbounded && !quant.isPossessive {
                    let atomDomain = seqStack[top].lastAtom ?? lastClosedGroup?.singleAtomDomain
                    if let domain = atomDomain {
                        if let prev = seqStack[top].prevUnbounded, prev.overlaps(domain) {
                            return "检测到连续重叠的无界量词（可能导致多项式回溯 / ReDoS），已拦截该规则。"
                        }
                        seqStack[top].lastUnbounded = domain
                        if seqStack[top].lastAtomWasBranchStart {
                            seqStack[top].leadingUnbounded = domain
                        }
                    }
                } else {
                    seqStack[top].lastUnbounded = nil
                }

                seqStack[top].lastAtom = nil
                seqStack[top].prevUnbounded = nil
                lastClosedGroup = nil
                i = quant.nextIndex
                continue
            }

            if ch == "^" || ch == "$" {
                if !stack.isEmpty {
                    stack[stack.count - 1].currentBranch.append(ch)
                }
                resetSequenceAnchor()
                lastClosedGroup = nil
                i += 1
                continue
            }

            if ch == "." {
                if !stack.isEmpty {
                    stack[stack.count - 1].hasWildcard = true
                    stack[stack.count - 1].currentBranch.append(ch)
                }
                recordAtom(.dot)
            } else {
                if !stack.isEmpty {
                    stack[stack.count - 1].currentBranch.append(ch)
                }
                recordAtom(CharDomain.single(ch))
            }

            lastClosedGroup = nil
            i += 1
        }

        // 兜底检查紧邻重复的无界通配符：`.*.*` / `.+.+` / `.*.+` / `.+.*`
        let compact = pattern.replacingOccurrences(of: "?", with: "")
        if compact.contains(".*.*") || compact.contains(".+.+") || compact.contains(".*.+") || compact.contains(".+.*") {
            return "检测到连续无界通配量词（如 .*.*），存在回溯性能风险，已拦截该规则。"
        }

        return nil
    }

    /// 判断正则是否属于极度宽泛的全匹配模式（如 `.*`、`.+`、`(?s).*`、`[\s\S]+` 等）。
    public static func isOverlyBroadPattern(_ pattern: String) -> Bool {
        var core = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        // 剥离开头内联标志，如 (?s)、(?m)、(?is)
        while core.hasPrefix("(?"), let closeIdx = core.firstIndex(of: ")") {
            let inside = core[core.index(core.startIndex, offsetBy: 2)..<closeIdx]
            if !inside.isEmpty && inside.allSatisfy({ "imsxU-".contains($0) }) {
                core = String(core[core.index(after: closeIdx)...])
            } else {
                break
            }
        }
        // 剥离首尾锚点与最外层冗余括号
        while core.hasPrefix("^") { core.removeFirst() }
        while core.hasSuffix("$") { core.removeLast() }
        while core.hasPrefix("(") && core.hasSuffix(")") && !core.hasPrefix("(?") {
            let inner = String(core.dropFirst().dropLast())
            if !inner.contains("(") && !inner.contains(")") {
                core = inner
            } else {
                break
            }
        }

        let broadExact: Set<String> = [
            ".*", ".+", ".*?", ".+?",
            "[\\s\\S]*", "[\\s\\S]+", "[\\s\\S]*?", "[\\s\\S]+?",
            "[\\S\\s]*", "[\\S\\s]+", "[\\S\\s]*?", "[\\S\\s]+?",
            "[^\\x00]*", "[^\\x00]+",
            "[^\\0]*", "[^\\0]+"
        ]
        return broadExact.contains(core)
    }

    /// 严格解析 AI 返回的净化正则 JSON（自动剥离 Markdown 代码围栏）。
    public static func parseSuggestionJSON(
        _ raw: String
    ) throws -> (name: String, pattern: String, replacement: String, explanation: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if let fenceEnd = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<fenceEnd.lowerBound])
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start <= end {
            cleaned = String(cleaned[start...end])
        }

        guard let data = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pattern = obj["pattern"] as? String else {
            throw PureReadAIError.invalidResponse
        }

        let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? "AI 净化规则" : rawName
        let replacement = (obj["replacement"] as? String) ?? ""
        let explanation = (obj["explanation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (name, pattern, replacement, explanation)
    }

    private struct CharDomain: Sendable {
        var asciiLo: UInt64 = 0 // 0...63
        var asciiHi: UInt64 = 0 // 64...127
        var matchesNonASCIIWord = false
        var matchesNonASCIISpace = false
        var matchesNonASCIIOther = false
        var nonASCIILiterals: Set<Character> = []

        var isUniversal: Bool {
            asciiLo == ~UInt64(0)
                && asciiHi == ~UInt64(0)
                && matchesNonASCIIWord
                && matchesNonASCIISpace
                && matchesNonASCIIOther
        }

        mutating func addASCII(_ code: UInt8) {
            guard code < 128 else { return }
            if code < 64 {
                asciiLo |= (UInt64(1) << UInt64(code))
            } else {
                asciiHi |= (UInt64(1) << UInt64(code - 64))
            }
        }

        mutating func addASCIIRange(_ lo: UInt8, _ hi: UInt8) {
            guard lo <= hi else { return }
            for code in lo...min(hi, 127) {
                addASCII(code)
            }
        }

        mutating func addCharacter(_ ch: Character) {
            if let ascii = ch.asciiValue, ascii < 128 {
                addASCII(ascii)
            } else {
                nonASCIILiterals.insert(ch)
            }
        }

        mutating func addRange(_ start: Character, _ end: Character) {
            if let lo = start.asciiValue, let hi = end.asciiValue, lo <= hi, hi < 128 {
                addASCIIRange(lo, hi)
            } else {
                matchesNonASCIIWord = true
                matchesNonASCIIOther = true
            }
        }

        func union(_ other: CharDomain) -> CharDomain {
            CharDomain(
                asciiLo: asciiLo | other.asciiLo,
                asciiHi: asciiHi | other.asciiHi,
                matchesNonASCIIWord: matchesNonASCIIWord || other.matchesNonASCIIWord,
                matchesNonASCIISpace: matchesNonASCIISpace || other.matchesNonASCIISpace,
                matchesNonASCIIOther: matchesNonASCIIOther || other.matchesNonASCIIOther,
                nonASCIILiterals: nonASCIILiterals.union(other.nonASCIILiterals)
            )
        }

        func inverted() -> CharDomain {
            CharDomain(
                asciiLo: ~asciiLo,
                asciiHi: ~asciiHi,
                matchesNonASCIIWord: !matchesNonASCIIWord,
                matchesNonASCIISpace: !matchesNonASCIISpace,
                matchesNonASCIIOther: !matchesNonASCIIOther,
                nonASCIILiterals: []
            )
        }

        func overlaps(_ other: CharDomain) -> Bool {
            if (asciiLo & other.asciiLo) != 0 { return true }
            if (asciiHi & other.asciiHi) != 0 { return true }
            if matchesNonASCIIWord && other.matchesNonASCIIWord { return true }
            if matchesNonASCIISpace && other.matchesNonASCIISpace { return true }
            if matchesNonASCIIOther && other.matchesNonASCIIOther { return true }
            if !nonASCIILiterals.isDisjoint(with: other.nonASCIILiterals) { return true }
            if Self.literalsMatchBroad(nonASCIILiterals, in: other) { return true }
            if Self.literalsMatchBroad(other.nonASCIILiterals, in: self) { return true }
            return false
        }

        private static func literalsMatchBroad(_ literals: Set<Character>, in domain: CharDomain) -> Bool {
            guard !literals.isEmpty,
                  domain.matchesNonASCIIWord || domain.matchesNonASCIISpace || domain.matchesNonASCIIOther else {
                return false
            }
            for ch in literals {
                if ch.isWhitespace {
                    if domain.matchesNonASCIISpace { return true }
                } else if ch.isLetter || ch.isNumber {
                    if domain.matchesNonASCIIWord { return true }
                } else {
                    if domain.matchesNonASCIIOther { return true }
                }
            }
            return false
        }

        static func single(_ ch: Character) -> CharDomain {
            var d = CharDomain()
            d.addCharacter(ch)
            return d
        }

        static let digit: CharDomain = {
            var d = CharDomain()
            d.addASCIIRange(48, 57) // '0'...'9'
            return d
        }()

        static let word: CharDomain = {
            var d = CharDomain()
            d.addASCIIRange(48, 57)  // '0'...'9'
            d.addASCIIRange(65, 90)  // 'A'...'Z'
            d.addASCIIRange(97, 122) // 'a'...'z'
            d.addASCII(95)           // '_'
            d.matchesNonASCIIWord = true
            return d
        }()

        static let space: CharDomain = {
            var d = CharDomain()
            d.addASCII(9)  // \t
            d.addASCII(10) // \n
            d.addASCII(11) // \v
            d.addASCII(12) // \f
            d.addASCII(13) // \r
            d.addASCII(32) // ' '
            d.matchesNonASCIISpace = true
            return d
        }()

        static let dot: CharDomain = {
            var d = CharDomain(
                asciiLo: ~UInt64(0),
                asciiHi: ~UInt64(0),
                matchesNonASCIIWord: true,
                matchesNonASCIISpace: true,
                matchesNonASCIIOther: true
            )
            // 默认 `.` 不匹配换行 `\n` (10)
            d.asciiLo &= ~(UInt64(1) << 10)
            return d
        }()
    }

    private static func parseEscapeAtom(
        _ chars: [Character],
        startingAt index: Int
    ) -> (domain: CharDomain?, literalChar: Character?, isZeroWidthAnchor: Bool, nextIndex: Int) {
        guard index + 1 < chars.count else {
            return (CharDomain.single("\\"), "\\", false, index + 1)
        }
        let next = chars[index + 1]
        switch next {
        case "d":
            return (.digit, nil, false, index + 2)
        case "D":
            return (.digit.inverted(), nil, false, index + 2)
        case "w":
            return (.word, nil, false, index + 2)
        case "W":
            return (.word.inverted(), nil, false, index + 2)
        case "s":
            return (.space, nil, false, index + 2)
        case "S":
            return (.space.inverted(), nil, false, index + 2)
        case "b", "B", "A", "Z", "z", "G":
            return (nil, nil, true, index + 2)
        case "n":
            return (.single("\n"), "\n", false, index + 2)
        case "r":
            return (.single("\r"), "\r", false, index + 2)
        case "t":
            return (.single("\t"), "\t", false, index + 2)
        case "f":
            return (.single("\u{0C}"), "\u{0C}", false, index + 2)
        case "v":
            return (.single("\u{0B}"), "\u{0B}", false, index + 2)
        case "x":
            if index + 3 < chars.count,
               let value = UInt32(String(chars[(index + 2)...(index + 3)]), radix: 16),
               let scalar = UnicodeScalar(value) {
                let ch = Character(scalar)
                return (.single(ch), ch, false, index + 4)
            }
            return (.single("x"), "x", false, index + 2)
        case "u":
            if index + 5 < chars.count,
               let value = UInt32(String(chars[(index + 2)...(index + 5)]), radix: 16),
               let scalar = UnicodeScalar(value) {
                let ch = Character(scalar)
                return (.single(ch), ch, false, index + 6)
            }
            return (.single("u"), "u", false, index + 2)
        case "p", "P":
            if index + 2 < chars.count && chars[index + 2] == "{" {
                var j = index + 3
                while j < chars.count && chars[j] != "}" { j += 1 }
                let end = (j < chars.count) ? (j + 1) : (index + 2)
                let broad = CharDomain(
                    asciiLo: 0,
                    asciiHi: 0,
                    matchesNonASCIIWord: true,
                    matchesNonASCIISpace: false,
                    matchesNonASCIIOther: true
                )
                return (broad, nil, false, end)
            }
            return (.single(next), next, false, index + 2)
        case "1"..."9":
            return (nil, nil, false, index + 2)
        default:
            return (.single(next), next, false, index + 2)
        }
    }

    private static func parseCharClass(
        _ chars: [Character],
        startingAt openIndex: Int
    ) -> (domain: CharDomain, nextIndex: Int)? {
        guard openIndex < chars.count && chars[openIndex] == "[" else { return nil }
        var j = openIndex + 1
        var negated = false
        if j < chars.count && chars[j] == "^" {
            negated = true
            j += 1
        }
        var domain = CharDomain()
        var firstItem = true

        while j < chars.count {
            if chars[j] == "]" && !firstItem {
                return (negated ? domain.inverted() : domain, j + 1)
            }
            firstItem = false

            let startChar: Character?
            if chars[j] == "\\" {
                let esc = parseEscapeAtom(chars, startingAt: j)
                j = esc.nextIndex
                if let literal = esc.literalChar {
                    startChar = literal
                } else {
                    if let d = esc.domain {
                        domain = domain.union(d)
                    }
                    continue
                }
            } else {
                startChar = chars[j]
                j += 1
            }

            guard let c1 = startChar else { continue }
            if j + 1 < chars.count && chars[j] == "-" && chars[j + 1] != "]" {
                j += 1 // skip '-'
                let endChar: Character?
                if chars[j] == "\\" {
                    let escEnd = parseEscapeAtom(chars, startingAt: j)
                    j = escEnd.nextIndex
                    endChar = escEnd.literalChar
                } else {
                    endChar = chars[j]
                    j += 1
                }
                if let c2 = endChar {
                    domain.addRange(c1, c2)
                } else {
                    domain.addCharacter(c1)
                    domain.addCharacter("-")
                }
            } else {
                domain.addCharacter(c1)
            }
        }
        return nil
    }

    private static func parseBranchAtoms(_ branch: String) -> [CharDomain]? {
        let chars = Array(branch)
        var i = 0
        var atoms: [CharDomain] = []

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" {
                let esc = parseEscapeAtom(chars, startingAt: i)
                if !esc.isZeroWidthAnchor {
                    guard let d = esc.domain else { return nil }
                    atoms.append(d)
                }
                i = esc.nextIndex
                continue
            }
            if ch == "[" {
                guard let parsed = parseCharClass(chars, startingAt: i) else { return nil }
                atoms.append(parsed.domain)
                i = parsed.nextIndex
                continue
            }
            if ch == "(" {
                // 扁平化无分支的纯包裹括号，例如 `(?:a)` / `(\w)`
                if i + 2 < chars.count && chars[i + 1] == "?" && chars[i + 2] == ":" {
                    i += 3
                } else {
                    i += 1
                }
                continue
            }
            if ch == ")" {
                i += 1
                continue
            }
            if ch == "|" {
                return nil
            }
            if ch == "^" || ch == "$" {
                i += 1
                continue
            }
            if let quant = parseQuantifier(chars, at: i) {
                i = quant.nextIndex
                continue
            }
            if ch == "." {
                atoms.append(.dot)
            } else {
                atoms.append(.single(ch))
            }
            i += 1
        }
        return atoms
    }

    private static func parseQuantifier(
        _ chars: [Character],
        at index: Int
    ) -> (isRepeating: Bool, isUnbounded: Bool, isPossessive: Bool, nextIndex: Int)? {
        let ch = chars[index]
        if ch == "+" || ch == "*" {
            var next = index + 1
            var possessive = false
            if next < chars.count && (chars[next] == "?" || chars[next] == "+") {
                possessive = (chars[next] == "+")
                next += 1
            }
            return (true, true, possessive, next)
        }
        if ch == "?" {
            var next = index + 1
            var possessive = false
            if next < chars.count && (chars[next] == "?" || chars[next] == "+") {
                possessive = (chars[next] == "+")
                next += 1
            }
            return (false, false, possessive, next)
        }
        if ch == "{" {
            var j = index + 1
            var digits1 = ""
            while j < chars.count && chars[j].isNumber {
                digits1.append(chars[j])
                j += 1
            }
            guard !digits1.isEmpty, j < chars.count else { return nil }
            var hasComma = false
            var digits2 = ""
            if chars[j] == "," {
                hasComma = true
                j += 1
                while j < chars.count && chars[j].isNumber {
                    digits2.append(chars[j])
                    j += 1
                }
            }
            guard j < chars.count && chars[j] == "}" else { return nil }
            var next = j + 1
            var possessive = false
            if next < chars.count && (chars[next] == "?" || chars[next] == "+") {
                possessive = (chars[next] == "+")
                next += 1
            }
            let minCount = Int(digits1) ?? 0
            let isRepeating: Bool
            let isUnbounded: Bool
            if hasComma {
                if digits2.isEmpty {
                    isRepeating = true // `{m,}` 无上界
                    isUnbounded = true
                } else {
                    let maxCount = Int(digits2) ?? 0
                    isRepeating = maxCount >= 2
                    isUnbounded = false
                }
            } else {
                isRepeating = minCount >= 2
                isUnbounded = false
            }
            return (isRepeating, isUnbounded, possessive, next)
        }
        return nil
    }

    private static func hasOverlappingBranches(_ branches: [String]) -> Bool {
        let nonEmpty = branches.filter { !$0.isEmpty }
        guard nonEmpty.count >= 2 else { return false }

        // 1. 字面量前缀重叠检测（如 `(a|aa)+`）
        for i in 0..<nonEmpty.count {
            for j in (i + 1)..<nonEmpty.count {
                let a = nonEmpty[i]
                let b = nonEmpty[j]
                if a == b || a.hasPrefix(b) || b.hasPrefix(a) {
                    return true
                }
            }
        }

        // 2. 字符类/原子语义重叠与全域互补检测（如 `(\w|\d)+`、`([a-z]|[a-z0-9])+`、`(\s|\S)+`）
        let parsed = nonEmpty.map { parseBranchAtoms($0) }
        var singleAtomUnion = CharDomain()
        var singleAtomCount = 0

        for atoms in parsed {
            if let atoms, atoms.count == 1 {
                singleAtomUnion = singleAtomUnion.union(atoms[0])
                singleAtomCount += 1
            }
        }
        if singleAtomCount >= 2 && singleAtomUnion.isUniversal {
            return true
        }

        for i in 0..<parsed.count {
            guard let atomsA = parsed[i], !atomsA.isEmpty else { continue }
            for j in (i + 1)..<parsed.count {
                guard let atomsB = parsed[j], !atomsB.isEmpty else { continue }
                let minLen = min(atomsA.count, atomsB.count)
                var allOverlap = true
                for k in 0..<minLen {
                    if !atomsA[k].overlaps(atomsB[k]) {
                        allOverlap = false
                        break
                    }
                }
                if allOverlap {
                    return true
                }
            }
        }
        return false
    }
}

extension PureReadAIService {
    /// 基于读者框选的脏文本与当前章节样本，调用快速模型生成精准净化正则并经本地安全校验。
    public func suggestPurificationRegex(
        selectedText: String,
        chapterText: String,
        bookTitle: String,
        bookUrl: String? = nil
    ) async throws -> PureReadAIRegexSuggestion {
        let cleanSelected = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSelected.isEmpty else {
            throw PureReadAIError.invalidResponse
        }

        let excerpt = Self.extractContextWindow(around: cleanSelected, in: chapterText, maxChars: 2400)
        let systemPrompt = """
        你是中文电子书正文净化正则专家。你的任务是根据读者选中的广告、水印、防盗提示或乱码片段，生成一条精准、安全、适用于 ICU / NSRegularExpression 的净化正则表达式。
        严格要求：
        1. 仅输出纯 JSON 对象，禁止输出任何解释性前后缀；JSON 必须且仅包含以下 4 个字符串键：
           {"name": "简短规则名", "pattern": "正则表达式", "replacement": "替换内容（通常为空字符串）", "explanation": "一句话说明"}
        2. 禁止使用过于宽泛的模式（如 .*、.+、[\\s\\S]+）和嵌套量词（如 (.+)+、(\\w+)+）。
        3. 正则必须仅匹配脏内容本身，避免误伤正常小说正文；如存在变体数字/域名，可用限定范围字符类（如 [a-zA-Z0-9.-]{3,40}）精准匹配。
        """

        let userPrompt = """
        书籍：《\(bookTitle)》
        读者选中的待净化文本：
        \(String(cleanSelected.prefix(600)))

        所在章节正文样本：
        \(excerpt)

        请返回严格 JSON。
        """

        let raw = try await sendRawMessages(
            system: systemPrompt,
            user: userPrompt,
            taskKind: "AI 净化规则生成",
            useFastModel: true,
            feature: nil,
            isBackground: false,
            temperature: 0.1,
            bookUrl: bookUrl,
            bookTitle: bookTitle
        )

        let parsed = try PureReadAIRegexValidator.parseSuggestionJSON(raw)
        return PureReadAIRegexValidator.evaluate(
            pattern: parsed.pattern,
            replacement: parsed.replacement,
            sampleText: chapterText,
            name: parsed.name,
            explanation: parsed.explanation
        )
    }

    private nonisolated static func extractContextWindow(
        around selected: String,
        in chapterText: String,
        maxChars: Int
    ) -> String {
        guard chapterText.count > maxChars else { return chapterText }
        if let range = chapterText.range(of: selected) {
            let half = maxChars / 2
            let lower = chapterText.index(range.lowerBound, offsetBy: -half, limitedBy: chapterText.startIndex) ?? chapterText.startIndex
            let upper = chapterText.index(lower, offsetBy: maxChars, limitedBy: chapterText.endIndex) ?? chapterText.endIndex
            return String(chapterText[lower..<upper])
        }
        return String(chapterText.prefix(maxChars))
    }
}
