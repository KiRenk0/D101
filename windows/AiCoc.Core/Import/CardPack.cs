using System.Text;
using System.Text.Json;

namespace AiCoc.Core.Import;

/// <summary>单张角色卡导出（JSON 规则包 &amp; COC7 .st 文字）。</summary>
public static class CardPack
{
    public const string Format = "aicoc-card";
    public const int Version = 1;

    private static readonly JsonSerializerOptions Pretty = new(Json.Options) { WriteIndented = true };

    private sealed record Payload(string Format, int Version, Character Character);

    public static bool Is(JsonElement v) => v.ValueKind == JsonValueKind.Object && v.Get("format").Str() == Format;

    public static byte[] Write(Character c) => Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new Payload(Format, Version, c with { Settled = null }), Pretty));

    public static Character Read(JsonElement v)
    {
        if (!Is(v)) throw new CocException("这不是单张角色卡文件");
        if (v.Get("version") is not { ValueKind: JsonValueKind.Number } ver || ver.GetInt32() != Version)
            throw new CocException("不支持这个版本的角色卡文件");
        if (v.Get("character") is not { ValueKind: JsonValueKind.Object } el)
            throw new CocException("角色卡文件里缺少角色数据");
        try
        {
            var c = JsonSerializer.Deserialize<Character>(el.GetRawText(), Json.Options) ?? throw new CocException("角色卡数据已损坏");
            return (c with { Id = Guid.NewGuid().ToString(), Settled = null }).Validated();
        }
        catch (JsonException)
        {
            throw new CocException("角色卡数据已损坏");
        }
    }

    /// <summary>导出为 COC7 常见的 .st 录入文字，可直接粘贴给骰娘或再次导入。</summary>
    public static string ToSt(Character c)
    {
        if (c.System != RuleSystem.Coc7) throw new CocException("只有 COC7 角色卡支持导出 .st 文字");
        var sb = new StringBuilder(".st ");
        if (c.Name.Length is > 0 and <= 20 && !c.Name.Any(char.IsAsciiDigit) && !c.Name.Contains("--", StringComparison.Ordinal))
            sb.Append(c.Name).Append("--");
        foreach (var k in Attrs.All) sb.Append(Rules.Name(k)).Append(c.Attrs[k]);
        sb.Append("幸运").Append(c.Luck).Append("生命").Append(c.Hp).Append("魔法").Append(c.Mp).Append("理智").Append(c.San);
        foreach (var (name, val) in c.Skills.OrderByDescending(x => x.Value).ThenBy(x => x.Key, StringComparer.Ordinal))
            sb.Append(name).Append(val);
        return sb.ToString();
    }
}
