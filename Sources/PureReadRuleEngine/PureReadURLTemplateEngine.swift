import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
#endif

/// PureRead URL 模板构造器：
/// - 展开 `{{key}}`、`{{page}}` 占位符，并按目标 `charset`（UTF-8 / GBK / GB2312 / Big5）做百分号编码；
/// - 宽容解析尾随请求配置 JSON（兼容单引号、无引号键、中文引号、尾逗号及对象型 `body`）；
/// - 自动补全相对 URL 并绑定书源作用域 `scopeID`。
public enum PureReadURLTemplateEngine {
    public static func buildRequest(
        template: String,
        baseUrl: String,
        scopeID: String? = nil,
        key: String? = nil,
        page: Int = 1,
        defaultHeaders: [String: String] = [:]
    ) throws -> PureReadHTTPRequest {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PureReadRuleError.malformedRule("请求模板为空")
        }

        let (rawPath, optionsJSON) = splitTemplateAndOptions(trimmed)
        let opts = optionsJSON.flatMap(parseLenientJSONObject)

        let requestedCharset: String? = {
            if let cs = opts?["charset"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), !cs.isEmpty {
                return cs
            }
            return nil
        }()
        let targetEncoding = requestedCharset.flatMap(PureReadTextDecoder.encoding(named:)) ?? .utf8

        let encodedKey = percentEncode(key ?? "", encoding: targetEncoding)
        let expandedPath = expandPageAngleBrackets(in: rawPath, page: page)
            .replacingOccurrences(of: "{{key}}", with: encodedKey)
            .replacingOccurrences(of: "{{page}}", with: String(page))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanBase = baseUrl.split(separator: "#", maxSplits: 1).first.map(String.init) ?? baseUrl
        let base = URL(string: cleanBase) ?? URL(string: baseUrl)
        guard let resolvedURL = URL(string: expandedPath, relativeTo: base)?.absoluteURL else {
            throw PureReadRuleError.malformedRule("无法解析目标 URL：\(expandedPath)")
        }

        var urlRequest = URLRequest(url: resolvedURL)
        urlRequest.httpMethod = "GET"
        for (hKey, hVal) in defaultHeaders {
            urlRequest.setValue(hVal, forHTTPHeaderField: hKey)
        }

        var followRedirects = true
        var timeoutOverride: TimeInterval?
        var useWebView = false
        var webViewDelaySeconds: TimeInterval?
        var webJs: String?

