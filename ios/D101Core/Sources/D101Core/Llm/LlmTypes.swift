import Foundation

public enum ToolMode: String, Codable, Equatable, Sendable {
    case native
    case json
}

public struct LlmProfile: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var kind: ProviderKind
    public var baseUrl: String
    public var model: String
    public var temperature: Double?
    public var maxTokens: Int
    public var contextTokens: Int
    public var toolMode: ToolMode
    public var thinking: ThinkingMode
    public var effort: Effort
    public var priceInput: Double?
    public var priceCache: Double?
    public var priceOutput: Double?
    public var priceUnit: String
    public var hasKey: Bool

    public init(
        id: String, name: String = "", kind: ProviderKind = .openai, baseUrl: String = "",
        model: String = "", temperature: Double? = nil, maxTokens: Int = 8000,
        contextTokens: Int = 64000, toolMode: ToolMode = .native, thinking: ThinkingMode = .auto,
        effort: Effort = .auto, priceInput: Double? = nil, priceCache: Double? = nil,
        priceOutput: Double? = nil, priceUnit: String = "¥", hasKey: Bool = false
    ) {
        self.id = id; self.name = name; self.kind = kind; self.baseUrl = baseUrl; self.model = model
        self.temperature = temperature; self.maxTokens = maxTokens; self.contextTokens = contextTokens
        self.toolMode = toolMode; self.thinking = thinking; self.effort = effort
        self.priceInput = priceInput; self.priceCache = priceCache; self.priceOutput = priceOutput
        self.priceUnit = priceUnit; self.hasKey = hasKey
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, baseUrl, model, temperature, maxTokens, contextTokens
        case toolMode, thinking, effort, priceInput, priceCache, priceOutput, priceUnit, hasKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(ProviderKind.self, forKey: .kind) ?? .openai
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature)
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 8000
        contextTokens = try c.decodeIfPresent(Int.self, forKey: .contextTokens) ?? 64000
        toolMode = try c.decodeIfPresent(ToolMode.self, forKey: .toolMode) ?? .native
        thinking = try c.decodeIfPresent(ThinkingMode.self, forKey: .thinking) ?? .auto
        effort = try c.decodeIfPresent(Effort.self, forKey: .effort) ?? .auto
        priceInput = try c.decodeIfPresent(Double.self, forKey: .priceInput)
        priceCache = try c.decodeIfPresent(Double.self, forKey: .priceCache)
        priceOutput = try c.decodeIfPresent(Double.self, forKey: .priceOutput)
        priceUnit = try c.decodeIfPresent(String.self, forKey: .priceUnit) ?? "¥"
        hasKey = try c.decodeIfPresent(Bool.self, forKey: .hasKey) ?? false
    }

    public var secretId: String { "llm-\(id)" }

    public func estimateCost(_ u: TokenUsage) -> Double? {
        if priceInput == nil && priceOutput == nil && priceCache == nil { return nil }
        let normalInput = max(0, u.input - u.cacheRead)
        let inPrice: Double = priceInput ?? 0.0
        let cachePrice: Double = priceCache ?? priceInput ?? 0.0
        let outPrice: Double = priceOutput ?? 0.0
        let inCost: Double = Double(normalInput) * inPrice
        let cacheCost: Double = Double(u.cacheRead) * cachePrice
        let outCost: Double = Double(u.output) * outPrice
        return (inCost + cacheCost + outCost) / 1_000_000.0
    }
}

public struct TokenUsage: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }

    enum CodingKeys: String, CodingKey { case input, output, cacheRead, cacheWrite }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.decodeIfPresent(Int.self, forKey: .input) ?? 0
        output = try c.decodeIfPresent(Int.self, forKey: .output) ?? 0
        cacheRead = try c.decodeIfPresent(Int.self, forKey: .cacheRead) ?? 0
        cacheWrite = try c.decodeIfPresent(Int.self, forKey: .cacheWrite) ?? 0
    }

    public var isEmpty: Bool { input == 0 && output == 0 && cacheRead == 0 && cacheWrite == 0 }

    public func add(_ other: TokenUsage?) -> TokenUsage {
        guard let other else { return self }
        return TokenUsage(input: input + other.input, output: output + other.output, cacheRead: cacheRead + other.cacheRead, cacheWrite: cacheWrite + other.cacheWrite)
    }

    public static let zero = TokenUsage()
}

