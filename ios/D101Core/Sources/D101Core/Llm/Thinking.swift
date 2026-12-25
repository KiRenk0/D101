import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Equatable, Sendable {
    case openai
    case anthropic
    case gemini
}

public enum ThinkingMode: String, Codable, CaseIterable, Equatable, Sendable {
    case auto
    case on
    case off
}

public enum Effort: String, Codable, CaseIterable, Comparable, Equatable, Sendable {
    case auto
    case low
    case medium
    case high
    case max

    public var label: String {
        switch self {
        case .auto: return "默认"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .max: return "最高"
        }
    }

    public var ordinal: Int {
        switch self {
        case .auto: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        case .max: return 4
        }
    }

    public var word: String { rawValue }
    public static func < (lhs: Effort, rhs: Effort) -> Bool { lhs.ordinal < rhs.ordinal }
}

public struct ThinkingPlan: Codable, Equatable, Sendable {
    public let fields: [String: JsonValue]
    public let note: String?

    public init(fields: [String: JsonValue], note: String? = nil) {
        self.fields = fields
        self.note = note
    }
}

public enum Thinking {
    private static let alwaysOn = "这个模型始终会思考，无法关闭。"
    private static let switchOnly = "这个模型只能开关思考，强度不会生效。"
    private static let noneMsg = "这个模型没有思考功能，这里的设置不会生效。"
    private static let unsure = "按 OpenAI 的通用写法发送，能否生效取决于服务商。"

    private static let claudeRx = Rx.make("claude-(?:[a-z]+-)?(\\d{1,2})(?:[-.](\\d{1,2}))?(?!\\d)", options: [.caseInsensitive])
    private static let geminiRx = Rx.make("gemini-(\\d+)(?:\\.(\\d+))?", options: [.caseInsensitive])
    private static let glmRx = Rx.make("glm-(\\d+)(?:\\.(\\d+))?", options: [.caseInsensitive])
    private static let qwenRx = Rx.make("qwen(\\d+)(?:\\.(\\d+))?", options: [.caseInsensitive])

    public static func plan(_ p: LlmProfile) -> ThinkingPlan {
        let effort: Effort = p.thinking == .off ? .auto : p.effort
        if p.thinking == .auto && effort == .auto {
            return ThinkingPlan(fields: [:])
        }
        switch p.kind {
        case .anthropic: return forClaude(p, effort)
        case .gemini: return forGemini(p, effort)
        case .openai: return forOpenAi(p, effort)
        }
    }

    private static func version(_ rx: NSRegularExpression, _ model: String) -> Int? {
        guard let m = Rx.firstMatch(rx, model),
              let majStr = Rx.group(m, 1, in: model),
              let maj = Int(majStr) else { return nil }
        let minVal = Rx.group(m, 2, in: model).flatMap(Int.init) ?? 0
        return maj * 100 + minVal
    }

    private static func budget(_ p: LlmProfile, _ e: Effort) -> Int {
        let want: Int
        switch e {
        case .low: want = 1024
        case .high: want = 16384
        case .max: want = 24576
        default: want = 4096
        }
        return max(1024, min(want, p.maxTokens * 3 / 4))
    }

    private static func typeObj(_ on: Bool) -> JsonValue {
        .object(["type": .string(on ? "enabled" : "disabled")])
    }

    private static func forClaude(_ p: LlmProfile, _ e: Effort) -> ThinkingPlan {
        let ver = version(claudeRx, p.model)
        if let ver, ver < 307 { return ThinkingPlan(fields: [:], note: noneMsg) }
        if p.thinking == .off { return ThinkingPlan(fields: ["thinking": typeObj(false)]) }
        let isAdaptive = ver.map { $0 >= 406 } ?? (p.model.range(of: "claude", options: .caseInsensitive) != nil)
        if isAdaptive {
            var fields: [String: JsonValue] = [:]
            if p.thinking == .on { fields["thinking"] = .object(["type": .string("adaptive")]) }
            if e != .auto { fields["output_config"] = .object(["effort": .string(e.word)]) }
            return ThinkingPlan(fields: fields)
        }
        var fields: [String: JsonValue] = [
            "thinking": .object(["type": .string("enabled"), "budget_tokens": .number(Double(budget(p, e)))])
        ]
        if p.maxTokens < 2048 { fields["max_tokens"] = .number(2048) }
        return ThinkingPlan(fields: fields)
    }

