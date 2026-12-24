using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <param name="Parts">加值的来源，供界面显示</param>
public sealed record RpgValue(string Name, int Modifier, string Parts);

public sealed record HurtOptions
{
    public bool Head { get; init; }
    public bool IgnoreArmor { get; init; }
    /// <summary>赛博朋克近战武器：护甲值减半</summary>
    public bool HalfArmor { get; init; }
    /// <summary>D&amp;D 重击倒地目标记两次死亡豁免失败；赛博朋克重创额外 5 点</summary>
    public bool Critical { get; init; }
    /// <summary>通用规则中直接减去的护甲</summary>
    public int Reduce { get; init; }
}

/// <param name="Taken">最终扣除的生命（含临时生命）</param>
public sealed record RpgChange(StatusPatch Set, string Note, int Taken = 0);

public static partial class RpgRules
{
    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();
    [GeneratedRegex("(?:检定|鉴定)$")] private static partial Regex Tail();
    [GeneratedRegex(@"^(.*?)([+\-]\d+)?$")] private static partial Regex WeaponSkill();
    [GeneratedRegex(@"(\d*)[dD](\d+)")] private static partial Regex DicePart();

    public static string Signed(int n) => n >= 0 ? $"+{n}" : $"{n}";
    /// <summary>D&amp;D 属性调整值</summary>
    public static int Mod(int score) => (int)Math.Floor((score - 10) / 2.0);
    public static int Proficiency(int level) => 2 + (Math.Clamp(level, 1, 20) - 1) / 4;

    private static RpgSheet Data(Character c) => c.Rpg ?? throw new CocException($"{c.Name}的角色卡没有这套规则的数据");

    public static string Canonical(RuleSystem s, string raw)
    {
        var n = Tail().Replace(Spaces().Replace(Dice.HalfWidth(raw.Trim()), ""), "");
        if (s == RuleSystem.Custom) return n;
        return RpgSystem.Of(s).Aliases.GetValueOrDefault(n.ToUpperInvariant(), n);
    }

    /// <summary>重伤 -2，濒死 -4，只用于赛博朋克。</summary>
    public static int WoundPenalty(Character c, Status? s) =>
        c.System != RuleSystem.Cpred || s is null ? 0 : s.Life == LifeState.Dying ? -4 : s.MajorWound ? -2 : 0;

    /// <summary>把“察觉”“敏捷豁免”“先攻”等名称解析为检定加值。</summary>
    public static RpgValue Resolve(Character c, string raw, Status? status = null)
    {
        var r = Data(c);
        var name = Canonical(c.System, raw);
        if (c.System == RuleSystem.Custom)
        {
            var v = r.Skills.TryGetValue(name, out var a) ? a : r.Stats.TryGetValue(name, out var b) ? b : 0;
            return new(name, v, r.Skills.ContainsKey(name) || r.Stats.ContainsKey(name) ? $"{name}{v}" : "卡上没有这一项，按 0 计算");
        }
        var def = RpgSystem.Of(c.System);
        var skill = def.Skills.GetValueOrDefault(name);
        if (c.System == RuleSystem.Dnd5e)
        {
            var prof = Proficiency(r.Level);
            if (name == "先攻") return new(name, Mod(r.Stats.GetValueOrDefault("敏捷", 10)), $"敏捷{Signed(Mod(r.Stats.GetValueOrDefault("敏捷", 10)))}");
            if (name.EndsWith("豁免", StringComparison.Ordinal))
            {
                var of = Canonical(c.System, name[..^2]);
                if (!def.Stats.Contains(of)) throw new CocException($"豁免要写明属性，如“敏捷豁免”，收到：{raw}");
                var m = Mod(r.Stats.GetValueOrDefault(of, 10));
                var trained = r.Saves.Contains(of);
                return new($"{of}豁免", m + (trained ? prof : 0), $"{of}{Signed(m)}{(trained ? $" 熟练+{prof}" : "")}");
            }
            if (def.Stats.Contains(name)) return new(name, Mod(r.Stats.GetValueOrDefault(name, 10)), $"{name}{Signed(Mod(r.Stats.GetValueOrDefault(name, 10)))}");
            var mult = r.Skills.GetValueOrDefault(name);
            var extra = mult > 0 ? $"{(mult > 1 ? "专精" : "熟练")}+{prof * mult}" : "";
            if (skill is not null)
            {
                var m = Mod(r.Stats.GetValueOrDefault(skill.Stat, 10));
                return new(name, m + prof * mult, $"{skill.Stat}{Signed(m)}{(extra.Length > 0 ? $" {extra}" : "")}");
            }
            // 卡上另外写的熟练项，如工具
            if (r.Skills.ContainsKey(name)) return new(name, prof * mult, extra);
        }
        else
        {
            var wound = WoundPenalty(c, status);
            var tail = wound < 0 ? $" 伤势{wound}" : "";
            if (def.Stats.Contains(name)) return new(name, r.Stats.GetValueOrDefault(name) + wound, $"{name}{r.Stats.GetValueOrDefault(name)}{tail}");
            // “语言:日语”这样的专精按大类找属性
            skill ??= def.Skills.GetValueOrDefault(name.Split(':')[0]);
            if (skill is not null || r.Skills.ContainsKey(name))
            {
                var stat = skill is null ? 0 : r.Stats.GetValueOrDefault(skill.Stat);
                var level = r.Skills.GetValueOrDefault(name);
                return new(name, stat + level + wound, $"{(skill is null ? "" : $"{skill.Stat}{stat} ")}{name}{level}{tail}");
            }
        }
        throw new CocException($"没有“{raw}”这一项。属性有：{string.Join('、', def.Stats)}；技能有：{string.Join('、', def.Skills.Keys)}");
    }

