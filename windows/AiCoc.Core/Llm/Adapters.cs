using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core.Import;

namespace AiCoc.Core.Llm;

internal sealed record WireRequest(string Url, Dictionary<string, string> Headers, JsonObject Body);

internal interface IStreamReader
{
    void Event(JsonElement e);
    ChatResult Finish();
}

internal abstract class Adapter
{
    /// <param name="key">没有密钥时为 null，此时不发送鉴权头</param>
    public abstract WireRequest Build(LlmProfile p, string? key, ChatRequest r);
    public abstract IStreamReader Reader(LlmProfile p, Action<string> onText, Action? onThinking = null);

    public static Adapter For(ProviderKind kind) => kind switch
    {
        ProviderKind.Anthropic => new AnthropicAdapter(),
        ProviderKind.Gemini => new GeminiAdapter(),
        _ => new OpenAiAdapter(),
    };

    protected static JsonNode? Reuse(NativeContent? n, LlmProfile p) => n is not null && n.Kind == p.Kind && n.Model == p.Model ? n.Data.DeepClone() : null;
    /// <summary>并入思考开关与强度</summary>
    protected static void Apply(LlmProfile p, JsonObject body)
    {
        foreach (var (k, v) in Thinking.Plan(p).Fields) body[k] = v?.DeepClone();
    }
    protected static JsonNode? Node(JsonElement e) => JsonNode.Parse(e.GetRawText());

    protected const string Blank = "（无内容）";

    /// <summary>相邻同角色消息合并：并行工具的结果必须放在同一条 user 消息里。</summary>
    protected static JsonArray Merge(IEnumerable<(string Role, JsonArray Parts)> items, string key)
    {
        var result = new JsonArray();
        foreach (var (role, parts) in items)
        {
            if (result.LastOrDefault() is JsonObject last && (string)last["role"]! == role)
            {
                var into = (JsonArray)last[key]!;
                foreach (var x in parts) into.Add(x?.DeepClone());
            }
            else result.Add(new JsonObject { ["role"] = role, [key] = parts });
        }
        return result;
    }
}

// ---------- OpenAI 兼容 ----------

