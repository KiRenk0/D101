using System.Text.Json.Serialization;
using AiCoc.Core.Data;

namespace AiCoc.Core;

/// <summary>随战役带到下一局的条目。Game 为它出自哪个故事，同一存档的各个分支相同。</summary>
public interface ICarried
{
    string Id { get; }
    string? Game { get; }
}

[JsonConverter(typeof(CamelEnum<ConsequenceWhen>))]
public enum ConsequenceWhen { Later, Scene, NextGame, Day }

/// <summary>一件事之后会带来什么。只有 KP 看得到。</summary>
/// <param name="Cause">玩家做了什么</param>
/// <param name="Effect">之后会怎样</param>
public sealed record Consequence(string Id, string Cause, string Effect) : ICarried
{
    /// <summary>谁知道这件事</summary>
    public string Knows { get; init; } = "";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public ConsequenceWhen When { get; init; }
    /// <summary>When 为 Scene 时的地点</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? At { get; init; }
    /// <summary>When 为 Day 时，到第几天</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Day { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Done { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
}
public sealed record ConsequenceEvent(Consequence Item) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}

/// <summary>某个人物或势力对主角们的态度，-3 到 3。</summary>
public sealed record Standing(string Id, string Name, int Level) : ICarried
{
    public string Place { get; init; } = "";
    /// <summary>最近几次改变的原因</summary>
    public List<string> Reasons { get; init; } = [];
    /// <summary>玩家看得出来</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Shown { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
}
public sealed record StandingEvent(Standing Item) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>后果、口碑，以及它们和共同回忆怎样在各局之间延续。</summary>
public static class Ledger
{
    public const int MaxCount = 100, KeepReasons = 5;
    private static readonly string[] Levels = ["势不两立", "敌视", "戒备", "中立", "友善", "信赖", "生死之交"];
    public static string Attitude(int level) => Levels[Math.Clamp(level, -3, 3) + 3];

    /// <summary>眼下就可以兑现的后果。</summary>
    public static bool Due(GameState s, Consequence c) => !c.Done && c.When switch
    {
        ConsequenceWhen.Scene => s.SceneNow?.Title is { Length: > 0 } now && c.At is { Length: > 0 } at && (now.Contains(at) || at.Contains(now)),
        ConsequenceWhen.NextGame => c.Game != s.Story,
        ConsequenceWhen.Day => c.Day is { } day && Journey.Day(s.Hours) >= day,
        _ => false,
    };

    /// <summary>战役里有、这一局还没有的。同一故事的另一条分支写进去的不算，免得两条分支互相影响。</summary>
    public static IEnumerable<T> Missing<T>(IEnumerable<T>? campaign, GameState s, Func<GameEvent, string?> idOf) where T : ICarried
    {
        var known = s.Events.Select(idOf).OfType<string>().ToHashSet();
        return (campaign ?? []).Where(x => !known.Contains(x.Id) && (x.Game is null || x.Game != s.Story));
    }

    /// <summary>
    /// 存回战役：以战役原有的为底，改过的替换，删掉的去掉。
    /// 同一故事的另一条分支留下的也去掉，所以战役以最后保存的那条分支为准。
    /// </summary>
    /// <param name="now">这一局现在有的</param>
    /// <param name="idOf">事件涉及的条目编号；不相干的事件为空</param>
    public static List<T> Merge<T>(IEnumerable<T>? old, IEnumerable<T> now, GameState s, Func<GameEvent, string?> idOf) where T : ICarried
    {
        var here = now.ToList();
        var seen = s.Events.Select(idOf).OfType<string>().ToHashSet();
        var kept = new List<T>();
        foreach (var x in old ?? [])
        {
            if (here.Find(y => y.Id == x.Id) is { } next)
            {
                kept.Add(next);
                here.Remove(next);
            }
            // 这一局见过却不在了，是被删掉的
            else if (!seen.Contains(x.Id) && (x.Game is null || x.Game != s.Story)) kept.Add(x);
        }
        return [.. kept, .. here];
    }

