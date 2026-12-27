using System.Text.Json;
using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>公开、仅 KP，或指定座位（KP 始终可见）。</summary>
[JsonConverter(typeof(VisibilityConverter))]
public sealed class Visibility
{
    public static readonly Visibility Public = new([]);
    public static readonly Visibility Kp = new([]);

    private Visibility(IReadOnlyList<string> seats) => Seats = seats;
    public static Visibility For(params IEnumerable<string> seats) => new([.. seats]);

    public IReadOnlyList<string> Seats { get; }
    public bool IsPublic => ReferenceEquals(this, Public);
    public bool IsKp => ReferenceEquals(this, Kp);

    public bool CanSee(string viewer) => viewer == Seat.KpId || IsPublic || (!IsKp && Seats.Contains(viewer));
}

public sealed class VisibilityConverter : JsonConverter<Visibility>
{
    public override Visibility Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String)
            return reader.GetString() switch { "public" => Visibility.Public, "kp" => Visibility.Kp, _ => throw new JsonException("未知的可见范围") };
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object || !doc.RootElement.TryGetProperty("seats", out var seats) || seats.ValueKind != JsonValueKind.Array)
            throw new JsonException("未知的可见范围");
        return Visibility.For(seats.EnumerateArray().Select(x => x.GetString() ?? "").ToArray());
    }

    public override void Write(Utf8JsonWriter writer, Visibility value, JsonSerializerOptions options)
    {
        if (value.IsPublic) writer.WriteStringValue("public");
        else if (value.IsKp) writer.WriteStringValue("kp");
        else
        {
            writer.WriteStartObject();
            writer.WriteStartArray("seats");
            foreach (var s in value.Seats) writer.WriteStringValue(s);
            writer.WriteEndArray();
            writer.WriteEndObject();
        }
    }
}

[JsonConverter(typeof(CamelEnum<Control>))]
public enum Control { Local, Remote, Ai }

[JsonConverter(typeof(CamelEnum<Channel>))]
public enum Channel { Narration, Npc, Say, Action, Ooc }

public sealed record Seat
{
    public const string KpId = "kp";
    public const string SpectatorId = "spectator";
    public required string Id { get; init; }
    public required string Name { get; init; }
    public Control Control { get; init; }
    /// <summary>调查员座位在入座后必有；KP 座位没有</summary>
    public Character? Character { get; init; }

    [JsonIgnore] public string DisplayName => Character?.Name ?? Name;

    /// <summary>队友只能看到公开信息；自己的卡完整保留。</summary>
    public Seat PublicFor(string viewer) => Id == viewer || Character is null ? this : this with
    {
        Character = Character with { PlayerName = "", Residence = "", Birthplace = "", Skills = [], Weapons = [], Items = [], Bag = null, CarryMax = null, Cash = "", Backstory = "", Persona = null, Settled = null, Rpg = Character.Rpg is { } r ? new() { Origin = r.Origin, Level = r.Level, Armor = r.Armor, HeadArmor = r.HeadArmor } : null },
    };
}

public sealed record Combatant(
    string Id,
    string Name,
    int Dex,
    string? SeatId = null,
    int? Hp = null,
    int? HpMax = null,
    int? Armor = null,
    int? HeadArmor = null,
    string? Injury = null,
    List<string>? Conditions = null,
    Dictionary<string, int>? ConditionRounds = null)
{
    /// <summary>非 KP 视角下隐藏敌人的精确生命与护甲，仅保留伤势等级。</summary>
    public Combatant PublicFor(string viewer)
    {
        if (viewer == Seat.KpId || SeatId is not null) return this;
        if (Hp is null && HpMax is null && Armor is null && HeadArmor is null) return this;
        var injury = Hp is { } h && HpMax is { } m && m > 0 ? Rules.EnemyInjury(h, m) : Injury;
        return this with { Hp = null, HpMax = null, Armor = null, HeadArmor = null, Injury = injury };
    }
}

public sealed record Combat(int Round, int Turn, IReadOnlyList<Combatant> Order)
{
    public Combat PublicFor(string viewer) => viewer == Seat.KpId ? this : this with { Order = [.. Order.Select(x => x.PublicFor(viewer))] };
}
public sealed record Scene(string Title, string Description, string? Time);
public sealed record Summary(int UpToSeq, string Text);

/// <summary>状态变化，只含有改动的字段。</summary>
public sealed record StatusPatch
{
    public int? Hp { get; init; }
    public int? Mp { get; init; }
    public int? San { get; init; }
    public int? Luck { get; init; }
    public bool? MajorWound { get; init; }
    public LifeState? Life { get; init; }
    public Sanity? Sanity { get; init; }
    public int? DayStartSan { get; init; }
    public int? SanLostToday { get; init; }
    public List<string>? Conditions { get; init; }
    public Dictionary<string, int>? ConditionRounds { get; init; }
    public Dictionary<string, int>? Ammo { get; init; }
    public Dictionary<string, int>? Skills { get; init; }
    public List<string>? Ticked { get; init; }
    public List<string>? Items { get; init; }
    /// <summary>空列表表示物品细节已清空，以 Items 为准</summary>
    public List<BagItem>? Bag { get; init; }
    public RpgState? Rpg { get; init; }