    // ---------- 检定 ----------

    private static Outcome Judge(int total, int? target, Compare how) => target is not { } t ? Outcome.None
        : how switch { Compare.Ge => total >= t, Compare.Gt => total > t, Compare.Le => total <= t, _ => total < t } ? Outcome.Success : Outcome.Fail;

    /// <param name="attack">攻击检定：20 必中并重击，1 必失</param>
    public static TestResult D20(int modifier, string parts, int? target, int mode = 0, bool attack = false, Rng? rng = null)
    {
        rng ??= Dice.Crypto;
        int[] rolls = mode == 0 ? [rng(20)] : [rng(20), rng(20)];
        var kept = mode < 0 ? rolls.Min() : rolls.Max();
        var outcome = attack && kept == 20 ? Outcome.Critical : attack && kept == 1 ? Outcome.Fumble : Judge(kept + modifier, target, Compare.Ge);
        return new("1D20", rolls, kept, modifier, parts, kept + modifier, target, Compare.Ge, outcome, Math.Sign(mode));
    }

    /// <summary>赛博朋克检定：掷出 10 再加一颗，掷出 1 再减一颗，只追加一次。平手算失败。</summary>
    public static TestResult D10(int modifier, string parts, int? target, Rng? rng = null)
    {
        rng ??= Dice.Crypto;
        var first = rng(10);
        int[] rolls = first is 10 or 1 ? [first, rng(10)] : [first];
        var kept = first == 10 ? first + rolls[1] : first == 1 ? first - rolls[1] : first;
        return new("1D10", rolls, kept, modifier, parts, kept + modifier, target, Compare.Gt, Judge(kept + modifier, target, Compare.Gt));
    }

    /// <param name="low">true 为“骰子不大于数值”，此时数值就是目标</param>
    public static TestResult Free(string dice, int value, string parts, int modifier, int? target, bool low, Rng? rng = null)
    {
        var r = Dice.Roll(dice, rng);
        int[] rolls = [.. r.Groups.SelectMany(g => g.Rolls)];
        if (modifier != 0) parts = $"{parts} 调整{Signed(modifier)}";
        return low ? new(r.Expr, rolls, r.Total, value + modifier, parts, r.Total, value + modifier, Compare.Le, Judge(r.Total, value + modifier, Compare.Le))
            : new(r.Expr, rolls, r.Total, value + modifier, parts, r.Total + value + modifier, target, Compare.Ge, Judge(r.Total + value + modifier, target, Compare.Ge));
    }

