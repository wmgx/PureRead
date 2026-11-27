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
        }

        return PureReadHTTPRequest(
            urlRequest: urlRequest,
            scopeID: scopeID ?? baseUrl,
            requestedCharset: requestedCharset,
            followRedirects: followRedirects
        )
    }

    public static func resolveURL(_ raw: String, relativeTo baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let base = URL(string: baseUrl), let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL {
            return resolved.absoluteString
        }
        return trimmed
    }

    private static func splitTemplateAndOptions(_ template: String) -> (String, String?) {
        guard let commaIndex = template.firstIndex(of: ",") else {
            return (template, nil)
        }
        let after = String(template[template.index(after: commaIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if after.hasPrefix("{"), after.hasSuffix("}") {
            let before = String(template[..<commaIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (before, after)
        }
        return (template, nil)
    }
}
