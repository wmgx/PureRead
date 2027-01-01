import CommonCrypto
import CryptoKit
import Foundation
import JavaScriptCore
import SwiftSoup
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
import PureReadNetwork
#endif

/// JS 规则执行上下文。
public struct PureReadJSContext: Sendable {
    public var baseUrl: String
    public var key: String?
    public var page: Int?
    public var source: PureReadBookSource?
    public var book: PureReadBook?
    public var chapter: PureReadChapter?
    public var variables: [String: String]
    /// 规则链初始输入文档（供 `<js>` / `@js:` 内 `java.getString` / `java.getElements` 对齐 Legado `AnalyzeRule.content` 语义，避免被前置筛选阶段截断）。
    public var originalContent: String?

    public init(
        baseUrl: String = "",
        key: String? = nil,
        page: Int? = nil,
        source: PureReadBookSource? = nil,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        variables: [String: String] = [:],
        originalContent: String? = nil
    ) {
        self.baseUrl = baseUrl
        self.key = key
        self.page = page
        self.source = source
        self.book = book
        self.chapter = chapter
        self.variables = variables
        self.originalContent = originalContent
    }
}

/// JS 规则执行结果。
public struct PureReadJSEvalOutput: Equatable, Sendable {
    public var value: PureJSONValue
    public var variables: [String: String]

    public init(value: PureJSONValue, variables: [String: String] = [:]) {
        self.value = value
        self.variables = variables
    }
}

/// 线程安全有界进程内 JS 运行时缓存与持久化变量存储（承载 Legado `cache.*`、`source.getVariable()`、`book.getVariable()` 与 Cookie 内存兜底）。
public final class PureReadJSCacheStore: @unchecked Sendable {
    public static let shared = PureReadJSCacheStore()

    private struct CacheEntry {
        var value: String
        var expiresAt: Date?
    }

    private struct State {
        var cache: [String: CacheEntry] = [:]
        var sourceVariables: [String: String] = [:]
        var bookVariables: [String: [String: String]] = [:]
        var fallbackCookies: [String: [String: String]] = [:]
    }

    private let state = LockedBox(State())
    private let maxEntries = 2_048

    public init() {}

    public func getCache(_ key: String) -> String? {
        state.withLock { box in
            guard let entry = box.cache[key] else { return nil }
            if let exp = entry.expiresAt, exp <= Date() {
                box.cache.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }
    }

    public func putCache(_ key: String, value: String, ttlSeconds: TimeInterval? = nil) {
        state.withLock { box in
            if box.cache.count >= maxEntries, let victim = box.cache.keys.first {
                box.cache.removeValue(forKey: victim)
            }
            let expiresAt = ttlSeconds.flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil }
            box.cache[key] = CacheEntry(value: value, expiresAt: expiresAt)
        }
    }

    public func deleteCache(_ key: String) {
        state.withLock { _ = $0.cache.removeValue(forKey: key) }
    }

    public func getSourceVariable(for sourceUrl: String) -> String {
        state.withLock { $0.sourceVariables[sourceUrl] ?? "" }
    }

    public func setSourceVariable(_ value: String, for sourceUrl: String) {
        state.withLock { $0.sourceVariables[sourceUrl] = value }
    }

    public func getBookVariables(bookUrl: String) -> [String: String] {
        state.withLock { $0.bookVariables[bookUrl] ?? [:] }
    }

    public func mergeBookVariables(_ vars: [String: String], for bookUrl: String) {
        guard !bookUrl.isEmpty, !vars.isEmpty else { return }
        state.withLock { box in
            var existing = box.bookVariables[bookUrl] ?? [:]
            for (k, v) in vars where !k.isEmpty {
                existing[k] = v
            }
            box.bookVariables[bookUrl] = existing
        }
    }

    public func getBookVariable(bookUrl: String, key: String) -> String {
        state.withLock { $0.bookVariables[bookUrl]?[key] ?? "" }
    }

    public func putBookVariable(bookUrl: String, key: String, value: String) {
        state.withLock { $0.bookVariables[bookUrl, default: [:]][key] = value }
    }

    public func getFallbackCookieHeader(host: String) -> String {
        state.withLock { box in
            guard let map = box.fallbackCookies[host.lowercased()], !map.isEmpty else { return "" }
            return map.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        }
    }

    public func setFallbackCookie(_ cookieString: String, host: String) {
        let lowerHost = host.lowercased()
        state.withLock { box in
            var map = box.fallbackCookies[lowerHost] ?? [:]
            for pair in cookieString.split(separator: ";") {
                let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !k.isEmpty { map[k] = v }
            }
            box.fallbackCookies[lowerHost] = map
        }
    }

    public func removeFallbackCookie(host: String) {
        state.withLock { _ = $0.fallbackCookies.removeValue(forKey: host.lowercased()) }
    }

    public func clearAll() {
        state.withLock {
            $0.cache.removeAll()
            $0.sourceVariables.removeAll()
            $0.bookVariables.removeAll()
            $0.fallbackCookies.removeAll()
        }
    }
}

/// 可复用 `JSVirtualMachine` 池 + 有界并发工作队列：
/// - 彻底解决旧引擎每次执行 JS 都冷创建 `JSVirtualMachine()` 的 CPU/内存抖动；
/// - 池大小有界，避免高并发搜书时 GCD 线程爆炸；
/// - 每次借用创建轻量隔离 `JSContext(virtualMachine:)`，保证脚本间零全局变量污染。
public final class PureReadJSVMPool: @unchecked Sendable {
    public static let shared = PureReadJSVMPool()

    private struct Slot: @unchecked Sendable {
        let vm: JSVirtualMachine
    }

    private struct State {
        var idle: [Slot]
        var waiters: [CheckedContinuation<Slot, Error>] = []
        var totalCheckouts: Int = 0
        var vmAllocations: Int = 0
    }

    private let state: LockedBox<State>
    private let workerQueue: DispatchQueue

    public init(poolSize: Int = min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4)) {
        let count = max(1, min(poolSize, 8))
        var slots: [Slot] = []
        slots.reserveCapacity(count)
        for _ in 0..<count {
            slots.append(Slot(vm: JSVirtualMachine()))
        }
        self.state = LockedBox(State(idle: slots, vmAllocations: count))
        self.workerQueue = DispatchQueue(
            label: "top.wmgx.pureread.js.workers",
            qos: .userInitiated,
            attributes: .concurrent
        )
    }

    public var metrics: (vmAllocations: Int, totalCheckouts: Int) {
        state.withLock { ($0.vmAllocations, $0.totalCheckouts) }
    }

    public func withVirtualMachine<T: Sendable>(
        _ body: @escaping @Sendable (JSVirtualMachine) throws -> T
    ) async throws -> T {
        let slot = try await borrowSlot()
        return try await withCheckedThrowingContinuation { continuation in
            workerQueue.async {
                let outcome = Result {
                    try autoreleasepool {
                        try body(slot.vm)
                    }
                }
                self.returnSlot(slot)
                continuation.resume(with: outcome)
            }
        }
    }

    private func borrowSlot() async throws -> Slot {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let acquired: Slot? = state.withLock { box in
                box.totalCheckouts += 1
                if let slot = box.idle.popLast() {
                    return slot
                }
                box.waiters.append(continuation)
                return nil
            }
            if let acquired {
                continuation.resume(returning: acquired)
            }
        }
    }

    private func returnSlot(_ slot: Slot) {
        let waiter: CheckedContinuation<Slot, Error>? = state.withLock { box in
            if !box.waiters.isEmpty {
                return box.waiters.removeFirst()
            }
            box.idle.append(slot)
            return nil
        }
        waiter?.resume(returning: slot)
    }
}

/// PureRead 池化 JavaScript 规则执行器（兼容 Legado 主流 `java` / `source` / `book` / `chapter` / `cookie` / `cache` / `org.jsoup.Jsoup` 宿主桥接）。
public final class PureReadJSEvaluator: Sendable {
    private let vmPool: PureReadJSVMPool
    private let syncHTTPExecutor: (any PureReadSyncHTTPExecutor)?
    private let cookieJar: (any PureReadCookieJar)?
    private let webViewRenderer: (any PureReadWebViewRenderer)?
    private let authStore: PureReadSourceAuthStore
    private let cacheStore: PureReadJSCacheStore
    private let maxScriptBytes: Int

