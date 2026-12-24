using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core.Import;

[JsonConverter(typeof(CamelEnum<LoreLogic>))]
public enum LoreLogic { Any, All, NotAny, NotAll }

public sealed record LoreEntry
{
    public required string Id { get; init; }
    public string Title { get; init; } = "";
    public List<string> Keys { get; init; } = [];
    /// <summary>次要关键词，与 Logic 配合；为空则不限制</summary>
    public List<string> Secondary { get; init; } = [];
    public LoreLogic Logic { get; init; }
    public string Content { get; init; } = "";
    /// <summary>常驻：无需关键词</summary>
    public bool Constant { get; init; }
    public bool Enabled { get; init; } = true;
    public double Order { get; init; } = 100;
    public bool CaseSensitive { get; init; }
}

/// <summary>宽松读取外来 JSON 的小工具，规则与 JavaScript 的 ?? 和真值判断一致。</summary>
internal static class Loose
{
    /// <summary>依次尝试多个字段，取第一个存在且不为 null 的。</summary>
    public static JsonElement? Get(this JsonElement e, params string[] keys)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        foreach (var k in keys)
            if (e.TryGetProperty(k, out var v) && v.ValueKind != JsonValueKind.Null) return v;
        return null;
    }

    public static bool Truthy(this JsonElement? e) => e is { } v && v.ValueKind switch
    {
        JsonValueKind.True or JsonValueKind.Object or JsonValueKind.Array => true,
        JsonValueKind.String => v.GetString()!.Length > 0,
        JsonValueKind.Number => v.GetDouble() != 0,
        _ => false,
    };

    public static string Str(this JsonElement? e) => e is not { } v ? "" : v.ValueKind == JsonValueKind.String ? v.GetString()! : v.GetRawText();

    public static double? Num(this JsonElement? e) => e is not { } v ? null
        : v.ValueKind == JsonValueKind.Number ? v.GetDouble()
        : v.ValueKind == JsonValueKind.String && double.TryParse(v.GetString(), System.Globalization.CultureInfo.InvariantCulture, out var n) ? n : 0;
}

public static class Lorebook
{
    // 与 SillyTavern 的 selectiveLogic 编号一致
    private static readonly LoreLogic[] LogicCodes = [LoreLogic.Any, LoreLogic.NotAll, LoreLogic.NotAny, LoreLogic.All];
    private static readonly Regex RegexKey = new(@"^/(.{1,200})/([a-z]*)\z", RegexOptions.Singleline);

    private static List<JsonElement> Entries(JsonElement v) => v.Get("entries") switch
    {
        { ValueKind: JsonValueKind.Array } a => [.. a.EnumerateArray()],
        // 数字键按数值排序，与 JavaScript 的对象遍历顺序相同
        { ValueKind: JsonValueKind.Object } o => [.. o.EnumerateObject().OrderBy(p => uint.TryParse(p.Name, out var n) ? n : long.MaxValue).Select(p => p.Value)],
        _ => [],
    };

    public static bool IsLorebook(JsonElement v)
    {
        var all = Entries(v);
        return all.Count > 0 && all.All(e => e.ValueKind == JsonValueKind.Object && e.TryGetProperty("content", out _));
    }

    private static List<string> Words(JsonElement? e)
    {
        IEnumerable<string> raw = e switch
        {
            { ValueKind: JsonValueKind.Array } a => a.EnumerateArray().Select(x => ((JsonElement?)x).Str()),
            { ValueKind: JsonValueKind.String } s => s.GetString()!.Split(',', '，'),
            _ => [],
        };
        return [.. raw.Select(x => x.Trim()).Where(x => x.Length > 0)];
    }

    public static List<LoreEntry> Parse(JsonElement v)
    {
        if (!IsLorebook(v)) throw new CocException("JSON 不是可识别的世界书");
        return [.. Entries(v).Select((e, i) =>
        {
            var keys = Words(e.Get("key", "keys"));
            var logic = (e.Get("selectiveLogic") ?? e.Get("extensions")?.Get("selectiveLogic")).Num() ?? 0;
            var title = e.Get("comment").Truthy() ? e.Get("comment").Str() : e.Get("name").Truthy() ? e.Get("name").Str() : keys.FirstOrDefault() ?? $"词条 {i + 1}";
            return new LoreEntry
            {
                Id = Guid.NewGuid().ToString(),
                Title = Drafts.Cut(title, 100),
                Keys = keys,
                Secondary = e.Get("selective") is { ValueKind: JsonValueKind.False } ? [] : Words(e.Get("keysecondary", "secondary_keys")),
                Logic = logic is 0 or 1 or 2 or 3 ? LogicCodes[(int)logic] : LoreLogic.Any,
                Content = e.Get("content").Str(),
                Constant = e.Get("constant").Truthy(),
                Enabled = e.TryGetProperty("enabled", out _) ? e.Get("enabled").Truthy() : !e.Get("disable").Truthy(),
                Order = e.Get("order", "insertion_order").Num() ?? 100,
                CaseSensitive = e.Get("caseSensitive", "case_sensitive").Truthy(),
            };
        })];
    }

    private static bool Hit(string key, string text, bool caseSensitive)
    {
        var m = RegexKey.Match(key);
        if (!m.Success) return text.Contains(key, caseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase);
        var flags = m.Groups[2].Value;
        var o = RegexOptions.CultureInvariant;
        if (flags.Contains('i')) o |= RegexOptions.IgnoreCase;
        if (flags.Contains('m')) o |= RegexOptions.Multiline;
        if (flags.Contains('s')) o |= RegexOptions.Singleline;
        try
        {
            // 外来的正则可能写得很慢，限时以免卡住界面
            return Regex.IsMatch(text, m.Groups[1].Value, o, TimeSpan.FromMilliseconds(100));
        }
        catch (Exception e) when (e is ArgumentException or RegexMatchTimeoutException)
        {
            return false;
        }
    }

    /// <summary>返回被最近对话触发的词条，按 Order 从高到低。</summary>
    public static List<LoreEntry> Trigger(IEnumerable<LoreEntry> entries, string text) =>
        [.. entries.Where(e =>
        {
            if (!e.Enabled || string.IsNullOrWhiteSpace(e.Content)) return false;
            if (e.Constant) return true;
            if (!e.Keys.Any(k => Hit(k, text, e.CaseSensitive))) return false;
            if (e.Secondary.Count == 0) return true;
            var n = e.Secondary.Count(k => Hit(k, text, e.CaseSensitive));
            return e.Logic switch { LoreLogic.Any => n > 0, LoreLogic.All => n == e.Secondary.Count, LoreLogic.NotAny => n == 0, _ => n < e.Secondary.Count };
        }).OrderByDescending(e => e.Order)];
}
