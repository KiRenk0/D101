using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core.Llm;

[JsonConverter(typeof(CamelEnum<ProviderKind>))]
public enum ProviderKind { Openai, Anthropic, Gemini }

/// <summary>Native：接口原生工具调用；Json：在正文里用代码块表达，供不支持工具的模型使用</summary>
[JsonConverter(typeof(CamelEnum<ToolMode>))]
public enum ToolMode { Native, Json }

public sealed record LlmProfile
{
    public required string Id { get; init; }
    public string Name { get; init; } = "";
    public ProviderKind Kind { get; init; }
    public string BaseUrl { get; init; } = "";
    public string Model { get; init; } = "";
    /// <summary>留空则不发送；部分新模型不接受此参数</summary>
    public double? Temperature { get; init; }
    public int MaxTokens { get; init; } = 8000;
    public int ContextTokens { get; init; } = 64000;
    public ToolMode ToolMode { get; init; }
    public ThinkingMode Thinking { get; init; }
    public Effort Effort { get; init; }
    /// <summary>计费单价（每百万 token），留空表示不估算费用</summary>
    public double? PriceInput { get; init; }
    public double? PriceCache { get; init; }
    public double? PriceOutput { get; init; }
    public string PriceUnit { get; init; } = "¥";
    /// <summary>密钥本身只存在系统安全存储里</summary>
    public bool HasKey { get; init; }

    [JsonIgnore] public string SecretId => $"llm-{Id}";

    /// <summary>按用户填写的单价估算一次或累计的费用；未填任何单价时返回 null。</summary>
    public double? EstimateCost(TokenUsage u)
    {
        if (PriceInput is null && PriceOutput is null && PriceCache is null) return null;
        var normalInput = Math.Max(0, u.Input - u.CacheRead);
        var cost = normalInput * (PriceInput ?? 0) + u.CacheRead * (PriceCache ?? PriceInput ?? 0) + u.Output * (PriceOutput ?? 0);
        return cost / 1_000_000.0;
    }
}

public sealed record TokenUsage(int Input = 0, int Output = 0, int CacheRead = 0, int CacheWrite = 0)
{
    public static readonly TokenUsage Zero = new();
    [JsonIgnore] public bool Empty => Input == 0 && Output == 0 && CacheRead == 0 && CacheWrite == 0;
    public TokenUsage Add(TokenUsage? other) => other is null ? this : new(Input + other.Input, Output + other.Output, CacheRead + other.CacheRead, CacheWrite + other.CacheWrite);
}

public sealed record Preset(string Label, ProviderKind Kind, string BaseUrl, bool Local = false)
{
    public static readonly Preset[] All = Json.Read<Preset[]>(GameData.Text("presets.json"));
}

public interface ISecretStore
{
    void Set(string id, string value);
    void Delete(string id);
    /// <summary>没有保存过时返回 null</summary>
    string? Get(string id);
}

public sealed record ToolDef(string Name, string Description, JsonElement Parameters);

/// <param name="Error">参数不是合法 JSON 对象时的说明，回传给模型让它重试</param>
public sealed record ToolCall(string Id, string Name, JsonObject Args, string? Error = null);

public abstract record ChatMessage;
/// <param name="Images">data: URL 形式的图片，排在文字前面</param>
public sealed record UserMessage(string Content, IReadOnlyList<string>? Images = null) : ChatMessage
{
    /// <summary>拆成类型和 base64；写法不对的忽略。</summary>
    internal IEnumerable<(string Mime, string Data)> Pictures => (Images ?? []).Select(u => (Url: u, At: u.IndexOf(";base64,", StringComparison.Ordinal)))
        .Where(x => x.At > 5 && x.Url.StartsWith("data:image/", StringComparison.Ordinal)).Select(x => (x.Url[5..x.At], x.Url[(x.At + 8)..]));
}
public sealed record AssistantMessage(string Content, IReadOnlyList<ToolCall>? ToolCalls = null, NativeContent? Native = null) : ChatMessage;
public sealed record ToolMessage(string CallId, string Name, string Content, bool IsError = false) : ChatMessage;

/// <summary>接口要求原样带回的内容（思考块、签名等），仅对同一接口同一模型有效。</summary>
public sealed record NativeContent(ProviderKind Kind, string Model, JsonNode Data);

public sealed record ChatRequest(string System, IReadOnlyList<ChatMessage> Messages, IReadOnlyList<ToolDef>? Tools = null);

public enum StopReason { End, Tool, Length, Refusal }
public sealed record ChatResult(string Text, IReadOnlyList<ToolCall> ToolCalls, StopReason Stop, NativeContent? Native = null, TokenUsage? Usage = null);

public enum LlmErrorKind { Auth, Rate, Network, Server, Request, NotFound, Aborted, Protocol }

public sealed class LlmException(LlmErrorKind kind, string message) : CocException(message)
{
    public LlmErrorKind Kind { get; } = kind;
    public static LlmException Aborted() => new(LlmErrorKind.Aborted, "已停止生成");
}

internal static class LlmJson
{
    private static readonly Regex HostOnly = new("^https?://[^/]+$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static (JsonObject Args, string? Error) ParseArgs(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return ([], null);
        try
        {
            if (JsonNode.Parse(raw) is JsonObject o)
            {
                // JsonObject 延迟展开，重复的键要到访问时才报错，这里提前触发
                _ = o.Count;
                return (o, null);
            }
        }
        catch (Exception e) when (e is JsonException or ArgumentException)
        {
        }
        return ([], "工具参数不是合法的 JSON 对象");
    }

    /// <summary>去掉末尾斜杠；只填了域名时补上版本路径。</summary>
    public static string JoinBase(string baseUrl, string version, string path)
    {
        var b = baseUrl.Trim().TrimEnd('/');
        return (HostOnly.IsMatch(b) ? $"{b}/{version}" : b) + path;
    }
}