    public init(
        vmPool: PureReadJSVMPool = .shared,
        syncHTTPExecutor: (any PureReadSyncHTTPExecutor)? = nil,
        cookieJar: (any PureReadCookieJar)? = nil,
        webViewRenderer: (any PureReadWebViewRenderer)? = nil,
        authStore: PureReadSourceAuthStore = .shared,
        cacheStore: PureReadJSCacheStore = .shared,
        maxScriptBytes: Int = 256 * 1_024
    ) {
        self.vmPool = vmPool
        self.syncHTTPExecutor = syncHTTPExecutor
        self.cookieJar = cookieJar
        self.webViewRenderer = webViewRenderer
        self.authStore = authStore
        self.cacheStore = cacheStore
        self.maxScriptBytes = max(1_024, maxScriptBytes)
    }

    public func evaluate(
        script: String,
        input: PureJSONValue,
        context: PureReadJSContext = .init()
    ) async throws -> PureReadJSEvalOutput {
        guard script.utf8.count <= maxScriptBytes else {
            throw PureReadRuleError.scriptFailed("脚本长度超过上限（\(maxScriptBytes) bytes）")
        }
        let executor = self.syncHTTPExecutor ?? PureReadNetworkRegistry.shared.syncExecutor
        let jar = self.cookieJar ?? PureReadNetworkRegistry.shared.cookieJar
        let renderer = self.webViewRenderer ?? PureReadNetworkRegistry.shared.webViewRenderer
        let auth = self.authStore
        let store = self.cacheStore
        return try await vmPool.withVirtualMachine { vm in
            try Self.runOnVM(
                vm,
                script: script,
                input: input,
                context: context,
                syncExecutor: executor,
                cookieJar: jar,
                webViewRenderer: renderer,
                authStore: auth,
                cacheStore: store
            )
        }
    }

