import Foundation

/// 增量解析 SSE，只关心 `data:` 字段。分块可能断在任何位置。
public final class SseParser {
    private let onData: (String) -> Void
    private var line = ""
    private var dataLines: [String] = []
    private var afterCr = false

    public init(onData: @escaping (String) -> Void) {
        self.onData = onData
    }

    public func push(_ chunk: String) {
        let utf8 = chunk.utf8
        var i = utf8.startIndex
        let end = utf8.endIndex
        while i < end {
            if afterCr {
                afterCr = false
                if utf8[i] == 10 {
                    i = utf8.index(after: i)
                    continue
                }
            }
            var j = i
            while j < end {
                let b = utf8[j]
                if b == 13 || b == 10 { break }
                j = utf8.index(after: j)
            }
            if j > i {
                line += String(decoding: utf8[i..<j], as: UTF8.self)
            }
            if j == end { break }
            afterCr = (utf8[j] == 13)
            endLine()
            i = utf8.index(after: j)
        }
    }

    public func end() {
        if !line.isEmpty { endLine() }
        endLine()
    }

    private func endLine() {
        let s = line
        line = ""
        if s.isEmpty {
            if !dataLines.isEmpty {
                onData(dataLines.joined(separator: "\n"))
                dataLines.removeAll(keepingCapacity: true)
            }
        } else if s.hasPrefix("data:") {
            var v = String(s.dropFirst(5))
            if v.hasPrefix(" ") { v.removeFirst() }
            dataLines.append(v)
        }
    }
}

/// 不支持原生工具的模型：把工具写进提示词，调用用 ```tool 代码块表达。
public enum JsonTools {
    public static let open = "```tool"
    private static let blockRx = Rx.make("```tool[ \\t\\r]*\\n([\\s\\S]*?)(?:```|\\z)")

    public static func convert(_ r: ChatRequest) -> ChatRequest {
        if r.tools.isEmpty { return r }
        let list = r.tools.map { t -> String in
            let params = (try? JsonCodec.encodeString(JsonValue.object(t.parameters))) ?? "{}"
            return "- \(t.name)：\(t.description)\n  参数：\(params)"
        }.joined(separator: "\n")
        let system = "\(r.system)\n\n# 工具\n需要使用工具时，在回复末尾为每次调用单独输出一个代码块，格式如下：\n\(open)\n{\"name\": \"工具名\", \"arguments\": {}}\n```\n输出后立即停止，等待系统返回结果。不要编造工具结果。\n可用工具：\n\(list)"
        let messages = r.messages.map { m -> ChatMessage in
            switch m {
            case .tool(_, let name, let content, let isError):
                return .user("[工具结果 \(name)]\(isError ? "（出错）" : "")\n\(content)")
            case .assistant(let content, let calls, _) where !calls.isEmpty:
                let parts = ([content] + calls.map(show)).filter { !$0.isEmpty }
                return .assistant(content: parts.joined(separator: "\n"))
            default:
                return m
            }
        }
        return ChatRequest(system: system, messages: messages)
    }

    private static func show(_ c: ToolCall) -> String {
        let payload = JsonValue.object([
            "name": .string(c.name),
            "arguments": .object(c.args),
        ])
        let s = (try? JsonCodec.encodeString(payload)) ?? "{}"
        return "\(open)\n\(s)\n```"
    }

    public static func extract(_ text: String) -> (String, [ToolCall]) {
        var calls: [ToolCall] = []
        let rest = Rx.replace(blockRx, in: text) { m, src in
            let id = "json_\(calls.count)"
            let body = Rx.group(m, 1, in: src) ?? ""
            let (v, error) = parseToolArgs(body)
            let name = v["name"]?.stringValue ?? ""
            let argsVal = v["arguments"]
            let badArgs: Bool
            if let argsVal, !argsVal.isNull {
                if case .object = argsVal { badArgs = false } else { badArgs = true }
            } else {
                badArgs = false
            }
            if error != nil || name.isEmpty || badArgs {
                calls.append(ToolCall(
                    id: id, name: name.isEmpty ? "unknown" : name, args: [:],
                    error: error ?? "工具调用格式应为 {\"name\": \"...\", \"arguments\": {...}}"
                ))
            } else {
                calls.append(ToolCall(id: id, name: name, args: argsVal?.objectValue ?? [:]))
            }
            return ""
        }
        return (rest.trimmingCharacters(in: .whitespacesAndNewlines), calls)
    }
}

/// 流式显示时隐藏工具代码块；可能是块开头的半截文本先扣住。
public final class ToolBlockFilter {
    private let output: (String) -> Void
    private var buf = ""
    private var inside = false

    public init(output: @escaping (String) -> Void) {
        self.output = output
    }

    public func push(_ t: String) {
        if t.isEmpty { return }
        if !inside && buf.isEmpty && !t.utf8.contains(96) {
            output(t)
            return
        }
        buf += t
        while true {
            if inside {
                if let range = buf.range(of: "```") {
                    buf = String(buf[range.upperBound...])
                    inside = false
                } else {
                    buf = String(buf.suffix(2))
                    return
                }
            }
            if let range = buf.range(of: JsonTools.open) {
                emit(String(buf[..<range.lowerBound]))
                buf = String(buf[range.upperBound...])
                inside = true
                continue
            }
            var keep = min(JsonTools.open.count - 1, buf.count)
            while keep > 0 && !JsonTools.open.hasPrefix(String(buf.suffix(keep))) {
                keep -= 1
            }
            emit(String(buf.dropLast(keep)))
            buf = String(buf.suffix(keep))
            return
        }
    }

    public func end() {
        if !inside { emit(buf) }
        buf = ""
    }

    private func emit(_ t: String) {
        if !t.isEmpty { output(t) }
    }
}