internal sealed class OpenAiAdapter : Adapter
{
    public override WireRequest Build(LlmProfile p, string? key, ChatRequest r)
    {
        var raw = p.BaseUrl.Trim().TrimEnd('/');
        var url = raw.EndsWith("/chat/completions", StringComparison.Ordinal) ? raw : LlmJson.JoinBase(raw, "v1", "/chat/completions");
        var messages = new JsonArray();
        if (r.System.Length > 0) messages.Add(new JsonObject { ["role"] = "system", ["content"] = r.System });
        foreach (var m in r.Messages)
        {
            switch (m)
            {
                case UserMessage u:
                    // 没有图片时仍发纯文字，有些兼容接口不认识数组写法
                    messages.Add(new JsonObject
                    {
                        ["role"] = "user",
                        ["content"] = u.Pictures.Any()
                            ? new JsonArray([.. u.Pictures.Select(x => new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = $"data:{x.Mime};base64,{x.Data}" } }), new JsonObject { ["type"] = "text", ["text"] = u.Content }])
                            : u.Content,
                    });
                    break;
                case ToolMessage t:
                    messages.Add(new JsonObject { ["role"] = "tool", ["tool_call_id"] = t.CallId, ["content"] = t.Content });
                    break;
                case AssistantMessage a:
                    var o = new JsonObject { ["role"] = "assistant", ["content"] = a.Content };
                    if (a.ToolCalls is { Count: > 0 } calls)
                        o["tool_calls"] = new JsonArray([.. calls.Select(c => new JsonObject
                        {
                            ["id"] = c.Id, ["type"] = "function",
                            ["function"] = new JsonObject { ["name"] = c.Name, ["arguments"] = c.Args.ToJsonString(Json.Options) },
                        })]);
                    // DeepSeek 等思考模型在工具往返中要求带回 reasoning_content
                    if (Reuse(a.Native, p) is JsonObject extra)
                        foreach (var (k, v) in extra) o[k] = v?.DeepClone();
                    messages.Add(o);
                    break;
            }
        }
        var body = new JsonObject { ["model"] = p.Model, ["messages"] = messages, ["stream"] = true, ["stream_options"] = new JsonObject { ["include_usage"] = true } };
        body[url.StartsWith("https://api.openai.com", StringComparison.OrdinalIgnoreCase) ? "max_completion_tokens" : "max_tokens"] = p.MaxTokens;
        if (p.Temperature is { } temp) body["temperature"] = temp;
        Apply(p, body);
        if (r.Tools is { Count: > 0 })
            body["tools"] = new JsonArray([.. r.Tools.Select(t => new JsonObject
            {
                ["type"] = "function",
                ["function"] = new JsonObject { ["name"] = t.Name, ["description"] = t.Description, ["parameters"] = Node(t.Parameters) },
            })]);
        return new(url, key is null ? [] : new() { ["Authorization"] = $"Bearer {key}" }, body);
    }

    public override IStreamReader Reader(LlmProfile p, Action<string> onText, Action? onThinking = null) => new R(p, onText, onThinking);

    private sealed class R(LlmProfile p, Action<string> onText, Action? onThinking) : IStreamReader
    {
        private sealed class Call
        {
            public string Id = "", Name = "";
            public readonly StringBuilder Args = new();
        }

        private readonly StringBuilder _text = new(), _reasoning = new();
        private readonly SortedDictionary<int, Call> _calls = [];
        private readonly JsonArray _details = [];
        private string _finish = "";
        private int _inTokens, _outTokens, _cacheRead;
        private bool _thought;

        private void SignalThinking()
        {
            if (_thought) return;
            _thought = true;
            onThinking?.Invoke();
        }

        /// <summary>OpenRouter 的思考明细分段送达，同一段拼回一条，下一轮原样带回</summary>
        private void Detail(JsonObject d)
        {
            if (_details.LastOrDefault() is JsonObject last && d["type"]?.ToString() is "reasoning.text" or "reasoning.summary"
                && JsonNode.DeepEquals(last["type"], d["type"]) && JsonNode.DeepEquals(last["index"], d["index"]))
            {
                foreach (var (k, v) in d)
                {
                    if (k is "text" or "summary" && v is not null) last[k] = $"{last[k]}{v}";
                    else if (v is not null) last[k] = v.DeepClone();
                }
            }
            else _details.Add(d);
        }

        public void Event(JsonElement e)
        {
            if (e.Get("usage") is { ValueKind: JsonValueKind.Object } u)
            {
                if (u.Get("prompt_tokens").Num() is { } pt) _inTokens = (int)pt;
                if (u.Get("completion_tokens").Num() is { } ct) _outTokens = (int)ct;
                if ((u.Get("prompt_tokens_details")?.Get("cached_tokens").Num() ?? u.Get("prompt_cache_hit_tokens").Num()) is { } cr) _cacheRead = (int)cr;
            }
            if (e.Get("choices") is not { ValueKind: JsonValueKind.Array } choices || choices.GetArrayLength() == 0) return;
            var c = choices[0];
            if (c.Get("finish_reason").Str() is { Length: > 0 } f) _finish = f;
            if (c.Get("delta", "message") is not { } d) return;
            if (d.Get("reasoning_content") is { ValueKind: JsonValueKind.String } think && think.GetString() is { Length: > 0 } ts)
            {
                _reasoning.Append(ts);
                SignalThinking();
            }
            if (d.Get("reasoning_details") is { ValueKind: JsonValueKind.Array } details && details.GetArrayLength() > 0)
            {
                foreach (var x in details.EnumerateArray())
                    if (Node(x) is JsonObject o) Detail(o);
                SignalThinking();
            }
            if (d.Get("content") is { ValueKind: JsonValueKind.String } content && content.GetString() is { Length: > 0 } t)
            {
                _text.Append(t);
                onText(t);
            }
            if (d.Get("tool_calls") is not { ValueKind: JsonValueKind.Array } calls) return;
            var i = 0;
            foreach (var x in calls.EnumerateArray())
            {
                var index = (int)(x.Get("index").Num() ?? i);
                i++;
                if (!_calls.TryGetValue(index, out var call)) _calls[index] = call = new();
                if (x.Get("id").Str() is { Length: > 0 } id) call.Id = id;
                var fn = x.Get("function");
                if (fn?.Get("name").Str() is { Length: > 0 } name) call.Name = name;
                call.Args.Append((fn?.Get("arguments")).Str());
            }
        }

        public ChatResult Finish()
        {
            var calls = _calls.Select(x =>
            {
                var (args, error) = LlmJson.ParseArgs(x.Value.Args.ToString());
                return new ToolCall(x.Value.Id.Length > 0 ? x.Value.Id : $"call_{x.Key}", x.Value.Name, args, error);
            }).ToList();
            var stop = _finish switch { "length" => StopReason.Length, "content_filter" => StopReason.Refusal, _ => calls.Count > 0 ? StopReason.Tool : StopReason.End };
            var extra = new JsonObject();
            if (_reasoning.Length > 0) extra["reasoning_content"] = _reasoning.ToString();
            if (_details.Count > 0) extra["reasoning_details"] = _details;
            var native = extra.Count > 0 ? new NativeContent(p.Kind, p.Model, extra) : null;
            var usage = new TokenUsage(_inTokens, _outTokens, _cacheRead);
            return new(_text.ToString(), calls, stop, native, usage.Empty ? null : usage);
        }
    }
}

