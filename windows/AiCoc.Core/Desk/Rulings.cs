using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>主持人对一个打算的说明，等玩家决定。</summary>
/// <param name="Goal">玩家想达到什么</param>
public sealed record RulingEvent(string RulingId, string SeatId, string Goal) : GameEvent
{
    /// <summary>检定的说明；空表示不用掷骰，只有代价</summary>
    public string Check { get; init; } = "";
    /// <summary>角色能预见的代价</summary>
    public string Risk { get; init; } = "";
}

/// <summary>同一次裁定里只有 KP 知道的部分，可见范围由 Stamp 强制。</summary>
public sealed record RulingNoteEvent(string RulingId) : GameEvent
{
    /// <summary>照做时交给 request_check 的参数；空表示不用掷骰</summary>
    public JsonObject? Roll { get; init; }
    /// <summary>失败时会怎样</summary>
    public string Fail { get; init; } = "";
}

[JsonConverter(typeof(CamelEnum<RulingChoice>))]
public enum RulingChoice { Do, Help, Drop }

/// <summary>玩家的决定。改口不用单独回答，重新写一条行动就算。</summary>
public sealed record RulingAnswerEvent(string RulingId, string SeatId, RulingChoice Choice) : GameEvent
{
    /// <summary>想请谁帮忙，座位编号</summary>
    public string? Helper { get; init; }
}

/// <summary>本桌的一条规矩，所有人可见。撤回剧情时保留。</summary>
public sealed record HouseRuleEvent(string RuleId, string Text) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}

public static class Rulings
{
    public static string Text(RulingAnswerEvent e, Func<string, string> who) => e.Choice switch
    {
        RulingChoice.Do => "决定照做", RulingChoice.Help => $"想请{who(e.Helper ?? "")}帮忙", _ => "决定不这样做",
    };
}
