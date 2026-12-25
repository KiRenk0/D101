import Foundation

public struct ProfileTest: Equatable, Sendable {
    public let tools: Bool
    public let text: String
    public init(tools: Bool, text: String) {
        self.tools = tools; self.text = text
    }
}

public protocol LlmTransport: Sendable {
    func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws
}

public struct UrlSessionLlmTransport: LlmTransport {
    public init() {}

    public func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws {
        guard let target = URL(string: url),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw LlmError(.request, "接口地址必须以 http:// 或 https:// 开头")
        }
        var req = URLRequest(url: target, timeoutInterval: 300)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(body.utf8)
        }
        do {
            let (bytes, response) = try await NoRedirectSession.shared.bytes(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw LlmError(.network, "无法读取服务器响应")
            }
            onChunk(http.statusCode, "")
            var buffer = Data()
            buffer.reserveCapacity(4096)
            for try await b in bytes {
                try Task.checkCancellation()
                buffer.append(b)
                if b == 0x0A || buffer.count >= 2048 {
                    if let s = String(data: buffer, encoding: .utf8) {
                        onChunk(http.statusCode, s)
                        buffer.removeAll(keepingCapacity: true)
                    } else if buffer.count >= 4096 {
                        onChunk(http.statusCode, String(decoding: buffer, as: UTF8.self))
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
            }
            if !buffer.isEmpty {
                onChunk(http.statusCode, String(decoding: buffer, as: UTF8.self))
            }
        } catch is CancellationError {
            throw LlmError.aborted()
        } catch let e as LlmError {
            throw e
        } catch let e as URLError {
            if e.code == .cancelled { throw LlmError.aborted() }
            if e.code == .timedOut { throw LlmError(.network, "模型长时间没有响应") }
            throw LlmError(.network, "无法连接模型接口：\(e.localizedDescription)")
        } catch {
            throw LlmError(.network, "无法连接模型接口：\(error.localizedDescription)")
        }
    }
}

public final class LlmClient {
    private static let keyLikeRx = Rx.make("\\b(sk|key|AIza)[-\\w]{12,}")
    private static let htmlRx = Rx.make("<html|<!doctype", options: [.caseInsensitive])
    private static let serverTypeRx = Rx.make("overload|unavailable|server|internal|api_error|\\A5[0-9][0-9]", options: [.caseInsensitive])
    private static let rateTypeRx = Rx.make("rate|exhausted|429", options: [.caseInsensitive])

    private let transport: LlmTransport
    private let secrets: SecretStore
    private let retries: Int
    private let retryDelayNs: UInt64

    public init(transport: LlmTransport = UrlSessionLlmTransport(), secrets: SecretStore, retries: Int = 2, retryDelayMs: Int = 1500) {
        self.transport = transport
        self.secrets = secrets
        self.retries = retries
        self.retryDelayNs = UInt64(max(0, retryDelayMs)) * 1_000_000
    }

    private func apiKey(_ p: LlmProfile) throws -> String? {
        if !p.hasKey { return nil }
        guard let k = secrets.get(p.secretId), !k.isEmpty else {
            throw LlmError(.auth, "未找到已保存的 API 密钥，请在设置中重新填写")
        }
        return k
    }

    private func mask(_ s: String) -> String {
        Rx.replace(Self.keyLikeRx, in: s, with: "$1***")
    }

    private func errorText(_ raw: String) -> String {
        let parsed = try? JsonValue.parse(raw)
        let root = parsed?.arrayValue?.first ?? parsed
        let e = root?["error"] ?? root
        let m = e?["message"]?.stringValue ?? e?.stringValue ?? ""
        if !m.isEmpty { return String(mask(m).prefix(400)) }
        if Rx.contains(Self.htmlRx, raw) {
            return "返回了网页而不是接口数据，请检查接口地址"
        }
        return String(mask(raw).prefix(200))
    }

    private func httpError(status: Int, raw: String, tuned: Bool = false) -> LlmError {
        let detail = errorText(raw)
        let tail = detail.isEmpty ? "" : "：\(detail)"
        if status < 400 { return LlmError(.notFound, "接口地址发生了跳转（\(status)），请填写最终地址") }
        if status == 401 || status == 403 { return LlmError(.auth, "密钥无效或没有权限（\(status)）\(tail)") }
        if status == 402 { return LlmError(.auth, "账户余额不足（402）\(tail)") }
        if status == 404 { return LlmError(.notFound, "接口地址或模型名不存在（404）\(tail)") }
        if status == 429 { return LlmError(.rate, "请求过于频繁或额度已用完（429）\(tail)") }
        if status >= 500 { return LlmError(.server, "模型服务暂时不可用（\(status)）\(tail)") }
        let extra = tuned ? "\n这个接口设置了思考开关或强度，模型可能不支持，可以改回“跟随模型”和“默认”再试。" : ""
        return LlmError(.request, "接口拒绝了请求（\(status)）\(tail)\(extra)")
    }

    public func chat(
        profile: LlmProfile,
        request: ChatRequest,
        onThinking: @escaping () -> Void = {},
        onText: @escaping (String) -> Void = { _ in }
    ) async throws -> ChatResult {
        var attempt = 0
        while true {
            var emitted = false
            do {
                return try await once(profile: profile, request: request, onThinking: onThinking) { chunk in
                    emitted = true
                    onText(chunk)
                }
            } catch let e as LlmError {
                let canRetry = e.kind == .rate || e.kind == .server || e.kind == .network
                if emitted || attempt >= retries || !canRetry { throw e }
            }
            let delay = retryDelayNs << UInt64(attempt)
            attempt += 1
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        }
    }

