import Foundation
import CoreFoundation

/// 独立 HTTP 方法定义。
public enum PureReadHTTPMethod: String, Codable, CaseIterable, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
    case head = "HEAD"
    case patch = "PATCH"
    case propfind = "PROPFIND"
    case mkcol = "MKCOL"
}

/// PureRead 统一网络请求描述（携带书源作用域与限流/重定向/WebView 渲染控制）。
public struct PureReadHTTPRequest: Sendable {
    public var urlRequest: URLRequest
    public var scopeID: String?
    public var requestedCharset: String?
    public var followRedirects: Bool
    public var maxRetries: Int
    public var bypassRateLimit: Bool
    public var variables: [String: String]
    public var timeoutOverride: TimeInterval?
    public var useWebView: Bool
    public var webViewDelaySeconds: TimeInterval?
    public var webJs: String?
    public var sourceRegex: String?

    public init(
        urlRequest: URLRequest,
        scopeID: String? = nil,
        requestedCharset: String? = nil,
        followRedirects: Bool = true,
        maxRetries: Int = 0,
        bypassRateLimit: Bool = false,
        variables: [String: String] = [:],
        timeoutOverride: TimeInterval? = nil,
        useWebView: Bool = false,
        webViewDelaySeconds: TimeInterval? = nil,
        webJs: String? = nil,
        sourceRegex: String? = nil
    ) {
        self.urlRequest = urlRequest
        self.scopeID = scopeID
        self.requestedCharset = requestedCharset
        self.followRedirects = followRedirects
        self.maxRetries = max(0, maxRetries)
        self.bypassRateLimit = bypassRateLimit
        self.variables = variables
        self.timeoutOverride = timeoutOverride
        self.useWebView = useWebView
        self.webViewDelaySeconds = webViewDelaySeconds
        self.webJs = webJs
        self.sourceRegex = sourceRegex
    }
}

/// 预编译字符集识别与文本解码工具：
/// - 正则一次性编译缓存；
/// - 优先用表驱动 BOM 识别 + CoreFoundation IANA 标准字符集解析，避免硬编码维护。
public enum PureReadTextDecoder {
    private struct BOMSignature {
        let bytes: [UInt8]
        let encoding: String.Encoding
    }

    private static let bomTable: [BOMSignature] = [
        BOMSignature(bytes: [0xFF, 0xFE, 0x00, 0x00], encoding: .utf32LittleEndian),
        BOMSignature(bytes: [0x00, 0x00, 0xFE, 0xFF], encoding: .utf32BigEndian),
        BOMSignature(bytes: [0xEF, 0xBB, 0xBF], encoding: .utf8),
        BOMSignature(bytes: [0xFF, 0xFE], encoding: .utf16LittleEndian),
        BOMSignature(bytes: [0xFE, 0xFF], encoding: .utf16BigEndian)
    ]

    private static let charsetAliases: [String: CFStringEncodings] = [
        "gbk": .GB_18030_2000,
        "gb2312": .GB_18030_2000,
        "gb-2312": .GB_18030_2000,
        "gb18030": .GB_18030_2000,
        "gb-18030": .GB_18030_2000,
        "big5": .big5,
        "big-5": .big5
    ]

    private static let headerCharsetPattern = try? NSRegularExpression(
        pattern: #"charset\s*=\s*["']?([^;"'\s]+)"#,
        options: .caseInsensitive
    )
    private static let htmlMetaPattern = try? NSRegularExpression(
        pattern: #"<meta\b[^>]*>"#,
        options: .caseInsensitive
    )
    private static let htmlCharsetPattern = try? NSRegularExpression(
        pattern: #"charset\s*=\s*["']?\s*([a-zA-Z0-9_-]+)"#,
        options: .caseInsensitive
    )