    /// <summary>别人也看得到的那部分状态，会合时补发。技能、成长、物品等只属于本人，不在里面。</summary>
    public static StatusPatch Shown(Status s) => new()
    {
        Hp = s.Hp, Mp = s.Mp, San = s.San, Luck = s.Luck, MajorWound = s.MajorWound, Life = s.Life, Sanity = s.Sanity,
        DayStartSan = s.DayStartSan, SanLostToday = s.SanLostToday, Conditions = s.Conditions, ConditionRounds = s.ConditionRounds ?? [], Rpg = s.Rpg,
    };

    public Status Apply(Status s) => s with
    {
        Hp = Hp ?? s.Hp, Mp = Mp ?? s.Mp, San = San ?? s.San, Luck = Luck ?? s.Luck,
        MajorWound = MajorWound ?? s.MajorWound, Life = Life ?? s.Life, Sanity = Sanity ?? s.Sanity,
        DayStartSan = DayStartSan ?? s.DayStartSan, SanLostToday = SanLostToday ?? s.SanLostToday,
        Conditions = Conditions ?? s.Conditions,
        ConditionRounds = ConditionRounds is null ? s.ConditionRounds : ConditionRounds.Count == 0 ? null : ConditionRounds,
        Ammo = Ammo is null ? s.Ammo : Ammo.Count == 0 ? null : Ammo,
        Skills = Skills ?? s.Skills, Ticked = Ticked ?? s.Ticked, Items = Items ?? s.Items, Rpg = Rpg ?? s.Rpg,
        // 只有文字的旧事件：沿用原有细节，再按文字对齐
        Bag = Bag is { Count: > 0 } ? Bag : Bag is not null || s.Bag is null ? null : Items is null ? s.Bag : Backpack.Write(Backpack.Of(Items, s.Bag)).Bag,
    };

    /// <summary>写入新的物品清单。</summary>
    public StatusPatch Carrying(Status s, IReadOnlyList<BagItem> list)
    {
        var (items, bag) = Backpack.Write(list);
        return this with { Items = items, Bag = bag ?? (s.Bag is null ? null : []) };
    }
}

[JsonPolymorphic(TypeDiscriminatorPropertyName = "type")]
[JsonDerivedType(typeof(MessageEvent), "message")]
[JsonDerivedType(typeof(RollEvent), "roll")]
[JsonDerivedType(typeof(CheckEvent), "check")]
[JsonDerivedType(typeof(TestEvent), "test")]
[JsonDerivedType(typeof(SanEvent), "san")]
[JsonDerivedType(typeof(StatusEvent), "status")]
[JsonDerivedType(typeof(ClueEvent), "clue")]
[JsonDerivedType(typeof(HandoutEvent), "handout")]
[JsonDerivedType(typeof(SceneEvent), "scene")]
[JsonDerivedType(typeof(CombatEvent), "combat")]
[JsonDerivedType(typeof(StashEvent), "stash")]
[JsonDerivedType(typeof(MapEvent), "map")]
[JsonDerivedType(typeof(ClockEvent), "clock")]
[JsonDerivedType(typeof(DrawEvent), "draw")]
[JsonDerivedType(typeof(WallEvent), "wall")]
[JsonDerivedType(typeof(SafetyEvent), "safety")]
[JsonDerivedType(typeof(VoteEvent), "vote")]
[JsonDerivedType(typeof(RulingEvent), "ruling")]
[JsonDerivedType(typeof(RulingNoteEvent), "rulingNote")]
[JsonDerivedType(typeof(RulingAnswerEvent), "rulingAnswer")]
[JsonDerivedType(typeof(HouseRuleEvent), "houseRule")]
[JsonDerivedType(typeof(SplitEvent), "split")]
[JsonDerivedType(typeof(MemoryEvent), "memory")]
[JsonDerivedType(typeof(ConsequenceEvent), "consequence")]
[JsonDerivedType(typeof(StandingEvent), "standing")]
[JsonDerivedType(typeof(PropEvent), "prop")]
[JsonDerivedType(typeof(BoostEvent), "boost")]
[JsonDerivedType(typeof(TimeEvent), "time")]
[JsonDerivedType(typeof(PlaceEvent), "place")]
[JsonDerivedType(typeof(RouteEvent), "route")]
[JsonDerivedType(typeof(TravelEvent), "travel")]
[JsonDerivedType(typeof(DowntimeEvent), "downtime")]
[JsonDerivedType(typeof(BaseEvent), "base")]
[JsonDerivedType(typeof(SummaryEvent), "summary")]
[JsonDerivedType(typeof(AssistantEvent), "assistant")]
[JsonDerivedType(typeof(SeatEvent), "seat")]
[JsonDerivedType(typeof(RetractEvent), "retract")]
public abstract record GameEvent
{
    public string Id { get; init; } = "";
    public int Seq { get; init; }
    public long Ts { get; init; }
    /// <summary>发起者座位</summary>
    public string By { get; init; } = Seat.KpId;
    public Visibility Vis { get; init; } = Visibility.Public;
}