    private static let hostBootstrapJS: String = #"""
    (function(g) {
      function wrapResponse(raw) {
        var r = raw || {};
        var hdrs = r.headers || {};
        function findHeaderValues(name) {
          var target = String(name || "").toLowerCase();
          var out = [];
          for (var k in hdrs) {
            if (Object.prototype.hasOwnProperty.call(hdrs, k) && k.toLowerCase() === target) {
              out.push(String(hdrs[k]));
            }
          }
          return out;
        }
        var respObj = {
          _isWrappedResponse: true,
          body: function() { return String(r.body || ""); },
          toString: function() { return String(r.body || ""); },
          valueOf: function() { return String(r.body || ""); },
          url: function() { return String(r.url || ""); },
          code: function() { return Number(r.statusCode || 0); },
          statusCode: function() { return Number(r.statusCode || 0); },
          header: function(name) {
            var vals = findHeaderValues(name);
            return vals.length ? vals[0] : "";
          },
          headers: function(name) {
            if (arguments.length === 0 || name === undefined || name === null) {
              return hdrs;
            }
            return findHeaderValues(name);
          },
          raw: function() {
            return {
              code: function() { return Number(r.statusCode || 0); },
              request: function() {
                return {
                  url: function() { return String(r.url || ""); }
                };
              },
              headers: function(name) { return respObj.headers(name); },
              header: function(name) { return respObj.header(name); }
            };
          }
        };
        return respObj;
      }

      function wrapElement(html) {
        return {
          _html: String(html || ""),
          text: function() { return g.__prDomText(this._html); },
          ownText: function() { return g.__prDomOwnText(this._html); },
          html: function() { return g.__prDomInnerHtml(this._html); },
          outerHtml: function() { return this._html; },
          toString: function() { return this._html; },
          attr: function(name) { return g.__prDomAttr(this._html, String(name || "")); },
          select: function(sel) { return wrapList(g.__prDomSelect(this._html, String(sel || ""))); },
          selectFirst: function(sel) {
            var items = g.__prDomSelect(this._html, String(sel || ""));
            return items && items.length ? wrapElement(items[0]) : null;
          },
          getElementsByTag: function(tag) { return this.select(String(tag || "")); },
          getElementsByClass: function(cls) { return this.select("." + String(cls || "").trim().replace(/\s+/g, ".")); },
          getElementById: function(id) { return this.selectFirst("#" + String(id || "")); }
        };
      }

      function wrapList(arr) {
        var list = (arr || []).map(wrapElement);
        list.toArray = function() { return this.slice(); };
        list.size = function() { return this.length; };
        list.isEmpty = function() { return this.length === 0; };
        list.get = function(i) { return this[i]; };
        list.first = function() { return this.length ? this[0] : null; };
        list.last = function() { return this.length ? this[this.length - 1] : null; };
        list.text = function() { return this.map(function(e){ return e.text(); }).join("\n"); };
        list.html = function() { return this.map(function(e){ return e.html(); }).join("\n"); };
        list.outerHtml = function() { return this.map(function(e){ return e.outerHtml(); }).join("\n"); };
        list.attr = function(name) { return this.length ? this[0].attr(name) : ""; };
        list.select = function(sel) {
          var out = [];
          for (var i = 0; i < this.length; i++) {
            var sub = g.__prDomSelect(this[i]._html, String(sel || ""));
            for (var j = 0; j < sub.length; j++) out.push(sub[j]);
          }
          return wrapList(out);
        };
        return list;
      }

      function stringifyHeaders(headers) {
        if (!headers) return "{}";
        if (typeof headers === "string") return headers;
        try { return JSON.stringify(headers); } catch (e) { return "{}"; }
      }

      function wrapJavaMap(raw) {
        var obj = {};
        if (raw && typeof raw === "object") {
          for (var k in raw) {
            if (Object.prototype.hasOwnProperty.call(raw, k)) {
              obj[k] = raw[k];
            }
          }
        }
        var methods = {
          get: function(k) {
            var key = String(k === undefined || k === null ? "" : k);
            return Object.prototype.hasOwnProperty.call(obj, key) ? obj[key] : null;
          },
          put: function(k, v) {
            var key = String(k === undefined || k === null ? "" : k);
            var prev = Object.prototype.hasOwnProperty.call(obj, key) ? obj[key] : null;
            obj[key] = (v === undefined || v === null) ? "" : String(v);
            return prev;
          },
          remove: function(k) {
            var key = String(k === undefined || k === null ? "" : k);
            var prev = Object.prototype.hasOwnProperty.call(obj, key) ? obj[key] : null;
            delete obj[key];
            return prev;
          },
          containsKey: function(k) {
            var key = String(k === undefined || k === null ? "" : k);
            return Object.prototype.hasOwnProperty.call(obj, key);
          },
          isEmpty: function() { return Object.keys(obj).length === 0; },
          size: function() { return Object.keys(obj).length; },
          keySet: function() { return Object.keys(obj); }
        };
        for (var m in methods) {
          Object.defineProperty(obj, m, { value: methods[m], enumerable: false, configurable: true });
        }
        return obj;
      }

      if (g.source) {
        if (typeof g.source.__rawGetLoginInfoMap === "function") {
          g.source.getLoginInfoMap = function() {
            return wrapJavaMap(g.source.__rawGetLoginInfoMap());
          };
        }
        if (typeof g.source.__rawGetLoginHeaderMap === "function") {
          g.source.getLoginHeaderMap = function() {
            return wrapJavaMap(g.source.__rawGetLoginHeaderMap());
          };
        }
      }

      g.java = {
        get: function(keyOrUrl, headers) {
          if (arguments.length >= 2) {
            return wrapResponse(g.__prHttpRequest("GET", String(keyOrUrl || ""), "", stringifyHeaders(headers)));
          }
          return g.__prVarGet(String(keyOrUrl || ""));
        },
        put: function(k, v) {
          var str = (v === undefined || v === null) ? "" : String(v);
          return g.__prVarPut(String(k || ""), str);
        },
        log: function(msg) {
          var s = (msg === undefined || msg === null) ? "" : (typeof msg === "object" ? JSON.stringify(msg) : String(msg));
          g.__prLog(s);
          return msg;
        },
        toast: function() { return ""; },
        longToast: function() { return ""; },
        ajax: function(urlOrList) {
          if (Array.isArray(urlOrList)) {
            return urlOrList.map(function(u) { return g.__prAjax(String(u || "")); });
          }
          return g.__prAjax(String(urlOrList || ""));
        },
        ajaxAll: function(urls) {
          var list = Array.isArray(urls) ? urls : [urls];
          return list.map(function(u) { return wrapResponse(g.__prConnect(String(u || ""), "{}")); });
        },
        post: function(url, body, headers) {
          var b = (body === undefined || body === null) ? "" : (typeof body === "object" ? JSON.stringify(body) : String(body));
          return wrapResponse(g.__prHttpRequest("POST", String(url || ""), b, stringifyHeaders(headers)));
        },
        connect: function(url, headers) {
          return wrapResponse(g.__prConnect(String(url || ""), stringifyHeaders(headers)));
        },
        setContent: function(content, base) {
          g.__prSetContent(
            (content === undefined || content === null) ? "" : (typeof content === "object" ? JSON.stringify(content) : String(content)),
            (base === undefined || base === null) ? "" : String(base)
          );
          return g.java;
        },
        getString: function(rule, isUrl) {
          return g.__prGetString(String(rule || ""), Boolean(isUrl));
        },
        getStringList: function(rule, isUrl) {
          return g.__prGetStringList(String(rule || ""), Boolean(isUrl));
        },
        getElements: function(rule) {
          return wrapList(g.__prGetElements(String(rule || "")));
        },
        getElement: function(rule) {
          return wrapList(g.__prGetElements(String(rule || "")));
        },
        base64Encode: function(str) { return g.__prBase64Encode(String(str === undefined || str === null ? "" : str)); },
        base64Decode: function(str, charset) { return g.__prBase64Decode(String(str || ""), String(charset || "utf-8")); },
        base64DecodeToByteArray: function(str) { return g.__prBase64DecodeBytes(String(str || "")); },
        md5Encode: function(str) { return g.__prMd5Encode(String(str === undefined || str === null ? "" : str)); },
        md5Encode16: function(str) { return g.__prMd5Encode(String(str === undefined || str === null ? "" : str)).substring(8, 24); },
        HMacHex: function(data, algo, key) { return g.__prHMac(String(data || ""), String(algo || "HmacSHA256"), String(key || ""), false); },
        HMacBase64: function(data, algo, key) { return g.__prHMac(String(data || ""), String(algo || "HmacSHA256"), String(key || ""), true); },
        desEncodeToBase64String: function(data, key) { return g.__prSymCrypt("DES/ECB/PKCS5Padding", String(key || ""), "", String(data || ""), true, "base64"); },
        desDecodeToString: function(data, key) { return g.__prSymCrypt("DES/ECB/PKCS5Padding", String(key || ""), "", String(data || ""), false, "str"); },
        aesBase64DecodeToString: function(data, key, mode, iv) {
          return g.__prSymCrypt(String(mode || "AES/CBC/PKCS5Padding"), String(key || ""), String(iv || ""), String(data || ""), false, "str");
        },
        aesEncodeToBase64String: function(data, key, mode, iv) {
          return g.__prSymCrypt(String(mode || "AES/CBC/PKCS5Padding"), String(key || ""), String(iv || ""), String(data || ""), true, "base64");
        },
        hexEncodeToString: function(str) { return g.__prHexEncode(String(str || "")); },
        hexDecodeToString: function(hex) { return g.__prHexDecode(String(hex || "")); },
        encodeURI: function(str, enc) { return g.__prEncodeURI(String(str === undefined || str === null ? "" : str), String(enc || "utf-8")); },
        timeFormat: function(ts) { return g.__prTimeFormat(Number(ts || 0), "yyyy/MM/dd HH:mm", 8); },
        timeFormatUTC: function(ts, fmt, sh) { return g.__prTimeFormat(Number(ts || 0), String(fmt || "yyyy-MM-dd HH:mm:ss"), Number(sh || 0)); },
        t2s: function(str) { return g.__prT2S(String(str === undefined || str === null ? "" : str)); },
        s2t: function(str) { return g.__prS2T(String(str === undefined || str === null ? "" : str)); },
        toNumChapter: function(str) { return g.__prToNumChapter(String(str === undefined || str === null ? "" : str)); },
        getWebViewUA: function() { return g.__prWebViewUA(); },
        webView: function(html, url, js) {
          var h = (html === undefined || html === null) ? "" : String(html);
          var u = (url === undefined || url === null) ? "" : String(url);
          var j = (js === undefined || js === null) ? "" : String(js);
          return g.__prWebView(h, u, j, "", "");
        },
        webViewGetSource: function(html, url, js, sourceRegex) {
          var h = (html === undefined || html === null) ? "" : String(html);
          var u = (url === undefined || url === null) ? "" : String(url);
          var j = (js === undefined || js === null) ? "" : String(js);
          var r = (sourceRegex === undefined || sourceRegex === null) ? "" : String(sourceRegex);
          return g.__prWebView(h, u, j, r, "");
        },
        startBrowser: function(url, title) {
          var t = (title === undefined || title === null || String(title).trim() === "") ? "网页验证" : String(title);
          g.__prWebView("", String(url || ""), "", "", t);
          return "";
        },
        startBrowserAwait: function(url, title) {
          var t = (title === undefined || title === null || String(title).trim() === "") ? "网页验证" : String(title);
          var body = g.__prWebView("", String(url || ""), "", "", t);
          return wrapResponse({ body: body, url: String(url || ""), statusCode: body ? 200 : 0, headers: {} });
        },
        androidId: function() { return "pureread-ios-device"; },
        deviceID: function() { return "pureread-ios-device"; },
        htmlFormat: function(str) { return g.__prHtmlFormat(String(str === undefined || str === null ? "" : str)); },
        randomUUID: function() { return g.__prRandomUUID(); },
        createSymmetricCrypto: function(transformation, key, iv) {
          var t = String(transformation || "AES/CBC/PKCS5Padding");
          var k = String(key || "");
          var v = (iv === undefined || iv === null) ? "" : String(iv);
          return {
            decryptStr: function(data) { return g.__prSymCrypt(t, k, v, String(data || ""), false, "str"); },
            decrypt: function(data) { return g.__prSymCrypt(t, k, v, String(data || ""), false, "str"); },
            encryptBase64: function(data) { return g.__prSymCrypt(t, k, v, String(data || ""), true, "base64"); },
            encryptHex: function(data) { return g.__prSymCrypt(t, k, v, String(data || ""), true, "hex"); }
          };
        }
      };

      g.cookie = {
        getCookie: function(url) { return g.__prCookieGet(String(url || "")); },
        getKey: function(url, key) { return g.__prCookieGetKey(String(url || ""), String(key || "")); },
        setCookie: function(url, str) { g.__prCookieSet(String(url || ""), String(str || "")); },
        replaceCookie: function(url, str) { g.__prCookieSet(String(url || ""), String(str || "")); },
        removeCookie: function(url) { g.__prCookieRemove(String(url || "")); }
      };

      g.cache = {
        get: function(k) { return g.__prCacheGet(String(k || "")); },
        put: function(k, v, ttl) { g.__prCachePut(String(k || ""), String(v === undefined || v === null ? "" : v), Number(ttl || 0)); },
        delete: function(k) { g.__prCacheDelete(String(k || "")); },
        getFromMemory: function(k) { return g.__prCacheGet(String(k || "")); },
        putMemory: function(k, v) { g.__prCachePut(String(k || ""), String(v === undefined || v === null ? "" : v), 0); },
        deleteMemory: function(k) { g.__prCacheDelete(String(k || "")); },
        getFile: function(k) { return g.__prCacheGet("file:" + String(k || "")); },
        putFile: function(k, v) { g.__prCachePut("file:" + String(k || ""), String(v === undefined || v === null ? "" : v), 0); }
      };

      g.org = {
        jsoup: {
          Jsoup: {
            parse: function(html) { return wrapElement(String(html || "")); },
            connect: function(url) {
              var reqHeaders = {};
              var conn = {
                userAgent: function(ua) { reqHeaders["User-Agent"] = String(ua || ""); return conn; },
                header: function(k, v) { reqHeaders[String(k || "")] = String(v || ""); return conn; },
                headers: function(map) { if (map && typeof map === "object") { for (var k in map) reqHeaders[k] = String(map[k]); } return conn; },
                timeout: function() { return conn; },
                ignoreContentType: function() { return conn; },
                ignoreHttpErrors: function() { return conn; },
                get: function() { return wrapElement(g.__prConnect(String(url || ""), stringifyHeaders(reqHeaders)).body || ""); },
                post: function() { return wrapElement(g.__prHttpRequest("POST", String(url || ""), "", stringifyHeaders(reqHeaders)).body || ""); },
                execute: function() { return wrapResponse(g.__prConnect(String(url || ""), stringifyHeaders(reqHeaders))); }
              };
              return conn;
            }
          }
        }
      };

      // 当上游 CSS 规则输出 HTML 字符串数组作为 `result` 时，兼容 Legado Jsoup `Elements.toArray()` / `.size()` 调用而不破坏普通数组行为
      if (Array.isArray(g.result)) {
        g.result.toArray = function() {
          return this.map(function(item) {
            return (typeof item === "string" && item.trim().indexOf("<") === 0) ? wrapElement(item) : item;
          });
        };
        g.result.size = function() { return this.length; };
        g.result.get = function(i) {
          var item = this[i];
          return (typeof item === "string" && item.trim().indexOf("<") === 0) ? wrapElement(item) : item;
        };
      }
    })(this);
    """#

    private static func runOnVM(
        _ vm: JSVirtualMachine,
        script: String,
        input: PureJSONValue,
        context: PureReadJSContext,
        syncExecutor: (any PureReadSyncHTTPExecutor)?,
        cookieJar: (any PureReadCookieJar)?,
        webViewRenderer: (any PureReadWebViewRenderer)?,
        authStore: PureReadSourceAuthStore,
        cacheStore: PureReadJSCacheStore
    ) throws -> PureReadJSEvalOutput {
        guard let jsContext = JSContext(virtualMachine: vm) else {
            throw PureReadRuleError.scriptFailed("无法初始化 JSContext")
        }

        let errorBox = LockedBox<String?>(nil)
        jsContext.exceptionHandler = { _, exception in
            errorBox.value = exception?.toString() ?? "未知 JavaScript 错误"
        }

        let variablesBox = LockedBox(context.variables)
        let explicitContentSet = LockedBox(false)
        let initialContent = context.originalContent ?? input.stringValue
        let fallbackResultContent = input.stringValue
        let currentContentBox = LockedBox(initialContent)
        let currentBaseUrlBox = LockedBox(context.baseUrl)
        let scopeID = context.source?.bookSourceUrl

        // 注入标准变量
        jsContext.setObject(context.baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        jsContext.setObject(context.key ?? "", forKeyedSubscript: "key" as NSString)
        jsContext.setObject(context.page ?? 1, forKeyedSubscript: "page" as NSString)
        jsContext.setObject(toJSObject(input), forKeyedSubscript: "result" as NSString)
        jsContext.setObject(initialContent, forKeyedSubscript: "src" as NSString)

        // 注入 `source` 宿主对象（兼容 `source.getKey()` / `source.key` / `source.getVariable()` / `source.setVariable()` / 登录信息兜底）
        let sourceObj = JSValue(newObjectIn: jsContext)!
        let srcUrl = context.source?.bookSourceUrl ?? ""
        let srcName = context.source?.bookSourceName ?? ""
        sourceObj.setObject(srcUrl, forKeyedSubscript: "bookSourceUrl" as NSString)
        sourceObj.setObject(srcName, forKeyedSubscript: "bookSourceName" as NSString)
        sourceObj.setObject(context.source?.bookSourceComment ?? "", forKeyedSubscript: "bookSourceComment" as NSString)
        sourceObj.setObject(context.source?.bookSourceGroup ?? "", forKeyedSubscript: "bookSourceGroup" as NSString)
        sourceObj.setObject(context.source?.loginUrl ?? "", forKeyedSubscript: "loginUrl" as NSString)
        sourceObj.setObject(context.source?.header ?? "", forKeyedSubscript: "header" as NSString)
        sourceObj.setObject(srcUrl, forKeyedSubscript: "key" as NSString)
        let getKeyBlock: @convention(block) () -> String = { srcUrl }
        let getTagBlock: @convention(block) () -> String = { srcName }
        let getSrcVarBlock: @convention(block) () -> String = { cacheStore.getSourceVariable(for: srcUrl) }
        let setSrcVarBlock: @convention(block) (String) -> Void = { val in cacheStore.setSourceVariable(val, for: srcUrl) }
        let getLoginHeaderBlock: @convention(block) () -> String = { authStore.loginHeader(for: srcUrl) }
        let getLoginHeaderMapBlock: @convention(block) () -> [String: String] = { authStore.loginHeaderMap(for: srcUrl) }
        let putLoginHeaderBlock: @convention(block) (JSValue) -> Void = { val in
            guard !val.isUndefined, !val.isNull else {
                authStore.removeLoginHeader(for: srcUrl)
                return
            }
            if val.isString, let str = val.toString() {
                authStore.putLoginHeader(str, for: srcUrl)
            } else if val.isObject, let dict = val.toDictionary(),
                      let data = try? JSONSerialization.data(withJSONObject: dict),
                      let str = String(data: data, encoding: .utf8) {
                authStore.putLoginHeader(str, for: srcUrl)
            }
        }
        let removeLoginHeaderBlock: @convention(block) () -> Void = { authStore.removeLoginHeader(for: srcUrl) }
        let getLoginInfoBlock: @convention(block) () -> String = { authStore.loginInfoJSON(for: srcUrl) }
        let getLoginInfoMapBlock: @convention(block) () -> [String: String] = { authStore.loginInfoMap(for: srcUrl) }
        let putLoginInfoBlock: @convention(block) (JSValue) -> Void = { val in
            guard !val.isUndefined, !val.isNull else {
                authStore.putLoginInfo([:], for: srcUrl)
                return
            }
            if val.isString, let str = val.toString() {
                authStore.putLoginInfoJSON(str, for: srcUrl)
            } else if val.isObject, let dict = val.toDictionary() {
                var mapped: [String: String] = [:]
                for (k, v) in dict { mapped[String(describing: k)] = String(describing: v) }
                authStore.putLoginInfo(mapped, for: srcUrl)
            }
        }
        let noopBlock: @convention(block) () -> Void = {}
        sourceObj.setObject(getKeyBlock, forKeyedSubscript: "getKey" as NSString)
        sourceObj.setObject(getTagBlock, forKeyedSubscript: "getTag" as NSString)
        sourceObj.setObject(getSrcVarBlock, forKeyedSubscript: "getVariable" as NSString)
        sourceObj.setObject(setSrcVarBlock, forKeyedSubscript: "setVariable" as NSString)
        sourceObj.setObject(getLoginHeaderBlock, forKeyedSubscript: "getLoginHeader" as NSString)
        sourceObj.setObject(getLoginHeaderMapBlock, forKeyedSubscript: "getLoginHeaderMap" as NSString)
        sourceObj.setObject(getLoginHeaderMapBlock, forKeyedSubscript: "__rawGetLoginHeaderMap" as NSString)
        sourceObj.setObject(putLoginHeaderBlock, forKeyedSubscript: "putLoginHeader" as NSString)
        sourceObj.setObject(removeLoginHeaderBlock, forKeyedSubscript: "removeLoginHeader" as NSString)
        sourceObj.setObject(getLoginInfoBlock, forKeyedSubscript: "getLoginInfo" as NSString)
        sourceObj.setObject(getLoginInfoMapBlock, forKeyedSubscript: "getLoginInfoMap" as NSString)
        sourceObj.setObject(getLoginInfoMapBlock, forKeyedSubscript: "__rawGetLoginInfoMap" as NSString)
        sourceObj.setObject(putLoginInfoBlock, forKeyedSubscript: "putLoginInfo" as NSString)
        sourceObj.setObject(noopBlock, forKeyedSubscript: "refreshExplore" as NSString)
        sourceObj.setObject(noopBlock, forKeyedSubscript: "refreshJSLib" as NSString)
        jsContext.setObject(sourceObj, forKeyedSubscript: "source" as NSString)

        // 注入 `book` 宿主对象
        let bookUrl = context.book?.bookUrl ?? ""
        let bookObj = JSValue(newObjectIn: jsContext)!
        bookObj.setObject(bookUrl, forKeyedSubscript: "bookUrl" as NSString)
        bookObj.setObject(context.book?.name ?? "", forKeyedSubscript: "name" as NSString)
        bookObj.setObject(context.book?.author ?? "", forKeyedSubscript: "author" as NSString)
        bookObj.setObject(context.book?.tocUrl ?? "", forKeyedSubscript: "tocUrl" as NSString)
        bookObj.setObject(context.book?.origin ?? srcUrl, forKeyedSubscript: "origin" as NSString)
        bookObj.setObject(context.book?.intro ?? "", forKeyedSubscript: "intro" as NSString)
        bookObj.setObject(context.book?.coverUrl ?? "", forKeyedSubscript: "coverUrl" as NSString)
        bookObj.setObject(context.book?.category ?? "", forKeyedSubscript: "kind" as NSString)
        bookObj.setObject(context.book?.wordCount ?? "", forKeyedSubscript: "wordCount" as NSString)
        bookObj.setObject(context.book?.latestChapterTitle ?? "", forKeyedSubscript: "lastChapter" as NSString)
        bookObj.setObject(context.book?.currentChapterIndex ?? 0, forKeyedSubscript: "durChapterIndex" as NSString)
        bookObj.setObject(context.book?.currentChapterTitle ?? "", forKeyedSubscript: "durChapterTitle" as NSString)
        let getBookVarBlock: @convention(block) (String) -> String = { k in
            if !bookUrl.isEmpty {
                let stored = cacheStore.getBookVariable(bookUrl: bookUrl, key: k)
                if !stored.isEmpty { return stored }
            }
            return variablesBox.withLock { $0[k] ?? "" }
        }
        let putBookVarBlock: @convention(block) (String, String) -> Void = { k, v in
            if !bookUrl.isEmpty { cacheStore.putBookVariable(bookUrl: bookUrl, key: k, value: v) }
            variablesBox.withLock { $0[k] = v }
        }
        bookObj.setObject(getBookVarBlock, forKeyedSubscript: "getVariable" as NSString)
        bookObj.setObject(putBookVarBlock, forKeyedSubscript: "putVariable" as NSString)
        bookObj.setObject(noopBlock, forKeyedSubscript: "setReverseToc" as NSString)
        jsContext.setObject(bookObj, forKeyedSubscript: "book" as NSString)
        jsContext.setObject(bookUrl, forKeyedSubscript: "bookUrl" as NSString)

        // 注入 `chapter` 宿主对象
        let chapterUrl = context.chapter?.url ?? ""
        let chapterObj = JSValue(newObjectIn: jsContext)!
        chapterObj.setObject(chapterUrl, forKeyedSubscript: "url" as NSString)
        chapterObj.setObject(context.chapter?.title ?? "", forKeyedSubscript: "title" as NSString)
        chapterObj.setObject(context.chapter?.index ?? 0, forKeyedSubscript: "index" as NSString)
        chapterObj.setObject(context.chapter?.isVolume ?? false, forKeyedSubscript: "isVolume" as NSString)
        chapterObj.setObject(getBookVarBlock, forKeyedSubscript: "getVariable" as NSString)
        chapterObj.setObject(putBookVarBlock, forKeyedSubscript: "putVariable" as NSString)
        jsContext.setObject(chapterObj, forKeyedSubscript: "chapter" as NSString)
        jsContext.setObject(chapterUrl, forKeyedSubscript: "chapterUrl" as NSString)

        for (varKey, varVal) in context.variables where !varKey.isEmpty {
            jsContext.setObject(varVal, forKeyedSubscript: varKey as NSString)
        }

        // 注入底层宿主原语（供 hostBootstrapJS 封装为完整的 `java` / `cookie` / `cache` / `org.jsoup`）
        let prVarGet: @convention(block) (String) -> String = { key in
            variablesBox.withLock { $0[key] ?? "" }
        }
        let prVarPut: @convention(block) (String, String) -> String = { key, value in
            variablesBox.withLock { $0[key] = value }
            return value
        }
        let prLog: @convention(block) (String) -> Void = { msg in
            PureReadDiagnostics.shared.record(.info, category: "rule-js", message: String(msg.prefix(200)))
        }
        let prBase64Encode: @convention(block) (String) -> String = { raw in
            Data(raw.utf8).base64EncodedString()
        }
        let prBase64Decode: @convention(block) (String, String) -> String = { raw, charset in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else { return "" }
            let enc = PureReadTextDecoder.encoding(named: charset) ?? .utf8
            return String(data: data, encoding: enc) ?? String(decoding: data, as: UTF8.self)
        }
        let prBase64DecodeBytes: @convention(block) (String) -> [Int] = { raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else { return [] }
            return data.map { Int(Int8(bitPattern: $0)) }
        }
        let prMd5Encode: @convention(block) (String) -> String = { raw in
            Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let prHMac: @convention(block) (String, String, String, Bool) -> String = { dataStr, algo, keyStr, asBase64 in
            Self.computeHMAC(data: dataStr, algorithm: algo, key: keyStr, base64: asBase64)
        }
        let prHexEncode: @convention(block) (String) -> String = { raw in
            Data(raw.utf8).map { String(format: "%02x", $0) }.joined()
        }
        let prHexDecode: @convention(block) (String) -> String = { hex in
            Self.hexDecodeToString(hex)
        }
        let prEncodeURI: @convention(block) (String, String) -> String = { raw, charset in
            let enc = PureReadTextDecoder.encoding(named: charset) ?? .utf8
            return PureReadURLTemplateEngine.percentEncode(raw, encoding: enc)
        }
        let prTimeFormat: @convention(block) (Double, String, Double) -> String = { ts, fmt, sh in
            Self.formatTimestamp(ts, pattern: fmt, shiftHours: sh)
        }
        let prT2S: @convention(block) (String) -> String = { raw in
            raw.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? raw
        }
        let prS2T: @convention(block) (String) -> String = { raw in
            raw.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? raw
        }
        let prToNumChapter: @convention(block) (String) -> String = { raw in
            Self.convertChineseChapterNumbers(raw)
        }
        let prWebViewUA: @convention(block) () -> String = {
            PureReadURLSessionTransport.Options.defaultMobileBrowserUserAgent
        }
        let prWebView: @convention(block) (String, String, String, String, String) -> String = { html, rawURL, jsCode, sourceRegex, interactiveTitle in
            guard let webViewRenderer else { return "" }
            let base = currentBaseUrlBox.value
            let fallbackBase = base.isEmpty ? srcUrl : base
            let cleanBase = fallbackBase.split(separator: "#", maxSplits: 1).first.map(String.init) ?? fallbackBase
            let targetURL: URL?
            if rawURL.isEmpty {
                targetURL = URL(string: cleanBase)
            } else {
                let (pathOnly, _) = PureReadURLTemplateEngine.splitTemplateAndOptions(rawURL)
                targetURL = URL(string: pathOnly, relativeTo: URL(string: cleanBase))?.absoluteURL
            }
            guard let url = targetURL else { return "" }
            var reqHeaders = authStore.loginHeaderMap(for: srcUrl)
            if let sourceHdr = context.source?.header,
               let parsed = PureReadURLTemplateEngine.parseLenientJSONObject(sourceHdr) {
                for (k, v) in parsed where reqHeaders[k] == nil {
                    let s = v.stringValue
                    if !s.isEmpty { reqHeaders[k] = s }
                }
            }
            let isInteractive = !interactiveTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let renderReq = PureReadWebViewRenderRequest(
                url: url,
                html: html.isEmpty ? nil : html,
                headers: reqHeaders,
                js: jsCode.isEmpty ? nil : jsCode,
                sourceRegex: sourceRegex.isEmpty ? nil : sourceRegex,
                timeoutSeconds: isInteractive ? 120 : 18,
                scopeID: scopeID,
                interactiveTitle: isInteractive ? interactiveTitle : nil
            )
            let sem = DispatchSemaphore(value: 0)
            let outBox = LockedBox<PureReadWebViewRenderResult?>(nil)
            Task.detached(priority: .userInitiated) {
                outBox.value = try? await webViewRenderer.render(renderReq)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + (isInteractive ? 125 : 20))
            guard let result = outBox.value else { return "" }
            if !sourceRegex.isEmpty, let matched = result.matchedResourceURL, !matched.isEmpty {
                return matched
            }
            if !jsCode.isEmpty, let jsRes = result.jsResult, !jsRes.isEmpty {
                return jsRes
            }
            return result.html
        }
        let prHtmlFormat: @convention(block) (String) -> String = { raw in
            PureReadBookSourceService.cleanHTMLContentIfNeeded(raw)
        }
        let prRandomUUID: @convention(block) () -> String = {
            UUID().uuidString
        }
        let prSymCrypt: @convention(block) (String, String, String, String, Bool, String) -> String = { trans, key, iv, data, encrypt, mode in
            Self.runSymmetricCrypto(transformation: trans, key: key, iv: iv, input: data, encrypt: encrypt, outputMode: mode)
        }

        // 网络请求原语（支持 `,{"method":"POST","body":...,"headers":...}`）
        let prAjax: @convention(block) (String) -> String = { rawURL in
            guard let syncExecutor, !rawURL.isEmpty else { return "" }
            let base = currentBaseUrlBox.value
            guard let req = try? PureReadURLTemplateEngine.buildRequest(
                template: rawURL,
                baseUrl: base.isEmpty ? srcUrl : base,
                scopeID: scopeID
            ) else { return "" }
            return (try? syncExecutor.executeSync(req).decodedText) ?? ""
        }
        let prConnect: @convention(block) (String, String) -> [String: Any] = { rawURL, headersJSON in
            guard let syncExecutor, !rawURL.isEmpty else {
                return ["body": "", "url": rawURL, "statusCode": 0, "headers": [:]]
            }
            let base = currentBaseUrlBox.value
            let defaultHeaders = Self.parseHeadersDict(headersJSON)
            guard let req = try? PureReadURLTemplateEngine.buildRequest(
                template: rawURL,
                baseUrl: base.isEmpty ? srcUrl : base,
                scopeID: scopeID,
                defaultHeaders: defaultHeaders
            ) else {
                return ["body": "", "url": rawURL, "statusCode": 0, "headers": [:]]
            }
            guard let resp = try? syncExecutor.executeSync(req) else {
                return ["body": "", "url": rawURL, "statusCode": 0, "headers": [:]]
            }
            return [
                "body": resp.decodedText,
                "url": resp.finalURL.absoluteString,
                "statusCode": resp.statusCode,
                "headers": resp.headers
            ]
        }
        let prHttpRequest: @convention(block) (String, String, String, String) -> [String: Any] = { method, rawURL, body, headersJSON in
            guard let syncExecutor, !rawURL.isEmpty else {
                return ["body": "", "url": rawURL, "statusCode": 0, "headers": [:]]
            }
            let base = currentBaseUrlBox.value
            let cleanBase = (base.isEmpty ? srcUrl : base).split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            guard let resolved = URL(string: rawURL, relativeTo: URL(string: cleanBase))?.absoluteURL else {
                return ["body": "", "url": rawURL, "statusCode": 0, "headers": [:]]
            }
            var urlReq = URLRequest(url: resolved)
            urlReq.httpMethod = method.uppercased()
            for (k, v) in Self.parseHeadersDict(headersJSON) {
                urlReq.setValue(v, forHTTPHeaderField: k)
            }
            if !body.isEmpty {
                urlReq.httpBody = Data(body.utf8)
                if urlReq.value(forHTTPHeaderField: "Content-Type") == nil {
                    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isJSON = (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
                    urlReq.setValue(
                        isJSON ? "application/json; charset=utf-8" : "application/x-www-form-urlencoded; charset=utf-8",
                        forHTTPHeaderField: "Content-Type"
                    )
                }
            }
            let req = PureReadHTTPRequest(urlRequest: urlReq, scopeID: scopeID)
            guard let resp = try? syncExecutor.executeSync(req) else {
                return ["body": "", "url": resolved.absoluteString, "statusCode": 0, "headers": [:]]
            }
            return [
                "body": resp.decodedText,
                "url": resp.finalURL.absoluteString,
                "statusCode": resp.statusCode,
                "headers": resp.headers
            ]
        }

        // 同步规则与 DOM 原语（`java.setContent` / `java.getString` / `java.getElements` / `org.jsoup.Jsoup.parse`）
        let prSetContent: @convention(block) (String, String) -> Void = { content, base in
            currentContentBox.value = content
            explicitContentSet.value = true
            if !base.isEmpty { currentBaseUrlBox.value = base }
        }
        let prGetString: @convention(block) (String, Bool) -> String = { rule, isUrl in
            var items = PureReadRuleEngine.evaluateNonJSSync(
                rule: rule,
                input: currentContentBox.value,
                variables: variablesBox.value,
                book: context.book,
                chapter: context.chapter
            )
            if items.isEmpty, !explicitContentSet.value, fallbackResultContent != currentContentBox.value {
                items = PureReadRuleEngine.evaluateNonJSSync(
                    rule: rule,
                    input: fallbackResultContent,
                    variables: variablesBox.value,
                    book: context.book,
                    chapter: context.chapter
                )
            }
            if isUrl {
                guard let first = items.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    return ""
                }
                return PureReadURLTemplateEngine.resolveURL(first, relativeTo: currentBaseUrlBox.value)
            }
            return items.joined(separator: "\n")
        }
        let prGetStringList: @convention(block) (String, Bool) -> [String] = { rule, isUrl in
            var items = PureReadRuleEngine.evaluateNonJSSync(
                rule: rule,
                input: currentContentBox.value,
                variables: variablesBox.value,
                book: context.book,
                chapter: context.chapter
            )
            if items.isEmpty, !explicitContentSet.value, fallbackResultContent != currentContentBox.value {
                items = PureReadRuleEngine.evaluateNonJSSync(
                    rule: rule,
                    input: fallbackResultContent,
                    variables: variablesBox.value,
                    book: context.book,
                    chapter: context.chapter
                )
            }
            if isUrl {
                let base = currentBaseUrlBox.value
                return items.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: base) }.filter { !$0.isEmpty }
            }
            return items
        }
        let prGetElements: @convention(block) (String) -> [String] = { rule in
            var els = PureReadRuleEngine.evaluateElementsHTMLSync(rule: rule, html: currentContentBox.value)
            if els.isEmpty, !explicitContentSet.value, fallbackResultContent != currentContentBox.value {
                els = PureReadRuleEngine.evaluateElementsHTMLSync(rule: rule, html: fallbackResultContent)
            }
            return els
        }
        let prDomSelect: @convention(block) (String, String) -> [String] = { html, sel in
            Self.swiftSoupSelect(html: html, selector: sel)
        }
        let prDomText: @convention(block) (String) -> String = { html in
            (try? SwiftSoup.parseBodyFragment(html).text()) ?? ""
        }
        let prDomOwnText: @convention(block) (String) -> String = { html in
            guard let doc = try? SwiftSoup.parseBodyFragment(html), let el = doc.body()?.children().first() else { return "" }
            return el.ownText()
        }
        let prDomInnerHtml: @convention(block) (String) -> String = { html in
            guard let doc = try? SwiftSoup.parseBodyFragment(html), let el = doc.body()?.children().first() else { return html }
            return (try? el.html()) ?? html
        }
        let prDomAttr: @convention(block) (String, String) -> String = { html, attr in
            guard let doc = try? SwiftSoup.parseBodyFragment(html), let el = doc.body()?.children().first() else { return "" }
            return (try? el.attr(attr)) ?? ""
        }

        // Cookie 与 Cache 原语
        let prCookieGet: @convention(block) (String) -> String = { rawURL in
            Self.syncGetCookieHeader(urlString: rawURL, scopeID: scopeID, jar: cookieJar, cacheStore: cacheStore)
        }
        let prCookieGetKey: @convention(block) (String, String) -> String = { rawURL, key in
            let header = Self.syncGetCookieHeader(urlString: rawURL, scopeID: scopeID, jar: cookieJar, cacheStore: cacheStore)
            for pair in header.split(separator: ";") {
                let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                if k == key {
                    return String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return ""
        }
        let prCookieSet: @convention(block) (String, String) -> Void = { rawURL, cookieStr in
            Self.syncSetCookieHeader(cookieStr, urlString: rawURL, scopeID: scopeID, jar: cookieJar, cacheStore: cacheStore)
        }
        let prCookieRemove: @convention(block) (String) -> Void = { rawURL in
            Self.syncRemoveCookie(urlString: rawURL, scopeID: scopeID, jar: cookieJar, cacheStore: cacheStore)
        }
        let prCacheGet: @convention(block) (String) -> Any = { k in
            cacheStore.getCache(k) ?? NSNull()
        }
        let prCachePut: @convention(block) (String, String, Double) -> Void = { k, v, ttl in
            cacheStore.putCache(k, value: v, ttlSeconds: ttl > 0 ? ttl : nil)
        }
        let prCacheDelete: @convention(block) (String) -> Void = { k in
            cacheStore.deleteCache(k)
        }

        jsContext.setObject(prVarGet, forKeyedSubscript: "__prVarGet" as NSString)
        jsContext.setObject(prVarPut, forKeyedSubscript: "__prVarPut" as NSString)
        jsContext.setObject(prLog, forKeyedSubscript: "__prLog" as NSString)
        jsContext.setObject(prBase64Encode, forKeyedSubscript: "__prBase64Encode" as NSString)
        jsContext.setObject(prBase64Decode, forKeyedSubscript: "__prBase64Decode" as NSString)
        jsContext.setObject(prBase64DecodeBytes, forKeyedSubscript: "__prBase64DecodeBytes" as NSString)
        jsContext.setObject(prMd5Encode, forKeyedSubscript: "__prMd5Encode" as NSString)
        jsContext.setObject(prHMac, forKeyedSubscript: "__prHMac" as NSString)
        jsContext.setObject(prHexEncode, forKeyedSubscript: "__prHexEncode" as NSString)
        jsContext.setObject(prHexDecode, forKeyedSubscript: "__prHexDecode" as NSString)
        jsContext.setObject(prEncodeURI, forKeyedSubscript: "__prEncodeURI" as NSString)
        jsContext.setObject(prTimeFormat, forKeyedSubscript: "__prTimeFormat" as NSString)
        jsContext.setObject(prT2S, forKeyedSubscript: "__prT2S" as NSString)
        jsContext.setObject(prS2T, forKeyedSubscript: "__prS2T" as NSString)
        jsContext.setObject(prToNumChapter, forKeyedSubscript: "__prToNumChapter" as NSString)
        jsContext.setObject(prWebViewUA, forKeyedSubscript: "__prWebViewUA" as NSString)
        jsContext.setObject(prWebView, forKeyedSubscript: "__prWebView" as NSString)
        jsContext.setObject(prHtmlFormat, forKeyedSubscript: "__prHtmlFormat" as NSString)
        jsContext.setObject(prRandomUUID, forKeyedSubscript: "__prRandomUUID" as NSString)
        jsContext.setObject(prSymCrypt, forKeyedSubscript: "__prSymCrypt" as NSString)
        jsContext.setObject(prAjax, forKeyedSubscript: "__prAjax" as NSString)
        jsContext.setObject(prConnect, forKeyedSubscript: "__prConnect" as NSString)
        jsContext.setObject(prHttpRequest, forKeyedSubscript: "__prHttpRequest" as NSString)
        jsContext.setObject(prSetContent, forKeyedSubscript: "__prSetContent" as NSString)
        jsContext.setObject(prGetString, forKeyedSubscript: "__prGetString" as NSString)
        jsContext.setObject(prGetStringList, forKeyedSubscript: "__prGetStringList" as NSString)
        jsContext.setObject(prGetElements, forKeyedSubscript: "__prGetElements" as NSString)
        jsContext.setObject(prDomSelect, forKeyedSubscript: "__prDomSelect" as NSString)
        jsContext.setObject(prDomText, forKeyedSubscript: "__prDomText" as NSString)
        jsContext.setObject(prDomOwnText, forKeyedSubscript: "__prDomOwnText" as NSString)
        jsContext.setObject(prDomInnerHtml, forKeyedSubscript: "__prDomInnerHtml" as NSString)
        jsContext.setObject(prDomAttr, forKeyedSubscript: "__prDomAttr" as NSString)
        jsContext.setObject(prCookieGet, forKeyedSubscript: "__prCookieGet" as NSString)
        jsContext.setObject(prCookieGetKey, forKeyedSubscript: "__prCookieGetKey" as NSString)
        jsContext.setObject(prCookieSet, forKeyedSubscript: "__prCookieSet" as NSString)
        jsContext.setObject(prCookieRemove, forKeyedSubscript: "__prCookieRemove" as NSString)
        jsContext.setObject(prCacheGet, forKeyedSubscript: "__prCacheGet" as NSString)
        jsContext.setObject(prCachePut, forKeyedSubscript: "__prCachePut" as NSString)
        jsContext.setObject(prCacheDelete, forKeyedSubscript: "__prCacheDelete" as NSString)

        _ = jsContext.evaluateScript(hostBootstrapJS)
        errorBox.value = nil

        // 先加载书源共享 jsLib（如有）
        if let jsLib = context.source?.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jsLib.isEmpty,
           !jsLib.hasPrefix("{") {
            _ = jsContext.evaluateScript(jsLib)
            // jsLib 偶发非致命兼容问题时保留主脚本执行机会（若主脚本依赖该函数，主脚本会明确报错）
            errorBox.value = nil
        }

        let evaluated = jsContext.evaluateScript(script)
        if let err = errorBox.value {
            throw PureReadRuleError.scriptFailed(err)
        }

        let outputValue = fromJSValue(evaluated)
        return PureReadJSEvalOutput(value: outputValue, variables: variablesBox.value)
    }

    // MARK: - 宿主工具实现

    private static func parseHeadersDict(_ raw: String) -> [String: String] {
        guard let parsed = PureReadURLTemplateEngine.parseLenientJSONObject(raw) else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in parsed {
            let s = v.stringValue
            if !s.isEmpty { out[k] = s }
        }
        return out
    }

    private static func swiftSoupSelect(html: String, selector: String) -> [String] {
        guard !html.isEmpty, !selector.isEmpty else { return [] }
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = String(trimmed.prefix(512)).lowercased()
        let doc: Document
        if lower.hasPrefix("<tr") {
            guard let d = try? SwiftSoup.parseBodyFragment("<table><tbody>\(trimmed)</tbody></table>") else { return [] }
            doc = d
        } else if lower.hasPrefix("<td") || lower.hasPrefix("<th") {
            guard let d = try? SwiftSoup.parseBodyFragment("<table><tbody><tr>\(trimmed)</tr></tbody></table>") else { return [] }
            doc = d
        } else if lower.contains("<html") || lower.contains("<head") || lower.hasPrefix("<!doctype") {
            guard let d = try? SwiftSoup.parse(trimmed) else { return [] }
            doc = d
        } else {
            guard let d = try? SwiftSoup.parseBodyFragment(trimmed) else { return [] }
            doc = d
        }
        guard let elements = try? doc.select(selector).array() else { return [] }
        return elements.compactMap { try? $0.outerHtml() }
    }

    private static func computeHMAC(data: String, algorithm: String, key: String, base64: Bool) -> String {
        let keyData = SymmetricKey(data: Data(key.utf8))
        let msgData = Data(data.utf8)
        let upper = algorithm.uppercased().replacingOccurrences(of: "-", with: "")
        let bytes: Data
        if upper.contains("SHA512") {
            bytes = Data(HMAC<SHA512>.authenticationCode(for: msgData, using: keyData))
        } else if upper.contains("SHA384") {
            bytes = Data(HMAC<SHA384>.authenticationCode(for: msgData, using: keyData))
        } else if upper.contains("SHA1") {
            bytes = Data(HMAC<Insecure.SHA1>.authenticationCode(for: msgData, using: keyData))
        } else if upper.contains("MD5") {
            bytes = Data(HMAC<Insecure.MD5>.authenticationCode(for: msgData, using: keyData))
        } else {
            bytes = Data(HMAC<SHA256>.authenticationCode(for: msgData, using: keyData))
        }
        return base64
            ? bytes.base64EncodedString()
            : bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDecodeToString(_ hex: String) -> String {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return "" }
        var data = Data()
        data.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2, limitedBy: clean.endIndex) ?? clean.endIndex
            guard next <= clean.endIndex, clean.distance(from: idx, to: next) == 2,
                  let byte = UInt8(clean[idx..<next], radix: 16) else {
                break
            }
            data.append(byte)
            idx = next
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func formatTimestamp(_ rawTs: Double, pattern: String, shiftHours: Double) -> String {
        guard rawTs > 0 else { return "" }
        let seconds = rawTs > 10_000_000_000 ? rawTs / 1_000.0 : rawTs
        let date = Date(timeIntervalSince1970: seconds)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: Int(shiftHours * 3600))
        formatter.dateFormat = pattern.isEmpty ? "yyyy-MM-dd HH:mm:ss" : pattern
        return formatter.string(from: date)
    }

    private static func convertChineseChapterNumbers(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"第([零〇一二两三四五六七八九十百千万]+)([章节回卷集部篇])"#) else {
            return input
        }
        let nsRange = NSRange(input.startIndex..., in: input)
        var out = input
        for match in regex.matches(in: input, range: nsRange).reversed() {
            guard let numRange = Range(match.range(at: 1), in: out),
                  let unitRange = Range(match.range(at: 2), in: out),
                  let fullRange = Range(match.range, in: out) else { continue }
            let cn = String(out[numRange])
            if let num = parseChineseInteger(cn) {
                let unit = String(out[unitRange])
                out.replaceSubrange(fullRange, with: "第\(num)\(unit)")
            }
        }
        return out
    }

    private static func parseChineseInteger(_ raw: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "万": 10000]
        var total = 0
        var section = 0
        var number = 0
        var hasValid = false
        for ch in raw {
            if let d = digits[ch] {
                number = d
                hasValid = true
            } else if let u = units[ch] {
                hasValid = true
                if u == 10000 {
                    section = (section + (number == 0 && section == 0 ? 1 : number)) * u
                    total += section
                    section = 0
                    number = 0
                } else {
                    if number == 0 && u == 10 && section == 0 && total == 0 {
                        number = 1
                    }
                    section += number * u
                    number = 0
                }
            } else {
                return nil
            }
        }
        return hasValid ? (total + section + number) : nil
    }

    private static func runSymmetricCrypto(
        transformation: String,
        key: String,
        iv: String,
        input: String,
        encrypt: Bool,
        outputMode: String
    ) -> String {
        let parts = transformation.uppercased().split(separator: "/").map(String.init)
        let algName = parts.indices.contains(0) ? parts[0] : "AES"
        let modeName = parts.indices.contains(1) ? parts[1] : "CBC"
        let padName = parts.indices.contains(2) ? parts[2] : "PKCS5PADDING"

        let alg: CCAlgorithm
        let blockSize: Int
        switch algName {
        case "DES":
            alg = CCAlgorithm(kCCAlgorithmDES)
            blockSize = kCCBlockSizeDES
        case "DESEDE", "3DES":
            alg = CCAlgorithm(kCCAlgorithm3DES)
            blockSize = kCCBlockSize3DES
        default:
            alg = CCAlgorithm(kCCAlgorithmAES)
            blockSize = kCCBlockSizeAES128
        }

        var options: CCOptions = 0
        if modeName == "ECB" { options |= CCOptions(kCCOptionECBMode) }
        if !padName.contains("NOPADDING") { options |= CCOptions(kCCOptionPKCS7Padding) }

        let keyData = Data(key.utf8)
        let ivData = iv.isEmpty ? nil : Data(iv.utf8)
        let inputData: Data
        if encrypt {
            inputData = Data(input.utf8)
        } else if let b64 = Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters) {
            inputData = b64
        } else {
            return ""
        }

        var outBuffer = Data(count: inputData.count + blockSize * 2)
        let outCapacity = outBuffer.count
        var outLength: Int = 0

        let status: CCCryptorStatus = outBuffer.withUnsafeMutableBytes { outBytes in
            inputData.withUnsafeBytes { inBytes in
                keyData.withUnsafeBytes { keyBytes in
                    if let ivData {
                        return ivData.withUnsafeBytes { ivBytes in
                            CCCrypt(
                                encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt),
                                alg,
                                options,
                                keyBytes.baseAddress, keyData.count,
                                ivBytes.baseAddress,
                                inBytes.baseAddress, inputData.count,
                                outBytes.baseAddress, outCapacity,
                                &outLength
                            )
                        }
                    } else {
                        return CCCrypt(
                            encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt),
                            alg,
                            options,
                            keyBytes.baseAddress, keyData.count,
                            nil,
                            inBytes.baseAddress, inputData.count,
                            outBytes.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        outBuffer.count = outLength
        if encrypt {
            if outputMode == "hex" {
                return outBuffer.map { String(format: "%02x", $0) }.joined()
            }
            return outBuffer.base64EncodedString()
        }
        return String(decoding: outBuffer, as: UTF8.self)
    }

    private static func syncGetCookieHeader(
        urlString: String,
        scopeID: String?,
        jar: (any PureReadCookieJar)?,
        cacheStore: PureReadJSCacheStore
    ) -> String {
        let clean = urlString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? urlString
        guard let url = URL(string: clean), let host = url.host else { return "" }
        if let jar {
            let sem = DispatchSemaphore(value: 0)
            let box = LockedBox<String?>(nil)
            Task.detached(priority: .userInitiated) {
                box.value = await jar.cookieHeader(for: url, scopeID: scopeID)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.0)
            if let header = box.value, !header.isEmpty { return header }
        }
        return cacheStore.getFallbackCookieHeader(host: host)
    }

    private static func syncSetCookieHeader(
        _ cookieStr: String,
        urlString: String,
        scopeID: String?,
        jar: (any PureReadCookieJar)?,
        cacheStore: PureReadJSCacheStore
    ) {
        let clean = urlString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? urlString
        guard let url = URL(string: clean), let host = url.host else { return }
        cacheStore.setFallbackCookie(cookieStr, host: host)
        if let jar {
            let sem = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                await jar.setManualCookieHeader(cookieStr, for: url, scopeID: scopeID)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.0)
        }
    }

    private static func syncRemoveCookie(
        urlString: String,
        scopeID: String?,
        jar: (any PureReadCookieJar)?,
        cacheStore: PureReadJSCacheStore
    ) {
        let clean = urlString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? urlString
        if let host = URL(string: clean)?.host {
            cacheStore.removeFallbackCookie(host: host)
        }
        if let jar {
            let sem = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                await jar.clear(scopeID: scopeID)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.0)
        }
    }

    private static func toJSObject(_ value: PureJSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let items): return items.map(toJSObject)
        case .object(let dict): return dict.mapValues(toJSObject)
        }
    }

    private static func fromJSValue(_ value: JSValue?) -> PureJSONValue {
        guard let value, !value.isUndefined, !value.isNull else { return .null }
        if value.isBoolean { return .bool(value.toBool()) }
        if value.isNumber { return .number(value.toDouble()) }
        if value.isString { return .string(value.toString() ?? "") }
        if value.isArray, let array = value.toArray() {
            return .array(array.map(fromFoundationObject))
        }
        if value.isObject {
            if value.hasProperty("_isWrappedResponse"),
               let bodyFn = value.forProperty("body"),
               let bodyRes = bodyFn.call(withArguments: []),
               bodyRes.isString {
                return .string(bodyRes.toString() ?? "")
            }
            if let dict = value.toDictionary() {
                var mapped: [String: PureJSONValue] = [:]
                for (k, v) in dict {
                    mapped[String(describing: k)] = fromFoundationObject(v)
                }
                return .object(mapped)
            }
        }
        return .string(value.toString() ?? "")
    }

    private static func fromFoundationObject(_ obj: Any) -> PureJSONValue {
        switch obj {
        case is NSNull: return .null
        case let b as Bool: return .bool(b)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String: return .string(s)
        case let arr as [Any]: return .array(arr.map(fromFoundationObject))
        case let dict as [AnyHashable: Any]:
            var mapped: [String: PureJSONValue] = [:]
            for (k, v) in dict { mapped[String(describing: k)] = fromFoundationObject(v) }
            return .object(mapped)
        default:
            return .string(String(describing: obj))
        }
    }
}
