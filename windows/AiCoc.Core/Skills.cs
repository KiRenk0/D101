using System.Text.Json;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

public static partial class Skills
{
    public const string Credit = "信用评级";
    public const string Mythos = "克苏鲁神话";
    public const string Brawl = "格斗:斗殴";

    private static readonly RuleTables T = GameData.Rules;
    public static readonly string[] All = [.. T.Skills.Keys];

    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();
    [GeneratedRegex("[★☆●○*Ω]")] private static partial Regex Marks();
    [GeneratedRegex(@"[（(【\[]([^）)】\]]*)[）)】\]]?$")] private static partial Regex Bracket();
    [GeneratedRegex("^([一-鿿]+)[(/]?([A-Za-z]{2,4})\\)?$")] private static partial Regex ZhEn();
    [GeneratedRegex("^([A-Za-z]{2,4})[(/]?([一-鿿]+)\\)?$")] private static partial Regex EnZh();
    [GeneratedRegex("[:=]+$")] private static partial Regex LabelTail();

    /// <summary>统一技能名写法：全半角、括号专精、常见别名。</summary>
    public static string Normalize(string raw)
    {
        var s = Marks().Replace(Spaces().Replace(Dice.HalfWidth(raw.Trim()), ""), "");
        s = Bracket().Replace(s, m => m.Groups[1].Length > 0 ? $":{m.Groups[1].Value}" : "", 1).TrimEnd(':');
        if (s.Equals("cm", StringComparison.OrdinalIgnoreCase)) s = "CM";
        if (T.Aliases.TryGetValue(s, out var alias)) return alias;
        var i = s.IndexOf(':');
        if (i < 0) return s;
        var full = $"{T.GroupAliases.GetValueOrDefault(s[..i], s[..i])}:{s[(i + 1)..]}";
        return T.Aliases.GetValueOrDefault(full, full);
    }

    private static string Group(string name) => name.Split(':')[0];

    public static int Base(string name, Attrs attrs)
    {
        if (T.Skills.TryGetValue(name, out var b))
            return b.ValueKind == JsonValueKind.Number ? b.GetInt32() : b.GetString() == "EDU" ? attrs.EDU : attrs.DEX / 2;
        return T.SpecialBase.TryGetValue(name, out var v) ? v : T.SkillGroups.GetValueOrDefault(Group(name));
    }

    public static bool IsKnown(string name) =>
        T.Skills.ContainsKey(name) || T.SpecialBase.ContainsKey(name) || (name.Contains(':') && T.SkillGroups.ContainsKey(Group(name)));

    /// <summary>返回属性代码、LUCK、SAN，或 null。</summary>
    public static string? AttrOf(string name) => T.AttrAliases.GetValueOrDefault(name.Trim().ToUpperInvariant());

    /// <summary>去掉空白、冒号和中英并列写法，返回标签本身，如“力量 STR：”→“力量”。</summary>
    public static string CleanLabel(string raw)
    {
        var s = LabelTail().Replace(Spaces().Replace(Dice.HalfWidth(raw), ""), "");
        var m = ZhEn().Match(s);
        var (zh, en) = (m.Groups[1].Value, m.Groups[2].Value);
        if (!m.Success)
        {
            m = EnZh().Match(s);
            if (!m.Success) return s;
            (en, zh) = (m.Groups[1].Value, m.Groups[2].Value);
        }
        if (AttrOf(zh) is { } a && a == AttrOf(en)) return zh;
        return T.Vitals.TryGetValue(zh, out var v) && v == T.Vitals.GetValueOrDefault(en.ToUpperInvariant()) ? zh : s;
    }
}