public sealed record MessageEvent(Channel Channel, string Speaker, string Text) : GameEvent;
public sealed record RollEvent(string Label, DiceResult Result) : GameEvent;
public sealed record CheckEvent(string CheckId, string? SeatId, string Name, string SkillName, CheckResult Result) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Pushed { get; init; }
    /// <summary>规则自动触发的检定，不能孤注一掷</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Final { get; init; }
    public int? LuckSpent { get; init; }
    public string? Reason { get; init; }
}
public sealed record SanEvent(string SeatId, string Reason, string Expr, SanResult Result) : GameEvent;
public sealed record StatusEvent(string SeatId, StatusPatch Set, string Note) : GameEvent;
public sealed record ClueEvent(string ClueId, string Title, string Text) : GameEvent;
public sealed record HandoutEvent(string HandoutId, string Title, string Caption, string Image) : GameEvent;
public sealed record SceneEvent(string Title, string Description, string? Time = null) : GameEvent;
public sealed record CombatEvent(Combat? Combat, string? Note = null) : GameEvent;
/// <summary>全队公共物品的完整清单，所有人可见。</summary>
public sealed record StashEvent(List<BagItem> Items, string Note) : GameEvent;
public sealed record SummaryEvent(int UpToSeq, string Text) : GameEvent;
/// <param name="Role">user 或 assistant</param>
public sealed record AssistantEvent(string Role, string Text) : GameEvent;
public sealed record SeatEvent(Seat Seat) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}
/// <summary>作废从 FromSeq 起、到本事件之前的全部事件。日志只追加，联机端才能同步撤回。</summary>
public sealed record RetractEvent(int FromSeq) : GameEvent;

/// <summary>只追加列表的 O(1) 只读快照切片，保证历史 GameState.Events 不可变。</summary>
internal sealed class ListSlice<T>(List<T> source, int count) : IReadOnlyList<T>
{
    public int Count => count;
    public T this[int index] => (uint)index < (uint)count ? source[index] : throw new ArgumentOutOfRangeException(nameof(index));
    public IEnumerator<T> GetEnumerator()
    {
        for (var i = 0; i < count; i++) yield return source[i];
    }
    System.Collections.IEnumerator System.Collections.IEnumerable.GetEnumerator() => GetEnumerator();
}