    public static string? IdOf(GameEvent e) => e switch { ConsequenceEvent c => c.Item.Id, StandingEvent x => x.Item.Id, PlaceEvent x => x.Item.Id, RouteEvent x => x.Item.Id, BaseEvent x => x.Item.Id, DowntimeEvent x => x.Item?.Id, _ => null };

    /// <summary>战役里的后果和口碑写进这一局时的样子。已经兑现的不用再带。</summary>
    public static List<GameEvent> Recall(GameState s, Campaign? c) =>
    [
        .. Missing(c?.Consequences, s, IdOf).Where(x => !x.Done).Select(x => new ConsequenceEvent(x) { Vis = Visibility.Kp }),
        .. Missing(c?.Standings, s, IdOf).Select(x => new StandingEvent(x) { Vis = x.Shown ? Visibility.Public : Visibility.Kp }),
        .. Missing(c?.Places, s, IdOf).Select(x => new PlaceEvent(x) { Vis = x.Hidden ? Visibility.Kp : Visibility.Public }),
        .. Missing(c?.Routes, s, IdOf).Select(x => new RouteEvent(x) { Vis = x.Hidden ? Visibility.Kp : Visibility.Public }),
        .. Missing(c?.Bases, s, IdOf).Select(x => new BaseEvent(x)),
        .. Missing(c?.Projects, s, IdOf).Where(p => !p.Finished).Select(p => (p, Seat: s.Seats.Find(x => x.Character?.Id == p.Who))).Where(x => x.Seat is not null)
            .Select(x => new DowntimeEvent(x.Seat!.Id, s.Spent.GetValueOrDefault(x.Seat.Id)) { Item = x.p }),
        // 时间只接一次；这一局已经过去的部分加在后面
        .. c?.Time is { Hours: > 0 } t && t.Game != s.Story && !s.Events.Any(e => e is TimeEvent { Continued: true }) ? RecallTime(s, t) : [],
    ];

    /// <summary>接着上一局的时间。之前的日子已经用过，不能在这一局再拿来休整。</summary>
    private static IEnumerable<GameEvent> RecallTime(GameState s, CampaignTime t) =>
        [new TimeEvent(t.Hours + s.Hours) { Continued = true, Note = $"现在是{Journey.Clock(t.Hours + s.Hours)}" }, .. s.Seats.Where(x => x.Character is not null).Select(x => new DowntimeEvent(x.Id, t.Hours + s.Spent.GetValueOrDefault(x.Id)))];

    /// <summary>结团时把这一局的回忆、后果和口碑存回战役。</summary>
    public static Campaign Save(Campaign c, GameState s)
    {
        static List<T>? Some<T>(List<T> x) => x.Count > 0 ? x : null;
        return c with
        {
            Memories = Some(Core.Memories.Merge(c.Memories, s)),
            Consequences = Some(Merge(c.Consequences, s.Consequences.Select(e => e.Item), s, IdOf)),
            Standings = Some(Merge(c.Standings, s.Standings.Select(e => e.Item), s, IdOf)),
            Places = Some(Merge(c.Places, s.Places.Select(e => e.Item), s, IdOf)),
            Routes = Some(Merge(c.Routes, s.Routes.Select(e => e.Item), s, IdOf)),
            Bases = Some(Merge(c.Bases, s.Bases.Select(e => e.Item), s, IdOf)),
            Projects = Some(Merge(c.Projects, s.Projects, s, IdOf)),
            Time = s.Hours > 0 ? new(s.Hours, s.Story) : c.Time,
        };
    }

    public static string Line(Standing x) => $"{x.Name}{(x.Place.Length > 0 ? $"（{x.Place}）" : "")}：{Attitude(x.Level)}{(x.Reasons.Count > 0 ? $"，因为{string.Join('；', x.Reasons)}" : "")}";
    public static string Line(Consequence x) => $"{x.Cause} → {x.Effect}{(x.Knows.Length > 0 ? $"（知情：{x.Knows}）" : "")}{x.When switch { ConsequenceWhen.Scene => $"（到{x.At}时）", ConsequenceWhen.NextGame => "（下一局）", ConsequenceWhen.Day => $"（第 {x.Day} 天）", _ => "" }}";
}
