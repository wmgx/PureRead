import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
#endif

/// PureRead URL 模板构造器：
/// - 展开 `{{key}}`、`{{page}}` 占位符；
/// - 解析尾随请求配置 JSON（`method` / `body` / `headers` / `charset` / `followRedirects`）；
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
        let encodedKey = (key ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? (key ?? "")
        let expandedPath = rawPath
            .replacingOccurrences(of: "{{key}}", with: encodedKey)
            .replacingOccurrences(of: "{{page}}", with: String(page))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let base = URL(string: baseUrl)
        guard let resolvedURL = URL(string: expandedPath, relativeTo: base)?.absoluteURL else {
            throw PureReadRuleError.malformedRule("无法解析目标 URL：\(expandedPath)")
        }

        var urlRequest = URLRequest(url: resolvedURL)
        urlRequest.httpMethod = "GET"
        for (hKey, hVal) in defaultHeaders {
            urlRequest.setValue(hVal, forHTTPHeaderField: hKey)
        }

        var requestedCharset: String?
        var followRedirects = true
        var timeoutOverride: TimeInterval?

        if let optionsJSON,
           case .object(let opts) = try? PureJSONValue.decode(string: optionsJSON) {
            if let method = opts["method"]?.stringValue.uppercased(), !method.isEmpty {
                urlRequest.httpMethod = method
            }
            if let charset = opts["charset"]?.stringValue, !charset.isEmpty {
                requestedCharset = charset
            }
            if let bodyTemplate = opts["body"]?.stringValue, !bodyTemplate.isEmpty {
                let expandedBody = bodyTemplate
                    .replacingOccurrences(of: "{{key}}", with: key ?? "")
                    .replacingOccurrences(of: "{{page}}", with: String(page))
                let encoding = requestedCharset.flatMap(PureReadTextDecoder.encoding(named:)) ?? .utf8
                urlRequest.httpBody = expandedBody.data(using: encoding) ?? Data(expandedBody.utf8)
                if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
                    urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                }
            }
            if case .object(let headerMap) = opts["headers"] {
                for (hKey, hVal) in headerMap {
                    urlRequest.setValue(hVal.stringValue, forHTTPHeaderField: hKey)
                }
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
        }

        return PureReadHTTPRequest(
            urlRequest: urlRequest,
            scopeID: scopeID ?? baseUrl,
            requestedCharset: requestedCharset,
            followRedirects: followRedirects,
            timeoutOverride: timeoutOverride
        )
    }

    public static func resolveURL(_ raw: String, relativeTo baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let (rawPath, optionsJSON) = splitTemplateAndOptions(trimmed)
        let resolvedPath: String
        if let base = URL(string: baseUrl), let resolved = URL(string: rawPath, relativeTo: base)?.absoluteURL {
            resolvedPath = resolved.absoluteString
        } else {
            resolvedPath = rawPath
        }
        if let optionsJSON {
            return "\(resolvedPath),\(optionsJSON)"
        }
        return resolvedPath
    }

    private static func splitTemplateAndOptions(_ template: String) -> (String, String?) {
        var searchStart = template.startIndex
        while searchStart < template.endIndex,
              let commaIndex = template[searchStart...].firstIndex(of: ",") {
            let after = String(template[template.index(after: commaIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if after.hasPrefix("{"), after.hasSuffix("}"),
               case .object = try? PureJSONValue.decode(string: after) {
                let before = String(template[..<commaIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (before, after)
            }
            searchStart = template.index(after: commaIndex)
        }
        return (template, nil)
    }
}
