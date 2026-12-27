using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

[JsonConverter(typeof(CamelEnum<BagKind>))]
public enum BagKind { Other, Weapon, Armor, Consumable, Tool, Document, Valuable }

/// <summary>背包里的一件（或一叠）物品。</summary>
public sealed record BagItem
{
    /// <summary>同一背包内唯一。由名称生成，如“绷带”“绷带#2”</summary>
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public int Count { get; init; } = 1;
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public BagKind Kind { get; init; }
    public string? Note { get; init; }
    /// <summary>单件重量；为空时按物品表估计</summary>
    public double? Weight { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Equipped { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Container { get; init; }
    /// <summary>容器能装的重量；为空表示不限</summary>
    public double? Capacity { get; init; }
    /// <summary>所在容器的编号；容器本身不能再放进容器</summary>
    public string? Inside { get; init; }
}

/// <param name="Limit">负重上限；为空表示不限</param>
public sealed record BagLoad(double Weight, double? Limit, string Unit, bool Over);

/// <summary>常见物品的分类与重量，只用来补全没有填写的内容。</summary>
public sealed record GearInfo(string Name, BagKind Kind, double? Weight = null);

/// <summary>
/// 背包的全部计算。旧版只有一串文字（Items），这里能从文字得到物品，也总能写回文字。
/// 只有文字表达不了的内容才另存 Bag，因此旧存档的格式不变。
/// </summary>
public static partial class Backpack
{
    public const int MaxEntries = 100, MaxCount = 9999;

    private static readonly Dictionary<string, GearInfo[]> Gear = Json.Read<Dictionary<string, GearInfo[]>>(GameData.Text("items.json"));
    private static readonly Dictionary<string, GearInfo> GearExactDnd = BuildExact("dnd5e");
    private static readonly Dictionary<string, GearInfo> GearExactCommon = BuildExact("common");

    private static Dictionary<string, GearInfo> BuildExact(string key)
    {
        var dict = new Dictionary<string, GearInfo>(StringComparer.Ordinal);
        foreach (var g in Gear.GetValueOrDefault(key) ?? []) dict.TryAdd(g.Name, g);
        return dict;
    }

    [GeneratedRegex(@"^(.*[^ \t\u3000])(?:[ \t\u3000]*×[ \t\u3000]*|[ \t\u3000]+[xX*][ \t\u3000]*)([1-9][0-9]{0,3})$")] private static partial Regex Stack();
    [GeneratedRegex(@"^[0-9.]+$")] private static partial Regex Digits();

    // ---------- 文字与物品互换 ----------

    /// <summary>“绷带×3”读作 3 份绷带；没写数量时 Count 为空。</summary>
    public static (string Name, int? Count) Parse(string text)
    {
        var t = text.Trim();
        return Stack().Match(t) is { Success: true } m && !Digits().IsMatch(m.Groups[1].Value) ? (m.Groups[1].Value, int.Parse(m.Groups[2].Value)) : (t, null);
    }

    public static string Format(BagItem x) => x.Count == 1 ? x.Name : $"{x.Name}×{x.Count}";

    private static string Unique(IEnumerable<BagItem> used, string name)
    {
        var ids = used.Select(x => x.Id).ToHashSet();
        if (!ids.Contains(name)) return name;
        var n = 2;
        while (ids.Contains($"{name}#{n}")) n++;
        return $"{name}#{n}";
    }

    private static BagItem Create(IEnumerable<BagItem> used, string text)
    {
        var (name, count) = Parse(text);
        return new() { Id = Unique(used, name), Name = name, Count = count ?? 1 };
    }

    /// <summary>以文字为准，沿用 bag 里同名物品的详细信息。旧版软件只会改文字，靠这里对齐。</summary>
    public static List<BagItem> Of(IReadOnlyList<string> items, IReadOnlyList<BagItem>? bag)
    {
        if (bag is { Count: > 0 } && bag.Select(Format).SequenceEqual(items)) return [.. bag];
        var left = new List<BagItem>(bag ?? []);
        var result = new List<BagItem>();
        // 先认出原有的物品，新物品的编号才不会与它们冲突
        var known = new BagItem?[items.Count];
        for (var i = 0; i < items.Count; i++)
            if (left.Find(x => Format(x) == items[i]) is { } same)
            {
                known[i] = same;
                left.Remove(same);
            }
        for (var i = 0; i < items.Count; i++)
        {
            if (known[i] is not null) continue;
            var (name, count) = Parse(items[i]);
            if (left.Find(x => x.Name == name) is not { } near) continue;
            known[i] = near with { Count = count ?? 1 };
            left.Remove(near);
        }
        var usedIds = new HashSet<string>(items.Count);
        for (var i = 0; i < items.Count; i++)
            if (known[i] is { } k) usedIds.Add(k.Id);
        for (var i = 0; i < items.Count; i++)
        {
            if (items[i].Trim().Length == 0) continue;
            if (known[i] is { } k) result.Add(k);
            else
            {
                var (name, count) = Parse(items[i]);
                var id = name;
                if (!usedIds.Add(id))
                {
                    var n = 2;
                    while (!usedIds.Add($"{name}#{n}")) n++;
                    id = $"{name}#{n}";
                }
                result.Add(new() { Id = id, Name = name, Count = count ?? 1 });
            }
        }
        return Tidy(result);
    }

    /// <summary>写回存档格式。文字足以还原时不另存 Bag。</summary>
    public static (List<string> Items, List<BagItem>? Bag) Write(IReadOnlyList<BagItem> list)
    {
        List<string> items = [.. list.Select(Format)];
        return (items, Of(items, null).SequenceEqual(list) ? null : [.. list]);
    }

    /// <summary>容器不在了，里面的东西就放回外面。</summary>
    private static List<BagItem> Tidy(List<BagItem> list)
    {
        var boxes = list.Where(x => x.Container).Select(x => x.Id).ToHashSet();
        return [.. list.Select(x => x.Inside is { } id && (x.Container || !boxes.Contains(id)) ? x with { Inside = null } : x)];
    }

    // ---------- 增减 ----------

    public static BagItem Find(IReadOnlyList<BagItem> list, string text)
    {
        var t = text.Trim();
        var name = Parse(t).Name;
        if ((list.FirstOrDefault(x => x.Id == t) ?? list.FirstOrDefault(x => Format(x) == t) ?? list.FirstOrDefault(x => x.Name == name)) is { } exact) return exact;
        var near = name.Length > 0 ? list.Where(x => x.Name.Contains(name) || name.Contains(x.Name)).ToList() : [];
        return near.Count == 1 ? near[0] : throw new CocException($"没有“{t}”。现有物品：{(list.Count > 0 ? string.Join('、', list.Select(Format)) : "无")}");
    }

    /// <summary>取出若干件。整件取走容器时连同里面的东西一起取走。</summary>
    public static (List<BagItem> Left, List<BagItem> Taken) Take(IReadOnlyList<BagItem> list, string id, int? count = null)
    {
        var item = list.First(x => x.Id == id);
        var n = count ?? item.Count;
        if (n < 1) throw new CocException("数量至少为 1");
        if (n > item.Count) throw new CocException($"{item.Name}只有 {item.Count} 件");
        var taken = item with { Count = n, Inside = null, Equipped = false };
        if (n < item.Count) return ([.. list.Select(x => x.Id == id ? x with { Count = item.Count - n } : x)], [taken]);
        var inner = item.Container ? list.Where(x => x.Inside == id).ToList() : [];
        return ([.. list.Where(x => x.Id != id && !inner.Contains(x))], [taken, .. inner]);
    }

    private static bool Stacks(BagItem a, BagItem b) => !a.Container && !b.Container && a with { Id = "", Count = 1 } == b with { Id = "", Count = 1 };

    /// <summary>放入物品：能叠放的合成一叠，编号重复时另起一个。</summary>
    public static List<BagItem> Put(IReadOnlyList<BagItem> list, IReadOnlyList<BagItem> added)
    {
        var result = Pack(list, added);
        if (result.Find(x => x.Count > MaxCount) is { } big) throw new CocException($"{big.Name}最多放 {MaxCount} 件");
        return result.Count <= MaxEntries ? result : throw new CocException($"物品最多 {MaxEntries} 种，请先整理");
    }

    /// <param name="split">一叠放不下时另起一叠，不超过单叠上限</param>
    private static List<BagItem> Pack(IReadOnlyList<BagItem> list, IReadOnlyList<BagItem> added, bool split = false)
    {
        var result = new List<BagItem>(list);
        var renamed = new Dictionary<string, string>();
        foreach (var raw in added)
        {
            var x = raw.Inside is { } box ? raw with { Inside = renamed.GetValueOrDefault(box, box) } : raw;
            var i = result.FindIndex(y => Stacks(x, y) && !(split && y.Count + x.Count > MaxCount));
            if (i >= 0)
            {
                result[i] = result[i] with { Count = result[i].Count + x.Count };
                continue;
            }
            var id = result.Any(y => y.Id == x.Id) || x.Id.Length == 0 ? Unique(result, x.Name) : x.Id;
            renamed[x.Id] = id;
            result.Add(x with { Id = id });
        }
        return result;
    }

    public static List<BagItem> Add(IReadOnlyList<BagItem> list, IEnumerable<string> texts)
    {
        var result = new List<BagItem>(list);
        foreach (var t in texts.Where(x => x.Trim().Length > 0))
        {
            var (name, count) = Parse(t);
            if (name.Length > 200) throw new CocException("物品名称不能超过 200 字");
            var n = count ?? 1;
            // 已有同名物品时加在它上面，说明和重量随之沿用
            var i = result.FindIndex(x => x.Name == name && !x.Container && !x.Equipped);
            if (i >= 0 && result[i].Count + n <= MaxCount) result[i] = result[i] with { Count = result[i].Count + n };
            else result = Put(result, [new() { Name = name, Count = n }]);
        }
        return result;
    }

    /// <summary>没写数量时移除全部同名物品，与旧版一致。</summary>
    public static (List<BagItem> List, List<string> Removed) Remove(IReadOnlyList<BagItem> list, IEnumerable<string> texts)
    {
        List<BagItem> result = [.. list];
        var removed = new List<string>();
        foreach (var t in texts.Where(x => x.Trim().Length > 0))
        {
            var found = Find(result, t);
            var left = Parse(t).Count is { } n ? n : result.Where(x => x.Name == found.Name).Sum(x => x.Count);
            var has = result.Where(x => x.Name == found.Name).Sum(x => x.Count);
            if (left > has) throw new CocException($"{found.Name}只有 {has} 件");
            removed.Add(Format(found with { Count = left }));
            while (left > 0)
            {
                var x = result.First(y => y.Name == found.Name);
                var by = Math.Min(left, x.Count);
                (result, var taken) = Take(result, x.Id, by);
                removed.AddRange(taken.Skip(1).Select(Format));
                left -= by;
            }
        }
        return (result, removed);
    }

    /// <summary>放进容器；box 为空表示取出来。</summary>
    public static List<BagItem> Store(RuleSystem system, IReadOnlyList<BagItem> list, string id, string? box, int? count = null)
    {
        var item = list.First(x => x.Id == id);
        if (item.Inside == box) return [.. list];
        if (box is not null)
        {
            if (list.FirstOrDefault(x => x.Id == box) is not { Container: true } into) throw new CocException("只能放进容器");
            if (item.Container) throw new CocException("容器不能放进另一个容器");
            if (into.Capacity is { } max)
            {
                var load = Round(list.Where(x => x.Inside == box).Append(item with { Count = count ?? item.Count }).Sum(x => WeightOf(system, x) * x.Count));
                if (load > max) throw new CocException($"{into.Name}装不下，最多 {Number(max)} {Unit(system)}");
            }
        }
        var (rest, taken) = Take(list, id, count);
        return Put(rest, [taken[0] with { Inside = box }]);
    }

    // ---------- 重量与分类 ----------

    private static double Round(double v) => Math.Floor(v * 100 + 0.5) / 100;
    public static string Number(double v) => Round(v).ToString("0.##", System.Globalization.CultureInfo.InvariantCulture);
    public static string Unit(RuleSystem s) => s == RuleSystem.Dnd5e ? "磅" : "千克";

    /// <summary>物品表里名称相同的一项；没有时取名称包含的最长一项。</summary>
    public static GearInfo? Known(RuleSystem system, string name)
    {
        var key = system == RuleSystem.Dnd5e ? "dnd5e" : "common";
        var exact = system == RuleSystem.Dnd5e ? GearExactDnd : GearExactCommon;
        if (exact.TryGetValue(name, out var hit)) return hit;
        GearInfo? best = null;
        foreach (var g in Gear.GetValueOrDefault(key) ?? [])
        {
            if (name.Contains(g.Name) && (best is null || g.Name.Length > best.Name.Length)) best = g;
        }
        return best;
    }

    public static BagKind KindOf(RuleSystem system, BagItem x) => x.Kind != BagKind.Other ? x.Kind : Known(system, x.Name)?.Kind ?? BagKind.Other;
    public static double WeightOf(RuleSystem system, BagItem x) => x.Weight ?? Known(system, x.Name)?.Weight ?? 0;

    /// <summary>总重与上限。角色卡武器栏里的武器按名称计入；只有 D&amp;D 自带上限，其他规则由用户填写。</summary>
    public static BagLoad Load(Character c, IReadOnlyList<BagItem> list)
    {
        var total = Round(list.Sum(x => WeightOf(c.System, x) * x.Count) + c.Weapons.Sum(w => Known(c.System, w.Name)?.Weight ?? 0));
        var limit = c.CarryMax ?? (c.System == RuleSystem.Dnd5e && c.Rpg?.Stats.TryGetValue("力量", out var str) == true ? str * 15 : (double?)null);
        return new(total, limit, Unit(c.System), limit is { } max && total > max);
    }

    /// <summary>给模型看的一行：装备中的和容器里的都写明。</summary>
    public static string Describe(IReadOnlyList<BagItem> list) => string.Join('、', list.Where(x => x.Inside is null).Select(x =>
    {
        var inner = x.Container ? string.Join('、', list.Where(y => y.Inside == x.Id).Select(Format)) : "";
        return $"{Format(x)}{(x.Equipped ? "（装备中）" : "")}{(inner.Length > 0 ? $"〔内有 {inner}〕" : "")}";
    }));

    // ---------- 结团 ----------

    /// <summary>把 before 到 now 的变化加到 latest 上。数量按名称合计，说明等只在 latest 没改过时更新。</summary>
    public static List<BagItem> Merge(IReadOnlyList<BagItem> latest, IReadOnlyList<BagItem> before, IReadOnlyList<BagItem> now)
    {
        if (latest.SequenceEqual(before)) return [.. now];
        static int Sum(IEnumerable<BagItem> list, string name) => list.Where(x => x.Name == name).Sum(x => x.Count);
        List<BagItem> result = [.. latest];
        foreach (var name in before.Concat(now).Select(x => x.Name).Distinct())
        {
            var delta = Sum(now, name) - Sum(before, name);
            for (var left = -delta; left > 0 && result.Find(x => x.Name == name) is { } x;)
            {
                var by = Math.Min(left, x.Count);
                // 只去掉它本身，容器里的东西由各自的变化决定
                if (by == x.Count) result.Remove(x);
                else result[result.IndexOf(x)] = x with { Count = x.Count - by };
                left -= by;
            }
            // 结团不受上限限制，免得丢东西
            if (delta > 0) result = Pack(result, [now.First(x => x.Name == name) with { Count = delta, Inside = null, Equipped = false }], true);
        }
        foreach (var n in now)
        {
            if (before.FirstOrDefault(x => x.Id == n.Id && x.Name == n.Name) is not { } b || n with { Count = b.Count } == b) continue;
            var i = result.FindIndex(x => x.Id == n.Id && x with { Count = b.Count } == b);
            if (i >= 0) result[i] = n with { Count = result[i].Count };
        }
        return Tidy(result);
    }

    // ---------- 校验 ----------

    /// <summary>来自文件或网络的背包必须先过这里。</summary>
    public static bool Valid(IReadOnlyList<BagItem> list) =>
        list.Count <= MaxEntries && list.Select(x => x.Id).Distinct().Count() == list.Count && list.All(Valid);
    public static bool Valid(BagItem x) =>
        x.Id.Length is > 0 and <= 210 && x.Name.Trim().Length is > 0 and <= 200 && x.Count is >= 1 and <= MaxCount && x.Note is null or { Length: <= 500 }
        && x.Weight is null or (>= 0 and <= 9999) && x.Capacity is null or (>= 0 and <= 9999) && x.Inside is null or { Length: <= 210 };
}
