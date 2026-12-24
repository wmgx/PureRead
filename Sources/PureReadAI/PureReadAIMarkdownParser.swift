import Foundation

// MARK: - 高容错中文大模型 Markdown 解析器

public struct PureReadAIMarkdownInlineStyle: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let bold = PureReadAIMarkdownInlineStyle(rawValue: 1 << 0)
    public static let italic = PureReadAIMarkdownInlineStyle(rawValue: 1 << 1)
    public static let strikethrough = PureReadAIMarkdownInlineStyle(rawValue: 1 << 2)
    public static let code = PureReadAIMarkdownInlineStyle(rawValue: 1 << 3)
}

public struct PureReadAIMarkdownInlineRun: Equatable, Hashable, Sendable {
    public var text: String
    public var style: PureReadAIMarkdownInlineStyle
    public var linkURL: String?

    public init(text: String, style: PureReadAIMarkdownInlineStyle = [], linkURL: String? = nil) {
        self.text = text
        self.style = style
        self.linkURL = linkURL
    }
}

public enum PureReadAIMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, runs: [PureReadAIMarkdownInlineRun])
    case paragraph(runs: [PureReadAIMarkdownInlineRun])
    case listItem(indent: Int, marker: String, checked: Bool?, runs: [PureReadAIMarkdownInlineRun])
    case blockquote(paragraphs: [[PureReadAIMarkdownInlineRun]])
    case codeBlock(language: String?, code: String)
    case table(headers: [[PureReadAIMarkdownInlineRun]], rows: [[[PureReadAIMarkdownInlineRun]]])
    case divider
}

/// 向后兼容简称别名，便于调用 `PureReadMarkdownParser.plainPreviewText(_:)`。
public typealias PureReadMarkdownParser = PureReadAIMarkdownParser

