using System.Text.Json.Serialization;
using AiCoc.Core.Data;

namespace AiCoc.Core;

/// <summary>承诺、恩情、恩怨、共同的玩笑、同伴自己的心事，以及玩家知道的目标和传闻。</summary>
[JsonConverter(typeof(CamelEnum<MemoryKind>))]
public enum MemoryKind { Promise, Favor, Grudge, Joke, Quest, Goal, Rumor }

/// <summary>一条共同回忆。在场的人按角色卡编号记，换一局也认得出来。</summary>
public sealed record Memory(string Id, MemoryKind Kind, string Text) : ICarried
{
    /// <summary>当时在场的角色卡编号</summary>
    public List<string> Who { get; init; } = [];
    /// <summary>在场者的名字，只用来显示</summary>
    public List<string> Names { get; init; } = [];
    /// <summary>目标的期限，用故事里的时间写</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Due { get; init; }
    /// <summary>期限在第几个小时到；没有按时间计时为空</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? DueAt { get; init; }
    /// <summary>已经兑现、了结或办完</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Closed { get; init; }
    /// <summary>出自哪个故事的哪一条记录</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Game { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? EventId { get; init; }
}

/// <summary>新增、修改或删除一条回忆。只有在场的人看得到。</summary>
public sealed record MemoryEvent(Memory Memory) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}

/// <summary>角色的立场，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。</summary>
public sealed record Persona
{
    public const int Max = 300;
    /// <summary>在意的事</summary>
    public string Cares { get; init; } = "";
    /// <summary>不会退让的底线</summary>
    public string Line { get; init; } = "";
    /// <summary>说话习惯</summary>
    public string Voice { get; init; } = "";
    /// <summary>自己的心事，可以发展成个人委托</summary>
    public string Want { get; init; } = "";

    [JsonIgnore] public bool Empty => Cares.Length + Line.Length + Voice.Length + Want.Length == 0;
    public string Describe() => string.Join('；', new[] { ("在意", Cares), ("底线", Line), ("说话习惯", Voice), ("心事", Want) }.Where(x => x.Item2.Trim().Length > 0).Select(x => $"{x.Item1}：{x.Item2.Trim()}"));
}

public static class Memories
{
    public const int MaxText = 200, MaxCount = 200;

    public static string Name(MemoryKind k) => k switch { MemoryKind.Promise => "承诺", MemoryKind.Favor => "恩情", MemoryKind.Grudge => "恩怨", MemoryKind.Joke => "玩笑", MemoryKind.Goal => "目标", MemoryKind.Rumor => "传闻", _ => "心事" };
    /// <summary>已经过了期限还没办完</summary>
    public static bool Late(Memory m, int hours) => !m.Closed && m.DueAt is { } at && hours > at;
    /// <summary>属于玩家的记事，而不是往事</summary>
    public static bool Journal(MemoryKind k) => k is MemoryKind.Goal or MemoryKind.Rumor;
    public static string Line(Memory m) => $"[{Name(m.Kind)}{(m.Closed ? "，已了结" : "")}] {m.Text}{(m.Due is { Length: > 0 } d && !m.Closed ? $"（期限：{d}）" : "")}";
    private static string? IdOf(GameEvent e) => (e as MemoryEvent)?.Memory.Id;

    private static Visibility SeenBy(GameState s, Memory m)
    {
        var seats = s.Seats.Where(x => x.Character is { } c && m.Who.Contains(c.Id)).Select(x => x.Id).ToArray();
        return seats.Length > 0 ? Visibility.For(seats) : Visibility.Kp;
    }

    /// <summary>写进记录时的样子，可见范围就是在场的人。</summary>
    public static MemoryEvent Stamp(GameState s, Memory m) => new(m) { Vis = SeenBy(s, m) };

    /// <summary>战役里带来、还没写进这一局的回忆，以及换了座位的人应当重新看到的回忆。在这一局里删掉过的不会再出现。</summary>
    public static List<MemoryEvent> Recall(GameState s, Campaign? campaign)
    {
        // 随剧情撤回的不算，下次再补上
        return [.. Ledger.Missing(campaign?.Memories, s, IdOf).Select(m => Stamp(s, m)),
            .. s.Memories.Select(e => (Old: e, New: Stamp(s, e.Memory))).Where(x => x.New.Vis.Seats.Any(id => !x.Old.Vis.Seats.Contains(id))).Select(x => x.New)];
    }

    /// <summary>结团时存回战役，见 Ledger.Merge。</summary>
    public static List<Memory> Merge(IEnumerable<Memory>? old, GameState s) => Ledger.Merge(old, s.Memories.Select(e => e.Memory), s, IdOf);
}
