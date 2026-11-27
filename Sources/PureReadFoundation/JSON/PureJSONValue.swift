import Foundation

/// PureRead 自研零依赖 JSON AST，替代上游 `RuleEngine/JSONValue.swift` 在基础层与业务层的扩散依赖。
public enum PureJSONValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([PureJSONValue])
    case object([String: PureJSONValue])

    public var stringValue: String {
        switch self {
        case .null: return ""
        case .bool(let v): return v ? "true" : "false"
        case .number(let v):
            if v.rounded(.towardZero) == v, v >= Double(Int64.min), v <= Double(Int64.max) {
                return String(Int64(v))
            }
            return String(v)
        case .string(let v): return v
        case .array, .object:
            guard let data = try? JSONEncoder().encode(self),
                  let text = String(data: data, encoding: .utf8) else {
                return ""
            }
            return text
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .number(let v): return v != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .number(let v): return v
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case .bool(let v): return v ? 1 : 0
        default: return nil
        }
    }

    public var arrayValue: [PureJSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var objectValue: [String: PureJSONValue]? {
        if case .object(let dict) = self { return dict }
        return nil
    }

    public subscript(key: String) -> PureJSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    public static func decode(data: Data) throws -> PureJSONValue {
        try JSONDecoder().decode(PureJSONValue.self, from: data)
    }

    public static func decode(string: String) throws -> PureJSONValue {
        try decode(data: Data(string.utf8))
    }
}

extension PureJSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int64.self) {
            self = .number(Double(int))
        } else if let double = try? container.decode(Double.self) {
            self = .number(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([PureJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: PureJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported PureJSONValue payload")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if value.rounded(.towardZero) == value, value >= Double(Int64.min), value <= Double(Int64.max) {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}