/// 专为中文大语言模型输出定制的高容错 Markdown 解析器：
/// 正确处理中文标点紧贴 `**加粗**`（如 `**《庆余年》**的`）、`###无空格标题`、`1.紧接中文` / `1、列表`、
/// GFM 管道表格、多行引用块、围栏代码块、任务清单、HTML `<br>`/`<strong>` 与外层 ` ```markdown ` 包装。
public enum PureReadAIMarkdownParser {
    private static let brRegex = try? NSRegularExpression(pattern: #"(?i)<br\s*/?>"#)
    private static let inlineHTMLRules: [(regex: NSRegularExpression, template: String)] = {
        let raw: [(String, String)] = [
            (#"(?is)<\s*(?:strong|b)\s*>(.*?)<\s*/\s*(?:strong|b)\s*>"#, "**$1**"),
            (#"(?is)<\s*(?:em|i)\s*>(.*?)<\s*/\s*(?:em|i)\s*>"#, "*$1*"),
            (#"(?is)<\s*(?:del|s)\s*>(.*?)<\s*/\s*(?:del|s)\s*>"#, "~~$1~~"),
            (#"(?is)<\s*code\s*>(.*?)<\s*/\s*code\s*>"#, "`$1`")
        ]
        return raw.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, template)
        }
    }()

    private final class ParsedBlocksBox: NSObject {
        let blocks: [PureReadAIMarkdownBlock]
        init(_ blocks: [PureReadAIMarkdownBlock]) { self.blocks = blocks }
    }

    private nonisolated(unsafe) static let parseCache: NSCache<NSString, ParsedBlocksBox> = {
        let cache = NSCache<NSString, ParsedBlocksBox>()
        cache.countLimit = 128
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    private nonisolated(unsafe) static let plainPreviewCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 256
        cache.totalCostLimit = 512_000
        return cache
    }()

    private static let residualLinkRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[([^\]]+)\]\((?:pureread|https?)://[^)\s]+\)"#
    )

    public static func parse(_ raw: String) -> [PureReadAIMarkdownBlock] {
        let cacheKey = raw as NSString
        if let cached = parseCache.object(forKey: cacheKey) {
            return cached.blocks
        }
        let normalized = unwrapOuterMarkdownFenceIfNeeded(
            raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        )
        let preprocessed = replaceHTMLBreaksOutsideCodeFences(normalized)
        let lines = preprocessed.components(separatedBy: "\n")

        var blocks: [PureReadAIMarkdownBlock] = []
        var paragraphBuffer: [String] = []
        var index = 0

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n")
            let runs = parseInline(preprocessInlineHTML(joined))
            if !runs.isEmpty {
                blocks.append(.paragraph(runs: runs))
            }
            paragraphBuffer.removeAll()
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. 空行
            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            // 2. 围栏代码块（``` 或 ~~~）
            if let fence = parseCodeFenceStart(trimmed) {
                flushParagraph()
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if isClosingFence(candidate, marker: fence.marker, minLength: fence.length) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                let code = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !code.isEmpty {
                    blocks.append(.codeBlock(language: fence.language, code: code))
                }
                continue
            }

            // 3. 分割线
            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                index += 1
                continue
            }

            // 4. GFM 管道表格（表头 + 分隔行）
            if index + 1 < lines.count,
               line.contains("|"),
               let headerCells = parseTableRow(trimmed),
               isTableSeparatorRow(lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                flushParagraph()
                let colCount = headerCells.count
                let parsedHeaders = headerCells.map { parseInline(preprocessInlineHTML($0)) }
                var parsedRows: [[[PureReadAIMarkdownInlineRun]]] = []
                index += 2
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowTrimmed.isEmpty, rowTrimmed.contains("|"), !isTableSeparatorRow(rowTrimmed),
                          var cells = parseTableRow(rowTrimmed) else {
                        break
                    }
                    if cells.count < colCount {
                        cells.append(contentsOf: repeatElement("", count: colCount - cells.count))
                    } else if cells.count > colCount {
                        cells = Array(cells.prefix(colCount))
                    }
                    parsedRows.append(cells.map { parseInline(preprocessInlineHTML($0)) })
                    index += 1
                }
                blocks.append(.table(headers: parsedHeaders, rows: parsedRows))
                continue
            }

            // 5. 标题（支持 `##+无空格` 与 `**### 标题**`）
            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, runs: parseInline(preprocessInlineHTML(heading.text))))
                index += 1
                continue
            }

            // 6. 引用块（合并连续 `>` 行）
            if isBlockquoteLine(trimmed) {
                flushParagraph()
                var quoteParagraphs: [[PureReadAIMarkdownInlineRun]] = []
                var currentQuoteLines: [String] = []
                while index < lines.count {
                    let qTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard isBlockquoteLine(qTrimmed) else { break }
                    let stripped = stripBlockquotePrefix(qTrimmed)
                    if stripped.isEmpty {
                        if !currentQuoteLines.isEmpty {
                            let runs = parseInline(preprocessInlineHTML(currentQuoteLines.joined(separator: "\n")))
                            if !runs.isEmpty { quoteParagraphs.append(runs) }
                            currentQuoteLines.removeAll()
                        }
                    } else {
                        currentQuoteLines.append(stripped)
                    }
                    index += 1
                }
                if !currentQuoteLines.isEmpty {
                    let runs = parseInline(preprocessInlineHTML(currentQuoteLines.joined(separator: "\n")))
                    if !runs.isEmpty { quoteParagraphs.append(runs) }
                }
                if !quoteParagraphs.isEmpty {
                    blocks.append(.blockquote(paragraphs: quoteParagraphs))
                }
                continue
            }

            // 7. 列表项（有序/无序/任务清单，支持缩进与中文紧接）
            if let listItem = parseListItem(line) {
                flushParagraph()
                blocks.append(.listItem(
                    indent: listItem.indent,
                    marker: listItem.marker,
                    checked: listItem.checked,
                    runs: parseInline(preprocessInlineHTML(listItem.text))
                ))
                index += 1
                continue
            }

            // 8. 普通正文行
            paragraphBuffer.append(line)
            index += 1
        }

        flushParagraph()
        parseCache.setObject(ParsedBlocksBox(blocks), forKey: cacheKey, cost: max(1, raw.utf8.count))
        return blocks
    }

    /// 剥离 `#`、`**`、`*`、`~~`、`` ` ``、`[文本](pureread://...)`、引用符及围栏等 Markdown 符号，
    /// 输出干净的单段纯文本，专供 2~3 行折叠摘要卡片使用。
    public static func plainPreviewText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cacheKey = trimmed as NSString
        if let cached = plainPreviewCache.object(forKey: cacheKey) {
            return cached as String
        }

        let blocks = parse(trimmed)
        var segments: [String] = []
        segments.reserveCapacity(blocks.count)

        func flattenRuns(_ runs: [PureReadAIMarkdownInlineRun]) -> String {
            runs.map(\.text).joined()
        }

        for block in blocks {
            switch block {
            case .heading(_, let runs):
                let s = flattenRuns(runs).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { segments.append(s) }
            case .paragraph(let runs):
                let s = flattenRuns(runs).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { segments.append(s) }
            case .listItem(_, _, let checked, let runs):
                let body = flattenRuns(runs).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    if let checked {
                        segments.append((checked ? "☑ " : "☐ ") + body)
                    } else {
                        segments.append(body)
                    }
                }
            case .blockquote(let paragraphs):
                let joined = paragraphs.map(flattenRuns)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !joined.isEmpty { segments.append(joined) }
            case .codeBlock(_, let code):
                let collapsed = code.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !collapsed.isEmpty { segments.append(collapsed) }
            case .table(let headers, let rows):
                let headerLine = headers.map(flattenRuns).filter { !$0.isEmpty }.joined(separator: " · ")
                if !headerLine.isEmpty { segments.append(headerLine) }
                for row in rows.prefix(2) {
                    let rowLine = row.map(flattenRuns).filter { !$0.isEmpty }.joined(separator: " · ")
                    if !rowLine.isEmpty { segments.append(rowLine) }
                }
            case .divider:
                continue
            }
        }

        var result = segments.joined(separator: " ")
        // 兜底清除流式半截或未闭合的残留 Markdown 标记（如残余 **、[文字](pureread://...)、行首 #）
        if result.contains("]("), let linkRegex = residualLinkRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = linkRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        result = result
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "`", with: "")

        // 折叠连续换行与多余空白
        let compact = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        plainPreviewCache.setObject(compact as NSString, forKey: cacheKey, cost: max(1, compact.utf8.count))
        return compact
    }

    // MARK: - 行内解析（中文标点安全）

    public static func parseInline(_ source: String, baseStyle: PureReadAIMarkdownInlineStyle = []) -> [PureReadAIMarkdownInlineRun] {
        guard !source.isEmpty else { return [] }
        var runs: [PureReadAIMarkdownInlineRun] = []
        var buffer = ""
        var i = source.startIndex

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            appendRun(PureReadAIMarkdownInlineRun(text: buffer, style: baseStyle), to: &runs)
            buffer.removeAll()
        }

        while i < source.endIndex {
            let ch = source[i]

            // 1. 反斜杠转义
            if ch == "\\" {
                let nextIdx = source.index(after: i)
                if nextIdx < source.endIndex, "*_~`[]()#>-|\\".contains(source[nextIdx]) {
                    buffer.append(source[nextIdx])
                    i = source.index(after: nextIdx)
                    continue
                }
            }

            // 2. 行内代码（`...` 或 ``...``）
            if ch == "`" {
                let tickCount = countRepeating(ch, in: source, from: i)
                let contentStart = source.index(i, offsetBy: tickCount)
                let delimiter = String(repeating: "`", count: tickCount)
                if let closeRange = source.range(of: delimiter, range: contentStart..<source.endIndex) {
                    let codeText = String(source[contentStart..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !codeText.isEmpty {
                        flushBuffer()
                        appendRun(PureReadAIMarkdownInlineRun(text: codeText, style: baseStyle.union(.code)), to: &runs)
                        i = closeRange.upperBound
                        continue
                    }
                }
            }

            // 3. 链接 [label](destination)
            if ch == "[", let parsedLink = parseLink(in: source, from: i) {
                flushBuffer()
                let innerRuns = parseInline(parsedLink.label, baseStyle: baseStyle)
                for inner in innerRuns {
                    appendRun(
                        PureReadAIMarkdownInlineRun(text: inner.text, style: inner.style, linkURL: parsedLink.destination),
                        to: &runs
                    )
                }
                i = parsedLink.nextIndex
                continue
            }

            // 4. 删除线 ~~...~~
            if ch == "~", source[i...].hasPrefix("~~") {
                let contentStart = source.index(i, offsetBy: 2)
                if let closeRange = source.range(of: "~~", range: contentStart..<source.endIndex) {
                    let inner = String(source[contentStart..<closeRange.lowerBound])
                    if !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        flushBuffer()
                        let nested = parseInline(inner, baseStyle: baseStyle.union(.strikethrough))
                        for item in nested { appendRun(item, to: &runs) }
                        i = closeRange.upperBound
                        continue
                    }
                }
            }

            // 5. 强调（* / _）
            if ch == "*" || ch == "_" {
                let runCount = countRepeating(ch, in: source, from: i)
                if ch == "_" {
                    let prevIsWord = i > source.startIndex && isASCIIWord(source[source.index(before: i)])
                    if prevIsWord {
                        buffer.append(ch)
                        i = source.index(after: i)
                        continue
                    }
                }

                let widthsToTry = runCount >= 3 ? [3, 2, 1] : (runCount == 2 ? [2, 1] : [1])
                var matched = false
                for width in widthsToTry {
                    let delim = String(repeating: ch, count: width)
                    let contentStart = source.index(i, offsetBy: width)
                    guard contentStart < source.endIndex else { continue }
                    if width == 1, source[contentStart].isWhitespace {
                        continue
                    }
                    if let closeRange = findClosingDelimiter(
                        delim,
                        width: width,
                        in: source,
                        from: contentStart,
                        isUnderscore: ch == "_"
                    ) {
                        let rawInner = String(source[contentStart..<closeRange.lowerBound])
                        let trimmedInner = width >= 2 ? rawInner.trimmingCharacters(in: .whitespaces) : rawInner
                        guard !trimmedInner.isEmpty else { continue }

                        flushBuffer()
                        var nextStyle = baseStyle
                        if width == 3 {
                            nextStyle.formUnion([.bold, .italic])
                        } else if width == 2 {
                            nextStyle.insert(.bold)
                        } else {
                            nextStyle.insert(.italic)
                        }
                        let nested = parseInline(trimmedInner, baseStyle: nextStyle)
                        for item in nested { appendRun(item, to: &runs) }
                        i = closeRange.upperBound
                        matched = true
                        break
                    }
                }
                if matched { continue }
            }

            buffer.append(ch)
            i = source.index(after: i)
        }

        flushBuffer()
        return runs
    }

    // MARK: - 辅助解析函数

    private static func appendRun(_ run: PureReadAIMarkdownInlineRun, to runs: inout [PureReadAIMarkdownInlineRun]) {
        guard !run.text.isEmpty else { return }
        if var last = runs.last, last.style == run.style, last.linkURL == run.linkURL {
            last.text += run.text
            runs[runs.count - 1] = last
        } else {
            runs.append(run)
        }
    }

    private static func unwrapOuterMarkdownFenceIfNeeded(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return text }
        let lines = trimmed.components(separatedBy: "\n")
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces).lowercased() else { return text }
        guard first == "```markdown" || first == "```md" else { return text }
        var inner = Array(lines.dropFirst())
        if let last = inner.last?.trimmingCharacters(in: .whitespaces), last == "```" {
            inner.removeLast()
        }
        return inner.joined(separator: "\n")
    }

    private static func replaceHTMLBreaksOutsideCodeFences(_ text: String) -> String {
        guard text.contains("<") else { return text }
        let lines = text.components(separatedBy: "\n")
        var inFence = false
        var fenceMarker: Character = "`"
        var result: [String] = []
        result.reserveCapacity(lines.count)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = parseCodeFenceStart(trimmed), !inFence {
                inFence = true
                fenceMarker = fence.marker
                result.append(line)
                continue
            } else if inFence, isClosingFence(trimmed, marker: fenceMarker, minLength: 3) {
                inFence = false
                result.append(line)
                continue
            }
            if !inFence, let brRegex {
                let ns = line as NSString
                let replaced = brRegex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "\n")
                result.append(replaced)
            } else {
                result.append(line)
            }
        }
        return result.joined(separator: "\n")
    }

    private static func preprocessInlineHTML(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var working = text
        for rule in inlineHTMLRules {
            let ns = working as NSString
            working = rule.regex.stringByReplacingMatches(in: working, range: NSRange(location: 0, length: ns.length), withTemplate: rule.template)
        }
        return working
    }

    private static func parseCodeFenceStart(_ trimmed: String) -> (marker: Character, length: Int, language: String?)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = countRepeating(first, in: trimmed, from: trimmed.startIndex)
        guard count >= 3 else { return nil }
        let rest = trimmed[trimmed.index(trimmed.startIndex, offsetBy: count)...].trimmingCharacters(in: .whitespaces)
        if first == "`", rest.contains("`") { return nil }
        return (first, count, rest.isEmpty ? nil : rest)
    }

    private static func isClosingFence(_ trimmed: String, marker: Character, minLength: Int) -> Bool {
        guard let first = trimmed.first, first == marker else { return false }
        let count = countRepeating(first, in: trimmed, from: trimmed.startIndex)
        guard count >= minLength else { return false }
        return trimmed[trimmed.index(trimmed.startIndex, offsetBy: count)...].trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, ["-", "*", "_", "—"].contains(first) else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var candidate = trimmed
        if candidate.hasPrefix("**") && candidate.hasSuffix("**") && candidate.count > 4 {
            let inner = String(candidate.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            if inner.hasPrefix("#") {
                candidate = inner
            }
        }
        var level = 0
        var idx = candidate.startIndex
        while idx < candidate.endIndex && candidate[idx] == "#" && level < 6 {
            level += 1
            idx = candidate.index(after: idx)
        }
        guard level > 0, idx < candidate.endIndex else { return nil }
        let hasSpaceAfterHashes = candidate[idx].isWhitespace
        guard hasSpaceAfterHashes || level >= 2 else { return nil }
        var content = candidate[idx...].trimmingCharacters(in: .whitespaces)
        while content.hasSuffix("#") && content.count > 1 {
            let withoutLast = content.dropLast()
            if withoutLast.last?.isWhitespace == true || withoutLast.last == "#" {
                content = withoutLast.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !content.isEmpty else { return nil }
        return (level, content)
    }

    private static func isBlockquoteLine(_ trimmed: String) -> Bool {
        trimmed == ">" || trimmed.hasPrefix(">")
    }

    private static func stripBlockquotePrefix(_ trimmed: String) -> String {
        guard trimmed.hasPrefix(">") else { return trimmed }
        var rest = trimmed.dropFirst()
        if rest.first == " " {
            rest = rest.dropFirst()
        }
        return String(rest)
    }

    private static func parseListItem(_ line: String) -> (indent: Int, marker: String, checked: Bool?, text: String)? {
        var leadingSpaces = 0
        var idx = line.startIndex
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            leadingSpaces += (line[idx] == "\t" ? 2 : 1)
            idx = line.index(after: idx)
        }
        let indent = min(leadingSpaces / 2, 3)
        let rest = String(line[idx...])
        guard !rest.isEmpty else { return nil }

        for boxPrefix in ["- [ ] ", "* [ ] ", "+ [ ] "] {
            if rest.hasPrefix(boxPrefix) {
                let body = String(rest.dropFirst(boxPrefix.count)).trimmingCharacters(in: .whitespaces)
                return body.isEmpty ? nil : (indent, "•", false, body)
            }
        }
        for checkedPrefix in ["- [x] ", "- [X] ", "* [x] ", "* [X] ", "+ [x] ", "+ [X] "] {
            if rest.hasPrefix(checkedPrefix) {
                let body = String(rest.dropFirst(checkedPrefix.count)).trimmingCharacters(in: .whitespaces)
                return body.isEmpty ? nil : (indent, "•", true, body)
            }
        }

        for prefix in ["- ", "* ", "+ ", "• ", "· "] {
            if rest.hasPrefix(prefix) {
                let body = String(rest.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return body.isEmpty ? nil : (indent, "•", nil, body)
            }
        }
        if rest.hasPrefix("-"), rest.count >= 2 {
            let afterDash = rest[rest.index(after: rest.startIndex)]
            if afterDash != "-", !afterDash.isNumber, !afterDash.isWhitespace {
                let body = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
                return body.isEmpty ? nil : (indent, "•", nil, body)
            }
        }

        var numEnd = rest.startIndex
        var digitCount = 0
        while numEnd < rest.endIndex && rest[numEnd].isNumber && digitCount < 4 {
            numEnd = rest.index(after: numEnd)
            digitCount += 1
        }
        if digitCount > 0, digitCount <= 3, numEnd < rest.endIndex {
            let sep = rest[numEnd]
            if sep == "." || sep == "、" || sep == ")" {
                let afterSep = rest.index(after: numEnd)
                if afterSep < rest.endIndex {
                    let nextChar = rest[afterSep]
                    let validFollow = nextChar.isWhitespace || sep == "、" || !nextChar.isNumber
                    let isPermissiveNoSpace = nextChar.unicodeScalars.first.map { $0.value > 0x2E00 } ?? false
                    if nextChar.isWhitespace || sep == "、" || (validFollow && isPermissiveNoSpace) {
                        let body = String(rest[afterSep...]).trimmingCharacters(in: .whitespaces)
                        if !body.isEmpty {
                            let marker = String(rest[..<numEnd]) + (sep == "、" ? "、" : ".")
                            return (indent, marker, nil, body)
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func parseTableRow(_ trimmed: String) -> [String]? {
        guard trimmed.contains("|") else { return nil }
        var working = trimmed
        if working.hasPrefix("|") { working.removeFirst() }
        if working.hasSuffix("|") { working.removeLast() }
        let cells = working.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.count >= 2 ? cells : nil
    }

    private static func isTableSeparatorRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        var working = trimmed
        if working.hasPrefix("|") { working.removeFirst() }
        if working.hasSuffix("|") { working.removeLast() }
        let parts = working.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { cell in
            guard !cell.isEmpty else { return false }
            var stripped = cell
            if stripped.hasPrefix(":") { stripped.removeFirst() }
            if stripped.hasSuffix(":") { stripped.removeLast() }
            return stripped.count >= 2 && stripped.allSatisfy { $0 == "-" }
        }
    }

    private static func parseLink(in source: String, from start: String.Index) -> (label: String, destination: String, nextIndex: String.Index)? {
        let afterOpenBracket = source.index(after: start)
        guard afterOpenBracket < source.endIndex else { return nil }
        guard let closeBracket = source[afterOpenBracket...].firstIndex(of: "]") else { return nil }
        let label = String(source[afterOpenBracket..<closeBracket])
        guard !label.isEmpty, !label.contains("\n") else { return nil }
        let afterBracket = source.index(after: closeBracket)
        guard afterBracket < source.endIndex, source[afterBracket] == "(" else { return nil }
        let urlStart = source.index(after: afterBracket)
        guard urlStart < source.endIndex,
              let closeParen = source[urlStart...].firstIndex(of: ")") else { return nil }
        let destination = String(source[urlStart..<closeParen]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty, !destination.contains("\n") else { return nil }
        return (label, destination, source.index(after: closeParen))
    }

    private static func findClosingDelimiter(
        _ delim: String,
        width: Int,
        in source: String,
        from start: String.Index,
        isUnderscore: Bool
    ) -> Range<String.Index>? {
        var searchStart = start
        while searchStart < source.endIndex {
            guard let range = source.range(of: delim, range: searchStart..<source.endIndex) else {
                return nil
            }
            if range.lowerBound > source.startIndex, source[source.index(before: range.lowerBound)] == "\\" {
                searchStart = range.upperBound
                continue
            }
            if width == 1, range.lowerBound > start, source[source.index(before: range.lowerBound)].isWhitespace {
                searchStart = range.upperBound
                continue
            }
            if isUnderscore, range.upperBound < source.endIndex, isASCIIWord(source[range.upperBound]) {
                searchStart = range.upperBound
                continue
            }
            return range
        }
        return nil
    }

    private static func countRepeating(_ ch: Character, in source: String, from start: String.Index) -> Int {
        var count = 0
        var idx = start
        while idx < source.endIndex && source[idx] == ch {
            count += 1
            idx = source.index(after: idx)
        }
        return count
    }

    private static func isASCIIWord(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }
}
