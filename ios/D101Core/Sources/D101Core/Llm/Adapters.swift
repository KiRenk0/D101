import Foundation

struct WireRequest {
    let url: String
    let headers: [String: String]
    let body: JsonValue
}

protocol StreamReader {
    func event(_ e: JsonValue)
    func finish() -> ChatResult
}

private let blankFallback = "（无内容）"

enum LlmAdapterFactory {
    static func build(profile p: LlmProfile, key: String?, request r: ChatRequest) -> WireRequest {
        switch p.kind {
        case .openai: return OpenAiAdapter.build(p, key: key, r: r)
        case .anthropic: return AnthropicAdapter.build(p, key: key, r: r)
        case .gemini: return GeminiAdapter.build(p, key: key, r: r)
        }
    }

    static func reader(profile p: LlmProfile, onText: @escaping (String) -> Void, onThinking: @escaping () -> Void) -> StreamReader {
        switch p.kind {
        case .openai: return OpenAiStreamReader(profile: p, onText: onText, onThinking: onThinking)
        case .anthropic: return AnthropicStreamReader(profile: p, onText: onText, onThinking: onThinking)
        case .gemini: return GeminiStreamReader(profile: p, onText: onText, onThinking: onThinking)
        }
    }

    fileprivate static func reuse(_ n: NativeContent?, _ p: LlmProfile) -> JsonValue? {
        guard let n, n.kind == p.kind, n.model == p.model else { return nil }
        return n.data
    }

    fileprivate static func merge(_ items: [(String, [JsonValue])], key: String) -> JsonValue {
        var out: [(String, [JsonValue])] = []
        for (role, parts) in items {
            if let last = out.last, last.0 == role {
                out[out.count - 1] = (role, last.1 + parts)
            } else {
                out.append((role, parts))
            }
        }
        return .array(out.map { role, parts in
            .object(["role": .string(role), key: .array(parts)])
        })
    }
}

// MARK: - OpenAI 兼容

private enum OpenAiAdapter {
    static func build(_ p: LlmProfile, key: String?, r: ChatRequest) -> WireRequest {
        var raw = p.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        let url = raw.hasSuffix("/chat/completions") ? raw : joinLlmBase(raw, version: "v1", path: "/chat/completions")

        var messages: [JsonValue] = []
        if !r.system.isEmpty {
            messages.append(.object(["role": .string("system"), "content": .string(r.system)]))
        }
        for m in r.messages {
            switch m {
            case .user(let content, let images):
                let pictures = ChatMessage.split(images).map { p -> JsonValue in
                    .object(["type": .string("image_url"), "image_url": .object(["url": .string("data:\(p.mime);base64,\(p.data)")])])
                }
                // 没有图片时仍发纯文字，有些兼容接口不认识数组写法
                let body: JsonValue = pictures.isEmpty ? .string(content) : .array(pictures + [.object(["type": .string("text"), "text": .string(content)])])
                messages.append(.object(["role": .string("user"), "content": body]))
            case .tool(let callId, _, let content, _):
                messages.append(.object(["role": .string("tool"), "tool_call_id": .string(callId), "content": .string(content)]))
            case .assistant(let content, let calls, let native):
                var obj: [String: JsonValue] = ["role": .string("assistant"), "content": .string(content)]
                if !calls.isEmpty {
                    obj["tool_calls"] = .array(calls.map { c in
                        let argStr = (try? JsonCodec.encodeString(JsonValue.object(c.args))) ?? "{}"
                        return .object([
                            "id": .string(c.id),
                            "type": .string("function"),
                            "function": .object(["name": .string(c.name), "arguments": .string(argStr)]),
                        ])
                    })
                }
                if let reused = LlmAdapterFactory.reuse(native, p)?.objectValue {
                    for (k, v) in reused { obj[k] = v }
                }
                messages.append(.object(obj))
            }
        }

        let maxKey = url.lowercased().hasPrefix("https://api.openai.com") ? "max_completion_tokens" : "max_tokens"
        var body: [String: JsonValue] = [
            "model": .string(p.model),
            "messages": .array(messages),
            "stream": .bool(true),
            "stream_options": .object(["include_usage": .bool(true)]),
            maxKey: .number(Double(p.maxTokens)),
        ]
        if let temp = p.temperature { body["temperature"] = .number(temp) }
        for (k, v) in Thinking.plan(p).fields { body[k] = v }
        if !r.tools.isEmpty {
            body["tools"] = .array(r.tools.map { t in
                .object([
                    "type": .string("function"),
                    "function": .object([
                        "name": .string(t.name),
                        "description": .string(t.description),
                        "parameters": .object(t.parameters),
                    ]),
                ])
            })
        }
        let headers: [String: String] = key.map { ["Authorization": "Bearer \($0)"] } ?? [:]
        return WireRequest(url: url, headers: headers, body: .object(body))
    }
}

