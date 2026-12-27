using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>进度钟：共 Size 格，已填 Filled 格。</summary>
public sealed record GameClock(string Id, string Title, int Size, int Filled)
{
    /// <summary>战斗每过一轮自动推进几格</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public int EachRound { get; init; }
    /// <summary>每换一次场景自动推进几格，用于没人去管的事</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public int EachScene { get; init; }
    /// <summary>故事里每过一天自动推进几格</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public int EachDay { get; init; }
    [JsonIgnore] public bool Full => Filled >= Size;
    public GameClock Add(int by) => this with { Filled = Math.Clamp(Filled + by, 0, Size) };
}

/// <summary>进度钟的最新样子。只给 KP 的用 Vis 区分。</summary>
public sealed record ClockEvent(GameClock Clock) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>从随机表或牌堆抽出的结果。Text 为空表示只洗牌。</summary>
public sealed record DrawEvent(string TableId, string Title) : GameEvent
{
    public string Text { get; init; } = "";
    /// <summary>随机表的骰子；牌堆没有</summary>
    public DiceResult? Roll { get; init; }
    /// <summary>牌堆还剩几张</summary>
    public int? Left { get; init; }
    /// <summary>这次抽之前洗过牌</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Shuffled { get; init; }
}

[JsonConverter(typeof(CamelEnum<PinKind>))]
public enum PinKind { Clue, Handout, Person, Place, Note }

/// <summary>钉在线索墙上的一张卡。线索和手书只记编号，内容从原处取。</summary>
/// <param name="Ref">线索或手书的编号</param>
public sealed record WallPin(string Id, PinKind Kind, string Title, int X, int Y)
{
    public string? Ref { get; init; }
    public string Text { get; init; } = "";
}

/// <summary>两张卡之间的连线。Text 为玩家写的推理。</summary>
public sealed record WallLink(string Id, string From, string To)
{
    public string Text { get; init; } = "";
}

/// <summary>线索墙的一处变化。Removed 为拿掉的卡或连线的编号；拿掉卡时，连着它的线一并消失。</summary>
public sealed record WallEvent : GameEvent
{
    public WallPin? Pin { get; init; }
    public WallLink? Link { get; init; }
    public string? Removed { get; init; }
}

[JsonConverter(typeof(CamelEnum<SafetyKind>))]
public enum SafetyKind { Pause, Resume, Skip, Soften }

/// <summary>安全牌。不记是谁按的：发起者一律写成 Desk.Anyone。</summary>
public sealed record SafetyEvent(SafetyKind Kind) : GameEvent;

/// <summary>投票的开始与结束。每个人投了什么只在房主的内存里，这里只有总数。</summary>
public sealed record VoteEvent(string VoteId, string Title, List<string> Options) : GameEvent
{
    /// <summary>各选项的票数；为空表示还在投</summary>
    public List<int>? Counts { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Cancelled { get; init; }
    [JsonIgnore] public bool Open => Counts is null && !Cancelled;
}

/// <summary>桌面工具的共用计算。</summary>
public static class Desk
{
    /// <summary>安全牌事件的发起者，不对应任何座位</summary>
    public const string Anyone = "table";
    public const int MaxPins = 200, WallWidth = 4000, WallHeight = 3000;

    /// <summary>不影响剧情的事件：撤回时保留，“换个说法”时跳过。</summary>
    public static bool Aside(GameEvent e) => e is WallEvent or VoteEvent or SafetyEvent or HouseRuleEvent or MemoryEvent;

    /// <summary>上次洗牌之后抽出的牌。</summary>
    public static List<string> Drawn(IEnumerable<GameEvent> live, string tableId)
    {
        var drawn = new List<string>();
        foreach (var e in live.OfType<DrawEvent>().Where(e => e.TableId == tableId))
        {
            if (e.Shuffled) drawn.Clear();
            if (e.Text.Length > 0) drawn.Add(e.Text);
        }
        return drawn;
    }

    public static bool Same(Visibility a, Visibility b) => a.IsPublic == b.IsPublic && a.IsKp == b.IsKp && a.Seats.SequenceEqual(b.Seats);

