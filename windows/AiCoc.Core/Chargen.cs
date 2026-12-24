namespace AiCoc.Core;

/// <summary>在初始值之上投入的点数。</summary>
public sealed record Allocation
{
    public Dictionary<string, int> Occupation { get; init; } = [];
    public Dictionary<string, int> Interest { get; init; } = [];
}

/// <param name="Errors">违规说明；为空即合规</param>
public sealed record AllocationCheck(string[] Errors, int OccupationLeft, int InterestLeft);

public static class Chargen
{
    public const int SkillCap = 90;
    private static readonly RuleTables T = GameData.Rules;

    public static Occupation? Find(string name) => Array.Find(T.Occupations, o => o.Name == name.Trim());
    public static int OccupationPoints(Occupation o, Attrs a) => a.EDU * o.Edu + (o.Plus is { } p ? p.Max(k => a[k]) * 2 : 0);
    public static int InterestPoints(Attrs a) => a.INT * 2;

    // ---------- 属性 ----------

    public static Attrs RollAttrs(Rng? rng = null) => Attrs.From(k => Dice.Roll(T.AttrDice[k.ToString()], rng).Total);

    public static int RollLuck(int age, Rng? rng = null)
    {
        int Once() => Dice.Roll(T.AttrDice["LUCK"], rng).Total;
        return Rules.AgeRule(age).LuckTwice ? Math.Max(Once(), Once()) : Once();
    }

    public static List<string> CheckPointBuy(Attrs a)
    {
        var r = T.PointBuy;
        var errors = Attrs.All.Where(k => a[k] < r.Min || a[k] > r.Max).Select(k => $"{Rules.Name(k)}须在 {r.Min}–{r.Max} 之间").ToList();
        var sum = Attrs.All.Sum(k => a[k]);
        if (sum != r.Total) errors.Add($"属性合计须为 {r.Total}，当前 {sum}");
        return errors;
    }

    /// <summary>自动分摊年龄扣点：每次从最高的属性扣。扣不出来时返回 null。</summary>
    public static Dictionary<Attr, int>? AutoAgeSplit(Attrs a, int age)
    {
        var rule = Rules.AgeRule(age);
        var split = new Dictionary<Attr, int>();
        for (var i = 0; i < rule.Deduct; i++)
        {
            int Left(Attr k) => a[k] - split.GetValueOrDefault(k);
            var top = rule.DeductFrom.Aggregate((x, y) => Left(y) > Left(x) ? y : x);
            if (Left(top) <= 1) return null;
            split[top] = split.GetValueOrDefault(top) + 1;
        }
        return split;
    }

    // ---------- 技能分配 ----------

    private static bool Matches(string pattern, string skill) =>
        pattern == "*" || (pattern.EndsWith(":*", StringComparison.Ordinal) ? skill.StartsWith(pattern[..^1], StringComparison.Ordinal) : pattern == skill);

    private static List<string[]> SlotsOf(Occupation o)
    {
        var slots = o.Skills.Select(s => new[] { s }).ToList();
        foreach (var c in o.Choices ?? []) slots.AddRange(Enumerable.Repeat(c.From, c.Pick));
        slots.AddRange(Enumerable.Repeat(new[] { "*" }, o.Free));
        return slots;
    }

    /// <summary>返回放不进本职技能栏位的技能（二分图匹配，栏位可互相调剂）。</summary>
    public static List<string> UnmatchedSkills(Occupation o, IEnumerable<string> skills)
    {
        var slots = SlotsOf(o);
        var owner = new string?[slots.Count];
        bool Place(string skill, HashSet<int> tried)
        {
            for (var i = 0; i < slots.Count; i++)
            {
                if (tried.Contains(i) || !slots[i].Any(p => Matches(p, skill))) continue;
                tried.Add(i);
                if (owner[i] is not { } old || Place(old, tried))
                {
                    owner[i] = skill;
                    return true;
                }
            }
            return false;
        }
        return skills.Where(s => !Place(s, [])).ToList();
    }

    public static string Describe(Occupation o)
    {
        static string Show(string s) => s.Replace(":*", "（任一专精）");
        var parts = o.Skills.Select(Show).ToList();
        parts.AddRange((o.Choices ?? []).Select(c => $"从[{string.Join('、', c.From.Select(Show))}]选 {c.Pick} 项"));
        if (o.Free > 0) parts.Add($"任意自选 {o.Free} 项");
        return string.Join('；', parts);
    }