public sealed class GameState
{
    public required IReadOnlyList<GameEvent> Events { get; init; }
    public required List<Seat> Seats { get; init; }
    public Dictionary<string, Status> Status { get; internal init; } = [];
    public Scene? Scene { get; set; }
    public List<ClueEvent> Clues { get; internal init; } = [];
    [JsonIgnore] public List<HandoutEvent> Handouts { get; internal init; } = [];
    public Combat? Combat { get; set; }
    /// <summary>全队公共物品</summary>
    public List<BagItem> Stash { get; set; } = [];
    /// <summary>这一局的全部地图，键为地图编号</summary>
    [JsonIgnore] public Dictionary<string, MapState> Maps { get; internal init; } = [];
    /// <summary>当前展开的地图；空串表示没有</summary>
    [JsonIgnore] public string ActiveMap { get; set; } = "";
    [JsonIgnore] public MapState? Board => Maps.GetValueOrDefault(ActiveMap);
    /// <summary>进度钟的最新事件，是否公开看 Vis</summary>
    [JsonIgnore] public List<ClockEvent> Clocks { get; internal init; } = [];
    /// <summary>线索墙上的卡和连线，各自的最新事件</summary>
    [JsonIgnore] public List<WallEvent> Pins { get; internal init; } = [];
    [JsonIgnore] public List<WallEvent> Links { get; internal init; } = [];
    /// <summary>有人按了“暂停”</summary>
    [JsonIgnore] public bool Paused { get; set; }
    /// <summary>正在进行的投票</summary>
    [JsonIgnore] public VoteEvent? Vote { get; set; }
    /// <summary>正在等玩家决定的裁定，每个座位最多一条</summary>
    [JsonIgnore] public List<RulingEvent> Rulings { get; internal init; } = [];
    [JsonIgnore] public Dictionary<string, RulingNoteEvent> RulingNotes { get; internal init; } = [];
    /// <summary>本桌的规矩</summary>
    [JsonIgnore] public List<HouseRuleEvent> HouseRules { get; internal init; } = [];
    /// <summary>正在分头行动；没有时为空</summary>
    [JsonIgnore] public SplitEvent? Split { get; set; }
    /// <summary>每个座位所在的场景。分头行动时各组不同</summary>
    [JsonIgnore] public Dictionary<string, Scene> SeatScenes { get; internal init; } = [];
    public PartyGroup? GroupOf(string seatId) => Split?.Groups.Find(g => g.Seats.Contains(seatId));
    [JsonIgnore] public PartyGroup? FocusGroup => Split is { } x ? x.Groups.Find(g => g.Id == x.Focus) : null;
    /// <summary>两个人在同一处；没有分头行动时总是</summary>
    public bool Together(string a, string b) => Split is null || GroupOf(a) is { } g && g.Seats.Contains(b);
    /// <summary>主持人镜头所在的场景</summary>
    [JsonIgnore] public Scene? SceneNow => FocusGroup is { Seats: [var first, ..] } ? SeatScenes.GetValueOrDefault(first) : Scene;
    /// <summary>共同回忆</summary>
    [JsonIgnore] public List<MemoryEvent> Memories { get; internal init; } = [];
    /// <summary>还没兑现和已经兑现的后果，只有 KP 的状态里有</summary>
    [JsonIgnore] public List<ConsequenceEvent> Consequences { get; internal init; } = [];
    [JsonIgnore] public List<StandingEvent> Standings { get; internal init; } = [];
    /// <summary>没有地图时记下的物件</summary>
    [JsonIgnore] public List<PropEvent> Props { get; internal init; } = [];
    /// <summary>还没用掉的配合，键见 BoostEvent.Key</summary>
    [JsonIgnore] public Dictionary<string, BoostEvent> Boosts { get; internal init; } = [];
    /// <summary>故事里过去的总时数</summary>
    [JsonIgnore] public int Hours { get; set; }
    [JsonIgnore] public List<PlaceEvent> Places { get; internal init; } = [];
    [JsonIgnore] public List<RouteEvent> Routes { get; internal init; } = [];
    /// <summary>全队所在地点的编号</summary>
    [JsonIgnore] public string? Here { get; set; }
    [JsonIgnore] public List<Project> Projects { get; internal init; } = [];
    /// <summary>各座位的空闲时间用到了哪个时刻</summary>
    [JsonIgnore] public Dictionary<string, int> Spent { get; internal init; } = [];
    [JsonIgnore] public List<BaseEvent> Bases { get; internal init; } = [];
    private string? _story;
    /// <summary>这一局属于哪个故事：第一条记录的编号；分支沿用原来那局的</summary>
    [JsonIgnore] public string? Story { get => _story ?? First; set => _story = value; }
    /// <summary>日志里最早的那一条，即使后来撤回了也不变</summary>
    [JsonIgnore] public string? First { get; init; }
    public Summary? Summary { get; set; }
    public int LastSeq { get; init; }
}

/// <summary>一局游戏就是一份只追加的事件日志，当前状态由日志推出。</summary>
public static class GameLog
{
    /// <summary>去掉已撤回的事件。</summary>
    public static List<GameEvent> Live(IEnumerable<GameEvent> log)
    {
        var result = new List<GameEvent>();
        foreach (var e in log)
        {
            if (e is RetractEvent r)
                while (result.Count > 0 && result[^1].Seq >= r.FromSeq) result.RemoveAt(result.Count - 1);
            else result.Add(e);
        }
        return result;
    }

    private static void Put<T>(List<T> list, T item, Predicate<T> same, bool remove = false)
    {
        var i = list.FindIndex(same);
        if (remove) list.RemoveAll(same);
        else if (i >= 0) list[i] = item;
        else list.Add(item);
    }

    public static GameState Replay(IEnumerable<Seat> seats, IReadOnlyList<GameEvent> log)
    {
        var live = Live(log);
        var s = new GameState { Events = live, Seats = [.. seats], LastSeq = log.Count > 0 ? log[^1].Seq : 0, First = log.Count > 0 ? log[0].Id : null };
        foreach (var seat in s.Seats)
            if (seat.Character is { } c) s.Status[seat.Id] = Core.Status.Initial(c);
        var clueIdx = new Dictionary<string, int>();
        var handoutIdx = new Dictionary<string, int>();
        var clockIdx = new Dictionary<string, int>();
        var pinIdx = new Dictionary<string, int>();
        var linkIdx = new Dictionary<string, int>();
        var rulingIdx = new Dictionary<string, int>();
        var memIdx = new Dictionary<string, int>();
        var propIdx = new Dictionary<string, int>();
        var placeIdx = new Dictionary<string, int>();
        var routeIdx = new Dictionary<string, int>();
        var projectIdx = new Dictionary<string, int>();
        var baseIdx = new Dictionary<string, int>();
        var consIdx = new Dictionary<string, int>();
        var standIdx = new Dictionary<string, int>();
        var hrIdx = new Dictionary<string, int>();
        var seatIdx = new Dictionary<string, int>();
        for (var k = 0; k < s.Seats.Count; k++) seatIdx[s.Seats[k].Id] = k;
        foreach (var ev in live)
            ApplyOne(s, ev, clueIdx, handoutIdx, clockIdx, pinIdx, linkIdx, rulingIdx, memIdx, propIdx, placeIdx, routeIdx, projectIdx, baseIdx, consIdx, standIdx, hrIdx, seatIdx);
        return s;
    }

