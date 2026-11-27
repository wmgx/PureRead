import Foundation

/// PureRead 自研 SQLite 存储引擎错误定义（零外部依赖）。
public enum PureReadSQLiteError: Error, LocalizedError, Equatable, Sendable {
    case openFailed(code: Int32, message: String)
    case prepareFailed(code: Int32, message: String, sql: String)
    case bindFailed(code: Int32, message: String)
    case stepFailed(code: Int32, message: String)
    case executeFailed(code: Int32, message: String)
    case migrationFailed(version: Int32, message: String)
    case decodeFailed(String)
    case poolClosed

    public var errorDescription: String? {
        switch self {
        case .openFailed(let code, let message):
            return "SQLite 打开失败 (\(code)): \(message)"
        case .prepareFailed(let code, let message, _):
            return "SQLite 预处理失败 (\(code)): \(message)"
        case .bindFailed(let code, let message):
            return "SQLite 参数绑定失败 (\(code)): \(message)"
        case .stepFailed(let code, let message):
            return "SQLite 执行失败 (\(code)): \(message)"
        case .executeFailed(let code, let message):
            return "SQLite 语句失败 (\(code)): \(message)"
        case .migrationFailed(let version, let message):
            return "SQLite 迁移 v\(version) 失败: \(message)"
        case .decodeFailed(let message):
            return "SQLite 数据解码失败: \(message)"
        case .poolClosed:
            return "SQLite 连接池已关闭"
        }
    }
}