    private static func forGemini(_ p: LlmProfile, _ e: Effort) -> ThinkingPlan {
        let ver = version(geminiRx, p.model)
        if let ver, ver < 205 { return ThinkingPlan(fields: [:], note: noneMsg) }
        let pro = p.model.range(of: "pro", options: .caseInsensitive) != nil
        let off = p.thinking == .off
        let config: JsonValue
        if ver == 205 {
            let b: Int = off ? (pro ? 128 : 0) : (e == .auto ? -1 : budget(p, e))
            config = .object(["thinkingBudget": .number(Double(b))])
        } else {
            let lvl: String
            if off {
                lvl = pro ? "low" : "minimal"
            } else if e == .low || e == .medium {
                lvl = e.word
            } else {
                lvl = "high"
            }
            config = .object(["thinkingLevel": .string(lvl)])
        }
        let note: String?
        if off && pro {
            note = "这个模型不能完全关闭思考，会用最低强度。"
        } else if ver != 205 && e == .max {
            note = "没有“最高”这一档，会按“高”发送。"
        } else {
            note = nil
        }
        return ThinkingPlan(fields: ["thinkingConfig": config], note: note)
    }

    private static func forOpenAi(_ p: LlmProfile, _ e: Effort) -> ThinkingPlan {
        let url = URL(string: p.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines))
        let host = url?.host?.lowercased() ?? ""
        let port = url?.port
        let model = p.model.lowercased()
        let on = p.thinking == .on
        let off = p.thinking == .off
        var fields: [String: JsonValue] = [:]
        var note: String? = nil

        func level(_ has: Effort...) {
            if e == .auto { return }
            let use = has.first(where: { $0 >= e }) ?? has.last!
            fields["reasoning_effort"] = .string(use.word)
            if use != e { note = "没有“\(e.label)”这一档，会按“\(use.label)”发送。" }
        }
        func length() {
            if e != .auto { fields["thinking_budget"] = .number(Double(budget(p, e))) }
        }
        func typed() {
            if on || off { fields["thinking"] = typeObj(on) }
        }
        func enabled() {
            if on || off { fields["enable_thinking"] = .bool(on) }
        }

        if host.hasSuffix("deepseek.com") {
            typed()
            level(.low, .high, .max)
        } else if host.contains("dashscope") || host.hasSuffix("aliyuncs.com") {
            enabled()
            if model.hasPrefix("qw") && (version(qwenRx, model) ?? 0) < 308 {
                length()
            } else {
                level(.low, .medium, .high, .max)
            }
        } else if host.contains("moonshot") || host.contains("kimi") {
            let k3 = model.contains("k3")
            let always = k3 || model.contains("thinking") || model.contains("k2.7-code")
            if !always { typed() } else if off { note = alwaysOn }
            if k3 { level(.low, .high, .max) } else if e != .auto { note = switchOnly }
        } else if host.hasSuffix("bigmodel.cn") || host.hasSuffix("z.ai") {
            let ver = version(glmRx, model) ?? 0
            if off && ver >= 503 { note = alwaysOn } else { typed() }
            if ver >= 502 { level(.low, .medium, .high, .max) } else if e != .auto { note = switchOnly }
        } else if host.contains("siliconflow") {
            enabled()
            if model.contains("deepseek-v4") || model.contains("glm-5") {
                level(.high, .max)
            } else {
                length()
            }
        } else if host.hasSuffix("volces.com") {
            typed()
            level(.low, .medium, .high)
        } else if host.hasSuffix("openrouter.ai") {
            if off {
                fields["reasoning"] = .object(["effort": .string("none")])
            } else if e == .auto {
                fields["reasoning"] = .object(["enabled": .bool(true)])
            } else {
                fields["reasoning"] = .object(["effort": .string(e.word)])
            }
        } else {
            let isOpenAi = host.hasSuffix("openai.com")
            let val: String
            if off {
                val = "none"
            } else if e == .auto {
                val = "medium"
            } else if e == .max && isOpenAi {
                val = "xhigh"
            } else {
                val = e.word
            }
            fields["reasoning_effort"] = .string(val)
            if !isOpenAi && port != 11434 && port != 1234 { note = unsure }
        }
        return ThinkingPlan(fields: fields, note: note)
    }
}