    public static string Name(Outcome o) => o switch { Outcome.Critical => "重击", Outcome.Fumble => "失手", Outcome.Success => "成功", Outcome.Fail => "失败", _ => "" };

    /// <summary>算式，如“1D20（14、7 取高）+5 = 19”</summary>
    public static string Formula(TestResult r)
    {
        var dice = r.Rolls.Length < 2 ? $"{r.Kept}" : r.Mode != 0 ? $"{string.Join('、', r.Rolls)} 取{(r.Mode > 0 ? "高" : "低")}"
            : r is { Dice: "1D10", Compare: Compare.Gt } ? $"{r.Rolls[0]}{(r.Rolls[0] == 10 ? "+" : "-")}{r.Rolls[1]}" : string.Join('+', r.Rolls);
        return r.Compare is Compare.Le or Compare.Lt ? $"{r.Dice}（{dice}）= {r.Total}" : $"{r.Dice}（{dice}）{Signed(r.Modifier)} = {r.Total}";
    }

    public static string Goal(TestResult r) => r.Target is not { } t ? "" : r.Compare switch { Compare.Ge => $"目标 {t}", Compare.Gt => $"须高于 {t}", Compare.Le => $"须不高于 {t}", _ => $"须低于 {t}" };

    public static string Describe(TestResult r) => string.Join('，', new[] { Goal(r), $"掷出 {Formula(r)}", Name(r.Outcome) }.Where(x => x.Length > 0));

    // ---------- 武器 ----------

    /// <summary>重击：每组骰子数量翻倍</summary>
    public static string DoubleDice(string expr) => DicePart().Replace(expr, m => $"{(m.Groups[1].Length > 0 ? int.Parse(m.Groups[1].Value) : 1) * 2}D{m.Groups[2].Value}");

    /// <summary>武器命中加值。技能栏写属性名（D&amp;D）或技能名（赛博朋克），可带“+1”这样的加值。</summary>
    public static RpgValue WeaponHit(Character c, Weapon w, Status? status = null)
    {
        var m = WeaponSkill().Match(Spaces().Replace(Dice.HalfWidth(w.Skill), ""));
        var bonus = m.Groups[2].Success ? int.Parse(m.Groups[2].Value) : 0;
        var of = m.Groups[1].Value;
        RpgValue v;
        if (c.System == RuleSystem.Dnd5e)
        {
            var r = Data(c);
            var (str, dex) = (Mod(r.Stats.GetValueOrDefault("力量", 10)), Mod(r.Stats.GetValueOrDefault("敏捷", 10)));
            var stat = of == "灵巧" || of.Length == 0 ? dex >= str ? "敏捷" : "力量" : of;
            v = Resolve(c, stat);
            var prof = Proficiency(r.Level);
            v = v with { Modifier = v.Modifier + prof, Parts = $"{v.Parts} 熟练+{prof}" };
        }
        else v = Resolve(c, of.Length > 0 ? of : "斗殴", status);
        return new(w.Name, v.Modifier + bonus, bonus == 0 ? v.Parts : $"{v.Parts} 武器{Signed(bonus)}");
    }

    /// <summary>实际伤害骰。D&amp;D 自动加上攻击所用的属性，写成“1D8+力量”时以写明的为准；武器加值也计入伤害。</summary>
    public static string WeaponDamage(Character c, Weapon w)
    {
        var expr = Spaces().Replace(Dice.HalfWidth(w.Damage), "");
        if (expr.Length == 0) return "0";
        if (c.System != RuleSystem.Dnd5e) return expr;
        var named = false;
        foreach (var stat in RpgSystem.Of(c.System).Stats)
            expr = Regex.Replace(expr, $@"\+?{stat}", _ =>
            {
                named = true;
                var n = Resolve(c, stat).Modifier;
                return n == 0 ? "" : Signed(n);
            });
        if (named) return expr;
        var add = WeaponHit(c, w).Modifier - Proficiency(Data(c).Level);
        return add == 0 ? expr : expr + Signed(add);
    }

