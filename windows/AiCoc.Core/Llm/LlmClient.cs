using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using AiCoc.Core.Import;

namespace AiCoc.Core.Llm;

public sealed record ProfileTest(bool Tools, string Text);

public sealed class LlmClient(HttpMessageHandler handler, ISecretStore secrets)
{
    /// <summary>首个字出现之前的自动重试次数</summary>
    public int Retries { get; init; } = 2;
    public TimeSpan RetryDelay { get; init; } = TimeSpan.FromSeconds(1.5);
    /// <summary>思考型模型可能很久才出第一个字</summary>
    public TimeSpan IdleTimeout { get; init; } = TimeSpan.FromMinutes(5);

    private readonly HttpClient _http = new(handler, false) { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>不跟随跳转，避免把密钥带到别的网站。</summary>
    public static HttpMessageHandler DefaultHandler() => new SocketsHttpHandler
    {
        AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(30), PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    };

    private string? Key(LlmProfile p) =>
        !p.HasKey ? null : secrets.Get(p.SecretId) ?? throw new LlmException(LlmErrorKind.Auth, "未找到已保存的 API 密钥，请在设置中重新填写");

    // ---------- 错误 ----------

    private static readonly Regex KeyLike = new(@"\b(sk|key|AIza)[-\w]{12,}");
    private static readonly Regex Html = new("<html|<!doctype", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex ServerType = new(@"overload|unavailable|server|internal|api_error|^5[0-9][0-9]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex RateType = new("rate|exhausted|429", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static string Mask(string s) => KeyLike.Replace(s, "$1***");

    private static string ErrorText(string raw)
    {
        try
        {
            using var doc = JsonDocument.Parse(raw);
            var d = doc.RootElement;
            if (d.ValueKind == JsonValueKind.Array && d.GetArrayLength() > 0) d = d[0];
            var e = d.Get("error") ?? d;
            var m = e.ValueKind == JsonValueKind.String ? e.GetString()! : e.Get("message").Str();
            if (m.Length > 0) return Drafts.Cut(Mask(m), 400);
        }
        catch (JsonException)
        {
        }
        return Html.IsMatch(raw) ? "返回了网页而不是接口数据，请检查接口地址" : Drafts.Cut(Mask(raw), 200);
    }

    private static LlmException HttpError(int status, string raw, bool tuned = false)
    {
        var detail = ErrorText(raw);
        var tail = detail.Length > 0 ? $"：{detail}" : "";
        return status switch
        {
            < 400 => new(LlmErrorKind.NotFound, $"接口地址发生了跳转（{status}），请填写最终地址"),
            401 or 403 => new(LlmErrorKind.Auth, $"密钥无效或没有权限（{status}）{tail}"),
            402 => new(LlmErrorKind.Auth, $"账户余额不足（402）{tail}"),
            404 => new(LlmErrorKind.NotFound, $"接口地址或模型名不存在（404）{tail}"),
            429 => new(LlmErrorKind.Rate, $"请求过于频繁或额度已用完（429）{tail}"),
            >= 500 => new(LlmErrorKind.Server, $"模型服务暂时不可用（{status}）{tail}"),
            _ => new(LlmErrorKind.Request, $"接口拒绝了请求（{status}）{tail}{(tuned ? "\n这个接口设置了思考开关或强度，模型可能不支持，可以改回“跟随模型”和“默认”再试。" : "")}"),
        };
    }

    // ---------- 传输 ----------

    /// <summary>逐块读取响应。返回状态码；取消、超时和网络错误统一转成 LlmException。</summary>
    private async Task<int> Send(string url, Dictionary<string, string> headers, string? body, Action<int, ReadOnlyMemory<char>> onChunk, CancellationToken ct)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https"))
            throw new LlmException(LlmErrorKind.Request, "接口地址必须以 http:// 或 https:// 开头");
        using var idle = CancellationTokenSource.CreateLinkedTokenSource(ct);
        idle.CancelAfter(IdleTimeout);
        try
        {
            using var req = new HttpRequestMessage(body is null ? HttpMethod.Get : HttpMethod.Post, uri);
            foreach (var (k, v) in headers)
                if (!req.Headers.TryAddWithoutValidation(k, v)) throw new LlmException(LlmErrorKind.Auth, "API 密钥含有无法发送的字符，请重新粘贴");
            if (body is not null) req.Content = new StringContent(body, Encoding.UTF8, "application/json");
            using var res = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, idle.Token).ConfigureAwait(false);
            var status = (int)res.StatusCode;
            await using var stream = await res.Content.ReadAsStreamAsync(idle.Token).ConfigureAwait(false);
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var buf = new char[4096];
            int n;
            while ((n = await reader.ReadAsync(buf, idle.Token).ConfigureAwait(false)) > 0)
            {
                idle.CancelAfter(IdleTimeout);
                onChunk(status, buf.AsMemory(0, n));
            }
            return status;
        }
        catch (OperationCanceledException)
        {
            throw ct.IsCancellationRequested ? LlmException.Aborted() : new LlmException(LlmErrorKind.Network, "模型长时间没有响应");
        }
        catch (Exception e) when (e is HttpRequestException or IOException)
        {
            if (ct.IsCancellationRequested) throw LlmException.Aborted();
            throw new LlmException(LlmErrorKind.Network, $"无法连接模型接口：{(e.InnerException ?? e).Message}");
        }
    }

    // ---------- 对话 ----------

    public async Task<ChatResult> Chat(LlmProfile profile, ChatRequest request, Action<string>? onText = null, CancellationToken ct = default, Action? onThinking = null)
    {
        for (var attempt = 0; ; attempt++)
        {
            if (ct.IsCancellationRequested) throw LlmException.Aborted();
            var emitted = false;
            try
            {
                return await Once(profile, request, t =>
                {
                    emitted = true;
                    onText?.Invoke(t);
                }, ct, onThinking).ConfigureAwait(false);
            }
            catch (LlmException e) when (!emitted && attempt < Retries && e.Kind is LlmErrorKind.Rate or LlmErrorKind.Server or LlmErrorKind.Network)
            {
                // 已经显示过文字就不能重来，否则会重复
            }
            try
            {
                await Task.Delay(RetryDelay * Math.Pow(2, attempt), ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw LlmException.Aborted();
            }
        }
    }

    private async Task<ChatResult> Once(LlmProfile profile, ChatRequest request, Action<string> onText, CancellationToken ct, Action? onThinking = null)
    {
        var jsonMode = profile.ToolMode == ToolMode.Json && request.Tools is { Count: > 0 };
        var filter = jsonMode ? new ToolBlockFilter(onText) : null;
        var adapter = Adapter.For(profile.Kind);
        var reader = adapter.Reader(profile, t =>
        {
            if (filter is null) onText(t);
            else filter.Push(t);
        }, onThinking);
        var raw = new StringBuilder();
        var events = 0;
        LlmException? failure = null;
        var sse = new SseParser(data =>
        {
            if (data == "[DONE]" || failure is not null) return;
            try
            {
                using var doc = JsonDocument.Parse(data);
                var d = doc.RootElement;
                events++;
                if (d.Get("error").Truthy() || d.Get("type").Str() == "error")
                {
                    var type = (d.Get("error")?.Get("type", "status", "code")).Str();
                    var kind = ServerType.IsMatch(type) ? LlmErrorKind.Server : RateType.IsMatch(type) ? LlmErrorKind.Rate : LlmErrorKind.Request;
                    failure = new(kind, $"模型接口中途报错：{ErrorText(data)}");
                    return;
                }
                reader.Event(d);
            }
            catch (JsonException)
            {
                failure = new(LlmErrorKind.Protocol, "模型接口返回了无法解析的数据");
            }
        });
        var wire = adapter.Build(profile, Key(profile), jsonMode ? JsonTools.Convert(request) : request);
        var status = await Send(wire.Url, wire.Headers, wire.Body.ToJsonString(Json.Options), (s, t) =>
        {
            if (raw.Length < 20000) raw.Append(t.Span);
            if (s < 300) sse.Push(t.Span);
        }, ct).ConfigureAwait(false);
        if (status >= 300) throw HttpError(status, raw.ToString(), profile.Thinking != ThinkingMode.Auto || profile.Effort != Effort.Auto);
        sse.End();
        if (failure is not null) throw failure;
        if (events == 0) throw new LlmException(LlmErrorKind.Protocol, $"接口没有返回流式数据{(raw.Length > 0 ? $"：{ErrorText(raw.ToString())}" : "")}");
        filter?.End();
        var result = reader.Finish();
        if (!jsonMode) return result;
        var (text, calls) = JsonTools.Extract(result.Text);
        return result with { Text = text, ToolCalls = calls, Stop = calls.Count > 0 && result.Stop == StopReason.End ? StopReason.Tool : result.Stop };
    }

    // ---------- 设置页 ----------

    public async Task<List<string>> ListModels(LlmProfile p, CancellationToken ct = default)
    {
        var key = Key(p);
        var headers = new Dictionary<string, string>();
        if (p.Kind == ProviderKind.Anthropic) headers["anthropic-version"] = "2023-06-01";
        if (key is not null) headers[p.Kind switch { ProviderKind.Anthropic => "x-api-key", ProviderKind.Gemini => "x-goog-api-key", _ => "Authorization" }] = p.Kind == ProviderKind.Openai ? $"Bearer {key}" : key;
        var root = p.BaseUrl.Trim().TrimEnd('/');
        const string tail = "/chat/completions";
        if (root.EndsWith(tail, StringComparison.Ordinal)) root = root[..^tail.Length];
        var query = p.Kind switch { ProviderKind.Gemini => "?pageSize=200", ProviderKind.Anthropic => "?limit=100", _ => "" };
        var raw = new StringBuilder();
        var status = await Send(LlmJson.JoinBase(root, p.Kind == ProviderKind.Gemini ? "v1beta" : "v1", $"/models{query}"), headers, null, (_, t) => raw.Append(t.Span), ct).ConfigureAwait(false);
        if (status >= 300) throw HttpError(status, raw.ToString());
        try
        {
            using var doc = JsonDocument.Parse(raw.ToString());
            var gemini = p.Kind == ProviderKind.Gemini;
            if (doc.RootElement.Get(gemini ? "models" : "data") is { ValueKind: JsonValueKind.Array } list)
                return [.. list.EnumerateArray()
                    .Where(m => !gemini || m.Get("supportedGenerationMethods") is not { ValueKind: JsonValueKind.Array } ways || ways.EnumerateArray().Any(w => w.GetString() == "generateContent"))
                    .Select(m => gemini ? m.Get("name").Str().Replace("models/", "") : m.Get("id").Str())
                    .Where(x => x.Length > 0).Order(StringComparer.Ordinal)];
        }
        catch (JsonException)
        {
        }
        throw new LlmException(LlmErrorKind.Protocol, "这个接口没有提供模型列表，请手动填写模型名");
    }

    /// <summary>实际请求一次，并看模型会不会用工具。</summary>
    public async Task<ProfileTest> Test(LlmProfile p, CancellationToken ct = default)
    {
        using var schema = JsonDocument.Parse("""{"type":"object","properties":{"expr":{"type":"string","description":"如 1D6"}},"required":["expr"]}""");
        var r = await Once(p, new("你在接受连接测试。", [new UserMessage("请调用 roll_dice 工具掷一次 1D6。")], [new("roll_dice", "掷骰子", schema.RootElement)]), _ => { }, ct).ConfigureAwait(false);
        return new(r.ToolCalls.Any(c => c.Name == "roll_dice" && c.Error is null), r.Text);
    }
}