    /// <summary>O(1) Copy-On-Write 增量推进状态。若 added 含撤回事件则返回 null，调用方回退全量重放。</summary>
    internal static GameState? Advance(GameState prev, IReadOnlyList<GameEvent> liveEventsSlice, IReadOnlyList<GameEvent> added, int lastSeq, string? firstId = null)
    {
        if (added.Count == 0) return prev;
        for (var i = 0; i < added.Count; i++)
            if (added[i] is RetractEvent) return null;

        bool touchSeats = false, touchStatus = false, touchClues = false, touchHandouts = false, touchMaps = false;
        bool touchClocks = false, touchPins = false, touchLinks = false, touchRulings = false, touchRulingNotes = false;
        bool touchHouseRules = false, touchSeatScenes = false, touchMemories = false, touchCons = false, touchStandings = false;
        bool touchProps = false, touchBoosts = false, touchPlaces = false, touchRoutes = false, touchProjects = false;
        bool touchSpent = false, touchBases = false;

        for (var i = 0; i < added.Count; i++)
        {
            switch (added[i])
            {
                case StatusEvent: touchStatus = true; break;
                case SceneEvent: touchSeatScenes = true; touchBoosts = true; break;
                case ClueEvent: touchClues = true; break;
                case HandoutEvent: touchHandouts = true; break;
                case MapEvent: touchMaps = true; break;
                case ClockEvent: touchClocks = true; break;
                case WallEvent w:
                    if (w.Pin is not null) touchPins = true;
                    if (w.Link is not null) touchLinks = true;
                    if (w.Removed is not null) { touchPins = true; touchLinks = true; }
                    break;
                case RulingEvent or RulingAnswerEvent or MessageEvent { Channel: Channel.Action }: touchRulings = true; break;
                case RulingNoteEvent: touchRulingNotes = true; break;
                case MemoryEvent: touchMemories = true; break;
                case PropEvent: touchProps = true; break;
                case BoostEvent: touchBoosts = true; break;
                case PlaceEvent: touchPlaces = true; break;
                case RouteEvent: touchRoutes = true; break;
                case DowntimeEvent d:
                    touchSpent = true;
                    if (d.Item is not null) touchProjects = true;
                    break;
                case BaseEvent: touchBases = true; break;
                case ConsequenceEvent: touchCons = true; break;
                case StandingEvent: touchStandings = true; break;
                case HouseRuleEvent: touchHouseRules = true; break;
                case SeatEvent:
                    touchSeats = true; touchStatus = true; touchRulings = true; touchSpent = true;
                    break;
            }
        }

        var s = new GameState
        {
            Events = liveEventsSlice,
            Seats = touchSeats ? [.. prev.Seats] : prev.Seats,
            Status = touchStatus ? new(prev.Status) : prev.Status,
            Scene = prev.Scene,
            Clues = touchClues ? [.. prev.Clues] : prev.Clues,
            Handouts = touchHandouts ? [.. prev.Handouts] : prev.Handouts,
            Combat = prev.Combat,
            Stash = prev.Stash,
            Maps = touchMaps ? new(prev.Maps) : prev.Maps,
            ActiveMap = prev.ActiveMap,
            Clocks = touchClocks ? [.. prev.Clocks] : prev.Clocks,
            Pins = touchPins ? [.. prev.Pins] : prev.Pins,
            Links = touchLinks ? [.. prev.Links] : prev.Links,
            Paused = prev.Paused,
            Vote = prev.Vote,
            Rulings = touchRulings ? [.. prev.Rulings] : prev.Rulings,
            RulingNotes = touchRulingNotes ? new(prev.RulingNotes) : prev.RulingNotes,
            HouseRules = touchHouseRules ? [.. prev.HouseRules] : prev.HouseRules,
            Split = prev.Split,
            SeatScenes = touchSeatScenes ? new(prev.SeatScenes) : prev.SeatScenes,
            Memories = touchMemories ? [.. prev.Memories] : prev.Memories,
            Consequences = touchCons ? [.. prev.Consequences] : prev.Consequences,
            Standings = touchStandings ? [.. prev.Standings] : prev.Standings,
            Props = touchProps ? [.. prev.Props] : prev.Props,
            Boosts = touchBoosts ? new(prev.Boosts) : prev.Boosts,
            Hours = prev.Hours,
            Places = touchPlaces ? [.. prev.Places] : prev.Places,
            Routes = touchRoutes ? [.. prev.Routes] : prev.Routes,
            Here = prev.Here,
            Projects = touchProjects ? [.. prev.Projects] : prev.Projects,
            Spent = touchSpent ? new(prev.Spent) : prev.Spent,
            Bases = touchBases ? [.. prev.Bases] : prev.Bases,
            First = prev.First ?? firstId ?? (added.Count > 0 ? added[0].Id : null),
            Summary = prev.Summary,
            LastSeq = lastSeq,
        };
        if (prev.Story != prev.First) s.Story = prev.Story;
        for (var i = 0; i < added.Count; i++) ApplyOne(s, added[i]);
        return s;
    }

