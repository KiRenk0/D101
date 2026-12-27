using System.Text.Json.Serialization;
using AiCoc.Core.Data;

namespace AiCoc.Core;

/// <summary>故事里的时间，从第 1 天清晨算起的总时数。</summary>
/// <param name="Hours">过去之后的总时数</param>
public sealed record TimeEvent(int Hours) : GameEvent
{
    /// <summary>接上了战役里之前的时间</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Continued { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>区域里的一个地点。</summary>
public sealed record RegionPlace(string Id, string Name) : ICarried
{
    public string Note { get; init; } = "";
    /// <summary>玩家还不知道</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Hidden { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
}
/// <summary>两地之间的路，来回相同。</summary>
/// <param name="Hours">走完要几个小时</param>
/// <param name="Risk">0 安全到 3 危险</param>
public sealed record RegionRoute(string Id, string From, string To, int Hours, int Risk) : ICarried
{
    /// <summary>遭遇时抽哪张随机表；没有时按内置的遭遇类型</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Table { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Hidden { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
}
public sealed record PlaceEvent(RegionPlace Item) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}
public sealed record RouteEvent(RegionRoute Item) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}
/// <summary>全队到了哪个地点。</summary>
public sealed record TravelEvent(string PlaceId) : GameEvent
{
    public string Note { get; init; } = "";
}

/// <summary>要花很多天的事：训练、制作、打听、零工。</summary>
/// <param name="Who">角色卡编号</param>
public sealed record Project(string Id, string Who, string Name, int Need, int Done) : ICarried
{
    /// <summary>COC7：练成后给哪项技能加成长标记</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Skill { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
    [JsonIgnore] public bool Finished => Done >= Need;
}
/// <summary>某名角色用掉了几天空闲时间，可能同时推进一件长期的事。</summary>
/// <param name="Until">用到哪个时刻为止，同一段时间不能再用一次</param>
public sealed record DowntimeEvent(string SeatId, int Until) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public Project? Item { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>能回去的地方。</summary>
public sealed record HomeBase(string Id, string Name) : ICarried
{
    /// <summary>在哪个地点；空表示没有说明</summary>
    public string Place { get; init; } = "";
    public string Note { get; init; } = "";
    /// <summary>住在这里的同伴和来客</summary>
    public List<string> People { get; init; } = [];
    public List<BagItem> Items { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
}
public sealed record BaseEvent(HomeBase Item) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>战役里的时间。Game 为它出自哪个故事。</summary>
public sealed record CampaignTime(int Hours, string? Game = null);

public static class Journey
{
    public const int DayHours = 24, MaxHours = 24 * 3650;
    private static readonly string[] Parts = ["清晨", "上午", "下午", "傍晚", "夜里", "深夜"];
    /// <summary>自写的遭遇类型，多数不是战斗</summary>
    public static readonly string[] Encounters = ["赶路的人，可以搭话", "天气变了，影响行程", "听到一条消息", "路被挡住，要想办法", "遇见认识的人", "发现不寻常的东西", "有人在跟踪或观察", "危险就在前面"];

    public static int Day(int hours) => hours / DayHours + 1;
    public static string Clock(int hours) => $"第 {Day(hours)} 天{Parts[hours % DayHours / 4]}";
    public static string Span(int hours) => hours % DayHours == 0 && hours > 0 ? $"{hours / DayHours} 天" : hours > DayHours ? $"{hours / DayHours} 天 {hours % DayHours} 小时" : $"{hours} 小时";
    public static string Risk(int risk) => risk switch { <= 0 => "安全", 1 => "有些风险", 2 => "危险", _ => "非常危险" };

    /// <summary>最省时间的走法；到不了时为空。一样久时走风险小的。</summary>
    /// <returns>依次经过的路，和到达的地点</returns>
    public static List<(RegionRoute Route, string To)>? Way(IReadOnlyList<RegionRoute> routes, string from, string to)
    {
        var best = new Dictionary<string, (int Hours, int Risk)> { [from] = (0, 0) };
        var via = new Dictionary<string, (RegionRoute Route, string From)>();
        var open = new List<string> { from };
        while (open.Count > 0)
        {
            var at = open.OrderBy(x => best[x]).ThenBy(x => x, StringComparer.Ordinal).First();
            open.Remove(at);
            if (at == to) break;
            foreach (var r in routes.Where(r => r.From == at || r.To == at))
            {
                var next = r.From == at ? r.To : r.From;
                var cost = (best[at].Hours + r.Hours, best[at].Risk + r.Risk);
                if (best.TryGetValue(next, out var old) && old.CompareTo(cost) <= 0) continue;
                (best[next], via[next]) = (cost, (r, at));
                if (!open.Contains(next)) open.Add(next);
            }
        }
        if (!best.ContainsKey(to)) return null;
        var way = new List<(RegionRoute, string)>();
        for (var x = to; x != from; x = via[x].From) way.Add((via[x].Route, x));
        way.Reverse();
        return way;
    }

    /// <summary>COC7 养伤。轻伤每天恢复 1 点；重伤每满一周做一次体质检定，成功恢复 1D3，极难成功恢复 2D3。</summary>
    public static (StatusPatch Set, string Note) Heal(Character c, Status s, int days, Rng? rng = null)
    {
        var max = c.Derived.HpMax;
        if (s.Life == LifeState.Dead) return (new(), "已经死亡");
        if (s.Life == LifeState.Dying) return (new(), "伤势尚未稳定，无法靠休养恢复");
        var (hp, major, rolls) = (s.Hp, s.MajorWound, new List<string>());
        if (!major) hp = Math.Min(max, hp + days);
        else
        {
            var left = days;
            for (var week = 0; week < days / 7 && major; week++)
            {
                var r = Rules.Check(c.Attrs.CON, rng: rng);
                var gain = !r.Success ? 0 : Dice.Roll(r.Level >= Level.Extreme ? "2D3" : "1D3", rng).Total;
                hp = Math.Min(max, hp + gain);
                left -= 7;
                rolls.Add($"第 {week + 1} 周体质 {r.Roll.Value}/{c.Attrs.CON}，{(gain > 0 ? $"恢复 {gain}" : "没有好转")}");
                // 恢复到一半以上或极难成功，就不再算重伤
                if (r.Success && (r.Level >= Level.Extreme || hp * 2 >= max)) major = false;
            }
            // 重伤痊愈后，剩下的天数按轻伤每天恢复 1 点
            if (!major && left > 0) hp = Math.Min(max, hp + left);
        }
        var note = $"休养 {days} 天，生命 {s.Hp} → {hp}{(s.MajorWound && !major ? "，重伤痊愈" : s.MajorWound && days < 7 ? "（重伤要满一周才有起色）" : "")}{(rolls.Count > 0 ? $"（{string.Join('；', rolls)}）" : "")}";
        return (new() { Hp = hp == s.Hp ? null : hp, MajorWound = major == s.MajorWound ? null : major, Life = s.Life == LifeState.Unconscious && hp > 0 ? LifeState.Ok : null, Mp = s.Mp < c.Derived.MpMax ? c.Derived.MpMax : null }, note);
    }
}
