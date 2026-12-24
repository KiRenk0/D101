namespace AiCoc.Core;

/// <summary>车卡时的选择。程序据此算出完整的角色卡。</summary>
public sealed record RpgSpec
{
    public RuleSystem System { get; init; }
    public string Name { get; init; } = "";
    public string Class { get; init; } = "";
    public string Origin { get; init; } = "";
    public int Level { get; init; } = 1;
    /// <summary>D&amp;D 为种族加值之前的数值</summary>
    public Dictionary<string, int> Stats { get; init; } = [];
    /// <summary>D&amp;D：选中的技能（值为 1）；赛博朋克：技能等级</summary>
    public Dictionary<string, int> Skills { get; init; } = [];
    public List<string> Weapons { get; init; } = [];
    public string Armor { get; init; } = "";
    public bool Shield { get; init; }
}

public static class RpgChargen
{
    private static readonly int[] BuyCost = [0, 1, 2, 3, 4, 5, 7, 9];

    // ---------- D&D ----------

    /// <summary>D&amp;D 购点花费；超出 8–15 时返回 null</summary>
    public static int? PointCost(IEnumerable<int> scores)
    {
        var sum = 0;
        foreach (var s in scores)
        {
            if (s is < 8 or > 15) return null;
            sum += BuyCost[s - 8];
        }
        return sum;
    }

    /// <summary>4D6 去掉最低的一颗，共六项，从高到低</summary>
    public static int[] RollScores(Rng? rng = null)
    {
        rng ??= Dice.Crypto;
        int One()
        {
            int[] r = [rng(6), rng(6), rng(6), rng(6)];
            return r.Sum() - r.Min();
        }
        return [.. Enumerable.Range(0, 6).Select(_ => One()).OrderDescending()];
    }

    /// <summary>种族另给的技能不占职业名额，这里是玩家可选的总数</summary>
    public static int SkillPicks(RpgSpec x)
    {
        var def = RpgSystem.Of(x.System);
        return (def.Class(x.Class)?.Pick ?? 0) + (Origin(def, x.Origin)?.FreeSkills ?? 0);
    }

    private static RpgOrigin? Origin(RpgSystem def, string name) => Array.Find(def.Origins, o => o.Name == name);

    // ---------- 赛博朋克 ----------

    public static int SkillCost(RuleSystem s, IReadOnlyDictionary<string, int> skills)
    {
        var def = RpgSystem.Of(s);
        return skills.Sum(x => x.Value * (def.Skills.GetValueOrDefault(x.Key.Split(':')[0])?.Cost ?? 1));
    }

    // ---------- 共用 ----------

    /// <summary>按职业给出一套完整且合规的默认选择，手动车卡从它开始改。</summary>
    public static RpgSpec Suggest(RuleSystem s, string className, string origin = "", int level = 0, int[]? scores = null)
    {
        var def = RpgSystem.Of(s);
        var c = def.Class(className) ?? throw new CocException($"没有“{className}”这个{def.ClassName}");
        var values = scores ?? def.Scores;
        var x = new RpgSpec
        {
            System = s, Class = c.Name, Origin = Origin(def, origin)?.Name ?? def.Origins[0].Name, Level = level > 0 ? level : s == RuleSystem.Cpred ? 4 : 1,
            Stats = c.Order.Select((k, i) => (k, values[i])).ToDictionary(p => p.k, p => p.Item2), Weapons = [.. c.Weapons], Armor = c.Armor, Shield = c.Shield,
        };
        return Fit(x);
    }