private final class OpenAiStreamReader: StreamReader {
    final class CallBuf {
        var id = ""
        var name = ""
        var args = ""
    }

    let profile: LlmProfile
    let onText: (String) -> Void
    let onThinking: () -> Void
    var text = ""
    var reasoning = ""
    var calls: [Int: CallBuf] = [:]
    var details: [[String: JsonValue]] = []
    var finishReason = ""
    var inTokens = 0
    var outTokens = 0
    var cacheRead = 0
    var thought = false

    init(profile: LlmProfile, onText: @escaping (String) -> Void, onThinking: @escaping () -> Void) {
        self.profile = profile; self.onText = onText; self.onThinking = onThinking
    }

    private func signalThinking() {
        if thought { return }
        thought = true
        onThinking()
    }

    private func appendDetail(_ d: [String: JsonValue]) {
        let type = d["type"]?.stringValue ?? ""
        if let last = details.last, (type == "reasoning.text" || type == "reasoning.summary"), last["type"] == d["type"], last["index"] == d["index"] {
            var merged = last
            for (k, v) in d where !v.isNull {
                if k == "text" || k == "summary" {
                    merged[k] = .string((last[k]?.stringValue ?? "") + v.asString)
                } else {
                    merged[k] = v
                }
            }
            details[details.count - 1] = merged
        } else {
            details.append(d)
        }
    }

    func event(_ e: JsonValue) {
        if let u = e["usage"]?.objectValue {
            if let v = u["prompt_tokens"]?.looseDouble { inTokens = Int(v) }
            if let v = u["completion_tokens"]?.looseDouble { outTokens = Int(v) }
            if let v = u["prompt_tokens_details"]?["cached_tokens"]?.looseDouble ?? u["prompt_cache_hit_tokens"]?.looseDouble {
                cacheRead = Int(v)
            }
        }
        guard let c = e["choices"]?.arrayValue?.first else { return }
        if let f = c["finish_reason"]?.stringValue, !f.isEmpty { finishReason = f }
        guard let d = c.first("delta", "message") else { return }
        if let rc = d["reasoning_content"]?.stringValue, !rc.isEmpty {
            reasoning += rc
            signalThinking()
        }
        if let arr = d["reasoning_details"]?.arrayValue, !arr.isEmpty {
            for item in arr {
                if let obj = item.objectValue { appendDetail(obj) }
            }
            signalThinking()
        }
        if let chunk = d["content"]?.stringValue, !chunk.isEmpty {
            text += chunk
            onText(chunk)
        }
        if let arr = d["tool_calls"]?.arrayValue {
            for (i, x) in arr.enumerated() {
                let idx = x["index"]?.intValue ?? i
                let buf = calls[idx] ?? CallBuf()
                calls[idx] = buf
                if let id = x["id"]?.stringValue, !id.isEmpty { buf.id = id }
                if let fn = x["function"] {
                    if let name = fn["name"]?.stringValue, !name.isEmpty { buf.name = name }
                    buf.args += fn["arguments"]?.stringValue ?? ""
                }
            }
        }
    }