    // ---------- 伤害与恢复 ----------

    private static RpgState StateOf(Character c, Status s) => s.Rpg ?? Status.Initial(c).Rpg ?? new();
    private static bool Seriously(int hp, int max) => hp > 0 && hp * 2 < max;

    /// <summary>赛博朋克：伤害骰有两枚以上 6 即为重创</summary>
    public static bool IsCriticalInjury(DiceResult r) => r.Groups.Where(g => g.Sides == 6).Sum(g => g.Rolls.Count(x => x == 6)) >= 2;

    public static int ArmorOf(Character c, Status s, bool head = false)
    {
        var (r, st) = (Data(c), StateOf(c, s));
        return Math.Max(0, head ? r.HeadArmor - st.HeadArmorLost : r.Armor - st.ArmorLost);
    }

    public static RpgChange Hurt(Character c, Status s, int amount, HurtOptions? options = null)
    {
        var o = options ?? new();
        if (s.Life == LifeState.Dead) throw new CocException($"{c.Name}已经死亡");
        var st = StateOf(c, s);
        var max = c.Derived.HpMax;
        var notes = new List<string>();
        amount = Math.Max(0, amount - Math.Max(0, o.Reduce));
        if (c.System == RuleSystem.Cpred)
        {
            var sp = o.IgnoreArmor ? 0 : ArmorOf(c, s, o.Head);
            if (o.HalfArmor) sp = (sp + 1) / 2;
            var through = Math.Max(0, amount - sp);
            if (through > 0 && sp > 0)
            {
                st = o.Head ? st with { HeadArmorLost = st.HeadArmorLost + 1 } : st with { ArmorLost = st.ArmorLost + 1 };
                notes.Add($"{(o.Head ? "头部" : "")}护甲挡下 {sp} 点并磨损 1 点");
            }
            else if (amount > 0 && through == 0) notes.Add("被护甲完全挡住");
            if (o.Head) through *= 2;
            if (o.Critical) notes.Add("造成重创，额外 5 点");
            var total = through + (o.Critical ? 5 : 0);
            var left = Math.Max(0, s.Hp - total);
            if (total > 0 && s.Hp == 0) st = st with { DeathFails = st.DeathFails + 1 };
            notes.Insert(0, $"受到 {total} 点伤害，生命 {s.Hp} → {left}");
            if (left == 0) notes.Add(s.Hp == 0 ? "濒死中再次受伤，死亡豁免更难" : "濒死，每回合需要死亡豁免");
            else if (Seriously(left, max) && !s.MajorWound) notes.Add("重伤，所有检定 -2");
            return new(new() { Hp = left, Life = left == 0 ? LifeState.Dying : LifeState.Ok, MajorWound = Seriously(left, max), Rpg = st }, string.Join('，', notes), total);
        }
        var temp = Math.Min(st.TempHp, amount);
        var rest = amount - temp;
        var hp = Math.Max(0, s.Hp - rest);
        notes.Add($"受到 {amount} 点伤害{(temp > 0 ? $"（临时生命抵消 {temp} 点）" : "")}，生命 {s.Hp} → {hp}");
        st = st with { TempHp = st.TempHp - temp };
        var life = s.Life;
        if (c.System == RuleSystem.Custom)
        {
            if (hp == 0) life = LifeState.Unconscious;
            if (life != s.Life) notes.Add("倒下，失去行动能力");
        }
        else if (rest > 0 && hp == 0)
        {
            life = LifeState.Dying;
            // 溢出的伤害达到生命上限时当场死亡
            if (rest - s.Hp >= max) life = LifeState.Dead;
            else if (s.Hp == 0)
            {
                st = st with { DeathFails = Math.Min(3, st.DeathFails + (o.Critical ? 2 : 1)) };
                notes.Add($"死亡豁免失败累计 {st.DeathFails} 次");
                if (st.DeathFails >= 3) life = LifeState.Dead;
            }
            else st = st with { DeathFails = 0, DeathSuccesses = 0 };
            notes.Add(life == LifeState.Dead ? "当场死亡" : "倒地濒死，每回合需要死亡豁免");
        }
        return new(new() { Hp = hp, Life = life, Rpg = st }, string.Join('，', notes), amount);
    }