    public static List<string> Check(RpgSpec x)
    {
        var def = RpgSystem.Of(x.System);
        var errors = new List<string>();
        if (def.Class(x.Class) is not { } c) return [$"没有“{x.Class}”这个{def.ClassName}，可选：{string.Join('、', def.Classes.Select(k => k.Name))}"];
        if (Origin(def, x.Origin) is not { } o) return [$"没有“{x.Origin}”这个{def.OriginName}，可选：{string.Join('、', def.Origins.Select(k => k.Name))}"];
        var dnd = x.System == RuleSystem.Dnd5e;
        if (x.Level < 1 || x.Level > (dnd ? 20 : 10)) errors.Add($"{def.LevelName}须在 1–{(dnd ? 20 : 10)} 之间");
        var (lo, hi) = dnd ? (3, 18) : (def.StatMin, def.StatMax);
        foreach (var k in def.Stats)
            if (x.Stats.GetValueOrDefault(k) is var v && (v < lo || v > hi)) errors.Add($"{k}须在 {lo}–{hi} 之间，当前 {v}");
        foreach (var w in x.Weapons)
            if (!def.Weapons.Any(k => k.Name == w)) errors.Add($"没有“{w}”这件武器，可选：{string.Join('、', def.Weapons.Select(k => k.Name))}");
        if (!def.Armors.Any(k => k.Name == x.Armor)) errors.Add($"没有“{x.Armor}”这种护甲，可选：{string.Join('、', def.Armors.Select(k => k.Name))}");
        if (dnd)
        {
            var own = x.Skills.Where(k => k.Value > 0).Select(k => k.Key).ToList();
            var bad = own.Where(k => !def.Skills.ContainsKey(k)).ToList();
            if (bad.Count > 0) errors.Add($"没有这些技能：{string.Join('、', bad)}");
            var outside = own.Count(k => def.Skills.ContainsKey(k) && !c.Skills.Contains(k));
            if (outside > o.FreeSkills) errors.Add($"{c.Name}的技能只能从这些里选：{string.Join('、', c.Skills)}{(o.FreeSkills > 0 ? $"（另有 {o.FreeSkills} 项不限）" : "")}");
            var picks = SkillPicks(x);
            if (own.Count != picks) errors.Add($"需要选 {picks} 项技能，当前 {own.Count} 项");
            foreach (var k in o.Skills.Where(own.Contains)) errors.Add($"{o.Name}自带{k}，不用再选");
            return errors;
        }
        var sum = def.Stats.Sum(k => x.Stats.GetValueOrDefault(k));
        if (sum != def.StatPoints) errors.Add($"属性合计须为 {def.StatPoints}，当前 {sum}");
        foreach (var (k, v) in x.Skills)
        {
            if (!def.Skills.ContainsKey(k.Split(':')[0])) errors.Add($"没有“{k}”这个技能");
            if (v < 0 || v > def.SkillMax) errors.Add($"{k}须在 0–{def.SkillMax} 之间");
        }
        var low = def.Required.Where(k => Best(x.Skills, k) < 2).ToList();
        if (low.Count > 0) errors.Add($"这些基础技能至少为 2：{string.Join('、', low)}");
        var cost = SkillCost(x.System, x.Skills);
        if (cost != def.SkillPoints) errors.Add($"技能点须正好用完 {def.SkillPoints} 点，当前 {cost} 点（标 ×2 的技能花费加倍）");
        return errors;
    }

    /// <summary>“语言:日语”也算作语言</summary>
    private static int Best(IReadOnlyDictionary<string, int> skills, string name) => skills.Where(p => p.Key.Split(':')[0] == name).Select(p => p.Value).DefaultIfEmpty(0).Max();