    func finish() -> ChatResult {
        let list = calls.sorted(by: { $0.key < $1.key }).map { i, c -> ToolCall in
            let (args, err) = parseToolArgs(c.args)
            return ToolCall(id: c.id.isEmpty ? "call_\(i)" : c.id, name: c.name, args: args, error: err)
        }
        let stop: StopReason
        switch finishReason {
        case "length": stop = .length
        case "content_filter": stop = .refusal
        default: stop = list.isEmpty ? .end : .tool
        }
        var extra: [String: JsonValue] = [:]
        if !reasoning.isEmpty { extra["reasoning_content"] = .string(reasoning) }
        if !details.isEmpty { extra["reasoning_details"] = .array(details.map { .object($0) }) }
        let native = extra.isEmpty ? nil : NativeContent(kind: profile.kind, model: profile.model, data: .object(extra))
        let usage = TokenUsage(input: inTokens, output: outTokens, cacheRead: cacheRead)
        return ChatResult(text: text, toolCalls: list, stop: stop, native: native, usage: usage.isEmpty ? nil : usage)
    }
}

// MARK: - Anthropic

private enum AnthropicAdapter {
    private static func textBlock(_ s: String, cached: Bool = false) -> JsonValue {
        var obj: [String: JsonValue] = ["type": .string("text"), "text": .string(s)]
        if cached { obj["cache_control"] = .object(["type": .string("ephemeral")]) }
        return .object(obj)
    }

    static func build(_ p: LlmProfile, key: String?, r: ChatRequest) -> WireRequest {
        var converted: [(String, [JsonValue])] = []
        for m in r.messages {
            switch m {
            case .user(let content, let images):
                let pictures = ChatMessage.split(images).map { p -> JsonValue in
                    .object(["type": .string("image"), "source": .object(["type": .string("base64"), "media_type": .string(p.mime), "data": .string(p.data)])])
                }
                converted.append(("user", pictures + [textBlock(content.isEmpty ? blankFallback : content)]))
            case .tool(let callId, _, let content, let isError):
                var obj: [String: JsonValue] = [
                    "type": .string("tool_result"),
                    "tool_use_id": .string(callId),
                    "content": .string(content),
                ]
                if isError { obj["is_error"] = .bool(true) }
                converted.append(("user", [.object(obj)]))
            case .assistant(let content, let calls, let native):
                if let reused = LlmAdapterFactory.reuse(native, p)?.arrayValue {
                    converted.append(("assistant", reused))
                } else {
                    var parts: [JsonValue] = []
                    let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        var endTrimmed = content
                        while let last = endTrimmed.last, last.isWhitespace || last.isNewline { endTrimmed.removeLast() }
                        parts.append(textBlock(endTrimmed))
                    }
                    for c in calls {
                        parts.append(.object([
                            "type": .string("tool_use"),
                            "id": .string(c.id),
                            "name": .string(c.name),
                            "input": .object(c.args),
                        ]))
                    }
                    if parts.isEmpty { parts.append(textBlock(blankFallback)) }
                    converted.append(("assistant", parts))
                }
            }
        }
        if converted.first?.0 != "user" {
            converted.insert(("user", [textBlock("（继续）")]), at: 0)
        }
        var rawMsgs = LlmAdapterFactory.merge(converted, key: "content").arrayValue ?? []
        // 给倒数第二条消息最后一个非思考块加缓存断点
        if rawMsgs.count >= 2 {
            let idx = rawMsgs.count - 2
            if var prevObj = rawMsgs[idx].objectValue, var contentArr = prevObj["content"]?.arrayValue {
                if let targetIdx = contentArr.lastIndex(where: { b in
                    let t = b["type"]?.stringValue ?? ""
                    return t != "thinking" && t != "redacted_thinking"
                }), var blockObj = contentArr[targetIdx].objectValue {
                    blockObj["cache_control"] = .object(["type": .string("ephemeral")])
                    contentArr[targetIdx] = .object(blockObj)
                    prevObj["content"] = .array(contentArr)
                    rawMsgs[idx] = .object(prevObj)
                }
            }
        }