        if let opts {
            if let method = opts["method"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
               !method.isEmpty {
                urlRequest.httpMethod = method
            }

            // 先应用单条请求自定义 headers，使其优先级高于书源默认头，并可供 body 判断 Content-Type
            if let headerVal = opts["headers"] {
                applyHeadersValue(headerVal, to: &urlRequest)
            }

            if let bodyVal = opts["body"] {
                applyBodyValue(
                    bodyVal,
                    key: key ?? "",
                    page: page,
                    requestedCharset: requestedCharset,
                    encoding: targetEncoding,
                    to: &urlRequest
                )
            }

            if let follow = opts["followRedirects"]?.boolValue {
                followRedirects = follow
            }
            if let rawTimeout = opts["timeout"]?.doubleValue, rawTimeout > 0 {
                let seconds = rawTimeout > 1000 ? rawTimeout / 1000.0 : rawTimeout
                let clamped = min(max(1, seconds), 60)
                timeoutOverride = clamped
                urlRequest.timeoutInterval = clamped
            }
            if let wv = opts["webView"]?.boolValue {
                useWebView = wv
            } else if let wvStr = opts["webView"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                      !wvStr.isEmpty, wvStr.lowercased() != "false", wvStr != "0" {
                useWebView = true
            }
            if let delayRaw = opts["webViewDelayTime"]?.doubleValue, delayRaw > 0 {
                webViewDelaySeconds = min(delayRaw > 100 ? delayRaw / 1000.0 : delayRaw, 15)
            }
            if let jsOpt = (opts["webJs"] ?? opts["js"])?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
               !jsOpt.isEmpty {
                webJs = jsOpt
            }
        }

        return PureReadHTTPRequest(
            urlRequest: urlRequest,
            scopeID: scopeID ?? baseUrl,
            requestedCharset: requestedCharset,
            followRedirects: followRedirects,
            timeoutOverride: timeoutOverride,
            useWebView: useWebView,
            webViewDelaySeconds: webViewDelaySeconds,
            webJs: webJs
        )
    }

    public static func resolveURL(_ raw: String, relativeTo baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let (rawPath, optionsJSON) = splitTemplateAndOptions(trimmed)
        let cleanBase = baseUrl.split(separator: "#", maxSplits: 1).first.map(String.init) ?? baseUrl
        let resolvedPath: String
        if let base = URL(string: cleanBase) ?? URL(string: baseUrl),
           let resolved = URL(string: rawPath, relativeTo: base)?.absoluteURL {
            resolvedPath = resolved.absoluteString
        } else {
            resolvedPath = rawPath
        }
        if let optionsJSON {
            return "\(resolvedPath),\(optionsJSON)"
        }
        return resolvedPath
    }

    /// 按指定字符集（支持 UTF-8、GBK/GB2312/GB18030、Big5 等）做 RFC 3986 百分号编码。
    public static func percentEncode(_ string: String, encoding: String.Encoding = .utf8) -> String {
        let data = string.data(using: encoding) ?? Data(string.utf8)
        var out = String()
        out.reserveCapacity(data.count * 3)
        for byte in data {
            let isUnreserved =
                (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D // -
                || byte == 0x2E // .
                || byte == 0x5F // _
                || byte == 0x7E // ~
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    /// 宽容解析 Legado 风格 JSON / JS 对象字面量（兼容单引号、无引号键、智能引号、尾逗号与未加引号的 `{{key}}` / `{{page}}`）。
    public static func parseLenientJSONObject(_ raw: String) -> [String: PureJSONValue]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return nil }
        if case .object(let dict) = try? PureJSONValue.decode(string: trimmed) {
            return dict
        }
        let normalized = normalizeJSObjectLiteralToJSON(trimmed)
        if case .object(let dict) = try? PureJSONValue.decode(string: normalized) {
            return dict
        }
        return nil
    }

    private static func applyHeadersValue(_ value: PureJSONValue, to request: inout URLRequest) {
        switch value {
        case .object(let headerMap):
            for (hKey, hVal) in headerMap {
                let s = hVal.stringValue
                if !s.isEmpty {
                    request.setValue(s, forHTTPHeaderField: hKey)
                }
            }
        case .string(let rawStr):
            if let parsed = parseLenientJSONObject(rawStr) {
                for (hKey, hVal) in parsed {
                    let s = hVal.stringValue
                    if !s.isEmpty {
                        request.setValue(s, forHTTPHeaderField: hKey)
                    }
                }
            }
        default:
            break
        }
    }

    private static func applyBodyValue(
        _ value: PureJSONValue,
        key: String,
        page: Int,
        requestedCharset: String?,
        encoding: String.Encoding,
        to request: inout URLRequest
    ) {
        switch value {
        case .string(let bodyTemplate):
            guard !bodyTemplate.isEmpty else { return }
            let trimmedBody = bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            let existingCT = request.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            let isJSONBody = existingCT.contains("json")
                || (trimmedBody.hasPrefix("{") && trimmedBody.hasSuffix("}"))
                || (trimmedBody.hasPrefix("[") && trimmedBody.hasSuffix("]"))

            if isJSONBody {
                let escapedKey = key
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let expandedBody = bodyTemplate
                    .replacingOccurrences(of: "{{key}}", with: escapedKey)
                    .replacingOccurrences(of: "{{page}}", with: String(page))
                request.httpBody = Data(expandedBody.utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                }
            } else {
                let encodedKey = percentEncode(key, encoding: encoding)
                let expandedBody = bodyTemplate
                    .replacingOccurrences(of: "{{key}}", with: encodedKey)
                    .replacingOccurrences(of: "{{page}}", with: String(page))
                request.httpBody = expandedBody.data(using: encoding) ?? Data(expandedBody.utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    let cs = requestedCharset ?? "utf-8"
                    request.setValue("application/x-www-form-urlencoded; charset=\(cs)", forHTTPHeaderField: "Content-Type")
                }
            }

        case .object, .array:
            let expandedJSON = expandPlaceholders(in: value, key: key, page: page)
            if let data = try? JSONEncoder().encode(expandedJSON) {
                request.httpBody = data
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                }
            }

        default:
            break
        }
    }

    private static func expandPlaceholders(in value: PureJSONValue, key: String, page: Int) -> PureJSONValue {
        switch value {
        case .string(let s):
            if s == "{{page}}" {
                return .number(Double(page))
            }
            return .string(
                s.replacingOccurrences(of: "{{key}}", with: key)
                    .replacingOccurrences(of: "{{page}}", with: String(page))
            )
        case .array(let items):
            return .array(items.map { expandPlaceholders(in: $0, key: key, page: page) })
        case .object(let dict):
            return .object(dict.mapValues { expandPlaceholders(in: $0, key: key, page: page) })
        default:
            return value
        }
    }

    /// 兼容 Legado `<page1,page2,page3>` 分页条件语法（如 `<,page/{{page}}/>` 在第 1 页展开为空，第 2 页起展开为 `page/2/`）。
    private static func expandPageAngleBrackets(in raw: String, page: Int) -> String {
        guard raw.contains("<"), raw.contains(">") else { return raw }
        guard let regex = try? NSRegularExpression(pattern: #"<([^<>]*,[^<>]*)>"#) else { return raw }
        var out = raw
        let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
        let zeroBasedPage = max(0, page - 1)
        for m in matches {
            guard let fullRange = Range(m.range, in: out),
                  let innerRange = Range(m.range(at: 1), in: out) else { continue }
            let options = String(out[innerRange]).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard !options.isEmpty else { continue }
            let chosen = zeroBasedPage < options.count ? options[zeroBasedPage] : options[options.count - 1]
            out.replaceSubrange(fullRange, with: chosen)
        }
        return out
    }

    public static func splitTemplateAndOptions(_ template: String) -> (String, String?) {
        var searchStart = template.startIndex
        while searchStart < template.endIndex,
              let commaIndex = template[searchStart...].firstIndex(of: ",") {
            let after = String(template[template.index(after: commaIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if after.hasPrefix("{"), after.hasSuffix("}"),
               parseLenientJSONObject(after) != nil {
                let before = String(template[..<commaIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (before, after)
            }
            searchStart = template.index(after: commaIndex)
        }
        return (template, nil)
    }

    /// 将单引号、智能引号、无引号键、尾逗号和未加引号的 `{{key}}` / `{{page}}` 规整为标准 JSON。
    private static func normalizeJSObjectLiteralToJSON(_ raw: String) -> String {
        let chars = Array(raw)
        let n = chars.count
        var out: [Character] = []
        out.reserveCapacity(n + 32)

        var i = 0
        var expectKeyOrValue = true

        func isIdentStart(_ c: Character) -> Bool {
            c.isLetter || c == "_" || c == "$"
        }
        func isIdentContinue(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$" || c == "-"
        }
        func isQuoteChar(_ c: Character) -> Bool {
            c == "\"" || c == "'" || c == "\u{201C}" || c == "\u{201D}" || c == "\u{2018}" || c == "\u{2019}"
        }
        func isSingleQuote(_ c: Character) -> Bool {
            c == "'" || c == "\u{2018}" || c == "\u{2019}"
        }
        func isDoubleQuote(_ c: Character) -> Bool {
            c == "\"" || c == "\u{201C}" || c == "\u{201D}"
        }

        while i < n {
            let c = chars[i]

            // 1. 字符串字面量（支持双引号、单引号与中英文智能引号）
            if isQuoteChar(c) {
                let single = isSingleQuote(c)
                out.append("\"")
                i += 1
                while i < n {
                    let ch = chars[i]
                    if ch == "\\", i + 1 < n {
                        let next = chars[i + 1]
                        if single && next == "'" {
                            out.append("'")
                        } else {
                            out.append("\\")
                            out.append(next)
                        }
                        i += 2
                        continue
                    }
                    if (single && isSingleQuote(ch)) || (!single && isDoubleQuote(ch)) {
                        i += 1
                        break
                    }
                    switch ch {
                    case "\"":
                        out.append("\\")
                        out.append("\"")
                    case "\n":
                        out.append("\\")
                        out.append("n")
                    case "\r":
                        out.append("\\")
                        out.append("r")
                    case "\t":
                        out.append("\\")
                        out.append("t")
                    default:
                        out.append(ch)
                    }
                    i += 1
                }
                out.append("\"")
                expectKeyOrValue = false
                continue
            }

            // 2. 对象值位置出现裸 `{{key}}` / `{{page}}` 时自动补引号，使其合法解析
            if c == "{", i + 1 < n, chars[i + 1] == "{" {
                var j = i + 2
                var foundEnd: Int? = nil
                while j + 1 < n {
                    if chars[j] == "}", chars[j + 1] == "}" {
                        foundEnd = j + 2
                        break
                    }
                    j += 1
                }
                if let end = foundEnd {
                    out.append("\"")
                    for k in i..<end {
                        let ch = chars[k]
                        if ch == "\"" { out.append("\\"); out.append("\"") }
                        else if ch == "\\" { out.append("\\"); out.append("\\") }
                        else if ch == "\n" { out.append("\\"); out.append("n") }
                        else { out.append(ch) }
                    }
                    out.append("\"")
                    i = end
                    expectKeyOrValue = false
                    continue
                }
            }

            // 3. 剥离 `}` 或 `]` 之前的尾随逗号
            if c == "," {
                var k = i + 1
                while k < n && chars[k].isWhitespace { k += 1 }
                if k < n && (chars[k] == "}" || chars[k] == "]") {
                    i += 1
                    continue
                }
                out.append(c)
                i += 1
                expectKeyOrValue = true
                continue
            }

            // 4. 无引号对象键（仅当后紧跟 `:`）
            if expectKeyOrValue && isIdentStart(c) {
                var j = i
                while j < n && isIdentContinue(chars[j]) { j += 1 }
                var k = j
                while k < n && chars[k].isWhitespace { k += 1 }
                if k < n && chars[k] == ":" {
                    out.append("\"")
                    out.append(contentsOf: chars[i..<j])
                    out.append("\"")
                    i = j
                    expectKeyOrValue = false
                    continue
                }
            }

            if c == "{" {
                expectKeyOrValue = true
            } else if c == ":" || c == "[" {
                expectKeyOrValue = false
            }

            out.append(c)
            i += 1
        }
        return String(out)
    }
}