    private func once(
        profile: LlmProfile,
        request: ChatRequest,
        onThinking: @escaping () -> Void = {},
        onText: @escaping (String) -> Void = { _ in }
    ) async throws -> ChatResult {
        let jsonMode = profile.toolMode == .json && !request.tools.isEmpty
        let filter = jsonMode ? ToolBlockFilter(output: onText) : nil
        let reader = LlmAdapterFactory.reader(profile: profile, onText: { chunk in
            if let filter { filter.push(chunk) } else { onText(chunk) }
        }, onThinking: onThinking)

        var raw = ""
        var events = 0
        var failure: LlmError?
        let sse = SseParser { [weak self] data in
            guard let self, data != "[DONE]", failure == nil else { return }
            guard let d = try? JsonValue.parse(data) else {
                failure = LlmError(.protocol, "模型接口返回了无法解析的数据")
                return
            }
            events += 1
            if d["error"]?.truthy == true || d["type"]?.stringValue == "error" {
                let type = d["error"]?.first("type", "status", "code")?.asString ?? ""
                let kind: LlmErrorKind
                if Rx.contains(Self.serverTypeRx, type) {
                    kind = .server
                } else if Rx.contains(Self.rateTypeRx, type) {
                    kind = .rate
                } else {
                    kind = .request
                }
                failure = LlmError(kind, "模型接口中途报错：\(self.errorText(data))")
            } else {
                reader.event(d)
            }
        }

        let wire = LlmAdapterFactory.build(profile: profile, key: try apiKey(profile), request: jsonMode ? JsonTools.convert(request) : request)
        let bodyStr = try JsonCodec.encodeString(wire.body)
        var status = 0
        try await transport.stream(url: wire.url, headers: wire.headers, body: bodyStr) { code, chunk in
            status = code
            if raw.count < 20000 { raw += chunk }
            if code < 300 { sse.push(chunk) }
        }
        if status >= 300 {
            throw httpError(status: status, raw: raw, tuned: profile.thinking != .auto || profile.effort != .auto)
        }
        sse.end()
        if let failure { throw failure }
        if events == 0 {
            let tail = raw.isEmpty ? "" : "：\(errorText(raw))"
            throw LlmError(.protocol, "接口没有返回流式数据\(tail)")
        }
        filter?.end()
        let res = reader.finish()
        if !jsonMode { return res }
        let (cleanText, calls) = JsonTools.extract(res.text)
        let stop = (!calls.isEmpty && res.stop == .end) ? .tool : res.stop
        return ChatResult(text: cleanText, toolCalls: calls, stop: stop, native: res.native, usage: res.usage)
    }

    public func listModels(_ p: LlmProfile) async throws -> [String] {
        let key = try apiKey(p)
        var headers: [String: String] = [:]
        if p.kind == .anthropic { headers["anthropic-version"] = "2023-06-01" }
        if let key {
            switch p.kind {
            case .anthropic: headers["x-api-key"] = key
            case .gemini: headers["x-goog-api-key"] = key
            case .openai: headers["Authorization"] = "Bearer \(key)"
            }
        }
        let gemini = p.kind == .gemini
        let query = gemini ? "?pageSize=200" : (p.kind == .anthropic ? "?limit=100" : "")
        var base = p.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") { base = String(base.dropLast("/chat/completions".count)) }
        let url = joinLlmBase(base, version: gemini ? "v1beta" : "v1", path: "/models\(query)")
        var raw = ""
        var status = 0
        try await transport.stream(url: url, headers: headers, body: nil) { code, chunk in
            status = code
            raw += chunk
        }
        if status >= 300 { throw httpError(status: status, raw: raw) }
        guard let root = try? JsonValue.parse(raw),
              let arr = root[gemini ? "models" : "data"]?.arrayValue else {
            throw LlmError(.protocol, "这个接口没有提供模型列表，请手动填写模型名")
        }
        var models: [String] = []
        for m in arr {
            if gemini, let methods = m["supportedGenerationMethods"]?.arrayValue,
               !methods.contains(where: { $0.stringValue == "generateContent" }) {
                continue
            }
            var id = m[gemini ? "name" : "id"]?.stringValue ?? ""
            if gemini && id.hasPrefix("models/") { id = String(id.dropFirst("models/".count)) }
            if !id.isEmpty { models.append(id) }
        }
        return models.sorted()
    }

    public func test(_ p: LlmProfile) async throws -> ProfileTest {
        let schema: [String: JsonValue] = [
            "type": .string("object"),
            "properties": .object(["expr": .object(["type": .string("string"), "description": .string("如 1D6")])]),
            "required": .array([.string("expr")]),
        ]
        let r = try await once(
            profile: p,
            request: ChatRequest(
                system: "你在接受连接测试。",
                messages: [.user("请调用 roll_dice 工具掷一次 1D6。")],
                tools: [ToolDef(name: "roll_dice", description: "掷骰子", parameters: schema)]
            )
        )
        return ProfileTest(tools: r.toolCalls.contains(where: { $0.name == "roll_dice" && $0.error == nil }), text: r.text)
    }
}