        var body: [String: JsonValue] = [
            "model": .string(p.model),
            "max_tokens": .number(Double(p.maxTokens)),
            "stream": .bool(true),
            "messages": .array(rawMsgs),
        ]
        if !r.system.isEmpty {
            let marker = "\n\n<模组_仅KP可见>"
            if let range = r.system.range(of: marker) {
                let head = String(r.system[..<range.lowerBound])
                let tail = String(r.system[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                body["system"] = .array([textBlock(head, cached: true), textBlock(tail, cached: true)])
            } else {
                body["system"] = .array([textBlock(r.system, cached: true)])
            }
        }
        if let temp = p.temperature, p.thinking != .on {
            body["temperature"] = .number(temp)
        }
        for (k, v) in Thinking.plan(p).fields { body[k] = v }
        if !r.tools.isEmpty {
            body["tools"] = .array(r.tools.map { t in
                .object([
                    "name": .string(t.name),
                    "description": .string(t.description),
                    "input_schema": .object(t.parameters),
                ])
            })
        }
        var headers = ["anthropic-version": "2023-06-01"]
        if let key { headers["x-api-key"] = key }
        return WireRequest(url: joinLlmBase(p.baseUrl, version: "v1", path: "/messages"), headers: headers, body: .object(body))
    }
}

private final class AnthropicStreamReader: StreamReader {
    let profile: LlmProfile
    let onText: (String) -> Void
    let onThinking: () -> Void
    var blocks: [[String: JsonValue]] = []
    var rawInputs: [Int: String] = [:]
    var stopReason = ""
    var rawIn = 0
    var outTokens = 0
    var cacheRead = 0
    var cacheWrite = 0
    var thought = false

    init(profile: LlmProfile, onText: @escaping (String) -> Void, onThinking: @escaping () -> Void) {
        self.profile = profile; self.onText = onText; self.onThinking = onThinking
    }

    func event(_ e: JsonValue) {
        let type = e["type"]?.stringValue ?? ""
        switch type {
        case "message_start":
            if let u = e["message"]?["usage"]?.objectValue {
                rawIn = Int(u["input_tokens"]?.looseDouble ?? Double(rawIn))
                cacheRead = Int(u["cache_read_input_tokens"]?.looseDouble ?? Double(cacheRead))
                cacheWrite = Int(u["cache_creation_input_tokens"]?.looseDouble ?? Double(cacheWrite))
            }
        case "message_delta":
            if let sr = e["delta"]?["stop_reason"]?.stringValue, !sr.isEmpty { stopReason = sr }
            if let u = e["usage"]?.objectValue {
                if let v = u["output_tokens"]?.looseDouble { outTokens = Int(v) }
                if let v = u["input_tokens"]?.looseDouble { rawIn = Int(v) }
                if let v = u["cache_read_input_tokens"]?.looseDouble { cacheRead = Int(v) }
                if let v = u["cache_creation_input_tokens"]?.looseDouble { cacheWrite = Int(v) }
            }
        case "content_block_start":
            let idx = e["index"]?.intValue ?? blocks.count
            while blocks.count <= idx { blocks.append([:]) }
            if let cb = e["content_block"]?.objectValue {
                blocks[idx] = cb
                let bt = cb["type"]?.stringValue ?? ""
                if (bt == "thinking" || bt == "redacted_thinking") && !thought {
                    thought = true
                    onThinking()
                }
            }
        case "content_block_delta":
            guard let idx = e["index"]?.intValue, idx < blocks.count, let delta = e["delta"]?.objectValue else { return }
            let dt = delta["type"]?.stringValue ?? ""
            if dt == "text_delta", let t = delta["text"]?.stringValue {
                blocks[idx]["text"] = .string((blocks[idx]["text"]?.stringValue ?? "") + t)
                if !t.isEmpty { onText(t) }
            } else if dt == "thinking_delta", let t = delta["thinking"]?.stringValue {
                blocks[idx]["thinking"] = .string((blocks[idx]["thinking"]?.stringValue ?? "") + t)
                if !thought { thought = true; onThinking() }
            } else if dt == "signature_delta", let sig = delta["signature"]?.stringValue {
                blocks[idx]["signature"] = .string((blocks[idx]["signature"]?.stringValue ?? "") + sig)
            } else if dt == "input_json_delta", let partial = delta["partial_json"]?.stringValue {
                rawInputs[idx, default: ""] += partial
            }
        default:
            break
        }
    }