public struct Preset: Codable, Equatable, Sendable {
    public let label: String
    public let kind: ProviderKind
    public let baseUrl: String
    public let local: Bool

    enum CodingKeys: String, CodingKey { case label, kind, baseUrl, local }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decode(String.self, forKey: .label)
        kind = try c.decode(ProviderKind.self, forKey: .kind)
        baseUrl = try c.decode(String.self, forKey: .baseUrl)
        local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? false
    }

    public static let all: [Preset] = {
        (try? JsonCodec.decode([Preset].self, from: GameData.text("presets.json"))) ?? []
    }()
}

public protocol SecretStore: AnyObject {
    func set(_ id: String, value: String)
    func delete(_ id: String)
    func get(_ id: String) -> String?
}

public struct ToolDef: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let parameters: [String: JsonValue]

    public init(name: String, description: String, parameters: [String: JsonValue]) {
        self.name = name; self.description = description; self.parameters = parameters
    }
}

public struct ToolCall: Equatable, Sendable {
    public let id: String
    public let name: String
    public let args: [String: JsonValue]
    public let error: String?

    public init(id: String, name: String, args: [String: JsonValue], error: String? = nil) {
        self.id = id; self.name = name; self.args = args; self.error = error
    }
}

public struct NativeContent: Equatable, Sendable {
    public let kind: ProviderKind
    public let model: String
    public let data: JsonValue

    public init(kind: ProviderKind, model: String, data: JsonValue) {
        self.kind = kind; self.model = model; self.data = data
    }
}

public enum ChatMessage: Equatable, Sendable {
    /// images 为 data: URL 形式的图片，排在文字前面
    case user(String, images: [String] = [])
    case assistant(content: String, toolCalls: [ToolCall] = [], native: NativeContent? = nil)
    case tool(callId: String, name: String, content: String, isError: Bool = false)
}

extension ChatMessage {
    /// 把 data: URL 拆成类型和 base64；写法不对的忽略。
    static func split(_ images: [String]) -> [(mime: String, data: String)] {
        images.compactMap { url in
            guard url.hasPrefix("data:image/"), let mark = url.range(of: ";base64,") else { return nil }
            return (String(url[url.index(url.startIndex, offsetBy: 5)..<mark.lowerBound]), String(url[mark.upperBound...]))
        }
    }
}

public struct ChatRequest: Equatable, Sendable {
    public let system: String
    public let messages: [ChatMessage]
    public let tools: [ToolDef]

    public init(system: String, messages: [ChatMessage], tools: [ToolDef] = []) {
        self.system = system; self.messages = messages; self.tools = tools
    }
}

public enum StopReason: String, Equatable, Sendable {
    case end, tool, length, refusal
}

public struct ChatResult: Equatable, Sendable {
    public let text: String
    public let toolCalls: [ToolCall]
    public let stop: StopReason
    public let native: NativeContent?
    public let usage: TokenUsage?

    public init(text: String, toolCalls: [ToolCall] = [], stop: StopReason = .end, native: NativeContent? = nil, usage: TokenUsage? = nil) {
        self.text = text; self.toolCalls = toolCalls; self.stop = stop; self.native = native; self.usage = usage
    }
}

public enum LlmErrorKind: String, Equatable, Sendable {
    case auth, rate, network, server, request, notFound, aborted, `protocol`
}

public struct LlmError: Error, LocalizedError, Equatable, Sendable {
    public let kind: LlmErrorKind
    public let message: String

    public init(_ kind: LlmErrorKind, _ message: String) {
        self.kind = kind; self.message = message
    }

    public var errorDescription: String? { message }

    public static func aborted() -> LlmError { LlmError(.aborted, "已停止生成") }
}

func parseToolArgs(_ raw: String) -> ([String: JsonValue], String?) {
    if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ([:], nil) }
    if let val = try? JsonValue.parse(raw), case .object(let obj) = val {
        return (obj, nil)
    }
    return ([:], "工具参数不是合法的 JSON 对象")
}

private let hostOnlyRx = Rx.make("https?://[^/]+", options: [.caseInsensitive])

func joinLlmBase(_ baseUrl: String, version: String, path: String) -> String {
    var b = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    while b.hasSuffix("/") { b.removeLast() }
    return (Rx.matches(hostOnlyRx, b) ? "\(b)/\(version)" : b) + path
}
