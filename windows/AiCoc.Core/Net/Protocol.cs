using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using AiCoc.Core.Engine;

namespace AiCoc.Core.Net;

// 与 Android 端通用的联机消息。改动这里要同时改 Kotlin 版，并提高 Version。

[JsonPolymorphic(TypeDiscriminatorPropertyName = "t")]
[JsonDerivedType(typeof(JoinMsg), "join")]
[JsonDerivedType(typeof(SitMsg), "seat")]
[JsonDerivedType(typeof(SpectateMsg), "spectate")]
[JsonDerivedType(typeof(SayMsg), "say")]
[JsonDerivedType(typeof(CheckMsg), "check")]
[JsonDerivedType(typeof(RollMsg), "roll")]
[JsonDerivedType(typeof(PushMsg), "push")]
[JsonDerivedType(typeof(AnswerMsg), "gate")]
[JsonDerivedType(typeof(AdvanceMsg), "advance")]
[JsonDerivedType(typeof(ReadyMsg), "ready")]
[JsonDerivedType(typeof(HoldMsg), "hold")]
[JsonDerivedType(typeof(InviteMsg), "invite")]
[JsonDerivedType(typeof(RulingMsg), "ruling")]
[JsonDerivedType(typeof(PonderMsg), "ponder")]
[JsonDerivedType(typeof(ShareMsg), "share")]
[JsonDerivedType(typeof(MemoryMsg), "memory")]
[JsonDerivedType(typeof(TalkMsg), "talk")]
[JsonDerivedType(typeof(BaseMsg), "base")]
[JsonDerivedType(typeof(ItemMsg), "item")]
[JsonDerivedType(typeof(TokenMsg), "token")]
[JsonDerivedType(typeof(PointMsg), "point")]
[JsonDerivedType(typeof(WallMsg), "wall")]
[JsonDerivedType(typeof(SafetyMsg), "safety")]
[JsonDerivedType(typeof(BallotMsg), "ballot")]
public abstract record GuestMsg
{
    public const int Version = 14;

    /// <summary>检查来自网络的内容，不合要求时抛出 CocException。</summary>
    public virtual void Validate() { }

