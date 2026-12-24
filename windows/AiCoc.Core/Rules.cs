using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

[JsonConverter(typeof(JsonStringEnumConverter<Attr>))]
public enum Attr { STR, CON, SIZ, DEX, APP, INT, POW, EDU }

[JsonConverter(typeof(CamelEnum<Difficulty>))]
public enum Difficulty { Regular, Hard, Extreme }

/// <summary>顺序即优劣，比较时直接用大小关系。</summary>
[JsonConverter(typeof(CamelEnum<Level>))]
public enum Level { Fumble, Fail, Regular, Hard, Extreme, Critical }

[JsonConverter(typeof(CamelEnum<LifeState>))]
public enum LifeState { Ok, Unconscious, Dying, Dead }

public sealed record Attrs
{
    [JsonPropertyName("STR")] public int STR { get; init; } = 50;
    [JsonPropertyName("CON")] public int CON { get; init; } = 50;
    [JsonPropertyName("SIZ")] public int SIZ { get; init; } = 50;
    [JsonPropertyName("DEX")] public int DEX { get; init; } = 50;
    [JsonPropertyName("APP")] public int APP { get; init; } = 50;
    [JsonPropertyName("INT")] public int INT { get; init; } = 50;
    [JsonPropertyName("POW")] public int POW { get; init; } = 50;
    [JsonPropertyName("EDU")] public int EDU { get; init; } = 50;

    public static readonly Attr[] All = Enum.GetValues<Attr>();

    [JsonIgnore]
    public int this[Attr a] => a switch
    {
        Attr.STR => STR, Attr.CON => CON, Attr.SIZ => SIZ, Attr.DEX => DEX,
        Attr.APP => APP, Attr.INT => INT, Attr.POW => POW, _ => EDU,
    };

    public Attrs With(Attr a, int v) => a switch
    {
        Attr.STR => this with { STR = v }, Attr.CON => this with { CON = v }, Attr.SIZ => this with { SIZ = v }, Attr.DEX => this with { DEX = v },
        Attr.APP => this with { APP = v }, Attr.INT => this with { INT = v }, Attr.POW => this with { POW = v }, _ => this with { EDU = v },
    };

    public static Attrs From(Func<Attr, int> value) => All.Aggregate(new Attrs(), (r, a) => r.With(a, value(a)));
}

public readonly record struct Judgement(Level Level, bool Success);
public sealed record CheckResult(PercentileRoll Roll, int Skill, Difficulty Difficulty, int Target, Level Level, bool Success);
public sealed record Derived(int HpMax, int MpMax, int SanStart, int Mov, int Build, string Db, int? SanMax = null);

/// <param name="EduChecks">教育成长检定次数</param>
/// <param name="Deduct">需要玩家自行分摊扣减的总点数</param>
/// <param name="LuckTwice">幸运掷两次取高</param>
public sealed record AgeRule(int EduChecks, int EduPenalty, int AppPenalty, int Deduct, Attr[] DeductFrom, bool LuckTwice);
public sealed record EduRoll(int Roll, int Gain);
public sealed record AgedAttrs(Attrs Attrs, IReadOnlyList<EduRoll> EduRolls);
public sealed record SanLoss(string Success, string Fail);

/// <param name="NeedsIntCheck">单次损失 ≥5，需要智力检定；检定成功则陷入临时疯狂</param>
/// <param name="Indefinite">当日累计损失达到当日起始理智的五分之一</param>
public sealed record SanResult(
    PercentileRoll Roll, bool Success, bool Fumble, int Loss, DiceResult? LossRoll, int Before, int After, bool NeedsIntCheck, bool Indefinite, bool Permanent);

/// <param name="NeedsConCheck">新受重伤且仍清醒，需要体质检定，失败则昏迷</param>
public sealed record DamageResult(int Damage, int Hp, int HpMax, bool MajorWound, LifeState Life, bool NewMajorWound, bool NeedsConCheck);
public sealed record Improvement(int Roll, int Gain, int Value, int SanGain);

public static partial class Rules
{
    public static string Name(Attr a) => GameData.Rules.AttrNames[a];
    public static string Name(Level l) => GameData.Rules.LevelNames[l];
    public static string Name(Difficulty d) => GameData.Rules.DifficultyNames[d];