    public static AllocationCheck Check(Attrs a, Occupation o, Allocation x, int cap = SkillCap)
    {
        var errors = new List<string>();
        foreach (var (k, v) in x.Occupation.Concat(x.Interest))
        {
            if (v < 0) errors.Add($"{k}的点数须为非负整数");
            if (k == Skills.Mythos) errors.Add("车卡时不能给克苏鲁神话加点");
            else if (!Skills.IsKnown(k)) errors.Add($"没有“{k}”这个技能");
        }
        var bad = UnmatchedSkills(o, x.Occupation.Where(p => p.Key != Skills.Credit && p.Value > 0).Select(p => p.Key));
        if (bad.Count > 0) errors.Add($"职业点不能用于：{string.Join('、', bad)}（{o.Name}的本职技能为：{Describe(o)}）");
        var values = SkillValues(a, x);
        foreach (var (k, v) in values)
            if (k != Skills.Credit && v > Math.Max(cap, Skills.Base(k, a))) errors.Add($"{k}为 {v}，超过上限 {cap}");
        var credit = values.GetValueOrDefault(Skills.Credit);
        if (credit < o.Credit[0] || credit > o.Credit[1]) errors.Add($"信用评级须在 {o.Credit[0]}–{o.Credit[1]} 之间，当前 {credit}");
        int op = OccupationPoints(o, a), ip = InterestPoints(a);
        int ol = op - x.Occupation.Values.Sum(), il = ip - x.Interest.Values.Sum();
        if (ol < 0) errors.Add($"职业点超支 {-ol} 点（上限 {op}）");
        if (il < 0) errors.Add($"兴趣点超支 {-il} 点（上限 {ip}）");
        return new([.. errors.Distinct()], ol, il);
    }

    public static Dictionary<string, int> SkillValues(Attrs a, Allocation x)
    {
        var values = new Dictionary<string, int>();
        foreach (var (k, v) in x.Occupation.Concat(x.Interest))
            if (v != 0) values[k] = (values.TryGetValue(k, out var old) ? old : Skills.Base(k, a)) + v;
        return values;
    }

    /// <summary>把不合规的分配修成合规：去掉非法技能、按比例缩放、补足剩余点数。</summary>
    public static Allocation Fit(Attrs a, Occupation o, Allocation x, int cap = SkillCap)
    {
        static List<KeyValuePair<string, int>> Clean(Dictionary<string, int> r) =>
            r.Where(p => p.Key is not (Skills.Credit or Skills.Mythos) && Skills.IsKnown(p.Key) && p.Value > 0).OrderByDescending(p => p.Value).ToList();

        var room = new Dictionary<string, int>();
        Dictionary<string, int> Spread(List<KeyValuePair<string, int>> want, int budget)
        {
            var result = new Dictionary<string, int>();
            void Give(string k, int n)
            {
                if (!room.ContainsKey(k)) room[k] = Math.Max(0, cap - Skills.Base(k, a));
                var g = Math.Min(n, Math.Min(room[k], budget));
                if (g <= 0) return;
                result[k] = result.GetValueOrDefault(k) + g;
                room[k] -= g;
                budget -= g;
            }
            var scale = Math.Min(1.0, (double)budget / Math.Max(1L, want.Sum(p => (long)p.Value)));
            foreach (var (k, v) in want) Give(k, (int)Math.Floor(v * scale));
            for (var moved = true; budget > 0 && moved;)
            {
                var before = budget;
                foreach (var (k, _) in want) Give(k, 5);
                moved = budget < before;
            }
            return result;
        }

        var wanted = Clean(x.Occupation);
        var bad = UnmatchedSkills(o, wanted.Select(p => p.Key)).ToHashSet();
        var occ = wanted.Where(p => !bad.Contains(p.Key)).ToList();
        // 没有可用技能时，至少给固定本职技能
        if (occ.Count == 0) occ.AddRange(o.Skills.Where(s => !s.EndsWith(":*", StringComparison.Ordinal)).Select(s => KeyValuePair.Create(s, 1)));
        var credit = Math.Clamp(x.Occupation.GetValueOrDefault(Skills.Credit) + x.Interest.GetValueOrDefault(Skills.Credit), o.Credit[0], o.Credit[1]);
        var occupation = Spread(occ, OccupationPoints(o, a) - credit);
        if (credit > 0) occupation[Skills.Credit] = credit;
        var hobby = Clean(x.Interest);
        if (hobby.Count == 0) hobby = [.. new[] { "聆听", "侦查", "闪避" }.Select(s => KeyValuePair.Create(s, 1))];
        return new() { Occupation = occupation, Interest = Spread(hobby, InterestPoints(a)) };
    }
}