// ---------- Anthropic ----------

internal sealed class AnthropicAdapter : Adapter
{
    private static JsonObject Text(string s) => new() { ["type"] = "text", ["text"] = s };

    public override WireRequest Build(LlmProfile p, string? key, ChatRequest r)
    {
        (string, JsonArray) Convert(ChatMessage m)
        {
            switch (m)
            {
                case UserMessage u:
                    return ("user", [.. u.Pictures.Select(x => new JsonObject { ["type"] = "image", ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = x.Mime, ["data"] = x.Data } }), Text(u.Content.Length > 0 ? u.Content : Blank)]);
                case ToolMessage t:
                    var result = new JsonObject { ["type"] = "tool_result", ["tool_use_id"] = t.CallId, ["content"] = t.Content };
                    if (t.IsError) result["is_error"] = true;
                    return ("user", [result]);
                case AssistantMessage a:
                    if (Reuse(a.Native, p) is JsonArray native) return ("assistant", native);
                    var parts = new JsonArray();
                    if (!string.IsNullOrWhiteSpace(a.Content)) parts.Add(Text(a.Content.TrimEnd()));
                    foreach (var c in a.ToolCalls ?? []) parts.Add(new JsonObject { ["type"] = "tool_use", ["id"] = c.Id, ["name"] = c.Name, ["input"] = c.Args.DeepClone() });
                    if (parts.Count == 0) parts.Add(Text(Blank));
                    return ("assistant", parts);
                default: throw new InvalidOperationException();
            }
        }
        var messages = Merge(r.Messages.Select(Convert), "content");
        if (messages.Count == 0 || (string)messages[0]!["role"]! != "user")
            messages.Insert(0, new JsonObject { ["role"] = "user", ["content"] = new JsonArray(Text("（继续）")) });
        // 给历史倒数第二条加上缓存断点，跳过思考块
        if (messages.Count >= 2 && messages[^2]?["content"] is JsonArray prevParts)
        {
            for (var i = prevParts.Count - 1; i >= 0; i--)
            {
                if (prevParts[i] is JsonObject block && (string?)block["type"] is not ("thinking" or "redacted_thinking"))
                {
                    block["cache_control"] = new JsonObject { ["type"] = "ephemeral" };
                    break;
                }
            }
        }
        var body = new JsonObject { ["model"] = p.Model, ["max_tokens"] = p.MaxTokens, ["stream"] = true, ["messages"] = messages };
        if (r.System.Length > 0)
        {
            JsonObject Cached(string s) => new() { ["type"] = "text", ["text"] = s, ["cache_control"] = new JsonObject { ["type"] = "ephemeral" } };
            const string marker = "\n\n<模组_仅KP可见>";
            var cut = r.System.IndexOf(marker, StringComparison.Ordinal);
            body["system"] = cut > 0
                ? new JsonArray(Cached(r.System[..cut]), Cached(r.System[(cut + 2)..]))
                : new JsonArray(Cached(r.System));
        }
        Apply(p, body);
        // Claude 思考时不接受温度
        if (p.Temperature is { } temp && (string?)body["thinking"]?["type"] is null or "disabled") body["temperature"] = temp;
        if (r.Tools is { Count: > 0 })
            body["tools"] = new JsonArray([.. r.Tools.Select(t => new JsonObject { ["name"] = t.Name, ["description"] = t.Description, ["input_schema"] = Node(t.Parameters) })]);
        var headers = new Dictionary<string, string> { ["anthropic-version"] = "2023-06-01" };
        if (key is not null) headers["x-api-key"] = key;
        return new(LlmJson.JoinBase(p.BaseUrl, "v1", "/messages"), headers, body);
    }

    public override IStreamReader Reader(LlmProfile p, Action<string> onText, Action? onThinking = null) => new R(p, onText, onThinking);

    private sealed class R(LlmProfile p, Action<string> onText, Action? onThinking) : IStreamReader
    {
        private readonly SortedDictionary<int, (JsonObject Block, StringBuilder Input)> _blocks = [];
        private string _stop = "";
        private int _inTokens, _outTokens, _cacheRead, _cacheWrite;
        private bool _thought;

        private void SignalThinking()
        {
            if (_thought) return;
            _thought = true;
            onThinking?.Invoke();
        }

        private void ReadUsage(JsonElement? u)
        {
            if (u is not { ValueKind: JsonValueKind.Object } obj) return;
            if (obj.Get("input_tokens").Num() is { } it) _inTokens = (int)it;
            if (obj.Get("output_tokens").Num() is { } ot) _outTokens = (int)ot;
            if (obj.Get("cache_read_input_tokens").Num() is { } cr) _cacheRead = (int)cr;
            if (obj.Get("cache_creation_input_tokens").Num() is { } cw) _cacheWrite = (int)cw;
        }

        private static void Append(JsonObject o, string key, string s) => o[key] = (o[key] is JsonValue v && v.TryGetValue<string>(out var old) ? old : "") + s;

        public void Event(JsonElement e)
        {
            var index = (int)(e.Get("index").Num() ?? 0);
            switch (e.Get("type").Str())
            {
                case "message_start":
                    ReadUsage(e.Get("message")?.Get("usage"));
                    break;
                case "content_block_start" when e.Get("content_block") is { ValueKind: JsonValueKind.Object } b:
                    _blocks[index] = ((JsonObject)Node(b)!, new());
                    if (b.Get("type").Str() == "thinking") SignalThinking();
                    if (b.Get("type").Str() == "text" && b.Get("text").Str() is { Length: > 0 } first) onText(first);
                    break;
                case "content_block_delta" when _blocks.TryGetValue(index, out var x) && e.Get("delta") is { } d:
                    switch (d.Get("type").Str())
                    {
                        case "text_delta":
                            var t = d.Get("text").Str();
                            Append(x.Block, "text", t);
                            if (t.Length > 0) onText(t);
                            break;
                        case "input_json_delta": x.Input.Append(d.Get("partial_json").Str()); break;
                        case "thinking_delta":
                            Append(x.Block, "thinking", d.Get("thinking").Str());
                            SignalThinking();
                            break;
                        case "signature_delta": x.Block["signature"] = d.Get("signature").Str(); break;
                    }
                    break;
                case "message_delta":
                    ReadUsage(e.Get("usage"));
                    if ((e.Get("delta")?.Get("stop_reason")).Str() is { Length: > 0 } s) _stop = s;
                    break;
            }
        }

        public ChatResult Finish()
        {
            var calls = new List<ToolCall>();
            var text = new StringBuilder();
            var data = new JsonArray();
            foreach (var (b, input) in _blocks.Values)
            {
                var type = (string?)b["type"];
                if (type == "tool_use")
                {
                    var (args, error) = input.Length > 0 ? LlmJson.ParseArgs(input.ToString()) : (b["input"]?.DeepClone() as JsonObject ?? [], null);
                    b["input"] = args.DeepClone();
                    calls.Add(new((string?)b["id"] ?? "", (string?)b["name"] ?? "", args, error));
                }
                else if (type == "text")
                {
                    var t = (string?)b["text"] ?? "";
                    // 空文本块带回去会被接口拒绝
                    if (t.Length == 0) continue;
                    text.Append(t);
                }
                data.Add(b.DeepClone());
            }
            var stop = _stop switch
            {
                "max_tokens" or "model_context_window_exceeded" => StopReason.Length,
                "refusal" => StopReason.Refusal,
                _ => calls.Count > 0 ? StopReason.Tool : StopReason.End,
            };
            var usage = new TokenUsage(_inTokens + _cacheRead + _cacheWrite, _outTokens, _cacheRead, _cacheWrite);
            return new(text.ToString(), calls, stop, data.Count > 0 ? new(p.Kind, p.Model, data) : null, usage.Empty ? null : usage);
        }
    }
}