    func finish() -> ChatResult {
        var text = ""
        var calls: [ToolCall] = []
        var cleanBlocks: [JsonValue] = []
        for (i, var b) in blocks.enumerated() {
            let bt = b["type"]?.stringValue ?? ""
            if bt == "text" {
                text += b["text"]?.stringValue ?? ""
            } else if bt == "tool_use" {
                let raw = rawInputs[i] ?? ""
                let (args, err) = raw.isEmpty ? (b["input"]?.objectValue ?? [:], nil) : parseToolArgs(raw)
                b["input"] = .object(args)
                calls.append(ToolCall(id: b["id"]?.stringValue ?? "call_\(i)", name: b["name"]?.stringValue ?? "", args: args, error: err))
            }
            if !b.isEmpty { cleanBlocks.append(.object(b)) }
        }
        let stop: StopReason
        switch stopReason {
        case "max_tokens": stop = .length
        case "refusal": stop = .refusal
        case "tool_use": stop = .tool
        default: stop = calls.isEmpty ? .end : .tool
        }
        let hasThinking = cleanBlocks.contains { let t = $0["type"]?.stringValue; return t == "thinking" || t == "redacted_thinking" }
        let native = hasThinking ? NativeContent(kind: profile.kind, model: profile.model, data: .array(cleanBlocks)) : nil
        let usage = TokenUsage(input: rawIn + cacheRead + cacheWrite, output: outTokens, cacheRead: cacheRead, cacheWrite: cacheWrite)
        return ChatResult(text: text, toolCalls: calls, stop: stop, native: native, usage: usage.isEmpty ? nil : usage)
    }
}

// MARK: - Gemini

private enum GeminiAdapter {
    static func build(_ p: LlmProfile, key: String?, r: ChatRequest) -> WireRequest {
        var items: [(String, [JsonValue])] = []
        for m in r.messages {
            switch m {
            case .user(let content, let images):
                let pictures = ChatMessage.split(images).map { p -> JsonValue in
                    .object(["inlineData": .object(["mimeType": .string(p.mime), "data": .string(p.data)])])
                }
                items.append(("user", pictures + [.object(["text": .string(content.isEmpty ? blankFallback : content)])]))
            case .tool(_, let name, let content, _):
                items.append(("user", [.object([
                    "functionResponse": .object([
                        "name": .string(name),
                        "response": .object(["result": .string(content)]),
                    ]),
                ])]))
            case .assistant(let content, let calls, let native):
                if let reused = LlmAdapterFactory.reuse(native, p)?.arrayValue {
                    items.append(("model", reused))
                } else {
                    var parts: [JsonValue] = []
                    if !content.isEmpty { parts.append(.object(["text": .string(content)])) }
                    for c in calls {
                        parts.append(.object([
                            "functionCall": .object(["name": .string(c.name), "args": .object(c.args)]),
                        ]))
                    }
                    if parts.isEmpty { parts.append(.object(["text": .string(blankFallback)])) }
                    items.append(("model", parts))
                }
            }
        }
        var genCfg: [String: JsonValue] = ["maxOutputTokens": .number(Double(p.maxTokens))]
        if let temp = p.temperature { genCfg["temperature"] = .number(temp) }
        for (k, v) in Thinking.plan(p).fields { genCfg[k] = v }

        var body: [String: JsonValue] = [
            "contents": LlmAdapterFactory.merge(items, key: "parts"),
            "generationConfig": .object(genCfg),
        ]
        if !r.system.isEmpty {
            body["systemInstruction"] = .object(["parts": .array([.object(["text": .string(r.system)])])])
        }
        if !r.tools.isEmpty {
            body["tools"] = .array([.object([
                "functionDeclarations": .array(r.tools.map { t in
                    .object([
                        "name": .string(t.name),
                        "description": .string(t.description),
                        "parameters": .object(t.parameters),
                    ])
                }),
            ])])
        }
        let encModel = p.model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.model
        let url = joinLlmBase(p.baseUrl, version: "v1beta", path: "/models/\(encModel):streamGenerateContent?alt=sse")
        let headers: [String: String] = key.map { ["x-goog-api-key": $0] } ?? [:]
        return WireRequest(url: url, headers: headers, body: .object(body))
    }
}

private final class GeminiStreamReader: StreamReader {
    let profile: LlmProfile
    let onText: (String) -> Void
    let onThinking: () -> Void
    var text = ""
    var calls: [ToolCall] = []
    var rawParts: [JsonValue] = []
    var finishReason = ""
    var inTokens = 0
    var outTokens = 0
    var cacheRead = 0
    var thought = false