    // ---------- 检定 ----------

    public static int TargetFor(int skill, Difficulty d) => skill / (d switch { Difficulty.Extreme => 5, Difficulty.Hard => 2, _ => 1 });

    /// <summary>大失败看“本次需要掷出的目标值”：低于 50 时 96–100，否则仅 100。</summary>
    public static Judgement Judge(int roll, int skill, Difficulty difficulty = Difficulty.Regular)
    {
        var target = TargetFor(skill, difficulty);
        if (roll == 1) return new(Level.Critical, true);
        if (roll == 100 || (roll >= 96 && target < 50)) return new(Level.Fumble, false);
        var level = roll <= TargetFor(skill, Difficulty.Extreme) ? Level.Extreme
            : roll <= TargetFor(skill, Difficulty.Hard) ? Level.Hard
            : roll <= skill ? Level.Regular : Level.Fail;
        return new(level, roll <= target);
    }

    public static CheckResult Check(int skill, Difficulty difficulty = Difficulty.Regular, int bonus = 0, Rng? rng = null)
    {
        var roll = Dice.Percentile(bonus, rng);
        var j = Judge(roll.Value, skill, difficulty);
        return new(roll, skill, difficulty, TargetFor(skill, difficulty), j.Level, j.Success);
    }

    /// <summary>花费幸运所需点数；大失败和已成功时不可用，返回 null。</summary>
    public static int? LuckCost(CheckResult r) => r.Success || r.Level == Level.Fumble ? null : r.Roll.Value - r.Target;

    /// <summary>失败且非大失败才可以孤注一掷。</summary>
    public static bool CanPush(CheckResult r) => !r.Success && r.Level != Level.Fumble;

    private static int Rank(Level l) => Math.Max(1, (int)l);

    /// <summary>对抗检定：先比成功等级，同级比技能值。返回 a、b 或 tie。</summary>
    public static string Opposed(int skillA, Level a, int skillB, Level b)
    {
        int ra = Rank(a), rb = Rank(b);
        if (ra != rb) return ra > rb ? "a" : "b";
        if (ra == 1 || skillA == skillB) return "tie";
        return skillA > skillB ? "a" : "b";
    }

    /// <summary>近战：同级时，闪避则防守方胜，反击则攻击方胜；双方失败则无人受伤。</summary>
    public static string ResolveMelee(Level attack, Level defend, bool dodge)
    {
        int a = Rank(attack), d = Rank(defend);
        if (a == 1 && d == 1) return "none";
        if (a != d) return a > d ? "attacker" : "defender";
        return dodge ? "defender" : "attacker";
    }

    // ---------- 衍生值与年龄 ----------

    public static (string Db, int Build) DamageBonus(int str, int siz)
    {
        var t = str + siz;
        if (t <= 64) return ("-2", -2);
        if (t <= 84) return ("-1", -1);
        if (t <= 124) return ("0", 0);
        if (t <= 164) return ("1D4", 1);
        var n = Math.Max(1, (int)Math.Ceiling((t - 204) / 80.0) + 1);
        return ($"{n}D6", n + 1);
    }

    public static Derived Derive(Attrs a, int age)
    {
        var mov = a.STR < a.SIZ && a.DEX < a.SIZ ? 7 : a.STR > a.SIZ && a.DEX > a.SIZ ? 9 : 8;
        if (age >= 40) mov -= Math.Min(5, age / 10 - 3);
        var (db, build) = DamageBonus(a.STR, a.SIZ);
        return new((a.CON + a.SIZ) / 10, a.POW / 5, a.POW, mov, build, db);
    }

    public static AgeRule AgeRule(int age)
    {
        static AgeRule Row(int checks, int deduct, int app) => new(checks, 0, app, deduct, deduct > 0 ? [Attr.STR, Attr.CON, Attr.DEX] : [], false);
        return age switch
        {
            < 15 or > 89 => throw new CocException("调查员年龄须在 15–89 岁之间"),
            < 20 => new(0, 5, 0, 5, [Attr.STR, Attr.SIZ], true),
            < 40 => Row(1, 0, 0),
            < 50 => Row(2, 5, 5),
            < 60 => Row(3, 10, 10),
            < 70 => Row(4, 20, 15),
            < 80 => Row(4, 40, 20),
            _ => Row(4, 80, 25),
        };
    }