    protected static void Need(bool ok)
    {
        if (!ok) throw new CocException("房主无法识别这次操作");
    }
    protected static bool Filled(string? s, int max) => !string.IsNullOrWhiteSpace(s) && s.Length <= max;
}
public sealed record JoinMsg(int V, string Code, string Name, string? Token = null, int LastSeq = 0) : GuestMsg
{
    public override void Validate() => Need(V == Version && Code is { Length: <= 20 } && Filled(Name, 40) && LastSeq >= 0);
}
public sealed record SitMsg(string SeatId, Character? Character = null) : GuestMsg
{
    public override void Validate()
    {
        Need(Filled(SeatId, 80));
        Character?.Validated();
    }
}
/// <param name="To">只说给这些座位听</param>
public sealed record SayMsg(Channel Channel, string Text, bool Secret = false, [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] List<string>? To = null) : GuestMsg
{
    public override void Validate() => Need((To is null || (To.Count <= 8 && To.All(x => Filled(x, 80)))) && Channel is Channel.Say or Channel.Action or Channel.Ooc && Filled(Text, 4000));
}
/// <summary>玩家主动检定时的附加选择，COC 不用。</summary>
/// <param name="Advantage">D&amp;D：1 优势，-1 劣势</param>
/// <param name="Luck">赛博朋克：花费的幸运点</param>
/// <param name="Dice">通用规则的检定骰</param>
/// <param name="Low">通用规则：掷低于数值为成功</param>
public sealed record CheckExtra(int Advantage = 0, int Luck = 0, string? Dice = null, bool Low = false);
public sealed record CheckMsg(string Skill, CheckExtra? Extra = null) : GuestMsg
{
    public override void Validate() => Need(Filled(Skill, 40) && (Extra is null || (Extra.Advantage is >= -1 and <= 1 && Extra.Luck is >= 0 and <= 10 && Extra.Dice is null or { Length: <= 40 })));
}
public sealed record RollMsg(string Expr) : GuestMsg
{
    public override void Validate() => Need(Filled(Expr, 100));
}
public sealed record PushMsg(string CheckId, string How) : GuestMsg
{
    public override void Validate() => Need(Filled(CheckId, 80) && How is { Length: <= 4000 });
}
public sealed record AnswerMsg(string Id, bool Ok) : GuestMsg;
public sealed record AdvanceMsg : GuestMsg;
public sealed record SpectateMsg : GuestMsg;
/// <summary>轮到大家说话时，各人的表态：说完了、这轮让过、还要补充。</summary>
[JsonConverter(typeof(CamelEnum<Stance>))]
public enum Stance { Done, Pass, More }
/// <param name="As">空表示收回表态</param>
public sealed record ReadyMsg(Stance? As = null) : GuestMsg;
/// <summary>喊“等等”，或收回。</summary>
public sealed record HoldMsg(bool On) : GuestMsg;
/// <summary>请主持人问问某人。不显示是谁提的。</summary>
public sealed record InviteMsg(string SeatId) : GuestMsg
{
    public override void Validate() => Need(Filled(SeatId, 80));
}
/// <summary>回答主持人的裁定。</summary>
/// <param name="Helper">想请谁帮忙，座位编号</param>
public sealed record RulingMsg(string RulingId, RulingChoice Choice, string? Helper = null) : GuestMsg
{
    public override void Validate() => Need(Filled(RulingId, 80) && Helper is null or { Length: <= 80 });
}
/// <summary>把只有自己这边知道的一条内容告诉大家。</summary>
public sealed record ShareMsg(string EventId) : GuestMsg
{
    public override void Validate() => Need(Filled(EventId, 80));
}
/// <summary>休整时找一名 AI 同伴聊天。</summary>
public sealed record TalkMsg(string SeatId, string Text) : GuestMsg
{
    public override void Validate() => Need(Filled(SeatId, 80) && Filled(Text, 2000));
}
/// <summary>在据点存取自己的物品。</summary>
/// <param name="Action">store 或 take</param>
/// <param name="Base">据点编号</param>
/// <param name="Item">物品编号或名称</param>
public sealed record BaseMsg(string Action, string Base, string Item, int? Count = null) : GuestMsg
{
    public override void Validate() => Need(Action is "store" or "take" && Filled(Base, 80) && Filled(Item, 210) && Count is null or (>= 1 and <= Backpack.MaxCount));

    internal JsonObject ToArgs(string seatId)
    {
        var o = new JsonObject { ["character"] = seatId, ["action"] = Action, ["name"] = Base, ["item"] = Item };
        if (Count is { } n) o["count"] = n;
        return o;
    }
}
/// <summary>核对共同回忆，含义同 remember 动作。只能动自己看得见的。</summary>
/// <param name="Present">当时在场的座位</param>
public sealed record MemoryMsg(string Action, string? Id = null, MemoryKind? Kind = null, string? Text = null, List<string>? Present = null, string? Due = null, int? DueDays = null) : GuestMsg
{
    public override void Validate() => Need(DueDays is null or (>= 1 and <= 3650) && Due is null or { Length: <= 40 } && Filled(Action, 20) && Id is null or { Length: <= 80 } && Text is null or { Length: <= Memories.MaxText } && (Present is null || (Present.Count <= 8 && Present.All(x => Filled(x, 80)))));

    internal JsonObject ToArgs(string seatId)
    {
        var o = new JsonObject { ["seat"] = seatId, ["action"] = Action };
        if (Id is not null) o["id"] = Id;
        if (Kind is { } k) o["kind"] = k.ToString();
        if (Text is not null) o["text"] = Text;
        if (Due is not null) o["due"] = Due;
        if (DueDays is { } days) o["due_days"] = days;
        if (Present is not null) o["present"] = new JsonArray([.. Present.Select(x => (JsonNode)x)]);
        return o;
    }
}
/// <summary>请房主代为想几条行动灵感；Off 为不用想了。</summary>
public sealed record PonderMsg(bool Off = false) : GuestMsg;
/// <summary>移动自己的棋子，由房主检查路线和移动力。</summary>
public sealed record TokenMsg(string To) : GuestMsg
{
    public override void Validate() => Cell.Parse(To ?? "");
}
/// <summary>在地图上指一下某个格子。</summary>
public sealed record PointMsg(string At) : GuestMsg
{
    public override void Validate() => Cell.Parse(At ?? "");
}
/// <summary>改动线索墙，含义同 wall 动作。只能动自己看得见的卡。</summary>
public sealed record WallMsg(string Action) : GuestMsg
{
    public string? Id { get; init; }
    public PinKind? Kind { get; init; }
    /// <summary>线索或手书的编号</summary>
    public string? Ref { get; init; }
    public string? Title { get; init; }
    public string? Text { get; init; }
    public int? X { get; init; }
    public int? Y { get; init; }
    public string? From { get; init; }
    public string? To { get; init; }
    public bool Secret { get; init; }