    init(profile: LlmProfile, onText: @escaping (String) -> Void, onThinking: @escaping () -> Void) {
        self.profile = profile; self.onText = onText; self.onThinking = onThinking
    }

    func event(_ e: JsonValue) {
        if let u = e["usageMetadata"]?.objectValue {
            if let v = u["promptTokenCount"]?.looseDouble { inTokens = Int(v) }
            let cand = Int(u["candidatesTokenCount"]?.looseDouble ?? 0)
            let thoughts = Int(u["thoughtsTokenCount"]?.looseDouble ?? 0)
            if cand + thoughts > 0 { outTokens = cand + thoughts }
            if let v = u["cachedContentTokenCount"]?.looseDouble { cacheRead = Int(v) }
        }
        guard let c = e["candidates"]?.arrayValue?.first else { return }
        if let f = c["finishReason"]?.stringValue, !f.isEmpty { finishReason = f }
        guard let parts = c["content"]?["parts"]?.arrayValue else { return }
        for part in parts {
            rawParts.append(part)
            if part["thought"]?.boolValue == true {
                if !thought { thought = true; onThinking() }
                continue
            }
            if let t = part["text"]?.stringValue, !t.isEmpty {
                text += t
                onText(t)
            }
            if let fc = part["functionCall"]?.objectValue {
                let name = fc["name"]?.stringValue ?? ""
                let args = fc["args"]?.objectValue ?? [:]
                calls.append(ToolCall(id: "gemini_\(calls.count)", name: name, args: args))
            }
        }
    }

    func finish() -> ChatResult {
        let stop: StopReason
        switch finishReason {
        case "MAX_TOKENS": stop = .length
        case "SAFETY", "RECITATION": stop = .refusal
        default: stop = calls.isEmpty ? .end : .tool
        }
        let hasThought = rawParts.contains { $0["thought"]?.boolValue == true || $0["thoughtSignature"] != nil }
        let native = hasThought ? NativeContent(kind: profile.kind, model: profile.model, data: .array(rawParts)) : nil
        let usage = TokenUsage(input: inTokens, output: outTokens, cacheRead: cacheRead)
        return ChatResult(text: text, toolCalls: calls, stop: stop, native: native, usage: usage.isEmpty ? nil : usage)
    }
}