    public static RpgChange Heal(Character c, Status s, int amount)
    {
        if (s.Life == LifeState.Dead) throw new CocException($"{c.Name}已经死亡");
        var max = c.Derived.HpMax;
        var hp = Math.Min(max, s.Hp + Math.Max(0, amount));
        var note = $"生命 {s.Hp} → {hp}{(s.Life != LifeState.Ok && hp > 0 ? "，恢复清醒" : "")}";
        return new(new()
        {
            Hp = hp, Life = hp > 0 ? LifeState.Ok : s.Life, MajorWound = c.System == RuleSystem.Cpred && Seriously(hp, max),
            Rpg = hp > 0 ? StateOf(c, s) with { DeathFails = 0, DeathSuccesses = 0 } : null,
        }, note);
    }

    public static (TestResult Result, RpgChange Change) DeathSave(Character c, Status s, Rng? rng = null)
    {
        if (s.Life != LifeState.Dying) throw new CocException($"{c.Name}现在不需要死亡豁免");
        var st = StateOf(c, s);
        if (c.System == RuleSystem.Cpred)
        {
            var body = Data(c).Stats.GetValueOrDefault("体格");
            var roll = (rng ?? Dice.Crypto)(10);
            var ok = roll != 10 && roll + st.DeathFails < body;
            var r = new TestResult("1D10", [roll], roll, st.DeathFails, st.DeathFails > 0 ? $"累计减值{Signed(st.DeathFails)}" : "", roll + st.DeathFails, body, Compare.Lt, ok ? Outcome.Success : Outcome.Fail);
            return (r, new(new() { Life = ok ? LifeState.Dying : LifeState.Dead, Rpg = st with { DeathFails = st.DeathFails + 1 } }, ok ? "撑过了这一回合，仍然濒死" : "没能撑住，死亡"));
        }
        if (c.System != RuleSystem.Dnd5e) throw new CocException("这套规则没有死亡豁免");
        var t = D20(0, "", 10, 0, true, rng);
        if (t.Kept == 20) return (t, new(new() { Hp = 1, Life = LifeState.Ok, Rpg = st with { DeathFails = 0, DeathSuccesses = 0 } }, "掷出 20，恢复 1 点生命并醒来"));
        // 1 记两次失败；其余按 10 判定
        st = t.Success ? st with { DeathSuccesses = st.DeathSuccesses + 1 } : st with { DeathFails = Math.Min(3, st.DeathFails + (t.Kept == 1 ? 2 : 1)) };
        if (st.DeathFails >= 3) return (t, new(new() { Life = LifeState.Dead, Rpg = st }, "第三次失败，死亡"));
        if (st.DeathSuccesses >= 3) return (t, new(new() { Life = LifeState.Unconscious, Rpg = st with { DeathFails = 0, DeathSuccesses = 0 } }, "第三次成功，伤势稳定但仍昏迷"));
        return (t, new(new() { Rpg = st }, $"死亡豁免 成功 {st.DeathSuccesses}/3，失败 {st.DeathFails}/3"));
    }

    public const string HitDice = "生命骰", Humanity = "人性";