    /// <summary>把不合规的选择修成合规，尽量保留原意。职业必须有效。</summary>
    public static RpgSpec Fit(RpgSpec x)
    {
        var def = RpgSystem.Of(x.System);
        var c = def.Class(x.Class) ?? throw new CocException($"没有“{x.Class}”这个{def.ClassName}");
        var o = Origin(def, x.Origin) ?? def.Origins[0];
        var dnd = x.System == RuleSystem.Dnd5e;
        var (lo, hi) = dnd ? (3, 18) : (def.StatMin, def.StatMax);
        var fallback = c.Order.Select((k, i) => (k, def.Scores[i])).ToDictionary(p => p.k, p => p.Item2);
        var stats = def.Stats.ToDictionary(k => k, k => Math.Clamp(x.Stats.GetValueOrDefault(k, fallback[k]), lo, hi));
        var weapons = x.Weapons.Where(w => def.Weapons.Any(k => k.Name == w)).ToList();
        x = x with
        {
            Origin = o.Name, Level = Math.Clamp(x.Level, 1, dnd ? 20 : 10), Weapons = weapons.Count > 0 ? weapons : [.. c.Weapons],
            Armor = def.Armors.Any(k => k.Name == x.Armor) ? x.Armor : c.Armor,
        };
        if (dnd)
        {
            var picks = SkillPicks(x);
            var free = o.FreeSkills;
            var chosen = new List<string>();
            foreach (var k in x.Skills.Where(p => p.Value > 0).Select(p => p.Key).Concat(c.Skills).Concat(def.Skills.Keys))
            {
                if (chosen.Count >= picks || chosen.Contains(k) || !def.Skills.ContainsKey(k) || o.Skills.Contains(k)) continue;
                if (!c.Skills.Contains(k) && free-- <= 0) continue;
                chosen.Add(k);
            }
            return x with { Stats = stats, Skills = chosen.ToDictionary(k => k, _ => 1) };
        }
        // 属性：多则从高的减，少则按优先顺序加
        for (var d = stats.Values.Sum() - def.StatPoints; d > 0; d--) stats[c.Order.Reverse().MaxBy(k => stats[k])!]--;
        for (var d = def.StatPoints - stats.Values.Sum(); d > 0; d--) stats[c.Order.First(k => stats[k] < hi)]++;

        int Cost(string k) => def.Skills[k.Split(':')[0]].Cost;
        var skills = x.Skills.Where(p => def.Skills.ContainsKey(p.Key.Split(':')[0]) && p.Value > 0).ToDictionary(p => p.Key, p => Math.Min(p.Value, def.SkillMax));
        foreach (var k in def.Required)
            if (Best(skills, k) < 2) skills[skills.Keys.FirstOrDefault(s => s.Split(':')[0] == k) ?? k] = 2;
        var left = def.SkillPoints - SkillCost(x.System, skills);
        while (left < 0)
        {
            // 先从不是必备的低等级技能里扣
            var k = skills.Where(p => p.Value > (def.Required.Contains(p.Key.Split(':')[0]) ? 2 : 0)).OrderBy(p => p.Value).ThenBy(p => p.Key, StringComparer.Ordinal).First().Key;
            left += Cost(k);
            if (--skills[k] == 0) skills.Remove(k);
        }
        foreach (var k in skills.OrderByDescending(p => p.Value).ThenBy(p => p.Key, StringComparer.Ordinal).Where(p => p.Value > 2).Select(p => p.Key).Concat(c.Skills).Concat(def.Required).Concat(def.Skills.Keys).ToList())
            while (left >= Cost(k) && skills.GetValueOrDefault(k) < def.SkillMax)
            {
                skills[k] = skills.GetValueOrDefault(k) + 1;
                left -= Cost(k);
            }
        return x with { Stats = stats, Skills = skills };
    }

    internal static List<RpgResource> ClassResources(RpgSystem def, RpgClass c, int level, IReadOnlyDictionary<string, int> stats)
    {
        var result = new List<RpgResource> { new(RpgRules.HitDice, level, level, RestKind.Long) };
        foreach (var x in c.Resources)
        {
            var n = x.Steps is { } steps ? steps.LastOrDefault(s => s[0] <= level)?[1] ?? 0
                : x.Stat is { } stat ? Math.Max(1, RpgRules.Mod(stats.GetValueOrDefault(stat, 10))) : level >= x.From ? level * x.PerLevel : 0;
            if (n > 0) result.Add(new(x.Name, n, n, x.Rest));
        }
        if (c.Caster == "pact")
        {
            var n = level switch { 1 => 1, <= 10 => 2, <= 16 => 3, _ => 4 };
            result.Add(new($"{Math.Min(5, (level + 1) / 2)}环法术位", n, n, RestKind.Short));
        }
        else if (c.Caster is not null)
        {
            var at = c.Caster == "half" ? level < 2 ? 0 : (level + 1) / 2 : level;
            if (at > 0) result.AddRange(def.Slots[at - 1].Select((n, i) => new RpgResource($"{i + 1}环法术位", n, n, RestKind.Long)));
        }
        return result;
    }

    private static int HitPoints(RpgClass c, RpgOrigin? o, int level, int con) => Math.Max(level, c.Hd + con + (level - 1) * (c.Hd / 2 + 1 + con) + level * (o?.HpPerLevel ?? 0));

