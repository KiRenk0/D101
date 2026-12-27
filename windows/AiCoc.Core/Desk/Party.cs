namespace AiCoc.Core;

/// <summary>分头行动时的一组人。名字所有人都看得到。</summary>
public sealed record PartyGroup(string Id, string Title, List<string> Seats);

/// <summary>队伍怎样分组、镜头在哪一组。Groups 为空表示会合。</summary>
public sealed record SplitEvent(List<PartyGroup> Groups, string Focus) : GameEvent
{
    public string Note { get; init; } = "";
}

/// <summary>分头行动时谁能看到什么。所有写入都经过这里，不靠主持人自己记得保密。</summary>
public static class Party
{
    /// <summary>公开的剧情内容收窄到发生地那一组；场外发言、投票、安全牌等不变。</summary>
    /// <param name="by">写入者；KP 写的算在镜头所在的那组</param>
    public static GameEvent Scoped(GameState s, GameEvent e, string by)
    {
        if (s.Split is null || !e.Vis.IsPublic) return e;
        var seat = e switch
        {
            MessageEvent { Channel: Channel.Ooc } => null,
            CheckEvent x => x.SeatId ?? by, TestEvent x => x.SeatId ?? by, SanEvent x => x.SeatId, StatusEvent x => x.SeatId,
            RulingEvent x => x.SeatId, RulingAnswerEvent x => x.SeatId, BoostEvent x => x.SeatId, DowntimeEvent x => x.SeatId,
            MessageEvent or RollEvent or DrawEvent or ClueEvent or HandoutEvent or SceneEvent or CombatEvent or StandingEvent or PropEvent => by,
            _ => null,
        };
        if (seat is null) return e;
        var seats = seat == Seat.KpId ? s.FocusGroup?.Seats : s.GroupOf(seat)?.Seats ?? [seat];
        return seats is null ? e : e with { Vis = Visibility.For(seats) };
    }

    /// <summary>镜头切到现在这组之后，主持人已经讲了几轮。</summary>
    public static int Stayed(IReadOnlyList<GameEvent> live)
    {
        var (turns, last) = (0, "");
        foreach (var e in live)
        {
            if (e is SplitEvent) (turns, last) = (0, "");
            if (e is not MessageEvent { Channel: not Channel.Ooc } m) continue;
            if (m.By == Seat.KpId && last != Seat.KpId) turns++;
            last = m.By;
        }
        return turns;
    }

    public static string Describe(SplitEvent e, Func<string, string> who) =>
        string.Join('；', e.Groups.Select(g => $"{g.Title}（{string.Join('、', g.Seats.Select(who))}）"));
}
