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

/// 保留键插入顺序的 JSON 值（用于对齐 Kotlin LinkedHashMap 语义）。
public enum OrderedJsonValue: Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([OrderedJsonValue])
    case object([(String, OrderedJsonValue)])

    public subscript(key: String) -> OrderedJsonValue? {
        guard case .object(let entries) = self else { return nil }
        for (k, v) in entries where k == key { return v }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var arrayValue: [OrderedJsonValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectKeys: [String] {
        guard case .object(let entries) = self else { return [] }
        return entries.map(\.0)
    }

    public func toJsonValue() -> JsonValue {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let n): return .number(n)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map { $0.toJsonValue() })
        case .object(let entries):
            var dict: [String: JsonValue] = [:]
            dict.reserveCapacity(entries.count)
            for (k, v) in entries { dict[k] = v.toJsonValue() }
            return .object(dict)
        }
    }
}

/// 轻量 RFC 8259 保序 JSON 解析器。
public enum OrderedJson {
    public static func parse(_ text: String) throws -> OrderedJsonValue {
        guard let data = text.data(using: .utf8) else {
            throw CocError("JSON 编码无效")
        }
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> OrderedJsonValue {
        var parser = Parser(Array(data))
        parser.skipWhitespace()
        let value = try parser.parseValue()
        parser.skipWhitespace()
        if parser.pos != parser.bytes.count {
            throw CocError("JSON 尾部有多余字符（位置 \(parser.pos)）")
        }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var pos: Int = 0

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func skipWhitespace() {
            while pos < bytes.count {
                switch bytes[pos] {
                case 0x20, 0x09, 0x0A, 0x0D: pos += 1
                default: return
                }
            }
        }

        mutating func parseValue() throws -> OrderedJsonValue {
            skipWhitespace()
            guard pos < bytes.count else { throw CocError("JSON 意外结束") }
            switch bytes[pos] {
            case 0x7B: return try parseObject()  // '{'
            case 0x5B: return try parseArray()   // '['
            case 0x22: return .string(try parseString()) // '"'
            case 0x74: try expectLiteral("true"); return .bool(true)
            case 0x66: try expectLiteral("false"); return .bool(false)
            case 0x6E: try expectLiteral("null"); return .null
            case 0x2D, 0x30...0x39: return .number(try parseNumber())
            default: throw CocError("JSON 非法字符（位置 \(pos)）")
            }
        }

        mutating func expectLiteral(_ s: StaticString) throws {
            let ok = s.withUTF8Buffer { buf -> Bool in
                guard pos + buf.count <= bytes.count else { return false }
                for i in 0..<buf.count {
                    if bytes[pos + i] != buf[i] { return false }
                }
                pos += buf.count
                return true
            }
            if !ok { throw CocError("JSON 字面量无效（位置 \(pos)）") }
        }

        mutating func parseObject() throws -> OrderedJsonValue {
            pos += 1 // '{'
            skipWhitespace()
            var entries: [(String, OrderedJsonValue)] = []
            var indexByKey: [String: Int] = [:]
            if pos < bytes.count && bytes[pos] == 0x7D { pos += 1; return .object(entries) }
            while true {
                skipWhitespace()
                guard pos < bytes.count && bytes[pos] == 0x22 else {
                    throw CocError("JSON 对象键应为字符串（位置 \(pos)）")
                }
                let key = try parseString()
                skipWhitespace()
                guard pos < bytes.count && bytes[pos] == 0x3A else {
                    throw CocError("JSON 对象缺少冒号（位置 \(pos)）")
                }
                pos += 1
                let val = try parseValue()
                if let idx = indexByKey[key] {
                    entries[idx].1 = val
                } else {
                    indexByKey[key] = entries.count
                    entries.append((key, val))
                }
                skipWhitespace()
                guard pos < bytes.count else { throw CocError("JSON 对象未闭合") }
                if bytes[pos] == 0x2C { pos += 1; continue } // ','
                if bytes[pos] == 0x7D { pos += 1; return .object(entries) } // '}'
                throw CocError("JSON 对象分隔符无效（位置 \(pos)）")
            }
        }

        mutating func parseArray() throws -> OrderedJsonValue {
            pos += 1 // '['
            skipWhitespace()
            var arr: [OrderedJsonValue] = []
            if pos < bytes.count && bytes[pos] == 0x5D { pos += 1; return .array(arr) }
            while true {
                arr.append(try parseValue())
                skipWhitespace()
                guard pos < bytes.count else { throw CocError("JSON 数组未闭合") }
                if bytes[pos] == 0x2C { pos += 1; continue } // ','
                if bytes[pos] == 0x5D { pos += 1; return .array(arr) } // ']'
                throw CocError("JSON 数组分隔符无效（位置 \(pos)）")
            }
        }

        mutating func parseHex4() throws -> UInt16 {
            guard pos + 4 <= bytes.count else { throw CocError("JSON Unicode 转义不完整") }
            var val: UInt16 = 0
            for _ in 0..<4 {
                let b = bytes[pos]; pos += 1
                let d: UInt16
                switch b {
                case 0x30...0x39: d = UInt16(b - 0x30)
                case 0x41...0x46: d = UInt16(b - 0x41 + 10)
                case 0x61...0x66: d = UInt16(b - 0x61 + 10)
                default: throw CocError("JSON Unicode 转义字符无效")
                }
                val = (val << 4) | d
            }
            return val
        }

        mutating func parseString() throws -> String {
            pos += 1 // '"'
            var out: [UInt8] = []
            while pos < bytes.count {
                let b = bytes[pos]
                if b == 0x22 {
                    pos += 1
                    guard let s = String(bytes: out, encoding: .utf8) else {
                        throw CocError("JSON 字符串 UTF-8 无效")
                    }
                    return s
                }
                if b == 0x5C { // '\\'
                    pos += 1
                    guard pos < bytes.count else { throw CocError("JSON 转义意外结束") }
                    let esc = bytes[pos]; pos += 1
                    switch esc {
                    case 0x22: out.append(0x22)
                    case 0x5C: out.append(0x5C)
                    case 0x2F: out.append(0x2F)
                    case 0x62: out.append(0x08)
                    case 0x66: out.append(0x0C)
                    case 0x6E: out.append(0x0A)
                    case 0x72: out.append(0x0D)
                    case 0x74: out.append(0x09)
                    case 0x75:
                        let unit = try parseHex4()
                        if (0xD800...0xDBFF).contains(unit),
                           pos + 2 <= bytes.count, bytes[pos] == 0x5C, bytes[pos + 1] == 0x75 {
                            pos += 2
                            let low = try parseHex4()
                            if (0xDC00...0xDFFF).contains(low) {
                                let scalarVal = 0x10000 + ((UInt32(unit - 0xD800) << 10) | UInt32(low - 0xDC00))
                                if let sc = UnicodeScalar(scalarVal) {
                                    out.append(contentsOf: String(sc).utf8)
                                }
                                continue
                            }
                        }
                        if let sc = UnicodeScalar(unit) {
                            out.append(contentsOf: String(sc).utf8)
                        }
                    default:
                        throw CocError("JSON 未知转义字符（位置 \(pos - 1)）")
                    }
                } else {
                    out.append(b)
                    pos += 1
                }
            }
            throw CocError("JSON 字符串未闭合")
        }

        mutating func parseNumber() throws -> Double {
            let start = pos
            if pos < bytes.count && bytes[pos] == 0x2D { pos += 1 }
            while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
            if pos < bytes.count && bytes[pos] == 0x2E {
                pos += 1
                while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
            }
            if pos < bytes.count && (bytes[pos] == 0x65 || bytes[pos] == 0x45) {
                pos += 1
                if pos < bytes.count && (bytes[pos] == 0x2B || bytes[pos] == 0x2D) { pos += 1 }
                while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
            }
            guard let s = String(bytes: bytes[start..<pos], encoding: .utf8), let d = Double(s) else {
                throw CocError("JSON 数字无效（位置 \(start)）")
            }
            return d
        }
    }
}

/// 按给定键顺序返回字典条目，未在 order 中出现的键按字典序附加在后。
public func orderedEntries<V>(_ dict: [String: V], order: [String]) -> [(String, V)] {
    var out: [(String, V)] = []
    out.reserveCapacity(dict.count)
    var seen = Set<String>()
    for k in order {
        if let v = dict[k], seen.insert(k).inserted {
            out.append((k, v))
        }
    }
    for k in dict.keys.sorted() where !seen.contains(k) {
        out.append((k, dict[k]!))
    }
    return out
}
