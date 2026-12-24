using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

[JsonConverter(typeof(CamelEnum<CardSource>))]
public enum CardSource { Manual, Ai, Xlsx, Text, Tavern, Document, Sample }

[JsonConverter(typeof(CamelEnum<Sanity>))]
public enum Sanity { Ok, Temporary, Indefinite, Permanent }

public sealed record Weapon
{
    public string Name { get; init; } = "";
    public string Skill { get; init; } = Skills.Brawl;
    /// <summary>伤害表达式，可写 DB，例如 1D3+DB</summary>
    public string Damage { get; init; } = "";
    public string Range { get; init; } = "";
    public string Attacks { get; init; } = "1";
    public string Ammo { get; init; } = "";
    public string Malfunction { get; init; } = "";
}

public sealed record Character
{
    public required string Id { get; init; }
    public required string Name { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public RuleSystem System { get; init; }
    /// <summary>COC 以外的规则必有；此时 Attrs、Mp、San 不使用</summary>
    public RpgSheet? Rpg { get; init; }
    public string PlayerName { get; init; } = "";
    public string Occupation { get; init; } = "";
    public int Age { get; init; } = 25;
    public string Gender { get; init; } = "";
    public string Residence { get; init; } = "";
    public string Birthplace { get; init; } = "";
    public string Era { get; init; } = "1920s";
    public required Attrs Attrs { get; init; }
    public int Luck { get; init; } = 50;
    /// <summary>当前值；上限由属性推出，HpMax/MpMax 仅在卡上写明不同数值时覆盖</summary>
    public int Hp { get; init; }
    public int Mp { get; init; }
    public int San { get; init; }
    public int? HpMax { get; init; }
    public int? MpMax { get; init; }
    /// <summary>只存与初始值不同的技能</summary>
    public Dictionary<string, int> Skills { get; init; } = [];
    public List<Weapon> Weapons { get; init; } = [];
    public List<string> Items { get; init; } = [];
    public string Cash { get; init; } = "";
    public string Backstory { get; init; } = "";
    /// <summary>data: URL，限制体积以免拖慢联机</summary>
    public string? Avatar { get; init; }
    public CardSource Source { get; init; }

    [JsonIgnore] public int SanMax => Math.Max(0, 99 - Skills.GetValueOrDefault(Core.Skills.Mythos));

    [JsonIgnore]
    public Derived Derived
    {
        get
        {
            var d = Rules.Derive(Attrs, Age);
            return d with { HpMax = HpMax ?? d.HpMax, MpMax = MpMax ?? d.MpMax, SanMax = SanMax };
        }
    }

    /// <summary>按属性填好生命、魔法和理智的新卡。</summary>
    public static Character Create(string name, Attrs? attrs = null, int age = 25, Dictionary<string, int>? skills = null)
    {
        var a = attrs ?? new Attrs();
        var d = Rules.Derive(a, age);
        var c = new Character { Id = Guid.NewGuid().ToString(), Name = name, Attrs = a, Age = age, Skills = skills ?? [], Hp = d.HpMax, Mp = d.MpMax };
        return c with { San = Math.Min(d.SanStart, c.SanMax) };
    }

    /// <summary>检查长度与取值。来自文件或网络的卡必须先过这里。</summary>
    public Character Validated()
    {
        static void Need(bool ok, string what)
        {
            if (!ok) throw new CocException($"角色卡的{what}不合要求");
        }
        static bool Score(int v) => v is >= 0 and <= 999;
        Need(Id.Length is > 0 and <= 100, "编号");
        Need(Name.Length is > 0 and <= 60, "姓名");
        Need(PlayerName.Length <= 60 && Occupation.Length <= 60 && Gender.Length <= 20 && Residence.Length <= 100 && Birthplace.Length <= 100 && Era.Length <= 30, "基本信息");
        Need(Age is >= 1 and <= 999, "年龄");
        Need(Attrs.All.All(k => Score(Attrs[k])), "属性");
        Need(Score(Luck) && Score(Hp) && Score(Mp) && Score(San) && Score(HpMax ?? 0) && Score(MpMax ?? 0), "当前状态");
        Need(Skills.Count <= 300 && Skills.All(x => x.Key.Length is > 0 and <= 60 && Score(x.Value)), "技能");
        Need(Weapons.Count <= 30 && Weapons.All(w => w.Name.Length <= 60 && w.Skill.Length <= 40 && w.Damage.Length <= 60 && w.Range.Length <= 30 && w.Attacks.Length <= 20 && w.Ammo.Length <= 20 && w.Malfunction.Length <= 10), "武器");
        Need(Items.Count <= 100 && Items.All(x => x.Length <= 200) && Cash.Length <= 200, "物品");
        Need(Backstory.Length <= 20000, "背景");
        Need(System == RuleSystem.Coc7 ? Rpg is null : Rpg is { } r && HpMax is > 0 && r.Valid(), "规则数据");
        Need(Avatar is null || Avatar.Length <= 400_000, "头像");
        return this;
    }
}

/// <summary>局内状态。角色卡本身不在跑团中改动，结束时再由用户决定是否写回。</summary>
public sealed record Status
{
    public int Hp { get; init; }
    public int Mp { get; init; }
    public int San { get; init; }
    public int Luck { get; init; }
    public bool MajorWound { get; init; }
    public LifeState Life { get; init; }
    public Sanity Sanity { get; init; }
    public int DayStartSan { get; init; }
    public int SanLostToday { get; init; }
    public List<string> Conditions { get; init; } = [];
    /// <summary>局内技能变化，如克苏鲁神话增长</summary>
    public Dictionary<string, int> Skills { get; init; } = [];
    /// <summary>本局成功使用过的技能，供幕后成长</summary>
    public List<string> Ticked { get; init; } = [];
    public List<string> Items { get; init; } = [];
    public RpgState? Rpg { get; init; }

