import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

#if canImport(WebKit)
import WebKit

/// 基于离屏 `WKWebView` 的有界并发无头渲染与自动过盾执行器：
/// - 每次渲染使用独立 `WKWebsiteDataStore.nonPersistent()`，杜绝跨书源 Cookie 污染；
/// - 加载前将当前书源作用域 Cookie 注入 `WKHTTPCookieStore`，渲染/过盾完成后自动回写 `PureReadCookieJar`；
/// - 通过有界并发槽（默认最多 2 个离屏 WebView）防止高并发搜书时 WebContent 进程爆炸导致内存飙升。
public final class PureReadWKWebViewRenderer: PureReadWebViewRenderer, @unchecked Sendable {
    private actor ConcurrencyGate {
        private let limit: Int
        private var active: Int = 0
        private var waiters: [CheckedContinuation<Void, Error>] = []

        init(limit: Int) {
            self.limit = max(1, min(limit, 4))
        }

        func acquire() async throws {
            try Task.checkCancellation()
            if active < limit {
                active += 1
                return
            }
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(continuation)
            }
        }

        func release() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.resume()
            } else {
                active = max(0, active - 1)
            }
        }
    }

    private let cookieJar: (any PureReadCookieJar)?
    private let defaultUserAgent: String
    private let gate: ConcurrencyGate

    public init(
        cookieJar: (any PureReadCookieJar)? = nil,
        defaultUserAgent: String = PureReadURLSessionTransport.Options.defaultMobileBrowserUserAgent,
        maxConcurrentWebViews: Int = 2
    ) {
        self.cookieJar = cookieJar
        self.defaultUserAgent = defaultUserAgent
        self.gate = ConcurrencyGate(limit: maxConcurrentWebViews)
    }

    public func render(_ request: PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult {
        let scheme = request.url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            throw PureReadNetworkError.invalidURL(request.url.absoluteString)
        }
        if let host = request.url.host, PureReadURLSessionTransport.isLoopbackOrLinkLocalHost(host) {
            throw PureReadNetworkError.blockedDestination(host)
        }

        let jar = self.cookieJar ?? PureReadNetworkRegistry.shared.cookieJar
        if let title = request.interactiveTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           let interactiveHandler = PureReadNetworkRegistry.shared.interactiveWebViewHandler {
            let result = try await interactiveHandler(request)
            if let jar, let captured = result.cookieHeader, !captured.isEmpty {
                await jar.setManualCookieHeader(captured, for: result.finalURL, scopeID: request.scopeID)
                await jar.setManualCookieHeader(captured, for: request.url, scopeID: request.scopeID)
            }
            return result
        }

        try await gate.acquire()
        let scopedCookieHeader: String? = if let jar {
            await jar.cookieHeader(for: request.url, scopeID: request.scopeID)
        } else {
            nil
        }

        do {
            let result = try await runOnMainActor(
                request: request,
                scopedCookieHeader: scopedCookieHeader,
                defaultUserAgent: defaultUserAgent
            )
            await gate.release()
            if let jar, let captured = result.cookieHeader, !captured.isEmpty {
                await jar.setManualCookieHeader(captured, for: result.finalURL, scopeID: request.scopeID)
            }
            return result
        } catch {
            await gate.release()
            throw error
        }
    }

    @MainActor
    private func runOnMainActor(
        request: PureReadWebViewRenderRequest,
        scopedCookieHeader: String?,
        defaultUserAgent: String
    ) async throws -> PureReadWebViewRenderResult {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        // 注入书源作用域已有 Cookie
        let cookieStore = config.websiteDataStore.httpCookieStore
        let mergedCookieHeader = request.headers.first(where: { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame })?.value
            ?? scopedCookieHeader
        if let mergedCookieHeader, !mergedCookieHeader.isEmpty, let host = request.url.host {
            for pair in mergedCookieHeader.split(separator: ";") {
                let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                if let cookie = HTTPCookie(properties: [
                    .name: name,
                    .value: value,
                    .domain: host,
                    .path: "/",
                    .secure: request.url.scheme?.lowercased() == "https" ? "TRUE" : "FALSE"
                ]) {
                    await cookieStore.setCookie(cookie)
                }
            }
        }

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let ua = request.headers.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value
            ?? defaultUserAgent
        webView.customUserAgent = ua

        let delegate = NavigationCompletionDelegate()
        webView.navigationDelegate = delegate

        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
        }

        let deadline = Date().addingTimeInterval(request.timeoutSeconds)

        if let inlineHTML = request.html {
            webView.loadHTMLString(inlineHTML, baseURL: request.url)
        } else {
            var urlReq = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeoutSeconds)
            for (k, v) in request.headers where k.caseInsensitiveCompare("Cookie") != .orderedSame {
                urlReq.setValue(v, forHTTPHeaderField: k)
            }
            webView.load(urlReq)
        }

        // 等待首次主文档加载完成（受超时保护）
        try await delegate.waitForInitialFinish(timeout: max(2, deadline.timeIntervalSinceNow))

        // 可选渲染延迟（适配 SPA / 延迟注入正文）
        if request.delaySeconds > 0 {
            let sleepTime = min(request.delaySeconds, max(0, deadline.timeIntervalSinceNow))
            if sleepTime > 0 {
                try await Task.sleep(nanoseconds: UInt64(sleepTime * 1_000_000_000))
            }
        }

        // 自动等待 Cloudflare / JS-Cookie 挑战页完成跳转（最多轮询至截止前）
        var html = (try? await evalString(webView, js: "document.documentElement ? document.documentElement.outerHTML : ''")) ?? ""
        if request.waitForChallengeClearance && PureReadWAFDetector.isChallengeHTML(html) {
            let pollEnd = min(deadline, Date().addingTimeInterval(6.5))
            while Date() < pollEnd && !Task.isCancelled {
                try await Task.sleep(nanoseconds: 650_000_000)
                if webView.isLoading { continue }
                let latest = (try? await evalString(webView, js: "document.documentElement ? document.documentElement.outerHTML : ''")) ?? ""
                if !latest.isEmpty { html = latest }
                if !PureReadWAFDetector.isChallengeHTML(html) {
                    break
                }
            }
        }

        // 若配置了 `sourceRegex`，嗅探页面已加载资源与媒体标签 URL
        var matchedResource: String? = nil
        if let pattern = request.sourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines), !pattern.isEmpty {
            let sniffJS = """
            (function(){
              var urls = [];
              try {
                var entries = performance.getEntriesByType('resource') || [];
                for (var i = 0; i < entries.length; i++) { if (entries[i].name) urls.push(entries[i].name); }
              } catch(e) {}
              var els = document.querySelectorAll('audio,video,source,img,iframe,a');
              for (var j = 0; j < els.length; j++) {
                var u = els[j].currentSrc || els[j].src || els[j].getAttribute('data-src') || els[j].href || '';
                if (u) urls.push(u);
              }
              return JSON.stringify(urls);
            })();
            """
            if let urlsJSON = try? await evalString(webView, js: sniffJS),
               case .array(let items) = try? PureJSONValue.decode(string: urlsJSON),
               let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                for item in items {
                    let candidate = item.stringValue
                    let range = NSRange(candidate.startIndex..., in: candidate)
                    if regex.firstMatch(in: candidate, range: range) != nil {
                        matchedResource = candidate
                        break
                    }
                }
            }
        }

        // 执行自定义 `webJs` / `java.webView(..., js)`
        var jsResult: String? = nil
        if let customJS = request.js?.trimmingCharacters(in: .whitespacesAndNewlines), !customJS.isEmpty {
            jsResult = try? await evalString(webView, js: customJS)
            // 执行脚本后刷新一次 DOM HTML
            if let refreshed = try? await evalString(webView, js: "document.documentElement ? document.documentElement.outerHTML : ''"),
               !refreshed.isEmpty {
                html = refreshed
            }
        }

        // 回收 WebView 产生的所有 Cookie（供后续直连请求复用过盾凭证）
        let finalURL = webView.url ?? request.url
        let allCookies = await cookieStore.allCookies()
        let finalHost = finalURL.host?.lowercased() ?? ""
        let relevant = allCookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return finalHost.isEmpty || finalHost == domain || finalHost.hasSuffix(".\(domain)")
        }
        let cookieHeader: String? = {
            let list = relevant.isEmpty ? allCookies : relevant
            let joined = list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            return joined.isEmpty ? nil : joined
        }()

        return PureReadWebViewRenderResult(
            html: html,
            finalURL: finalURL,
            jsResult: jsResult,
            matchedResourceURL: matchedResource,
            cookieHeader: cookieHeader
        )
    }

    @MainActor
    private func evalString(_ webView: WKWebView, js: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            webView.evaluateJavaScript(js) { value, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                if let s = value as? String {
                    cont.resume(returning: s)
                } else if let n = value as? NSNumber {
                    cont.resume(returning: n.stringValue)
                } else if let v = value, !(v is NSNull) {
                    cont.resume(returning: String(describing: v))
                } else {
                    cont.resume(returning: "")
                }
            }
        }
    }

    @MainActor
    private final class NavigationCompletionDelegate: NSObject, WKNavigationDelegate {
        private var finished = false
        private var finishError: Error?
        private var continuation: CheckedContinuation<Void, Error>?

        func waitForInitialFinish(timeout: TimeInterval) async throws {
            if finished {
                if let err = finishError { throw err }
                return
            }
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0.5, timeout) * 1_000_000_000))
                    guard let self, let pending = self.continuation else { return }
                    self.continuation = nil
                    self.finished = true
                    pending.resume(throwing: PureReadNetworkError.timeout(seconds: timeout))
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            if let cont = continuation {
                continuation = nil
                cont.resume()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
            finished = true
            finishError = error
            if let cont = continuation {
                continuation = nil
                cont.resume(throwing: error)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
            finished = true
            finishError = error
            if let cont = continuation {
                continuation = nil
                cont.resume(throwing: error)
            }
        }
    }
}
#endif