    private static void PutIndexed<T>(List<T> list, Dictionary<string, int>? idx, string key, T item, Predicate<T> same, bool remove = false)
    {
        if (idx is null)
        {
            Put(list, item, same, remove);
            return;
        }
        if (remove)
        {
            if (idx.TryGetValue(key, out var at))
            {
                list.RemoveAt(at);
                idx.Remove(key);
                // Reindex trailing elements only on removal (rare)
                foreach (var k in idx.Keys.ToList())
                    if (idx[k] > at) idx[k]--;
            }
            return;
        }
        if (idx.TryGetValue(key, out var i)) list[i] = item;
        else
        {
            idx[key] = list.Count;
            list.Add(item);
        }
    }

    private static void ApplyOne(
        GameState s, GameEvent ev,
        Dictionary<string, int>? clueIdx = null, Dictionary<string, int>? handoutIdx = null,
        Dictionary<string, int>? clockIdx = null, Dictionary<string, int>? pinIdx = null, Dictionary<string, int>? linkIdx = null,
        Dictionary<string, int>? rulingIdx = null, Dictionary<string, int>? memIdx = null, Dictionary<string, int>? propIdx = null,
        Dictionary<string, int>? placeIdx = null, Dictionary<string, int>? routeIdx = null, Dictionary<string, int>? projectIdx = null,
        Dictionary<string, int>? baseIdx = null, Dictionary<string, int>? consIdx = null, Dictionary<string, int>? standIdx = null,
        Dictionary<string, int>? hrIdx = null, Dictionary<string, int>? seatIdx = null)
    {
        switch (ev)
        {
            case StatusEvent e:
                if (s.Status.TryGetValue(e.SeatId, out var cur)) s.Status[e.SeatId] = e.Set.Apply(cur);
                break;
            case SceneEvent e:
                s.Scene = new(e.Title, e.Description, e.Time);
                if (e.Vis.IsPublic)
                {
                    for (var j = 0; j < s.Seats.Count; j++)
                    {
                        var id = s.Seats[j].Id;
                        s.SeatScenes[id] = s.Scene;
                        s.Boosts.Remove(BoostEvent.KeyOf(id, false));
                        s.Boosts.Remove(BoostEvent.KeyOf(id, true));
                    }
                }
                else
                {
                    foreach (var id in e.Vis.Seats)
                    {
                        s.SeatScenes[id] = s.Scene;
                        s.Boosts.Remove(BoostEvent.KeyOf(id, false));
                        s.Boosts.Remove(BoostEvent.KeyOf(id, true));
                    }
                }
                break;
            case ClueEvent e:
                if (clueIdx is not null && clueIdx.TryGetValue(e.ClueId, out var ci))
                {
                    s.Clues.RemoveAt(ci);
                    foreach (var k in clueIdx.Keys.ToList())
                        if (clueIdx[k] > ci) clueIdx[k]--;
                }
                else if (clueIdx is null) s.Clues.RemoveAll(c => c.ClueId == e.ClueId);
                if (clueIdx is not null) clueIdx[e.ClueId] = s.Clues.Count;
                s.Clues.Add(e);
                break;
            case HandoutEvent e:
                if (handoutIdx is not null && handoutIdx.TryGetValue(e.HandoutId, out var hi))
                {
                    s.Handouts.RemoveAt(hi);
                    foreach (var k in handoutIdx.Keys.ToList())
                        if (handoutIdx[k] > hi) handoutIdx[k]--;
                }
                else if (handoutIdx is null) s.Handouts.RemoveAll(h => h.HandoutId == e.HandoutId);
                if (handoutIdx is not null) handoutIdx[e.HandoutId] = s.Handouts.Count;
                s.Handouts.Add(e);
                break;
            case CombatEvent e:
                s.Combat = e.Combat;
                break;
            case StashEvent e:
                s.Stash = e.Items;
                break;
            case MapEvent e:
                if (e.MapId.Length > 0) s.Maps[e.MapId] = MapState.Apply(s.Maps.GetValueOrDefault(e.MapId), e);
                if (e.Active || e.MapId.Length == 0) s.ActiveMap = e.MapId;
                break;
            case ClockEvent e:
                PutIndexed(s.Clocks, clockIdx, e.Clock.Id, e, x => x.Clock.Id == e.Clock.Id, e.Removed);
                break;
            case WallEvent { Pin: { } pin } e:
                PutIndexed(s.Pins, pinIdx, pin.Id, e, x => x.Pin!.Id == pin.Id);
                break;
            case WallEvent { Link: { } link } e:
                PutIndexed(s.Links, linkIdx, link.Id, e, x => x.Link!.Id == link.Id);
                break;
            case WallEvent { Removed: { } id }:
                s.Pins.RemoveAll(x => x.Pin!.Id == id);
                s.Links.RemoveAll(x => x.Link!.Id == id || x.Link.From == id || x.Link.To == id);
                if (pinIdx is not null)
                {
                    pinIdx.Clear();
                    for (var j = 0; j < s.Pins.Count; j++) pinIdx[s.Pins[j].Pin!.Id] = j;
                }
                if (linkIdx is not null)
                {
                    linkIdx.Clear();
                    for (var j = 0; j < s.Links.Count; j++) linkIdx[s.Links[j].Link!.Id] = j;
                }
                break;
            case SafetyEvent { Kind: SafetyKind.Pause or SafetyKind.Resume } e:
                s.Paused = e.Kind == SafetyKind.Pause;
                break;
            case VoteEvent e:
                if (e.Open) s.Vote = e;
                else if (s.Vote?.VoteId == e.VoteId) s.Vote = null;
                break;
            case RulingEvent e:
                PutIndexed(s.Rulings, rulingIdx, e.SeatId, e, x => x.SeatId == e.SeatId);
                break;
            case RulingNoteEvent e:
                s.RulingNotes[e.RulingId] = e;
                break;
            case RulingAnswerEvent e:
                s.Rulings.RemoveAll(x => x.RulingId == e.RulingId);
                if (rulingIdx is not null)
                {
                    rulingIdx.Clear();
                    for (var j = 0; j < s.Rulings.Count; j++) rulingIdx[s.Rulings[j].SeatId] = j;
                }
                break;
            case MessageEvent { Channel: Channel.Action } e:
                if (rulingIdx is not null) PutIndexed(s.Rulings, rulingIdx, e.By, null!, x => x.SeatId == e.By, remove: true);
                else s.Rulings.RemoveAll(x => x.SeatId == e.By);
                break;
            case SplitEvent e:
                s.Split = e.Groups.Count > 0 ? e : null;
                break;
            case MemoryEvent e:
                PutIndexed(s.Memories, memIdx, e.Memory.Id, e, x => x.Memory.Id == e.Memory.Id, e.Removed);
                break;
            case PropEvent e:
                PutIndexed(s.Props, propIdx, e.Prop.Id, e, x => x.Prop.Id == e.Prop.Id, e.Removed);
                break;
            case BoostEvent e:
                if (e.Used) s.Boosts.Remove(e.Key);
                else s.Boosts[e.Key] = e;
                break;
            case TimeEvent e:
                s.Hours = e.Hours;
                break;
            case PlaceEvent e:
                PutIndexed(s.Places, placeIdx, e.Item.Id, e, x => x.Item.Id == e.Item.Id, e.Removed);
                break;
            case RouteEvent e:
                PutIndexed(s.Routes, routeIdx, e.Item.Id, e, x => x.Item.Id == e.Item.Id, e.Removed);
                break;
            case TravelEvent e:
                s.Here = e.PlaceId;
                break;
            case DowntimeEvent e:
                s.Spent[e.SeatId] = e.Until;
                if (e.Item is { } project) PutIndexed(s.Projects, projectIdx, project.Id, project, x => x.Id == project.Id, project.Need == 0);
                break;
            case BaseEvent e:
                PutIndexed(s.Bases, baseIdx, e.Item.Id, e, x => x.Item.Id == e.Item.Id, e.Removed);
                break;
            case ConsequenceEvent e:
                PutIndexed(s.Consequences, consIdx, e.Item.Id, e, x => x.Item.Id == e.Item.Id, e.Removed);
                break;
            case StandingEvent e:
                PutIndexed(s.Standings, standIdx, e.Item.Id, e, x => x.Item.Id == e.Item.Id, e.Removed);
                break;
            case HouseRuleEvent e:
                PutIndexed(s.HouseRules, hrIdx, e.RuleId, e, x => x.RuleId == e.RuleId, e.Removed);
                break;
            case SummaryEvent e:
                s.Summary = new(e.UpToSeq, e.Text);
                break;
            case SeatEvent e:
                var i = seatIdx is not null ? (seatIdx.TryGetValue(e.Seat.Id, out var si) ? si : -1) : s.Seats.FindIndex(x => x.Id == e.Seat.Id);
                var old = i < 0 ? null : s.Seats[i];
                if (e.Removed)
                {
                    if (i >= 0)
                    {
                        s.Seats.RemoveAt(i);
                        if (seatIdx is not null)
                        {
                            seatIdx.Remove(e.Seat.Id);
                            foreach (var k in seatIdx.Keys.ToList())
                                if (seatIdx[k] > i) seatIdx[k]--;
                        }
                    }
                    if (rulingIdx is not null) PutIndexed(s.Rulings, rulingIdx, e.Seat.Id, null!, x => x.SeatId == e.Seat.Id, remove: true);
                    else s.Rulings.RemoveAll(x => x.SeatId == e.Seat.Id);
                    break;
                }
                if (i >= 0) s.Seats[i] = e.Seat;
                else
                {
                    if (seatIdx is not null) seatIdx[e.Seat.Id] = s.Seats.Count;
                    s.Seats.Add(e.Seat);
                }
                if (e.Seat.Character is { } c && old?.Character?.Id != c.Id)
                {
                    s.Status[e.Seat.Id] = Core.Status.Initial(c);
                    s.Spent[e.Seat.Id] = s.Hours;
                }
                break;
        }
    }