    public override void Validate()
    {
        static bool Short(string? s, int max) => s is null || s.Length <= max;
        if (!Short(Action, 20) || !Short(Id, 80) || !Short(Ref, 80) || !Short(Title, 80) || !Short(Text, 500) || !Short(From, 80) || !Short(To, 80)) throw new CocException("房主无法识别这次操作");
    }

    /// <summary>换成 wall 动作的参数。</summary>
    internal JsonObject ToArgs(string seatId)
    {
        var o = new JsonObject { ["seat"] = seatId, ["action"] = Action, ["secret"] = Secret };
        foreach (var (key, value) in new[] { ("id", Id), ("kind", Kind?.ToString()), ("ref", Ref), ("title", Title), ("text", Text), ("from", From), ("to", To) })
            if (value is not null) o[key] = value;
        if (X is { } x) o["x"] = x;
        if (Y is { } y) o["y"] = y;
        return o;
    }
}
/// <summary>按安全牌。旁观者也可以；房主不记录是谁。</summary>
public sealed record SafetyMsg(SafetyKind Kind) : GuestMsg;
/// <summary>投票，结束前可以改投。</summary>
public sealed record BallotMsg(string VoteId, int Option) : GuestMsg;
/// <summary>整理自己的物品。含义同 move_item 动作，但不能凭空增加物品或改动名称和数量。</summary>
/// <param name="Item">物品编号或名称</param>
/// <param name="To">转交对象的座位编号</param>
/// <param name="Container">放进哪个容器；空表示取出来</param>
/// <param name="Detail">edit 时的新内容，只取分类、说明、重量和容器设置</param>
public sealed record ItemMsg(string Action, string Item, int? Count = null, string? To = null, string? Container = null, bool Secret = false, BagItem? Detail = null) : GuestMsg
{
    public static readonly string[] Allowed = ["use", "drop", "give", "stash", "take", "equip", "unequip", "store", "edit"];
    public override void Validate() => Need(Allowed.Contains(Action) && Filled(Item, 210) && Count is null or (>= 1 and <= Backpack.MaxCount) && To is null or { Length: <= 80 }
        && Container is null or { Length: <= 210 } && (Action == "edit") == (Detail is not null) && (Detail is null || Backpack.Valid(Detail)));

    /// <summary>换成 move_item 动作的参数。</summary>
    internal JsonObject ToArgs(string seatId)
    {
        var args = new JsonObject { ["character"] = seatId, ["action"] = Action, ["item"] = Item, ["secret"] = Secret };
        if (Count is { } n) args["count"] = n;
        if (To is { } to) args["to"] = to;
        if (Container is { } box) args["container"] = box;
        if (Detail is { } d)
        {
            (args["name"], args["count"], args["kind"], args["note"]) = (d.Name, d.Count, d.Kind.ToString(), d.Note ?? "");
            (args["weight"], args["capacity"], args["is_container"]) = (d.Weight is { } w ? w : "", d.Capacity is { } c ? c : "", d.Container);
        }
        return args;
    }
}

[JsonConverter(typeof(CamelEnum<GateKind>))]
public enum GateKind { Roll, Luck }

/// <summary>等待某位真人玩家确认掷骰或花费幸运。</summary>
public sealed record GateInfo(string Id, string SeatId, GateKind Kind, string Text, int? Cost = null);

public sealed record SeatCard(string Name, string Occupation);
/// <param name="Character">房主已指定角色时才有；没有则由加入者自带</param>
public sealed record OpenSeat(string Id, string Name, SeatCard? Character = null);