// ---------- Gemini ----------

internal sealed class GeminiAdapter : Adapter
{
    private static JsonObject Text(string s) => new() { ["text"] = s };

    /// <summary>Gemini 的参数格式不接受这两个字段。</summary>
    private static JsonNode? Schema(JsonNode? n) => n switch
    {
        JsonArray a => new JsonArray([.. a.Select(Schema)]),
        JsonObject o => new JsonObject(o.Where(x => x.Key is not ("additionalProperties" or "$schema")).Select(x => KeyValuePair.Create(x.Key, Schema(x.Value)))),
        _ => n?.DeepClone(),
    };

    public override WireRequest Build(LlmProfile p, string? key, ChatRequest r)
    {
        (string, JsonArray) Convert(ChatMessage m)
        {
            switch (m)
            {
                case UserMessage u:
                    return ("user", [.. u.Pictures.Select(x => new JsonObject { ["inlineData"] = new JsonObject { ["mimeType"] = x.Mime, ["data"] = x.Data } }), Text(u.Content.Length > 0 ? u.Content : Blank)]);
                case ToolMessage t:
                    return ("user", [new JsonObject { ["functionResponse"] = new JsonObject { ["name"] = t.Name, ["response"] = new JsonObject { [t.IsError ? "error" : "result"] = t.Content } } }]);
                case AssistantMessage a:
                    if (Reuse(a.Native, p) is JsonArray native) return ("model", native);
                    var parts = new JsonArray();
                    if (a.Content.Length > 0) parts.Add(Text(a.Content));
                    foreach (var c in a.ToolCalls ?? []) parts.Add(new JsonObject { ["functionCall"] = new JsonObject { ["name"] = c.Name, ["args"] = c.Args.DeepClone() } });
                    if (parts.Count == 0) parts.Add(Text(Blank));
                    return ("model", parts);
                default: throw new InvalidOperationException();
            }
        }
        var config = new JsonObject { ["maxOutputTokens"] = p.MaxTokens };
        if (p.Temperature is { } temp) config["temperature"] = temp;
        Apply(p, config);
        var body = new JsonObject { ["contents"] = Merge(r.Messages.Select(Convert), "parts"), ["generationConfig"] = config };
        if (r.System.Length > 0) body["systemInstruction"] = new JsonObject { ["parts"] = new JsonArray(Text(r.System)) };
        if (r.Tools is { Count: > 0 })
            body["tools"] = new JsonArray(new JsonObject
            {
                ["functionDeclarations"] = new JsonArray([.. r.Tools.Select(t => new JsonObject { ["name"] = t.Name, ["description"] = t.Description, ["parameters"] = Schema(Node(t.Parameters)) })]),
            });
        var model = p.Model.StartsWith("models/", StringComparison.Ordinal) ? p.Model[7..] : p.Model;
        return new(LlmJson.JoinBase(p.BaseUrl, "v1beta", $"/models/{Uri.EscapeDataString(model)}:streamGenerateContent?alt=sse"),
            key is null ? [] : new() { ["x-goog-api-key"] = key }, body);
    }