    /// <param name="kind">short、long、day 或 session</param>
    public static RpgChange Rest(Character c, Status s, string kind, int hitDice = 0, Rng? rng = null)
    {
        var r = Data(c);
        var st = StateOf(c, s);
        var res = new Dictionary<string, int>(st.Resources);
        var max = c.Derived.HpMax;
        if (kind == "session")
        {
            var luck = r.Stats.GetValueOrDefault("幸运");
            return new(new() { Luck = luck }, $"幸运点恢复到 {luck}");
        }
        if (s.Life == LifeState.Dead) return new(new(), "已经死亡");
        if (kind == "day")
        {
            if (s.Hp <= 0) return new(new(), "伤势尚未稳定，无法靠休养恢复");
            return Heal(c, s, r.Stats.GetValueOrDefault("体格"));
        }
        if (kind == "short")
        {
            foreach (var x in r.Resources.Where(x => x.Rest == RestKind.Short)) res[x.Name] = x.Max;
            // 满血的同伴不用陪着花生命骰
            var n = s.Hp > 0 && s.Hp < max ? Math.Min(hitDice, res.GetValueOrDefault(HitDice)) : 0;
            var notes = new List<string>();
            var set = new StatusPatch { Rpg = st with { Resources = res } };
            if (n > 0)
            {
                var con = Mod(r.Stats.GetValueOrDefault("体质", 10));
                var roll = Dice.Roll($"{n}D{RpgSystem.Of(c.System).Class(c.Occupation)?.Hd ?? 8}", rng);
                res[HitDice] -= n;
                var hp = Math.Min(max, s.Hp + Math.Max(0, roll.Total + con * n));
                notes.Add($"花费 {n} 颗生命骰，生命 {s.Hp} → {hp}");
                set = set with { Hp = hp };
            }
            return new(set, string.Join('，', notes.Prepend("短休")));
        }
        // 长休时体力至少为 1 才能受益
        if (s.Hp <= 0 && c.System == RuleSystem.Dnd5e) return new(new(), "生命为 0，无法从长休中获益");
        foreach (var x in r.Resources.Where(x => x.Rest != RestKind.None || c.System == RuleSystem.Custom))
            res[x.Name] = x.Name == HitDice && c.System == RuleSystem.Dnd5e ? Math.Min(x.Max, res.GetValueOrDefault(x.Name) + Math.Max(1, x.Max / 2)) : x.Max;
        return new(new() { Hp = max, Life = LifeState.Ok, Rpg = st with { Resources = res, TempHp = 0, DeathFails = 0, DeathSuccesses = 0 } }, $"充分休息，生命 {s.Hp} → {max}，资源恢复");
    }

    public static TestResult Initiative(Character c, Status? s = null, Rng? rng = null)
    {
        if (c.System == RuleSystem.Cpred)
        {
            // 先攻不加骰也不减骰
            var v = Resolve(c, "反应", s);
            var roll = (rng ?? Dice.Crypto)(10);
            return new("1D10", [roll], roll, v.Modifier, v.Parts, roll + v.Modifier, null, Compare.Ge, Outcome.None);
        }
        var m = c.System == RuleSystem.Dnd5e ? Resolve(c, "先攻") : new("先攻", Data(c).Skills.GetValueOrDefault("先攻", Data(c).Stats.GetValueOrDefault("先攻")), "");
        return D20(m.Modifier, m.Parts, null, 0, false, rng);
    }

    /// <summary>由属性推出的数值，供角色卡显示和写进提示词。</summary>
    public static List<string> Summary(Character c)
    {
        var r = Data(c);
        var def = RpgSystem.Of(c.System);
        if (c.System == RuleSystem.Cpred)
        {
            var hp = c.Derived.HpMax;
            return [$"护甲 躯干{r.Armor} 头部{r.HeadArmor}", $"重伤线 {(hp + 1) / 2}", $"死亡豁免 {r.Stats.GetValueOrDefault("体格")}", .. def.Class(c.Occupation) is { } role ? new[] { $"职业能力 {role.Ability} {r.Level}" } : []];
        }
        if (c.System != RuleSystem.Dnd5e) return r.Armor != 0 ? [$"护甲 {r.Armor}"] : [];
        var prof = Proficiency(r.Level);
        var result = new List<string> { $"护甲等级 {r.Armor}", $"熟练加值 +{prof}", $"先攻 {Signed(Resolve(c, "先攻").Modifier)}", $"被动察觉 {10 + Resolve(c, "察觉").Modifier}" };
        if (Array.Find(def.Origins, x => x.Name == r.Origin) is { Speed: > 0 } origin) result.Add($"速度 {origin.Speed} 尺");
        if (def.Class(c.Occupation)?.CastStat is { } cast)
        {
            var m = Mod(r.Stats.GetValueOrDefault(cast, 10));
            result.Add($"法术豁免 DC {8 + prof + m}");
            result.Add($"法术攻击 {Signed(prof + m)}");
        }
        return result;
    }
}