[JsonPolymorphic(TypeDiscriminatorPropertyName = "t")]
[JsonDerivedType(typeof(WaitMsg), "wait")]
[JsonDerivedType(typeof(DeniedMsg), "denied")]
[JsonDerivedType(typeof(LobbyMsg), "lobby")]
[JsonDerivedType(typeof(WelcomeMsg), "welcome")]
[JsonDerivedType(typeof(EventsMsg), "events")]
[JsonDerivedType(typeof(DraftMsg), "draft")]
[JsonDerivedType(typeof(BusyMsg), "busy")]
[JsonDerivedType(typeof(GateMsg), "gate")]
[JsonDerivedType(typeof(GateDoneMsg), "gateDone")]
[JsonDerivedType(typeof(ReadyStateMsg), "ready")]
[JsonDerivedType(typeof(HeldMsg), "held")]
[JsonDerivedType(typeof(IdeasMsg), "ideas")]
[JsonDerivedType(typeof(PointedMsg), "point")]
[JsonDerivedType(typeof(TimerMsg), "timer")]
[JsonDerivedType(typeof(BallotsMsg), "ballots")]
[JsonDerivedType(typeof(ErrorMsg), "error")]
public abstract record HostMsg;
public sealed record WaitMsg : HostMsg;
public sealed record DeniedMsg(string Reason) : HostMsg;
public sealed record LobbyMsg(string Title, List<OpenSeat> Seats, RuleSystem System = default) : HostMsg;
public sealed record WelcomeMsg(string Title, string SeatId, string Token, List<Seat> Seats, int From, List<GameEvent> Events, bool Busy, RuleSystem System = default, CheckExtra? Check = null, [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Dictionary<string, Stance>? Ready = null) : HostMsg;
public sealed record EventsMsg(List<GameEvent> Events) : HostMsg;
public sealed record DraftMsg(Draft? Draft) : HostMsg;
public sealed record BusyMsg(bool Busy) : HostMsg;
public sealed record GateMsg(GateInfo Gate) : HostMsg;
public sealed record GateDoneMsg(string Id) : HostMsg;
/// <summary>各座位的表态；没有表态的不列出。</summary>
public sealed record ReadyStateMsg(Dictionary<string, Stance> Ready) : HostMsg;
/// <summary>只发给本人的行动灵感。</summary>
/// <param name="Left">这次开桌还能请求几次，0 表示不能用</param>
public sealed record IdeasMsg(List<string> Items, bool Pondering, int Left) : HostMsg;
/// <summary>谁喊了“等等”；空表示没有。</summary>
public sealed record HeldMsg(string? SeatId) : HostMsg;
/// <summary>有人在地图上指了某个格子，只显示几秒。</summary>
public sealed record PointedMsg(string Name, string At) : HostMsg;
/// <summary>现实时间的倒计时。发剩余秒数而不是时刻，各设备的钟不必一致。0 表示停止。</summary>
public sealed record TimerMsg(string Title, int Seconds) : HostMsg;
/// <summary>正在进行的投票已有几人投过，共几人。</summary>
public sealed record BallotsMsg(string VoteId, int Count, int Total) : HostMsg;
public sealed record ErrorMsg(string Text) : HostMsg;

/// <summary>二维码里的房间链接，手机扫码后直接打开加入页。</summary>
public sealed partial record RoomLink(string Host, int Port, string Code)
{
    [GeneratedRegex(@"^[\w.-]+\z")] private static partial Regex HostName();

    public override string ToString() => $"aicoc://join?host={Uri.EscapeDataString(Host)}&port={Port}&code={Uri.EscapeDataString(Code)}";

    public static RoomLink? Parse(string s)
    {
        if (!Uri.TryCreate(s.Trim(), UriKind.Absolute, out var u) || u.Scheme != "aicoc" || u.Host != "join") return null;
        var q = u.Query.TrimStart('?').Split('&').Select(p => p.Split('=', 2)).Where(p => p.Length == 2).GroupBy(p => p[0]).ToDictionary(g => g.Key, g => Uri.UnescapeDataString(g.First()[1]));
        return q.TryGetValue("host", out var host) && HostName().IsMatch(host) && int.TryParse(q.GetValueOrDefault("port"), out var port) && port is > 0 and < 65536
            ? new(host, port, q.GetValueOrDefault("code", "")) : null;
    }
}
