import Foundation

/// 通用 JSON 值，支持跨端宽松解析、规则包、LLM 消息与 Spec 对比。
public enum JsonValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JsonValue])
    case object([String: JsonValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let arr = try? c.decode([JsonValue].self) {
            self = .array(arr)
        } else if let obj = try? c.decode([String: JsonValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "不支持的 JSON 值")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null:
            try c.encodeNil()
        case .bool(let b):
            try c.encode(b)
        case .number(let n):
            if n.isFinite && n.rounded(.towardZero) == n && abs(n) <= 9_007_199_254_740_992.0 {
                try c.encode(Int64(n))
            } else {
                try c.encode(n)
            }
        case .string(let s):
            try c.encode(s)
        case .array(let arr):
            try c.encode(arr)
        case .object(let obj):
            try c.encode(obj)
        }
    }

    // MARK: - 便捷访问

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var intValue: Int? {
        guard case .number(let n) = self, n.isFinite, n.rounded(.towardZero) == n else { return nil }
        return Int(n)
    }

    public var int64Value: Int64? {
        guard case .number(let n) = self, n.isFinite, n.rounded(.towardZero) == n else { return nil }
        return Int64(n)
    }

    public var arrayValue: [JsonValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JsonValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public subscript(key: String) -> JsonValue? {
        guard case .object(let o) = self else { return nil }
        return o[key]
    }

    /// 依次尝试多个字段，取第一个存在且不为 null 的（对齐 Kotlin get(vararg keys)）。
    public func first(_ keys: String...) -> JsonValue? {
        guard case .object(let o) = self else { return nil }
        for k in keys {
            if let v = o[k], !v.isNull { return v }
        }
        return nil
    }

    /// 对齐 JS/Kotlin 的真值判断。
    public var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let n): return n != 0.0 && !n.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }

    /// 转为字符串（标量直接取内容，复合类型序列化为 JSON）。
    public var asString: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            if n.isFinite && n.rounded(.towardZero) == n && abs(n) <= 9_007_199_254_740_992.0 {
                return String(Int64(n))
            }
            return String(n)
        case .string(let s): return s
        case .array, .object:
            return (try? JsonCodec.encodeString(self)) ?? ""
        }
    }

    /// 宽松读取数值。
    public var looseDouble: Double? {
        switch self {
        case .number(let n): return n
        case .bool(let b): return b ? 1.0 : 0.0
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0.0
        default: return 0.0
        }
    }

    public func toAny() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if n.isFinite && n.rounded(.towardZero) == n && abs(n) <= 9_007_199_254_740_992.0 {
                return Int64(n)
            }
            return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.toAny() }
        case .object(let o): return o.mapValues { $0.toAny() }
        }
    }

    public static func parse(_ text: String) throws -> JsonValue {
        guard let data = text.data(using: .utf8) else {
            throw CocError("JSON 编码无效")
        }
        return try JsonCodec.decode(JsonValue.self, from: data)
    }

    public static func from<T: Encodable>(_ value: T) throws -> JsonValue {
        let data = try JsonCodec.encode(value)
        return try JsonCodec.decode(JsonValue.self, from: data)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JsonCodec.encode(self)
        return try JsonCodec.decode(type, from: data)
    }
}

/// 统一的 JSON 编解码器（对齐 C#/Kotlin：不转义斜杠，省略 nil）。
public enum JsonCodec {
    public static func makeEncoder(pretty: Bool = false, sortedKeys: Bool = false) -> JSONEncoder {
        let enc = JSONEncoder()
        var fmt: JSONEncoder.OutputFormatting = [.withoutEscapingSlashes]
        if pretty { fmt.insert(.prettyPrinted) }
        if sortedKeys { fmt.insert(.sortedKeys) }
        enc.outputFormatting = fmt
        return enc
    }

    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    public static func encode<T: Encodable>(_ value: T, pretty: Bool = false, sortedKeys: Bool = false) throws -> Data {
        try makeEncoder(pretty: pretty, sortedKeys: sortedKeys).encode(value)
    }

    public static func encodeString<T: Encodable>(_ value: T, pretty: Bool = false, sortedKeys: Bool = false) throws -> String {
        let data = try encode(value, pretty: pretty, sortedKeys: sortedKeys)
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try makeDecoder().decode(type, from: data)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        guard let data = string.data(using: .utf8) else {
            throw CocError("JSON 编码无效")
        }
        return try decode(type, from: data)
    }
}

/// 保持插入顺序的键编码辅助（Swift `Encodable` 合成字典会按需编码；枚举字典须转成 `[String: V]`）。
public struct AnyCodingKey: CodingKey {
    public var stringValue: String
    public var intValue: Int?
    public init(_ string: String) {
        self.stringValue = string
        self.intValue = nil
    }
    public init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
    public init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}
