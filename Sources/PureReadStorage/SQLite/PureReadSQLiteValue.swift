import Foundation
import SQLite3

/// SQLite 类型安全绑定值。
public enum PureReadSQLiteValue: Equatable, Sendable {
    case null
    case int64(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public static func int(_ value: Int) -> PureReadSQLiteValue {
        .int64(Int64(value))
    }

    public static func bool(_ value: Bool) -> PureReadSQLiteValue {
        .int64(value ? 1 : 0)
    }

    public static func optionalText(_ value: String?) -> PureReadSQLiteValue {
        value.map(PureReadSQLiteValue.text) ?? .null
    }

    public static func optionalInt64(_ value: Int64?) -> PureReadSQLiteValue {
        value.map(PureReadSQLiteValue.int64) ?? .null
    }

    public static func optionalDouble(_ value: Double?) -> PureReadSQLiteValue {
        value.map(PureReadSQLiteValue.double) ?? .null
    }

    public static func optionalBlob(_ value: Data?) -> PureReadSQLiteValue {
        value.map(PureReadSQLiteValue.blob) ?? .null
    }
}

/// 轻量只读结果行视图，直接从当前 `sqlite3_stmt` 游标读取，避免额外中间字典拷贝。
public struct PureReadSQLiteRow {
    private let statement: OpaquePointer

    init(statement: OpaquePointer) {
        self.statement = statement
    }

    public var columnCount: Int32 {
        sqlite3_column_count(statement)
    }

    public func isNull(at index: Int32) -> Bool {
        sqlite3_column_type(statement, index) == SQLITE_NULL
    }

    public func int64(at index: Int32) -> Int64 {
        sqlite3_column_int64(statement, index)
    }

    public func optionalInt64(at index: Int32) -> Int64? {
        isNull(at: index) ? nil : sqlite3_column_int64(statement, index)
    }

    public func int(at index: Int32) -> Int {
        Int(sqlite3_column_int64(statement, index))
    }

    public func bool(at index: Int32) -> Bool {
        sqlite3_column_int64(statement, index) != 0
    }

    public func double(at index: Int32) -> Double {
        sqlite3_column_double(statement, index)
    }

    public func optionalDouble(at index: Int32) -> Double? {
        isNull(at: index) ? nil : sqlite3_column_double(statement, index)
    }

    public func string(at index: Int32) -> String {
        guard let raw = sqlite3_column_text(statement, index) else { return "" }
        let length = Int(sqlite3_column_bytes(statement, index))
        guard length > 0 else { return "" }
        let buffer = UnsafeBufferPointer(start: raw, count: length)
        return String(decoding: buffer, as: UTF8.self)
    }

    public func optionalString(at index: Int32) -> String? {
        isNull(at: index) ? nil : string(at: index)
    }

    public func data(at index: Int32) -> Data {
        let length = Int(sqlite3_column_bytes(statement, index))
        guard length > 0, let raw = sqlite3_column_blob(statement, index) else { return Data() }
        return Data(bytes: raw, count: length)
    }

    public func optionalData(at index: Int32) -> Data? {
        isNull(at: index) ? nil : data(at: index)
    }
}
