using System.Text.RegularExpressions;

namespace AiCoc.Core.Import;

/// <summary>导入结果的草稿。先给用户核对，确认后才变成角色卡。</summary>
public sealed class CardDraft
{
    public CardSource Source { get; set; }
    public string? Name { get; set; }
    public string? PlayerName { get; set; }
    public string? Occupation { get; set; }
    public int? Age { get; set; }
    public string? Gender { get; set; }
    public string? Residence { get; set; }
    public string? Birthplace { get; set; }
    public Dictionary<Attr, int> Attrs { get; set; } = [];
    public int? Luck { get; set; }
    public int? Hp { get; set; }
    public int? HpMax { get; set; }
    public int? Mp { get; set; }
    public int? MpMax { get; set; }
    public int? San { get; set; }
    public Dictionary<string, int> Skills { get; set; } = [];
    public List<Weapon> Weapons { get; set; } = [];
    public List<string> Items { get; set; } = [];
    public string? Cash { get; set; }
    public string Backstory { get; set; } = "";
    public string? Avatar { get; set; }
    /// <summary>需要用户重点核对的事项</summary>
    public List<string> Warnings { get; set; } = [];
}

/// <param name="Key">属性代码，或 hp、mp、san、luck、age</param>
/// <param name="Attr">为空表示是状态值</param>
/// <param name="Loose">灵感、知识等派生写法，不覆盖明确写出的属性</param>
internal sealed record Slot(string Key, Attr? Attr, bool Loose);

public static class Drafts
{
    private static readonly RuleTables T = GameData.Rules;
    private static readonly Regex LooseName = new("^(灵感|知识|idea|know)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static List<Attr> MissingAttrs(CardDraft d) => [.. Core.Attrs.All.Where(a => !d.Attrs.ContainsKey(a))];

    internal static string? TextField(string label) => T.TextFields.GetValueOrDefault(label.ToUpperInvariant()) ?? T.TextFields.GetValueOrDefault(label);

    /// <summary>已有内容时不覆盖，返回是否写入。</summary>
    internal static bool SetText(CardDraft d, string field, string value)
    {
        switch (field)
        {
            case "name" when d.Name is null: d.Name = value; return true;
            case "playerName" when d.PlayerName is null: d.PlayerName = value; return true;
            case "occupation" when d.Occupation is null: d.Occupation = value; return true;
            case "gender" when d.Gender is null: d.Gender = value; return true;
            case "residence" when d.Residence is null: d.Residence = value; return true;
            case "birthplace" when d.Birthplace is null: d.Birthplace = value; return true;
            default: return false;
        }
    }

    internal static Slot? SlotOf(string label)
    {
        var s = Skills.CleanLabel(label);
        if (T.Vitals.TryGetValue(s.ToUpperInvariant(), out var v)) return new(v, null, false);
        return Skills.AttrOf(s) switch
        {
            null => null,
            "LUCK" => new("luck", null, false),
            "SAN" => new("san", null, false),
            var a => new(a, Enum.Parse<Attr>(a), LooseName.IsMatch(s)),
        };
    }

    /// <summary>写入一个“名称 + 数值”。返回 false 表示不认识这个名称。</summary>
    public static bool Put(CardDraft d, string label, int value, bool acceptUnknown = false)
    {
        if (SlotOf(label) is { } slot)
        {
            if (slot.Attr is { } a)
            {
                if (!slot.Loose || !d.Attrs.ContainsKey(a)) d.Attrs[a] = value;
                return true;
            }
            switch (slot.Key)
            {
                case "hp": d.Hp = value; break;
                case "mp": d.Mp = value; break;
                case "san": d.San = value; break;
                case "luck": d.Luck = value; break;
                case "age": d.Age = value; break;
            }
            return true;
        }
        var name = Skills.Normalize(Skills.CleanLabel(label));
        if (!Skills.IsKnown(name) && !acceptUnknown) return false;
        d.Skills[name] = value;
        return true;
    }

    internal static string Cut(string? s, int max) => s is null ? "" : s.Length <= max ? s : s[..max];

    public static Character ToCharacter(CardDraft d)
    {
        static int Clamp(int n) => Math.Clamp(n, 0, 999);
        var attrs = Core.Attrs.From(a => Clamp(d.Attrs.GetValueOrDefault(a, 50)));
        var skills = d.Skills.Where(p => Clamp(p.Value) != Skills.Base(p.Key, attrs)).ToDictionary(p => p.Key, p => Clamp(p.Value));
        var name = d.Name?.Trim();
        var c = Character.Create(Cut(string.IsNullOrEmpty(name) ? "未命名调查员" : name, 60), attrs, d.Age is >= 1 ? Clamp(d.Age.Value) : 25, skills);
        int? hpMax = d.HpMax is { } h ? Clamp(h) : null, mpMax = d.MpMax is { } m ? Clamp(m) : null;
        return c with
        {
            Source = d.Source,
            PlayerName = Cut(d.PlayerName, 60),
            Occupation = Cut(d.Occupation, 60),
            Gender = Cut(d.Gender, 20),
            Residence = Cut(d.Residence, 100),
            Birthplace = Cut(d.Birthplace, 100),
            Weapons = [.. d.Weapons.Take(30)],
            Items = [.. d.Items.Take(100).Select(x => Cut(x, 200))],
            Cash = Cut(d.Cash, 200),
            Backstory = Cut(d.Backstory, 20000),
            Avatar = string.IsNullOrEmpty(d.Avatar) ? null : d.Avatar,
            Luck = Clamp(d.Luck ?? c.Luck),
            HpMax = hpMax,
            MpMax = mpMax,
            Hp = Clamp(d.Hp ?? hpMax ?? c.Hp),
            Mp = Clamp(d.Mp ?? mpMax ?? c.Mp),
            San = Clamp(d.San ?? c.San),
        };
    }

    /// <summary>汇总草稿中的疑点，供预览页显示。</summary>
    public static List<string> Review(CardDraft d)
    {
        var notes = new List<string>(d.Warnings);
        var missing = MissingAttrs(d);
        if (missing.Count > 0) notes.Add($"未识别到属性：{string.Join('、', missing.Select(Rules.Name))}（暂按 50 处理）");
        if (d.Luck is null) notes.Add("未识别到幸运（暂按 50 处理）");
        if (string.IsNullOrEmpty(d.Name)) notes.Add("未识别到姓名");
        foreach (var a in Core.Attrs.All)
        {
            if (!d.Attrs.TryGetValue(a, out var v)) continue;
            if (v is > 0 and <= 18) notes.Add($"{Rules.Name(a)}为 {v}，可能是第六版数值（第七版需 ×5）");
            else if (v > 99) notes.Add($"{Rules.Name(a)}为 {v}，超出常人范围");
        }
        if (d.Skills.Count == 0) notes.Add("未识别到技能");
        return notes;
    }
}
