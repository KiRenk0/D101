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

public sealed class GameState
{
    public required IReadOnlyList<GameEvent> Events { get; init; }
    public required List<Seat> Seats { get; init; }
    public Dictionary<string, Status> Status { get; } = [];
    public Scene? Scene { get; set; }
    public List<ClueEvent> Clues { get; } = [];
    [JsonIgnore] public List<HandoutEvent> Handouts { get; } = [];
    public Combat? Combat { get; set; }
    /// <summary>全队公共物品</summary>
    public List<BagItem> Stash { get; set; } = [];
    /// <summary>这一局的全部地图，键为地图编号</summary>
    [JsonIgnore] public Dictionary<string, MapState> Maps { get; } = [];
    /// <summary>当前展开的地图；空串表示没有</summary>
    [JsonIgnore] public string ActiveMap { get; set; } = "";
    [JsonIgnore] public MapState? Board => Maps.GetValueOrDefault(ActiveMap);
    /// <summary>进度钟的最新事件，是否公开看 Vis</summary>
    [JsonIgnore] public List<ClockEvent> Clocks { get; } = [];
    /// <summary>线索墙上的卡和连线，各自的最新事件</summary>
    [JsonIgnore] public List<WallEvent> Pins { get; } = [];
    [JsonIgnore] public List<WallEvent> Links { get; } = [];
    /// <summary>有人按了“暂停”</summary>
    [JsonIgnore] public bool Paused { get; set; }
    /// <summary>正在进行的投票</summary>
    [JsonIgnore] public VoteEvent? Vote { get; set; }
    /// <summary>正在等玩家决定的裁定，每个座位最多一条</summary>
    [JsonIgnore] public List<RulingEvent> Rulings { get; } = [];
    [JsonIgnore] public Dictionary<string, RulingNoteEvent> RulingNotes { get; } = [];
    /// <summary>本桌的规矩</summary>
    [JsonIgnore] public List<HouseRuleEvent> HouseRules { get; } = [];
    /// <summary>正在分头行动；没有时为空</summary>
    [JsonIgnore] public SplitEvent? Split { get; set; }
    /// <summary>每个座位所在的场景。分头行动时各组不同</summary>
    [JsonIgnore] public Dictionary<string, Scene> SeatScenes { get; } = [];
    public PartyGroup? GroupOf(string seatId) => Split?.Groups.Find(g => g.Seats.Contains(seatId));
    [JsonIgnore] public PartyGroup? FocusGroup => Split is { } x ? x.Groups.Find(g => g.Id == x.Focus) : null;
    /// <summary>两个人在同一处；没有分头行动时总是</summary>
    public bool Together(string a, string b) => Split is null || GroupOf(a) is { } g && g.Seats.Contains(b);
    /// <summary>主持人镜头所在的场景</summary>
    [JsonIgnore] public Scene? SceneNow => FocusGroup is { Seats: [var first, ..] } ? SeatScenes.GetValueOrDefault(first) : Scene;
    /// <summary>共同回忆</summary>
    [JsonIgnore] public List<MemoryEvent> Memories { get; } = [];
    /// <summary>还没兑现和已经兑现的后果，只有 KP 的状态里有</summary>
    [JsonIgnore] public List<ConsequenceEvent> Consequences { get; } = [];
    [JsonIgnore] public List<StandingEvent> Standings { get; } = [];
    /// <summary>没有地图时记下的物件</summary>
    [JsonIgnore] public List<PropEvent> Props { get; } = [];
    /// <summary>还没用掉的配合，键见 BoostEvent.Key</summary>
    [JsonIgnore] public Dictionary<string, BoostEvent> Boosts { get; } = [];
    /// <summary>故事里过去的总时数</summary>
    [JsonIgnore] public int Hours { get; set; }
    [JsonIgnore] public List<PlaceEvent> Places { get; } = [];
    [JsonIgnore] public List<RouteEvent> Routes { get; } = [];
    /// <summary>全队所在地点的编号</summary>
    [JsonIgnore] public string? Here { get; set; }
    [JsonIgnore] public List<Project> Projects { get; } = [];
    /// <summary>各座位的空闲时间用到了哪个时刻</summary>
    [JsonIgnore] public Dictionary<string, int> Spent { get; } = [];
    [JsonIgnore] public List<BaseEvent> Bases { get; } = [];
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
        var s = new GameState { Events = Live(log), Seats = [.. seats], LastSeq = log.Count > 0 ? log[^1].Seq : 0, First = log.Count > 0 ? log[0].Id : null };
        foreach (var seat in s.Seats)
            if (seat.Character is { } c) s.Status[seat.Id] = Core.Status.Initial(c);
        foreach (var ev in s.Events)
        {
            switch (ev)
            {
                case StatusEvent e:
                    if (s.Status.TryGetValue(e.SeatId, out var cur)) s.Status[e.SeatId] = e.Set.Apply(cur);
                    break;
                case SceneEvent e:
                    s.Scene = new(e.Title, e.Description, e.Time);
                    foreach (var id in e.Vis.IsPublic ? s.Seats.Select(x => x.Id) : e.Vis.Seats) {
                        s.SeatScenes[id] = s.Scene;
                        // 换了地方，之前的配合就不算了
                        s.Boosts.Remove(BoostEvent.KeyOf(id, false));
                        s.Boosts.Remove(BoostEvent.KeyOf(id, true));
                    }
                    break;
                case ClueEvent e:
                    s.Clues.RemoveAll(c => c.ClueId == e.ClueId);
                    s.Clues.Add(e);
                    break;
                case HandoutEvent e:
                    s.Handouts.RemoveAll(h => h.HandoutId == e.HandoutId);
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
                    Put(s.Clocks, e, x => x.Clock.Id == e.Clock.Id, e.Removed);
                    break;
                case WallEvent { Pin: { } pin } e:
                    Put(s.Pins, e, x => x.Pin!.Id == pin.Id);
                    break;
                case WallEvent { Link: { } link } e:
                    Put(s.Links, e, x => x.Link!.Id == link.Id);
                    break;
                case WallEvent { Removed: { } id }:
                    s.Pins.RemoveAll(x => x.Pin!.Id == id);
                    s.Links.RemoveAll(x => x.Link!.Id == id || x.Link.From == id || x.Link.To == id);
                    break;
                case SafetyEvent { Kind: SafetyKind.Pause or SafetyKind.Resume } e:
                    s.Paused = e.Kind == SafetyKind.Pause;
                    break;
                case VoteEvent e:
                    if (e.Open) s.Vote = e;
                    else if (s.Vote?.VoteId == e.VoteId) s.Vote = null;
                    break;
                case RulingEvent e:
                    Put(s.Rulings, e, x => x.SeatId == e.SeatId);
                    break;
                case RulingNoteEvent e:
                    s.RulingNotes[e.RulingId] = e;
                    break;
                case RulingAnswerEvent e:
                    s.Rulings.RemoveAll(x => x.RulingId == e.RulingId);
                    break;
                // 重新写了行动，就是改了主意
                case MessageEvent { Channel: Channel.Action } e:
                    s.Rulings.RemoveAll(x => x.SeatId == e.By);
                    break;
                case SplitEvent e:
                    s.Split = e.Groups.Count > 0 ? e : null;
                    break;
                case MemoryEvent e:
                    Put(s.Memories, e, x => x.Memory.Id == e.Memory.Id, e.Removed);
                    break;
                case PropEvent e:
                    Put(s.Props, e, x => x.Prop.Id == e.Prop.Id, e.Removed);
                    break;
                case BoostEvent e:
                    if (e.Used) s.Boosts.Remove(e.Key);
                    else s.Boosts[e.Key] = e;
                    break;
                case TimeEvent e:
                    s.Hours = e.Hours;
                    break;
                case PlaceEvent e:
                    Put(s.Places, e, x => x.Item.Id == e.Item.Id, e.Removed);
                    break;
                case RouteEvent e:
                    Put(s.Routes, e, x => x.Item.Id == e.Item.Id, e.Removed);
                    break;
                case TravelEvent e:
                    s.Here = e.PlaceId;
                    break;
                case DowntimeEvent e:
                    s.Spent[e.SeatId] = e.Until;
                    if (e.Item is { } project) Put(s.Projects, project, x => x.Id == project.Id, project.Need == 0);
                    break;
                case BaseEvent e:
                    Put(s.Bases, e, x => x.Item.Id == e.Item.Id, e.Removed);
                    break;
                case ConsequenceEvent e:
                    Put(s.Consequences, e, x => x.Item.Id == e.Item.Id, e.Removed);
                    break;
                case StandingEvent e:
                    Put(s.Standings, e, x => x.Item.Id == e.Item.Id, e.Removed);
                    break;
                case HouseRuleEvent e:
                    Put(s.HouseRules, e, x => x.RuleId == e.RuleId, e.Removed);
                    break;
                case SummaryEvent e:
                    s.Summary = new(e.UpToSeq, e.Text);
                    break;
                case SeatEvent e:
                    var i = s.Seats.FindIndex(x => x.Id == e.Seat.Id);
                    var old = i < 0 ? null : s.Seats[i];
                    if (e.Removed)
                    {
                        if (i >= 0) s.Seats.RemoveAt(i);
                        s.Rulings.RemoveAll(x => x.SeatId == e.Seat.Id);
                        break;
                    }
                    if (i >= 0) s.Seats[i] = e.Seat;
                    else s.Seats.Add(e.Seat);
                    if (e.Seat.Character is { } c && old?.Character?.Id != c.Id)
                    {
                        s.Status[e.Seat.Id] = Core.Status.Initial(c);
                        // 之前的空闲时间不属于新来的人
                        s.Spent[e.Seat.Id] = s.Hours;
                    }
                    break;
            }
        }
        return s;
    }

    /// <summary>
    /// 某座位可以收到的日志。玩家设备和 AI 队友的上下文都必须经过这里。
    /// 摘要和 AI 助理对话可能含模组内幕，不论标记为何，一律只给 KP。
    /// </summary>
    public static List<GameEvent> Visible(IEnumerable<GameEvent> log, string viewer) =>
        viewer == Seat.KpId ? [.. log] : [.. log.Where(e => e is not (SummaryEvent or AssistantEvent or RulingNoteEvent or ConsequenceEvent) && e.Vis.CanSee(viewer))];

    /// <summary>某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到，已经被 Visible 挡下。</summary>
    public static IEnumerable<GameEvent> WithMaps(IEnumerable<GameEvent> log, string viewer, int after = 0)
    {
        var all = log as IReadOnlyCollection<GameEvent> ?? [.. log];
        var seen = Visible(all, viewer).Where(e => e.Seq > after);
        return viewer == Seat.KpId ? seen : seen.Concat(MapFog.Party(all, after)).OrderBy(e => e.Seq);
    }

    /// <summary>发往玩家设备的日志只能由这里产生。</summary>
    public static List<GameEvent> ForDevice(IEnumerable<GameEvent> log, string viewer, int after = 0) =>
        [.. WithMaps(log, viewer, after).Select(e => e switch
        {
            SeatEvent x => x with { Seat = x.Seat.PublicFor(viewer) },
            CombatEvent x when x.Combat is not null => x with { Combat = x.Combat.PublicFor(viewer) },
            StatusEvent x when x.SeatId != viewer => x with { Set = x.Set with { Ticked = null, Skills = null, Items = null, Bag = null, Ammo = null, Rpg = x.Set.Rpg is { } r ? r with { Resources = [] } : null } },
            _ => e,
        })];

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