    public static func decode(
        data: Data,
        requestedCharset: String? = nil,
        headers: [String: String] = [:]
    ) -> String {
        let resolvedEncoding = requestedCharset.flatMap(encoding(named:))
            ?? contentTypeCharset(in: headers).flatMap(encoding(named:))
            ?? bomEncoding(data)
            ?? htmlEncoding(data)
            ?? .utf8
        let stripped = removingBOM(data)
        if let decoded = String(data: stripped, encoding: resolvedEncoding) {
            return decoded
        }
        // 当响应明确声明或探测为非 UTF-8（如 GBK/GB2312/Big5）且存在个别坏字节时，先用目标编码做容错解码，避免整页退化为 UTF-8 乱码
        if resolvedEncoding != .utf8 {
            var converted: NSString?
            let used = NSString.stringEncoding(
                for: stripped,
                encodingOptions: [
                    .suggestedEncodingsKey: [resolvedEncoding.rawValue],
                    .useOnlySuggestedEncodingsKey: true,
                    .allowLossyKey: true
                ],
                convertedString: &converted,
                usedLossyConversion: nil
            )
            if used != 0, let text = converted as String?, !text.isEmpty {
                return text
            }
            if let fallbackUTF8 = String(data: stripped, encoding: .utf8) {
                return fallbackUTF8
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func contentTypeCharset(in headers: [String: String]) -> String? {
        let headerEntry = headers.first { key, _ in
            key.caseInsensitiveCompare("Content-Type") == .orderedSame
        }
        guard let contentType = headerEntry?.value,
              let pattern = headerCharsetPattern,
              let match = pattern.firstMatch(in: contentType, range: NSRange(contentType.startIndex..., in: contentType)),
              let capture = Range(match.range(at: 1), in: contentType) else {
            return nil
        }
        return String(contentType[capture])
    }

    public static func htmlEncoding(_ data: Data) -> String.Encoding? {
        guard let metaPattern = htmlMetaPattern, let charsetPattern = htmlCharsetPattern else { return nil }
        let preview = String(decoding: data.prefix(16_384), as: UTF8.self)
        let fullNSRange = NSRange(preview.startIndex..., in: preview)
        for tagMatch in metaPattern.matches(in: preview, range: fullNSRange) {
            guard let charsetMatch = charsetPattern.firstMatch(in: preview, range: tagMatch.range),
                  let capture = Range(charsetMatch.range(at: 1), in: preview),
                  let resolved = encoding(named: String(preview[capture])) else {
                continue
            }
            return resolved
        }
        return nil
    }

    public static func encoding(named rawCharset: String) -> String.Encoding? {
        let key = rawCharset
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !key.isEmpty else { return nil }
        if let alias = charsetAliases[key] {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(alias.rawValue))
            return String.Encoding(rawValue: nsEnc)
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(key as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    public static func bomEncoding(_ data: Data) -> String.Encoding? {
        bomTable.first { data.starts(with: $0.bytes) }?.encoding
    }

    public static func removingBOM(_ data: Data) -> Data {
        guard let matched = bomTable.first(where: { data.starts(with: $0.bytes) }) else {
            return data
        }
        return data.dropFirst(matched.bytes.count)
    }
}

/// 带惰性文本缓存的统一 HTTP 响应对象。
public struct PureReadHTTPResponse: Sendable {
    public var data: Data
    public var statusCode: Int
    public var headers: [String: String]
    public var finalURL: URL
    public var requestedCharset: String?
    public var requestVariables: [String: String]
    private let decodedTextCache: LockedBox<String?>

    public init(
        data: Data,
        statusCode: Int,
        headers: [String: String],
        finalURL: URL,
        requestedCharset: String? = nil,
        requestVariables: [String: String] = [:]
    ) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.finalURL = finalURL
        self.requestedCharset = requestedCharset
        self.requestVariables = requestVariables
        self.decodedTextCache = LockedBox(nil)
    }

    public var decodedText: String {
        decodedTextCache.withLock { cached in
            if let cached { return cached }
            let text = PureReadTextDecoder.decode(
                data: data,
                requestedCharset: requestedCharset,
                headers: headers
            )
            cached = text
            return text
        }
    }

    public func headerValue(named name: String) -> String? {
        headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    }
}

/// 异步流式 HTTP 响应。
public struct PureReadHTTPStreamResponse: Sendable {
    public var statusCode: Int
    public var headers: [String: String]
    public var finalURL: URL
    public var expectedContentLength: Int64?
    public var chunks: AsyncThrowingStream<Data, Error>

    public init(
        statusCode: Int,
        headers: [String: String],
        finalURL: URL,
        expectedContentLength: Int64?,
        chunks: AsyncThrowingStream<Data, Error>
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.finalURL = finalURL
        self.expectedContentLength = expectedContentLength
        self.chunks = chunks
    }
}

/// 异步 HTTP 传输核心协议。
public protocol PureReadHTTPTransport: Sendable {
    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse
}

/// 流式 HTTP 传输扩展协议。
public protocol PureReadStreamingHTTPTransport: PureReadHTTPTransport {
    func stream(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPStreamResponse
}

/// 同步 HTTP 执行协议：专门用于解开规则引擎 JS 桥接与具体网络层实现的双向耦合。
public protocol PureReadSyncHTTPExecutor: Sendable {
    func executeSync(_ request: PureReadHTTPRequest) throws -> PureReadHTTPResponse
}

/// 可插拔网络中间件契约（Phase 2.2 用于组合限流、Cookie 隔离、重试、WAF 过盾与日志）。
public protocol PureReadHTTPMiddleware: Sendable {
    func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse
}

/// 作用域隔离 CookieJar 契约（Phase 2.2 替换全局 `HTTPCookieStorage.shared`）。
public protocol PureReadCookieJar: Sendable {
    func cookieHeader(for url: URL, scopeID: String?) async -> String?
    func storeResponseHeaders(_ headers: [String: String], for url: URL, scopeID: String?) async
    func setManualCookieHeader(_ cookieString: String, for url: URL, scopeID: String?) async
    func clear(scopeID: String?) async
}

public extension PureReadCookieJar {
    func setManualCookieHeader(_ cookieString: String, for url: URL, scopeID: String?) async {}
}

/// Per-Host 并发/速率流控与熔断契约。
public protocol PureReadHostRateLimiter: Sendable {
    func acquirePermit(for host: String) async throws
    func recordOutcome(for host: String, statusCode: Int?, latencySeconds: TimeInterval, failed: Bool) async
}

/// 无头 / 交互式 WebView 渲染与过盾请求描述（承载 Legado `webView: true`、`webJs`、`sourceRegex`、`java.webView` 与 `java.startBrowserAwait`）。
public struct PureReadWebViewRenderRequest: Sendable {
    public var url: URL
    public var html: String?
    public var headers: [String: String]
    public var js: String?
    public var sourceRegex: String?
    public var delaySeconds: TimeInterval
    public var timeoutSeconds: TimeInterval
    public var scopeID: String?
    public var waitForChallengeClearance: Bool
    /// 非空时表示需要向用户展示可见交互式 WebView（例如 `java.startBrowserAwait(url, title)` 人机验证或手动登录）。
    public var interactiveTitle: String?

    public init(
        url: URL,
        html: String? = nil,
        headers: [String: String] = [:],
        js: String? = nil,
        sourceRegex: String? = nil,
        delaySeconds: TimeInterval = 0,
        timeoutSeconds: TimeInterval = 18,
        scopeID: String? = nil,
        waitForChallengeClearance: Bool = true,
        interactiveTitle: String? = nil
    ) {
        self.url = url
        self.html = html
        self.headers = headers
        self.js = js
        self.sourceRegex = sourceRegex
        self.delaySeconds = max(0, delaySeconds)
        let upperTimeout: TimeInterval = (interactiveTitle == nil) ? 45 : 180
        self.timeoutSeconds = max(3, min(timeoutSeconds, upperTimeout))
        self.scopeID = scopeID
        self.waitForChallengeClearance = waitForChallengeClearance
        self.interactiveTitle = interactiveTitle
    }
}

/// 无头 WebView 渲染结果。
public struct PureReadWebViewRenderResult: Equatable, Sendable {
    public var html: String
    public var finalURL: URL
    public var jsResult: String?
    public var matchedResourceURL: String?
    public var cookieHeader: String?

    public init(
        html: String,
        finalURL: URL,
        jsResult: String? = nil,
        matchedResourceURL: String? = nil,
        cookieHeader: String? = nil
    ) {
        self.html = html
        self.finalURL = finalURL
        self.jsResult = jsResult
        self.matchedResourceURL = matchedResourceURL
        self.cookieHeader = cookieHeader
    }
}

/// 可插拔无头 WebView 渲染器契约：解耦规则/网络层与平台 `WKWebView` 实现，支持单测 Mock 注入。
public protocol PureReadWebViewRenderer: Sendable {
    func render(_ request: PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult
}

/// 网络服务注册表：支持 Phase 2.2 零侵入热替换默认传输层与无头 WebView 渲染器。
public final class PureReadNetworkRegistry: @unchecked Sendable {
    public static let shared = PureReadNetworkRegistry()

    private struct State {
        var transport: (any PureReadHTTPTransport)?
        var streamingTransport: (any PureReadStreamingHTTPTransport)?
        var syncExecutor: (any PureReadSyncHTTPExecutor)?
        var cookieJar: (any PureReadCookieJar)?
        var rateLimiter: (any PureReadHostRateLimiter)?
        var webViewRenderer: (any PureReadWebViewRenderer)?
        var interactiveWebViewHandler: (@Sendable (PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult)?
    }

    private let state = LockedBox(State())

    public init() {}

    public func register(
        transport: (any PureReadHTTPTransport)? = nil,
        streamingTransport: (any PureReadStreamingHTTPTransport)? = nil,
        syncExecutor: (any PureReadSyncHTTPExecutor)? = nil,
        cookieJar: (any PureReadCookieJar)? = nil,
        rateLimiter: (any PureReadHostRateLimiter)? = nil,
        webViewRenderer: (any PureReadWebViewRenderer)? = nil,
        interactiveWebViewHandler: (@Sendable (PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult)? = nil
    ) {
        state.withLock { box in
            if let transport { box.transport = transport }
            if let streamingTransport { box.streamingTransport = streamingTransport }
            if let syncExecutor { box.syncExecutor = syncExecutor }
            if let cookieJar { box.cookieJar = cookieJar }
            if let rateLimiter { box.rateLimiter = rateLimiter }
            if let webViewRenderer { box.webViewRenderer = webViewRenderer }
            if let interactiveWebViewHandler { box.interactiveWebViewHandler = interactiveWebViewHandler }
        }
    }

    public var transport: (any PureReadHTTPTransport)? { state.withLock(\.transport) }
    public var streamingTransport: (any PureReadStreamingHTTPTransport)? { state.withLock(\.streamingTransport) }
    public var syncExecutor: (any PureReadSyncHTTPExecutor)? { state.withLock(\.syncExecutor) }
    public var cookieJar: (any PureReadCookieJar)? { state.withLock(\.cookieJar) }
    public var rateLimiter: (any PureReadHostRateLimiter)? { state.withLock(\.rateLimiter) }
    public var webViewRenderer: (any PureReadWebViewRenderer)? { state.withLock(\.webViewRenderer) }
    public var interactiveWebViewHandler: (@Sendable (PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult)? {
        state.withLock(\.interactiveWebViewHandler)
    }
}