    /// <summary>两者都能看到的范围；没有共同的玩家时为空。</summary>
    public static Visibility? Meet(Visibility a, Visibility b)
    {
        if (a.IsPublic) return b;
        if (b.IsPublic) return a;
        if (a.IsKp || b.IsKp) return Visibility.Kp;
        var both = a.Seats.Where(b.Seats.Contains).ToArray();
        return both.Length > 0 ? Visibility.For(both) : null;
    }

    /// <summary>撤回 from 及之后的事件时要保留的：线索墙、投票和安全牌。线索被撤回后，钉着它的卡不再保留。</summary>
    public static List<GameEvent> Kept(IReadOnlyList<GameEvent> live, int from)
    {
        var sources = live.Where(e => e.Seq < from).Select(e => e switch { ClueEvent c => c.ClueId, HandoutEvent h => h.HandoutId, _ => "" }).ToHashSet();
        // 回忆随剧情撤回，但真人删掉的不能因此又冒出来
        return [.. live.Where(e => e.Seq >= from && Aside(e) && e is not MemoryEvent { Removed: false } && (e is not WallEvent { Pin.Ref: { } id } || sources.Contains(id)))];
    }

    public static string Name(SafetyKind k) => k switch { SafetyKind.Pause => "暂停", SafetyKind.Resume => "继续", SafetyKind.Skip => "跳过", _ => "淡化" };

    /// <summary>写给模型的说明。只要求换方向，不提是谁。</summary>
    public static string ForKp(SafetyKind k) => k switch
    {
        SafetyKind.Pause => "有人需要暂停，先停下来",
        SafetyKind.Resume => "可以继续了。不要提起或追问刚才为什么暂停",
        SafetyKind.Skip => "跳过当前这段内容：立刻换到之后的场景，不再描述它，也不要提起或追问原因",
        _ => "淡化当前这段内容：一两句话带过，不写细节，之后也照此处理，不要提起或追问原因",
    };

    public static string Text(VoteEvent v) => v.Cancelled ? $"投票“{v.Title}”已取消" : v.Counts is not { } n ? $"开始投票“{v.Title}”：{string.Join('、', v.Options)}"
        : $"投票“{v.Title}”结果：{string.Join('、', v.Options.Select((o, i) => $"{o} {n[i]} 票"))}";

    public static string Text(DrawEvent d) => d.Text.Length == 0 ? $"“{d.Title}”重新洗牌" : $"{d.Title}：{d.Text}{(d.Roll is { } r ? $"（{r.Expr} = {r.Total}）" : "")}{(d.Shuffled ? "（抽完后重新洗牌）" : "")}";

    /// <summary>墙上的推理。结果只含这个视角看得见的。</summary>
    public static string? Notes(GameState s)
    {
        string Title(string id) => s.Pins.Find(p => p.Pin!.Id == id)?.Pin!.Title ?? "";
        var notes = s.Pins.Select(p => p.Pin!).Where(p => p.Kind == PinKind.Note && p.Text.Length > 0).Select(p => $"- {(p.Title.Length > 0 ? $"{p.Title}：" : "")}{p.Text}")
            .Concat(s.Links.Select(l => l.Link!).Where(l => l.Text.Length > 0).Select(l => $"- {Title(l.From)} — {Title(l.To)}：{l.Text}")).TakeLast(20).ToList();
        return notes.Count > 0 ? string.Join('\n', notes) : null;
    }

    /// <summary>本局的安全边界，写进主持人和 AI 队友的提示词。</summary>
    public static string Limits(string lines, string veils)
    {
        static string One(string s) => string.Join('、', s.Split(['\n', '、', '，', ',', ';', '；'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        var (l, v) = (One(lines), One(veils));
        if (l.Length + v.Length == 0) return "";
        return $"# 安全边界\n这是玩家事先约定的，优先于模组和其他要求，不要在故事里提起这些约定。{(l.Length > 0 ? $"\n- 绝不出现，也不要暗示：{l}" : "")}{(v.Length > 0 ? $"\n- 只能淡化处理，一笔带过、不写细节：{v}" : "")}";
    }
}
