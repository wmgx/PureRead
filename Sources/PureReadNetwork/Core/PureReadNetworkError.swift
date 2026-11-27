import Foundation

/// PureRead 独立网络层错误定义。
public enum PureReadNetworkError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case blockedDestination(String)
    case nonHTTPResponse
    case httpStatus(statusCode: Int, url: URL, snippet: String)
    case tooManyRedirects(maxRedirects: Int)
    case circuitOpen(host: String, retryAfterSeconds: TimeInterval)
    case hostRateLimited(host: String)
    case timeout(seconds: TimeInterval)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的请求地址：\(raw)"
        case .blockedDestination(let host):
            return "已拦截受限网络目标（回环/链路本地地址）：\(host)"
        case .nonHTTPResponse:
            return "服务端未返回有效的 HTTP 响应"
        case .httpStatus(let code, let url, _):
            return "HTTP \(code)（\(url.host ?? url.absoluteString)）"
        case .tooManyRedirects(let maxRedirects):
            return "重定向次数超过上限（\(maxRedirects)）"
        case .circuitOpen(let host, let retryAfter):
            return "站点 \(host) 触发熔断保护，约 \(Int(ceil(retryAfter))) 秒后重试"
        case .hostRateLimited(let host):
            return "站点 \(host) 请求频率受限"
        case .timeout(let seconds):
            return "网络请求超时（>\(Int(seconds))s）"
        case .cancelled:
            return "网络请求已取消"
        }
    }
}
