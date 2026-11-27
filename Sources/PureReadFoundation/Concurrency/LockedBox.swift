import Foundation
import os

/// 高性能线程安全容器（基于 `os_unfair_lock`，兼容 iOS 15+ / macOS 13+ 与 Swift 6 严格并发）。
/// 用于替换手写 `NSLock` + `nonisolated(unsafe)` 的零散组合，消除后台回调中的数据竞争。
public final class LockedBox<Value>: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock_s>
    private var storage: Value

    public init(_ initialValue: Value) {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock_s())
        storage = initialValue
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body(&storage)
    }

    public var value: Value {
        get {
            os_unfair_lock_lock(lock)
            defer { os_unfair_lock_unlock(lock) }
            return storage
        }
        set {
            os_unfair_lock_lock(lock)
            storage = newValue
            os_unfair_lock_unlock(lock)
        }
    }
}

/// 线程安全的 `NotificationCenter` 观察者令牌容器，支持在 `@MainActor` 类的 `deinit` 中安全解绑，
/// 无需使用 `nonisolated(unsafe)`。
public final class LockedObserverBag: @unchecked Sendable {
    private struct Storage {
        var unnamed: [NSObjectProtocol] = []
        var keyed: [String: NSObjectProtocol] = [:]
    }

    private let center: NotificationCenter
    private let storage = LockedBox(Storage())

    public init(center: NotificationCenter = .default) {
        self.center = center
    }

    deinit {
        removeAll()
    }

    public func insert(_ token: NSObjectProtocol) {
        storage.withLock { $0.unnamed.append(token) }
    }

    public func replace(key: String, with token: NSObjectProtocol?) {
        let old: NSObjectProtocol? = storage.withLock { state in
            let previous = state.keyed[key]
            if let token {
                state.keyed[key] = token
            } else {
                state.keyed.removeValue(forKey: key)
            }
            return previous
        }
        if let old {
            center.removeObserver(old)
        }
    }

    public func removeAll() {
        let tokens: [NSObjectProtocol] = storage.withLock { state in
            let all = state.unnamed + Array(state.keyed.values)
            state.unnamed.removeAll()
            state.keyed.removeAll()
            return all
        }
        for token in tokens {
            center.removeObserver(token)
        }
    }
}

/// 线程安全的清理回调容器（例如解绑 `MPRemoteCommand` 目标），支持 `deinit` 与显式清空，
/// 消除 `@MainActor` 类型对 `nonisolated(unsafe)` 数组的依赖。
public final class LockedCleanupBag: @unchecked Sendable {
    private let actions = LockedBox<[@Sendable () -> Void]>([])

    public init() {}

    deinit {
        runAll()
    }

    public func append(_ cleanup: @escaping @Sendable () -> Void) {
        actions.withLock { $0.append(cleanup) }
    }

    public func runAll() {
        let pending = actions.withLock { list -> [@Sendable () -> Void] in
            let snapshot = list
            list.removeAll()
            return snapshot
        }
        for action in pending {
            action()
        }
    }
}
