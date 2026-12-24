using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using AiCoc.Core.Import;

namespace AiCoc.Core.Engine;

/// <summary>规则书里与掷骰、车卡有关的要点。由 AI 整理、手工填写，或随规则包导入。</summary>
public sealed partial record RuleSheet
{
    /// <summary>检定骰，如 2D6；空串表示没有写明</summary>
    public string Dice { get; init; } = "";
    /// <summary>true 为骰子不大于数值即成功，false 为骰子加数值达到目标即成功</summary>
    public bool Low { get; init; }
    /// <summary>掷高时的固定目标值</summary>
    public int? Target { get; init; }
    /// <summary>新角色的生命上限；0 表示没有写明</summary>
    public int Hp { get; init; }
    /// <summary>属性与新角色的默认值</summary>
    public Dictionary<string, int> Stats { get; init; } = [];
    public Dictionary<string, int> Skills { get; init; } = [];
    public List<RpgResource> Resources { get; init; } = [];
    /// <summary>核心规则摘要</summary>
    public string Summary { get; init; } = "";

    public const int MaxSummary = 6000;

    /// <summary>整理写法并校验，不合格时说明原因。</summary>
    public RuleSheet Checked()
    {
        static Dictionary<string, int> Map(Dictionary<string, int> m, string what)
        {
            if (m.Count > 200) throw new CocException($"{what}不能超过 200 项");
            var r = new Dictionary<string, int>();
            foreach (var (k, v) in m)
            {
                var name = k.Trim();
                if (name.Length is 0 or > 60) throw new CocException($"{what}的名称须为 1–60 个字");
                if (v is < -999 or > 999) throw new CocException($"{name}的数值须在 -999–999 之间");
                r[name] = v;
            }
            return r;
        }
        var dice = Dice.Trim();
        if (dice.Length > 40) throw new CocException("检定骰写得太长");
        if (dice.Length > 0) Core.Dice.Range(dice);
        if (Target is < -999 or > 999) throw new CocException("目标值须在 -999–999 之间");
        if (Hp is < 0 or > 999) throw new CocException("生命须在 0–999 之间");
        if (Resources.Count > 50) throw new CocException("资源不能超过 50 项");
        foreach (var r in Resources)
        {
            if (r.Name.Trim().Length is 0 or > 40) throw new CocException("资源的名称须为 1–40 个字");
            if (r.Max is < 0 or > 9999) throw new CocException($"{r.Name.Trim()}的上限须在 0–9999 之间");
        }
        return new()
        {
            Dice = dice.ToUpperInvariant(), Low = Low, Target = Low ? null : Target, Hp = Hp, Stats = Map(Stats, "属性"), Skills = Map(Skills, "技能"),
            Resources = [.. Resources.Select(r => new RpgResource(r.Name.Trim(), r.Max, r.Max, r.Rest)).DistinctBy(r => r.Name)], Summary = Drafts.Cut(Summary.Trim(), MaxSummary),
        };
    }

    /// <summary>给模型看的写法。</summary>
    public string ToText() => string.Join('\n', new[]
    {
        Dice.Length == 0 ? "" : Low ? $"检定：掷 {Dice}，不大于角色数值即成功" : $"检定：掷 {Dice} 加角色数值，{(Target is { } t ? $"达到 {t} 即成功" : "达到目标值即成功")}",
        Hp > 0 ? $"新角色生命：{Hp}" : "",
        Stats.Count > 0 ? $"属性（默认值）：{MapText(Stats)}" : "",
        Skills.Count > 0 ? $"技能（默认值）：{MapText(Skills)}" : "",
        Resources.Count > 0 ? $"资源：{ResourceText(Resources)}" : "",
        Summary,
    }.Where(x => x.Length > 0));

    /// <summary>给通用规则的角色补上书里有而卡上没有的项目。</summary>
    public Character Fill(Character c)
    {
        if (c.Rpg is not { } r) return c;
        static Dictionary<string, int> Join(Dictionary<string, int> own, Dictionary<string, int> more)
        {
            var m = new Dictionary<string, int>(own);
            foreach (var (k, v) in more) m.TryAdd(k, v);
            return m;
        }
        return c with { Rpg = r with { Stats = Join(r.Stats, Stats), Skills = Join(r.Skills, Skills), Resources = [.. r.Resources, .. Resources.Where(x => r.Resources.All(o => o.Name != x.Name))] } };
    }

    /// <summary>按规则书新建一张空白卡。</summary>
    public Character NewCard(string name = "未命名角色")
    {
        var c = Fill(RpgChargen.Blank(RuleSystem.Custom, name));
        return Hp > 0 ? c with { Hp = Hp, HpMax = Hp } : c;
    }

    // ---------- 表格文字 ----------

