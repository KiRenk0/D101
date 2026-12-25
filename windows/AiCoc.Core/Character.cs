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
    /// <summary>已经结算到这张卡上的局。没有结算过时为空，旧版会忽略它</summary>
    public List<SettledGame>? Settled { get; init; }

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
        Need(Settled is null || (Settled.Count <= SettledGame.Keep && Settled.All(x => x.Game.Length is > 0 and <= 100 && x.Lines is not { Count: > 500 })), "结算记录");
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

/// <summary>某一局结算时的状态。含理智、物品等私密内容，不能发给别的设备。</summary>
public sealed record SettledGame(string Game, Status Status)
{
    /// <summary>每张卡最多保留的局数</summary>
    public const int Keep = 20;
    /// <summary>这一局到目前为止的成长检定；没有时为空</summary>
    public List<GrowthLine>? Lines { get; init; }
}

[JsonConverter(typeof(CamelEnum<ValueKind>))]
public enum ValueKind { Attr, Luck, San, Skill }

public sealed record Resolved(string Name, int Value, ValueKind Kind);
public sealed record GrowthLine(string Skill, int Roll, int Before, int After);
public sealed record Settlement(Character Character, IReadOnlyList<GrowthLine> Lines, int SanGain);
/// <param name="Lines">这一局已经做过的成长检定</param>
/// <param name="Pending">还没有做成长检定的技能</param>
/// <param name="Changed">现在结算会不会改动角色卡</param>
public sealed record SettleState(bool Settled, List<GrowthLine> Lines, List<string> Pending, bool Changed);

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

    /// <summary>
    /// 幕后成长：把一局的变化合并进角色卡，并对成功用过的技能做成长检定。
    /// 以最新的卡为底，只加上本局的变化量，这样开局后在卡上的修改和别局的成长都会保留。
    /// </summary>
    /// <param name="start">开局时的卡</param>
    /// <param name="latest">角色卡里现在的样子；已删除时为空</param>
    /// <param name="game">这一局的编号。记在卡上，再次结算时只算新增的变化；空串表示不记</param>
    public static Settlement Settle(Character start, Status s, Rng? rng = null, Character? latest = null, string game = "")
    {
        var c = latest is not null && latest.System == start.System ? latest : start;
        var last = game.Length == 0 ? null : c.Settled?.Find(x => x.Game == game);
        var old = last?.Status;
        var from = old ?? Status.Initial(start);
        var hpMax = c.Derived.HpMax;
        // 活着的角色写回时至少有 1 点生命，比较时也按写回的数算
        var hp = s.Life == LifeState.Dead ? old?.Life == LifeState.Dead ? c.Hp : 0
            : Math.Min(hpMax, Math.Max(1, Merge(c.Hp, old is null || old.Life == LifeState.Dead ? from.Hp : Math.Max(1, from.Hp), s.Hp, hpMax)));
        List<SettledGame>? Record(List<GrowthLine> added) => game.Length == 0 ? c.Settled : [.. (c.Settled ?? []).Where(x => x.Game != game).TakeLast(SettledGame.Keep - 1),
            new(game, s with { Ticked = [.. from.Ticked.Union(s.Ticked)] }) { Lines = added.Count > 0 ? [.. last?.Lines ?? [], .. added] : last?.Lines }];
        var next = c with { Hp = hp, Luck = Merge(c.Luck, from.Luck, s.Luck, 99), Items = MergeItems(c.Items, from.Items, s.Items) };
        if (c.Rpg is { } rpg)
        {
            int Left(RpgResource x) => s.Rpg is { } now && now.Resources.TryGetValue(x.Name, out var v) ? Merge(x.Cur, from.Rpg?.Resources.GetValueOrDefault(x.Name, v) ?? v, v, x.Max) : x.Cur;
            return new(next with
            {
                Luck = c.System == RuleSystem.Cpred ? rpg.Stats.GetValueOrDefault("幸运") : next.Luck, Settled = Record([]),
                Rpg = rpg with { Resources = [.. rpg.Resources.Select(x => x with { Cur = Math.Clamp(Left(x), 0, x.Max) })] },
            }, [], 0);
        }
        var skills = new Dictionary<string, int>(c.Skills);
        foreach (var k in s.Skills.Keys.Union(from.Skills.Keys)) skills[k] = Merge(Resolve(c, k).Value, Resolve(start, k, from).Value, Resolve(start, k, s).Value, 99);
        var lines = new List<GrowthLine>();
        var sanGain = 0;
        foreach (var skill in s.Ticked.Except(from.Ticked))
        {
            var before = Resolve(c with { Skills = skills }, skill).Value;
            var r = Rules.ImproveSkill(before, rng);
            lines.Add(new(skill, r.Roll, before, r.Value));
            sanGain += r.SanGain;
            if (r.Gain > 0) skills[skill] = r.Value;
        }
        next = next with { Skills = skills, Settled = Record(lines) };
        var san = Merge(c.San, from.San, s.San, 99);
        return new(next with { Mp = next.Derived.MpMax, San = Math.Min(next.SanMax, san + (san > 0 ? sanGain : 0)) }, lines, sanGain);
    }

    /// <summary>这一局结算到哪一步了，供结团页显示。参数含义与 Settle 相同。</summary>
    public static SettleState Settled(Character start, Status s, Character? latest, string game)
    {
        var last = game.Length == 0 || latest?.System != start.System ? null : latest.Settled?.Find(x => x.Game == game);
        List<string> pending = [.. s.Ticked.Except(last?.Status.Ticked ?? [])];
        static string Card(Character c) => Json.Write(c with { Settled = null });
        return new(last is not null, last?.Lines ?? [], pending, last is null || pending.Count > 0 || Card(Settle(start, s, latest: latest, game: game).Character) != Card(latest!));
    }

    /// <summary>把 before 到 now 的变化加到 latest 上。只有一边改过时，结果就是改过的那个值。</summary>
    private static int Merge(int latest, int before, int now, int max) =>
        now == before ? latest : latest == before ? now : Math.Clamp(latest + now - before, 0, Math.Max(max, Math.Max(latest, now)));

    private static List<string> MergeItems(List<string> latest, List<string> before, List<string> now)
    {
        if (latest.SequenceEqual(before)) return [.. now];
        List<string> result = [.. latest], gained = [.. now];
        foreach (var x in before)
            if (!gained.Remove(x)) result.Remove(x);
        return [.. result, .. gained];
    }
}