    public override IStreamReader Reader(LlmProfile p, Action<string> onText, Action? onThinking = null) => new R(p, onText, onThinking);

    private sealed class R(LlmProfile p, Action<string> onText, Action? onThinking) : IStreamReader
    {
        private readonly JsonArray _parts = [];
        private readonly List<ToolCall> _calls = [];
        private readonly StringBuilder _text = new();
        private string _finish = "";
        private int _inTokens, _outTokens, _cacheRead;
        private bool _thought;

        public void Event(JsonElement e)
        {
            if (e.Get("usageMetadata") is { ValueKind: JsonValueKind.Object } u)
            {
                if (u.Get("promptTokenCount").Num() is { } pt) _inTokens = (int)pt;
                var cand = (int)(u.Get("candidatesTokenCount").Num() ?? 0);
                var think = (int)(u.Get("thoughtsTokenCount").Num() ?? 0);
                if (cand + think > 0) _outTokens = cand + think;
                if (u.Get("cachedContentTokenCount").Num() is { } cr) _cacheRead = (int)cr;
            }
            if ((e.Get("promptFeedback")?.Get("blockReason")).Truthy()) _finish = "SAFETY";
            if (e.Get("candidates") is not { ValueKind: JsonValueKind.Array } all || all.GetArrayLength() == 0) return;
            var c = all[0];
            if (c.Get("finishReason").Str() is { Length: > 0 } f) _finish = f;
            if (c.Get("content")?.Get("parts") is not { ValueKind: JsonValueKind.Array } parts) return;
            foreach (var x in parts.EnumerateArray())
            {
                _parts.Add(Node(x));
                if (x.Get("thought").Truthy() && !_thought)
                {
                    _thought = true;
                    onThinking?.Invoke();
                }
                if (x.Get("functionCall") is { } call)
                {
                    var id = call.Get("id").Str();
                    var args = call.Get("args") is { ValueKind: JsonValueKind.Object } a ? (JsonObject)Node(a)! : [];
                    _calls.Add(new(id.Length > 0 ? id : $"call_{_calls.Count}", call.Get("name").Str(), args));
                }
                else if (x.Get("text") is { ValueKind: JsonValueKind.String } t && !x.Get("thought").Truthy() && t.GetString() is { Length: > 0 } s)
                {
                    _text.Append(s);
                    onText(s);
                }
            }
        }

        public ChatResult Finish()
        {
            var stop = _finish switch
            {
                "MAX_TOKENS" => StopReason.Length,
                "SAFETY" or "RECITATION" or "BLOCKLIST" or "PROHIBITED_CONTENT" or "SPII" => StopReason.Refusal,
                _ => _calls.Count > 0 ? StopReason.Tool : StopReason.End,
            };
            var usage = new TokenUsage(_inTokens, _outTokens, _cacheRead);
            return new(_text.ToString(), _calls, stop, _parts.Count > 0 ? new(p.Kind, p.Model, _parts) : null, usage.Empty ? null : usage);
        }
    }
}