    public static Status Initial(Character c) => new()
    {
        Hp = c.Hp, Mp = c.Mp, San = c.San, Luck = c.Luck, DayStartSan = c.San, Items = [.. c.Items],
        MajorWound = c.System == RuleSystem.Cpred && c.Hp > 0 && c.Hp * 2 < c.Derived.HpMax,
        Life = c.System != RuleSystem.Coc7 && c.Hp == 0 ? LifeState.Unconscious : LifeState.Ok,
        Rpg = c.Rpg is null ? null : new() { Resources = c.Rpg.Resources.ToDictionary(x => x.Name, x => x.Cur) },
    };
}

[JsonConverter(typeof(CamelEnum<ValueKind>))]
public enum ValueKind { Attr, Luck, San, Skill }

public sealed record Resolved(string Name, int Value, ValueKind Kind);
public sealed record GrowthLine(string Skill, int Roll, int Before, int After);
public sealed record Settlement(Character Character, IReadOnlyList<GrowthLine> Lines, int SanGain);

public static partial class Sheet
{
    [GeneratedRegex(@"([+\-])?\s*(?:DB|伤害加值)", RegexOptions.IgnoreCase)] private static partial Regex DbPattern();

    /// <summary>把“侦查”“力量”“幸运”等名称解析为当前数值。</summary>
    public static Resolved Resolve(Character c, string raw, Status? status = null)
    {
        switch (Skills.AttrOf(raw))
        {
            case "LUCK": return new("幸运", status?.Luck ?? c.Luck, ValueKind.Luck);
            case "SAN": return new("理智", status?.San ?? c.San, ValueKind.San);
            case { } a: return new(raw.Trim(), c.Attrs[Enum.Parse<Attr>(a)], ValueKind.Attr);
        }
        var name = Skills.Normalize(raw);
        var value = status is not null && status.Skills.TryGetValue(name, out var s) ? s : c.Skills.TryGetValue(name, out var v) ? v : Skills.Base(name, c.Attrs);
        return new(name, value, ValueKind.Skill);
    }

    /// <summary>把武器伤害中的 DB 换成实际加值。</summary>
    public static string WeaponDamage(Character c, string damage)
    {
        var db = c.Derived.Db;
        var s = DbPattern().Replace(damage, m => db == "0" ? "" : $"{m.Groups[1].Value}({db})").Trim();
        return s.Length > 0 ? s : "0";
    }

    /// <summary>幕后成长：把局内状态写回角色卡，并对成功用过的技能做成长检定。</summary>
    public static Settlement Settle(Character c, Status s, Rng? rng = null)
    {
        if (c.Rpg is { } rpg)
        {
            var luck = c.System == RuleSystem.Cpred ? rpg.Stats.GetValueOrDefault("幸运") : s.Luck;
            return new(c with
            {
                Hp = s.Life == LifeState.Dead ? 0 : Math.Min(c.Derived.HpMax, Math.Max(1, s.Hp)), Luck = luck, Items = [.. s.Items],
                Rpg = rpg with { Resources = [.. rpg.Resources.Select(x => x with { Cur = Math.Clamp(s.Rpg?.Resources.GetValueOrDefault(x.Name, x.Cur) ?? x.Cur, 0, x.Max) })] },
            }, [], 0);
        }
        var skills = new Dictionary<string, int>(c.Skills);
        foreach (var (k, v) in s.Skills) skills[k] = v;
        var lines = new List<GrowthLine>();
        var sanGain = 0;
        foreach (var skill in s.Ticked)
        {
            var before = Resolve(c with { Skills = skills }, skill).Value;
            var r = Rules.ImproveSkill(before, rng);
            lines.Add(new(skill, r.Roll, before, r.Value));
            sanGain += r.SanGain;
            if (r.Gain > 0) skills[skill] = r.Value;
        }
        var next = c with { Skills = skills, Items = [.. s.Items], Luck = s.Luck };
        var d = next.Derived;
        next = next with
        {
            Hp = s.Life == LifeState.Dead ? 0 : Math.Min(d.HpMax, Math.Max(1, s.Hp)),
            Mp = d.MpMax,
            San = Math.Min(next.SanMax, s.San + (s.San > 0 ? sanGain : 0)),
        };
        return new(next, lines, sanGain);
    }
}