    /// <summary>
    /// 某座位可以收到的日志。玩家设备和 AI 队友的上下文都必须经过这里。
    /// 摘要和 AI 助理对话可能含模组内幕，不论标记为何，一律只给 KP。
    /// </summary>
    /// <summary>某事件对 viewer 是否可见（不含地图）。</summary>
    internal static bool IsVisible(GameEvent e, string viewer) =>
        viewer == Seat.KpId || (e is not (SummaryEvent or AssistantEvent or RulingNoteEvent or ConsequenceEvent) && e.Vis.CanSee(viewer));

    /// <summary>利用 seq 单调递增二分定位首个 Seq > after 的下标。</summary>
    internal static int FirstAfter(IReadOnlyList<GameEvent> log, int after)
    {
        if (after <= 0) return 0;
        int lo = 0, hi = log.Count;
        while (lo < hi)
        {
            var mid = (lo + hi) >>> 1;
            if (log[mid].Seq <= after) lo = mid + 1;
            else hi = mid;
        }
        return lo;
    }

    public static List<GameEvent> Visible(IEnumerable<GameEvent> log, string viewer) =>
        viewer == Seat.KpId ? [.. log] : [.. log.Where(e => IsVisible(e, viewer))];

    /// <summary>某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到，已经被 Visible 挡下。</summary>
    public static List<GameEvent> WithMaps(IEnumerable<GameEvent> log, string viewer, int after = 0)
    {
        var all = log as IReadOnlyList<GameEvent> ?? [.. log];
        var start = FirstAfter(all, after);
        if (viewer == Seat.KpId)
        {
            if (start == 0) return [.. all];
            var slice = new List<GameEvent>(all.Count - start);
            for (var i = start; i < all.Count; i++) slice.Add(all[i]);
            return slice;
        }
        var seen = new List<GameEvent>();
        for (var i = start; i < all.Count; i++)
            if (IsVisible(all[i], viewer)) seen.Add(all[i]);
        var maps = MapFog.Party(all, after);
        if (maps.Count == 0) return seen;
        seen.Capacity = seen.Count + maps.Count;
        foreach (var m in maps) seen.Add(m);
        seen.Sort(static (a, b) => a.Seq.CompareTo(b.Seq));
        return seen;
    }