    /// <param name="split">对各属性的扣减分配，合计必须等于该年龄段要求的点数</param>
    public static AgedAttrs ApplyAge(Attrs start, int age, IReadOnlyDictionary<Attr, int> split, Rng? rng = null)
    {
        rng ??= Dice.Crypto;
        var rule = AgeRule(age);
        var attrs = start;
        var used = 0;
        foreach (var k in Attrs.All)
        {
            var v = split.GetValueOrDefault(k);
            if (v == 0) continue;
            if (v < 0 || !rule.DeductFrom.Contains(k)) throw new CocException($"该年龄段不能从{Name(k)}扣点");
            if (attrs[k] - v < 1) throw new CocException($"{Name(k)}扣减后不能低于 1");
            attrs = attrs.With(k, attrs[k] - v);
            used += v;
        }
        if (used != rule.Deduct) throw new CocException($"该年龄段共需扣减 {rule.Deduct} 点，当前分配了 {used} 点");
        attrs = attrs with { APP = Math.Max(1, attrs.APP - rule.AppPenalty), EDU = Math.Max(1, attrs.EDU - rule.EduPenalty) };
        var rolls = new List<EduRoll>();
        for (var i = 0; i < rule.EduChecks; i++)
        {
            var roll = rng(100);
            var before = attrs.EDU;
            if (roll > before) attrs = attrs with { EDU = Math.Min(99, before + rng(10)) };
            rolls.Add(new(roll, attrs.EDU - before));
        }
        return new(attrs, rolls);
    }

    // ---------- 理智 ----------

    [GeneratedRegex(@"^\s*([^/／]+)[/／]([^/／]+)\s*$")] private static partial Regex SanLossPattern();

    public static SanLoss ParseSanLoss(string expr)
    {
        var m = SanLossPattern().Match(expr);
        if (!m.Success) throw new CocException($"理智损失格式应为“成功/失败”，例如 1/1D6，收到：{expr}");
        Dice.Range(m.Groups[1].Value);
        Dice.Range(m.Groups[2].Value);
        return new(m.Groups[1].Value.Trim(), m.Groups[2].Value.Trim());
    }

    public static SanResult SanCheck(int san, int dayStartSan, int lostToday, string loss, int bonus = 0, Rng? rng = null)
    {
        var parsed = ParseSanLoss(loss);
        var roll = Dice.Percentile(bonus, rng);
        var j = Judge(roll.Value, san);
        var fumble = j.Level == Level.Fumble;
        var lossRoll = fumble ? null : Dice.Roll(j.Success ? parsed.Success : parsed.Fail, rng);
        var amount = Math.Min(san, Math.Max(0, lossRoll?.Total ?? Dice.Range(parsed.Fail).Max));
        var after = san - amount;
        return new(roll, j.Success, fumble, amount, lossRoll, san, after,
            amount >= 5 && after > 0,
            amount > 0 && after > 0 && lostToday + amount >= Math.Max(1, dayStartSan / 5),
            after == 0);
    }

    // ---------- 伤害与成长 ----------

    public static DamageResult ApplyDamage(int hp, int hpMax, bool majorWound, int damage, int armor = 0)
    {
        var dmg = Math.Max(0, damage - Math.Max(0, armor));
        var fresh = dmg > 0 && dmg * 2 >= hpMax;
        var major = majorWound || fresh;
        var left = Math.Max(0, hp - dmg);
        var life = dmg > hpMax ? LifeState.Dead : left > 0 ? LifeState.Ok : major ? LifeState.Dying : LifeState.Unconscious;
        return new(dmg, left, hpMax, major, life, fresh, fresh && life == LifeState.Ok);
    }

    /// <summary>技能成长：掷骰大于技能值或大于 95 时提升 1D10。首次达到 90 时恢复 2D6 理智。</summary>
    public static Improvement ImproveSkill(int value, Rng? rng = null)
    {
        rng ??= Dice.Crypto;
        var roll = rng(100);
        var gain = roll > value || roll > 95 ? rng(10) : 0;
        var next = value + gain;
        return new(roll, gain, next, value < 90 && next >= 90 ? rng(6) + rng(6) : 0);
    }
}
