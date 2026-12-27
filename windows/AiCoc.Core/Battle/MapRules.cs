namespace AiCoc.Core;

/// <summary>各规则的格子大小、移动力，以及写给模型看的地图文字。</summary>
public static class MapRules
{
    /// <summary>新地图每格的距离</summary>
    public static (double Size, string Unit) Scale(RuleSystem s) => s switch
    {
        RuleSystem.Dnd5e => (5, "尺"), RuleSystem.Cpred => (2, "米"), RuleSystem.Coc7 => (2, "码"), _ => (1, "格"),
    };

    /// <summary>角色一轮能移动的距离；通用规则没有规定时为空，表示不限制。</summary>
    public static double? Speed(Character c) => c.System switch
    {
        RuleSystem.Coc7 => c.Derived.Mov * 5,
        RuleSystem.Dnd5e => Array.Find(RpgSystem.Of(c.System).Origins, o => o.Name == c.Rpg?.Origin) is { Speed: > 0 } o ? o.Speed : 30,
        RuleSystem.Cpred => c.Rpg?.Stats.TryGetValue("移动", out var move) == true ? move * 2 : null,
        _ => null,
    };

    /// <summary>棋子在当前回合的标记，换了回合移动力就重新计算。不在战斗中时为空。</summary>
    public static string? TurnOf(Combat? c) => c is null ? null : $"{c.Round}-{c.Turn}";

    /// <summary>还能走几格；为空表示不限。</summary>
    public static int? Left(MapToken t, Character? c, BattleMap map, Combat? combat)
    {
        if (TurnOf(combat) is not { } turn || (t.Speed ?? (c is null ? null : Speed(c))) is not { } speed) return null;
        return Math.Max(0, (int)Math.Floor(speed / map.CellSize + 1e-9) - (t.Turn == turn ? t.Moved : 0));
    }

    public static string Length(BattleMap m, int cells) => m.Unit is "格" or "" ? $"{cells} 格" : $"{cells} 格（{Backpack.Number(cells * m.CellSize)} {m.Unit}）";

    private static string SideName(string side) => side == "n" ? "上边" : "左边";

    /// <summary>当前地图的文字说明。传入玩家视角的地图时，自然只含玩家知道的内容。</summary>
    public static string Describe(MapState s, bool kp)
    {
        var m = s.Map;
        var grid = s.Grid();
        var (props, people) = (s.Tokens.Where(t => t.Prop is not null).ToList(), s.Tokens.Where(t => t.Prop is null).ToList());
        var lines = new List<string>
        {
            $"地图《{m.Title}》：{m.Width}×{m.Height} 格，每格 {Backpack.Number(m.CellSize)} {(m.Unit.Length > 0 ? m.Unit : "格")}，左上角 A1，右下角 {new Cell(m.Width - 1, m.Height - 1)}",
        };
        if (m.Areas.Count > 0) lines.Add($"区域：{string.Join('；', m.Areas.Select(a => $"{a.Name} {a.From}–{a.To}"))}");
        if (m.Dark) lines.Add("一片漆黑，只有光源照到的地方和身边一格看得清");
        if (people.Count > 0)
            lines.Add($"棋子：{string.Join('；', people.Take(30).Select(t => $"{t.Name} {t.At}{(t.Side > 1 ? $"（占 {t.Side}×{t.Side}）" : "")}{(t.Light is > 0 ? $"（光照 {t.Light} 格）" : "")}{(kp && t.Hidden ? "（隐藏）" : "")}"))}");
        if (props.Count > 0)
            lines.Add($"物件：{string.Join('；', props.Take(30).Select(t => $"{t.Name} {t.At}{(PropText(t) is { Length: > 0 } x ? $"（{x}）" : "")}{(kp && t.Hidden ? "（玩家还没发现）" : "")}"))}");
        // 只列角色与其他棋子的距离，全部两两列出太长
        var pairs = people.Where(t => t.SeatId is not null).SelectMany(a => people.Where(b => b.SeatId is null).Select(b => (a, b)))
            .OrderBy(p => MapGrid.Distance(p.a.At, p.b.At, p.a.Side, p.b.Side)).Take(12)
            .Select(p => $"{p.a.Name}–{p.b.Name} {Length(m, MapGrid.Distance(p.a.At, p.b.At, p.a.Side, p.b.Side))}{(Sees(grid, p.a, p.b) ? "" : "，视线被挡")}").ToList();
        if (pairs.Count > 0) lines.Add($"距离：{string.Join('；', pairs)}");
        var doors = m.Edges.Where(e => e.Kind == EdgeKind.Door).Take(20).Select(e => $"{new Cell(e.X, e.Y)} {SideName(e.Side)}{(e.Open ? "开着" : "关着")}{(kp && e.Secret ? "，暗门" : "")}").ToList();
        if (doors.Count > 0) lines.Add($"门：{string.Join('；', doors)}");
        if (m.Labels.Count > 0) lines.Add($"标注：{string.Join('；', m.Labels.Take(30).Select(l => $"{new Cell(l.X, l.Y)} {l.Text}{(kp && l.Secret ? "（仅KP）" : "")}"))}");
        return string.Join('\n', lines);
    }

    /// <summary>物件的状态、挡不挡路和光照</summary>
    public static string PropText(MapToken t) => string.Join('，', new[] { t.Prop?.State ?? "", t.Prop?.Block switch { PropBlock.Move => "挡路", PropBlock.Sight => "挡住路和视线", _ => "" }, t.Light is > 0 ? $"照亮 {t.Light} 格" : "" }.Where(x => x.Length > 0));

    public static bool Sees(MapGrid grid, MapToken a, MapToken b) => a.Cells.Where(grid.Inside).Any(x => b.Cells.Where(grid.Inside).Any(y => grid.Sees(x, y)));

    /// <summary>检查长度与取值。来自文件、模型或界面的地图必须先过这里。</summary>
    public static BattleMap Checked(BattleMap m)
    {
        static void Need(bool ok, string what)
        {
            if (!ok) throw new CocException($"地图的{what}不合要求");
        }
        Need(m.Width is >= 3 and <= BattleMap.MaxSide && m.Height is >= 3 and <= BattleMap.MaxSide, "大小");
        Need(m.Title.Trim().Length is > 0 and <= 60 && m.Unit.Length <= 6 && m.CellSize is > 0 and <= 1000, "名称或比例");
        Need(m.Rows.Count == m.Height && m.Rows.All(r => r.Length == m.Width && r.All(c => c is BattleMap.Floor or BattleMap.Rough or BattleMap.Obstacle or BattleMap.Solid)), "地形");
        Need(m.Edges.Count <= 8000 && m.Edges.All(e => e.X >= 0 && e.Y >= 0 && e.X <= m.Width && e.Y <= m.Height && e.Side is "n" or "w"), "墙和门");
        Need(m.Labels.Count <= 200 && m.Labels.All(l => l.X >= 0 && l.Y >= 0 && l.X < m.Width && l.Y < m.Height && l.Text.Length is > 0 and <= 80), "标注");
        Need(m.Areas.Count <= 100 && m.Areas.All(a => a.Name.Length <= 60), "区域");
        return m;
    }
}
