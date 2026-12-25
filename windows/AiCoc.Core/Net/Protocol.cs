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
public abstract record GuestMsg
{
    public const int Version = 4;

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
