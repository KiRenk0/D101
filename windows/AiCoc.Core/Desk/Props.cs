using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>物件挡不挡路。Move 挡路但看得过去，Sight 两样都挡。</summary>
[JsonConverter(typeof(CamelEnum<PropBlock>))]
public enum PropBlock { None, Move, Sight }

/// <summary>地图上的棋子其实是一件东西，如推车、柜子、油灯。</summary>
/// <param name="State">现在的样子，如 翻倒、打开、已损坏</param>
public sealed record MapProp(PropBlock Block = PropBlock.None, string State = "");

/// <summary>没有地图时记下的物件，属于某个场景。</summary>
public sealed record SceneProp(string Id, string Name, string Place, string State);
public sealed record PropEvent(SceneProp Prop) : GameEvent
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Removed { get; init; }
}

/// <summary>帮忙、引开注意、掩护。</summary>
[JsonConverter(typeof(CamelEnum<BoostKind>))]
public enum BoostKind { Help, Distract, Cover }

/// <summary>有人帮了 SeatId 一把，用在接下来的一次检定（掩护则是接下来的一次攻击）上。</summary>
public sealed record BoostEvent(string SeatId, string From, BoostKind Kind, string How) : GameEvent
{
    /// <summary>已经用掉</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Used { get; init; }

    /// <summary>掩护和其他配合用在不同的地方，可以同时有</summary>
    [JsonIgnore] public string Key => KeyOf(SeatId, Kind == BoostKind.Cover);
    public static string KeyOf(string seatId, bool cover) => cover ? $"{seatId}/cover" : seatId;

    public static string Name(BoostKind k) => k switch { BoostKind.Help => "帮忙", BoostKind.Distract => "引开注意", _ => "掩护" };
    /// <summary>各规则怎样算。通用规则没有统一算法，由主持人决定。</summary>
    public static string Effect(RuleSystem s, BoostKind k) => (s, k) switch
    {
        (RuleSystem.Coc7, BoostKind.Cover) => "对其射击时给射手 1 颗惩罚骰",
        (RuleSystem.Dnd5e, BoostKind.Cover) => "下一次受到攻击时护甲等级 +2",
        (RuleSystem.Cpred, BoostKind.Cover) => "攻击者要先打穿掩体或换个位置",
        (RuleSystem.Coc7, _) => "下一次检定奖励骰 +1", (RuleSystem.Dnd5e, _) => "下一次检定有优势", (RuleSystem.Cpred, _) => "下一次检定 +1",
        _ => "请酌情给加值",
    };
    public string Text(Func<string, string> who, RuleSystem s) => Used ? $"{who(SeatId)}用上了{who(From)}的{Name(Kind)}" : $"{who(From)}为{who(SeatId)}{Name(Kind)}：{How}（{Effect(s, Kind)}）";
}