    /// <summary>据选择算出角色卡。调用前应先通过 Check。</summary>
    public static Character Build(RpgSpec x)
    {
        var def = RpgSystem.Of(x.System);
        var c = def.Class(x.Class)!;
        var o = Origin(def, x.Origin)!;
        var armor = Array.Find(def.Armors, a => a.Name == x.Armor)!;
        var stats = new Dictionary<string, int>(x.Stats);
        var weapons = x.Weapons.Select(w => Array.Find(def.Weapons, k => k.Name == w)!).Select(w => new Weapon { Name = w.Name, Skill = w.Skill, Damage = w.Damage, Range = w.Range }).ToList();
        var items = new List<string>();
        if (armor.Name != "无甲") items.Add(armor.Name);
        var card = new Character { Id = Guid.NewGuid().ToString(), Name = x.Name.Trim() is { Length: > 0 } n ? n : "未命名角色", System = x.System, Occupation = c.Name, Attrs = new(), Era = "", Weapons = weapons, Items = items, Mp = 0, San = 0, Luck = 0 };
        if (x.System == RuleSystem.Cpred)
        {
            var hp = 10 + 5 * ((stats["体格"] + stats["意志"] + 1) / 2);
            var humanity = stats["共情"] * 10;
            return card with
            {
                Hp = hp, HpMax = hp, Luck = stats["幸运"],
                Rpg = new()
                {
                    Origin = o.Name, Level = x.Level, Stats = stats, Skills = x.Skills.Where(p => p.Value > 0).ToDictionary(p => p.Key, p => p.Value), Armor = armor.Value, HeadArmor = armor.Value,
                    Resources = [new(RpgRules.Humanity, humanity, humanity)], Features = $"{c.Ability}：{c.Note}",
                },
            };
        }
        foreach (var (k, v) in o.Bonus) stats[k] += v;
        // 自选加值与等级提升都给优先属性，上限 20
        void Raise(int points, Func<string, bool> allowed)
        {
            foreach (var k in c.Order.Where(allowed))
                while (points > 0 && stats[k] < 20)
                {
                    stats[k]++;
                    points--;
                }
        }
        foreach (var k in c.Order.Where(k => !o.Bonus.ContainsKey(k)).Take(o.Free)) stats[k]++;
        Raise(c.Asi.Count(l => l <= x.Level) * 2, _ => true);

        int Mod(string k) => RpgRules.Mod(stats[k]);
        var ac = armor.Value + Math.Min(Mod("敏捷"), armor.Cap ?? 99) + (x.Shield ? 2 : 0);
        if (armor.Name == "无甲" && c.Unarmored is { } u && !(x.Shield && u == "感知")) ac += Mod(u);
        if (x.Shield) items.Add("盾牌");
        var hpMax = HitPoints(c, o, x.Level, Mod("体质"));
        return card with
        {
            Hp = hpMax, HpMax = hpMax,
            Rpg = new()
            {
                Origin = o.Name, Level = x.Level, Stats = stats, Saves = [.. c.Saves], Armor = ac,
                Skills = x.Skills.Where(p => p.Value > 0).Select(p => p.Key).Concat(o.Skills).Distinct().ToDictionary(k => k, _ => 1),
                Resources = ClassResources(def, c, x.Level, stats), Features = o.Note,
            },
        };
    }

    /// <summary>D&amp;D 升一级：增加生命、生命骰、职业资源与法术位。属性提升和新能力由玩家自己填。</summary>
    public static (Character Character, string Note) LevelUp(Character card)
    {
        if (card is not { System: RuleSystem.Dnd5e, Rpg: { } r }) throw new CocException("只有 D&D 角色可以自动升级");
        if (r.Level >= 20) throw new CocException("已经是最高等级");
        var def = RpgSystem.Of(card.System);
        if (def.Class(card.Occupation) is not { } c) throw new CocException($"“{card.Occupation}”不在内置职业里，请手动修改等级和生命");
        var level = r.Level + 1;
        var gain = Math.Max(1, c.Hd / 2 + 1 + RpgRules.Mod(r.Stats.GetValueOrDefault("体质", 10)) + (Array.Find(def.Origins, x => x.Name == r.Origin)?.HpPerLevel ?? 0));
        var fresh = ClassResources(def, c, level, r.Stats);
        // 契约法术位升环后，旧的一档要去掉；自己添加的资源保留
        var old = ClassResources(def, c, r.Level, r.Stats).Select(x => x.Name).ToHashSet();
        var next = card with
        {
            Hp = card.Hp + gain, HpMax = card.Derived.HpMax + gain,
            Rpg = r with { Level = level, Resources = [.. fresh, .. r.Resources.Where(x => !old.Contains(x.Name) && fresh.All(f => f.Name != x.Name))] },
        };
        var note = $"升到 {level} 级，生命上限 +{gain}";
        if (c.Asi.Contains(level)) note += "。这一级可以提升属性：把 2 点加到属性上";
        return (next, note);
    }

    /// <summary>空白卡，用于通用规则和导入。</summary>
    public static Character Blank(RuleSystem s, string name = "未命名角色")
    {
        var def = RpgSystem.Of(s);
        var dnd = s == RuleSystem.Dnd5e;
        return new()
        {
            Id = Guid.NewGuid().ToString(), Name = name, System = s, Attrs = new(), Era = "", Hp = 10, HpMax = 10, Luck = 0,
            Rpg = new() { Stats = def.Stats.ToDictionary(k => k, _ => dnd ? 10 : 5), Armor = dnd ? 10 : 0 },
        };
    }
}