    internal static GameEvent SanitizeForDevice(GameEvent e, string viewer) => e switch
    {
        SeatEvent x => x with { Seat = x.Seat.PublicFor(viewer) },
        CombatEvent x when x.Combat is not null => x with { Combat = x.Combat.PublicFor(viewer) },
        StatusEvent x when x.SeatId != viewer => x with { Set = x.Set with { Ticked = null, Skills = null, Items = null, Bag = null, Ammo = null, Rpg = x.Set.Rpg is { } r ? r with { Resources = [] } : null } },
        _ => e,
    };

    /// <summary>发往玩家设备的日志只能由这里产生。</summary>
    public static List<GameEvent> ForDevice(IEnumerable<GameEvent> log, string viewer, int after = 0) =>
        [.. WithMaps(log, viewer, after).Select(e => SanitizeForDevice(e, viewer))];

    /// <summary>复用增量 MapFogTracker 生成发往玩家设备的增量日志。</summary>
    internal static List<GameEvent> ForDevice(IReadOnlyList<GameEvent> log, string viewer, int after, MapFogTracker? tracker)
    {
        if (tracker is null || viewer == Seat.KpId) return ForDevice(log, viewer, after);
        tracker.Feed(log);
        var start = FirstAfter(log, after);
        var seen = new List<GameEvent>();
        for (var i = start; i < log.Count; i++)
            if (IsVisible(log[i], viewer)) seen.Add(SanitizeForDevice(log[i], viewer));
        var maps = tracker.After(after);
        if (maps.Count == 0) return seen;
        seen.Capacity = seen.Count + maps.Count;
        foreach (var m in maps) seen.Add(m);
        seen.Sort(static (a, b) => a.Seq.CompareTo(b.Seq));
        return seen;
    }

    /// <summary>给事件编号。摘要、助理对话和地图强制为仅 KP 可见。</summary>
    public static GameEvent Stamp(int lastSeq, GameEvent body, string by, Visibility? vis = null, long? ts = null, string? id = null) => body with
    {
        Id = id ?? Guid.NewGuid().ToString(),
        Seq = lastSeq + 1,
        Ts = ts ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
        By = by,
        Vis = body is SummaryEvent or AssistantEvent or MapEvent or RulingNoteEvent or ConsequenceEvent ? Visibility.Kp : vis ?? Visibility.Public,
    };
}