    [GeneratedRegex(@"^(.+?)[\s:：]*([+-]?[0-9]{1,4})$")] private static partial Regex MapPart();
    [GeneratedRegex(@"^(.+?)[\s:：]*([0-9]{1,4})?\s*(短休|长休)?$")] private static partial Regex ResourcePart();
    private static IEnumerable<string> Parts(string s) => s.Split(['\n', '，', ',', '、', '；', ';']).Select(x => x.Trim()).Where(x => x.Length > 0);

    public static string MapText(Dictionary<string, int> m) => string.Join('，', m.Select(x => $"{x.Key} {x.Value}"));
    /// <summary>读“体魄 2，敏捷 3”。没有写数值的按 0。</summary>
    public static Dictionary<string, int> ParseMap(string s)
    {
        var r = new Dictionary<string, int>();
        foreach (var p in Parts(s))
            if (MapPart().Match(p) is { Success: true } m) r[m.Groups[1].Value] = int.Parse(m.Groups[2].Value, System.Globalization.CultureInfo.InvariantCulture);
            else r[p] = 0;
        return r;
    }

    public static string ResourceText(IEnumerable<RpgResource> m) => string.Join('，', m.Select(x => $"{x.Name} {x.Max}{x.Rest switch { RestKind.Short => " 短休", RestKind.Long => " 长休", _ => "" }}"));
    /// <summary>读“法力 5 长休，运气 3”。</summary>
    public static List<RpgResource> ParseResources(string s) => [.. Parts(s).Select(p =>
    {
        var m = ResourcePart().Match(p);
        var max = m.Groups[2].Success ? int.Parse(m.Groups[2].Value, System.Globalization.CultureInfo.InvariantCulture) : 0;
        return new RpgResource(m.Groups[1].Value, max, max, m.Groups[3].Value switch { "短休" => RestKind.Short, "长休" => RestKind.Long, _ => RestKind.None });
    })];
}

/// <summary>规则包：可以交换的规则书文件，一个带固定标记的 JSON。</summary>
public static class RulePack
{
    public const string Format = "aicoc-rules";

    /// <summary>随程序附带的原创小规则书，也是规则包格式的示范。</summary>
    public static Book Sample()
    {
        using var doc = JsonDocument.Parse(GameData.Text("sample-rules.json"));
        return Read(doc.RootElement, "") with { Id = "sample-rules" };
    }

    public static bool Is(JsonElement v) => v.ValueKind == JsonValueKind.Object && v.Get("format") is { ValueKind: JsonValueKind.String } f && f.GetString() == Format;

    public static Book Read(JsonElement v, string fallbackTitle)
    {
        string Text(string key) => v.Get(key) switch
        {
            null or { ValueKind: JsonValueKind.Null } => "",
            { ValueKind: JsonValueKind.String } x => x.GetString()!,
            _ => throw new CocException($"规则包的 {key} 应为文字"),
        };
        if (v.Get("version") is { } n && (n.ValueKind != JsonValueKind.Number || !n.TryGetInt32(out var version) || version != 1)) throw new CocException("规则包的版本不受支持，请更新软件");
        RuleSystem? system = Text("system") switch
        {
            "" => null, "coc7" => RuleSystem.Coc7, "dnd5e" => RuleSystem.Dnd5e, "cpred" => RuleSystem.Cpred, "custom" => RuleSystem.Custom,
            _ => throw new CocException("规则包的 system 只能是 coc7、dnd5e、cpred 或 custom"),
        };
        RuleSheet? sheet = null;
        if (v.Get("sheet") is { ValueKind: not JsonValueKind.Null } s)
        {
            try
            {
                sheet = s.Deserialize<RuleSheet>(Json.Options)!.Checked();
            }
            catch (Exception e) when (e is JsonException or InvalidOperationException or NullReferenceException)
            {
                throw new CocException("规则包的 sheet 格式不正确，请对照说明检查");
            }
        }
        var body = Documents.Tidy(Text("text"));
        if (body.Length == 0 && sheet is null) throw new CocException("规则包里没有 text，也没有 sheet");
        return new()
        {
            Id = Guid.NewGuid().ToString(), Role = BookRole.Rules, Title = Drafts.Cut(Text("title").Trim() is { Length: > 0 } t ? t : fallbackTitle, 100), System = system, Text = body, Sheet = sheet,
            CreatedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
        };
    }

    public static string Write(Book b)
    {
        var o = new JsonObject { ["format"] = Format, ["version"] = 1, ["title"] = b.Title };
        if (b.System is { } s) o["system"] = JsonSerializer.SerializeToNode(s, Json.Options);
        if (b.Sheet is { } sheet) o["sheet"] = JsonSerializer.SerializeToNode(sheet, Json.Options);
        // 词条形式的规则书也写成正文，免得导出后丢内容
        o["text"] = b.Kind == BookKind.Text ? b.Text : string.Join("\n\n", b.Entries.Where(e => e.Enabled).Select(e => $"# {e.Title}\n{e.Content}"));
        return o.ToJsonString(new JsonSerializerOptions(Json.Options) { WriteIndented = true });
    }
}
