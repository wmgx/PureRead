import CryptoKit
import Foundation
import JavaScriptCore
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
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

    public init(
        baseUrl: String = "",
        key: String? = nil,
        page: Int? = nil,
        source: PureReadBookSource? = nil,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        variables: [String: String] = [:]
    ) {
        self.baseUrl = baseUrl
        self.key = key
        self.page = page
        self.source = source
        self.book = book
        self.chapter = chapter
        self.variables = variables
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

/// PureRead 池化 JavaScript 规则执行器。
public final class PureReadJSEvaluator: Sendable {
    private let vmPool: PureReadJSVMPool
    private let syncHTTPExecutor: (any PureReadSyncHTTPExecutor)?
    private let maxScriptBytes: Int

    public init(
        vmPool: PureReadJSVMPool = .shared,
        syncHTTPExecutor: (any PureReadSyncHTTPExecutor)? = nil,
        maxScriptBytes: Int = 64 * 1_024
    ) {
        self.vmPool = vmPool
        self.syncHTTPExecutor = syncHTTPExecutor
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
        return try await vmPool.withVirtualMachine { vm in
            try Self.runOnVM(vm, script: script, input: input, context: context, syncExecutor: executor)
        }
    }

    private static func runOnVM(
        _ vm: JSVirtualMachine,
        script: String,
        input: PureJSONValue,
        context: PureReadJSContext,
        syncExecutor: (any PureReadSyncHTTPExecutor)?
    ) throws -> PureReadJSEvalOutput {
        guard let jsContext = JSContext(virtualMachine: vm) else {
            throw PureReadRuleError.scriptFailed("无法初始化 JSContext")
        }

        let errorBox = LockedBox<String?>(nil)
        jsContext.exceptionHandler = { _, exception in
            errorBox.value = exception?.toString() ?? "未知 JavaScript 错误"
        }

        let variablesBox = LockedBox(context.variables)

        // 注入标准变量
        jsContext.setObject(context.baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        jsContext.setObject(context.key ?? "", forKeyedSubscript: "key" as NSString)
        jsContext.setObject(context.page ?? 1, forKeyedSubscript: "page" as NSString)
        jsContext.setObject(toJSObject(input), forKeyedSubscript: "result" as NSString)

        if let source = context.source {
            jsContext.setObject(
                [
                    "bookSourceUrl": source.bookSourceUrl,
                    "bookSourceName": source.bookSourceName
                ],
                forKeyedSubscript: "source" as NSString
            )
        }
        if let book = context.book {
            jsContext.setObject(
                [
                    "bookUrl": book.bookUrl,
                    "name": book.name,
                    "author": book.author
                ],
                forKeyedSubscript: "book" as NSString
            )
            jsContext.setObject(book.bookUrl, forKeyedSubscript: "bookUrl" as NSString)
        } else {
            jsContext.setObject("", forKeyedSubscript: "bookUrl" as NSString)
        }
        if let chapter = context.chapter {
            jsContext.setObject(
                [
                    "url": chapter.url,
                    "title": chapter.title,
                    "index": chapter.index
                ],
                forKeyedSubscript: "chapter" as NSString
            )
            jsContext.setObject(chapter.url, forKeyedSubscript: "chapterUrl" as NSString)
        } else {
            jsContext.setObject("", forKeyedSubscript: "chapterUrl" as NSString)
        }
        for (varKey, varVal) in context.variables where !varKey.isEmpty {
            jsContext.setObject(varVal, forKeyedSubscript: varKey as NSString)
        }

        // 注入精简 `java` 宿主桥接对象
        let getVar: @convention(block) (String) -> String = { key in
            variablesBox.withLock { $0[key] ?? "" }
        }
        let putVar: @convention(block) (String, String) -> String = { key, value in
            variablesBox.withLock { $0[key] = value }
            return value
        }
        let base64Encode: @convention(block) (String) -> String = { raw in
            Data(raw.utf8).base64EncodedString()
        }
        let base64Decode: @convention(block) (String) -> String = { raw in
            guard let data = Data(base64Encoded: raw) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        let md5Encode: @convention(block) (String) -> String = { raw in
            Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let ajaxBlock: @convention(block) (String) -> String = { rawURL in
            guard let syncExecutor,
                  let url = URL(string: rawURL, relativeTo: URL(string: context.baseUrl))?.absoluteURL else {
                return ""
            }
            let req = PureReadHTTPRequest(
                urlRequest: URLRequest(url: url),
                scopeID: context.source?.bookSourceUrl
            )
            return (try? syncExecutor.executeSync(req).decodedText) ?? ""
        }

        let javaObj = JSValue(newObjectIn: jsContext)!
        javaObj.setObject(getVar, forKeyedSubscript: "get" as NSString)
        javaObj.setObject(putVar, forKeyedSubscript: "put" as NSString)
        javaObj.setObject(base64Encode, forKeyedSubscript: "base64Encode" as NSString)
        javaObj.setObject(base64Decode, forKeyedSubscript: "base64Decode" as NSString)
        javaObj.setObject(md5Encode, forKeyedSubscript: "md5Encode" as NSString)
        javaObj.setObject(ajaxBlock, forKeyedSubscript: "ajax" as NSString)
        jsContext.setObject(javaObj, forKeyedSubscript: "java" as NSString)

        // 先加载书源共享 jsLib（如有）
        if let jsLib = context.source?.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jsLib.isEmpty,
           !jsLib.hasPrefix("{") {
            _ = jsContext.evaluateScript(jsLib)
        }

        let evaluated = jsContext.evaluateScript(script)
        if let err = errorBox.value {
            throw PureReadRuleError.scriptFailed(err)
        }

        let outputValue = fromJSValue(evaluated)
        return PureReadJSEvalOutput(value: outputValue, variables: variablesBox.value)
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
        if value.isObject, let dict = value.toDictionary() {
            var mapped: [String: PureJSONValue] = [:]
            for (k, v) in dict {
                mapped[String(describing: k)] = fromFoundationObject(v)
            }
            return .object(mapped)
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
