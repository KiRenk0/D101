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
[JsonDerivedType(typeof(ItemMsg), "item")]
[JsonDerivedType(typeof(TokenMsg), "token")]
[JsonDerivedType(typeof(PointMsg), "point")]
[JsonDerivedType(typeof(WallMsg), "wall")]
[JsonDerivedType(typeof(SafetyMsg), "safety")]
[JsonDerivedType(typeof(BallotMsg), "ballot")]
public abstract record GuestMsg
{
    public const int Version = 7;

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
public sealed record SayMsg(Channel Channel, string Text, bool Secret = false) : GuestMsg
{
    public override void Validate() => Need(Channel is Channel.Say or Channel.Action or Channel.Ooc && Filled(Text, 4000));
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
public sealed record ReadyMsg(bool Ready) : GuestMsg;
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
[JsonDerivedType(typeof(PointedMsg), "point")]
[JsonDerivedType(typeof(TimerMsg), "timer")]
[JsonDerivedType(typeof(BallotsMsg), "ballots")]
[JsonDerivedType(typeof(ErrorMsg), "error")]
public abstract record HostMsg;
public sealed record WaitMsg : HostMsg;
public sealed record DeniedMsg(string Reason) : HostMsg;
public sealed record LobbyMsg(string Title, List<OpenSeat> Seats, RuleSystem System = default) : HostMsg;
public sealed record WelcomeMsg(string Title, string SeatId, string Token, List<Seat> Seats, int From, List<GameEvent> Events, bool Busy, RuleSystem System = default, CheckExtra? Check = null, [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] List<string>? Ready = null) : HostMsg;
public sealed record EventsMsg(List<GameEvent> Events) : HostMsg;
public sealed record DraftMsg(Draft? Draft) : HostMsg;
public sealed record BusyMsg(bool Busy) : HostMsg;
public sealed record GateMsg(GateInfo Gate) : HostMsg;
public sealed record GateDoneMsg(string Id) : HostMsg;
public sealed record ReadyStateMsg(List<string> Ready) : HostMsg;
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
