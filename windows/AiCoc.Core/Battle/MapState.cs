using System.Text;
using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>Off 全部可见；Manual 由 KP 揭开；Sight 按角色视线自动探索</summary>
[JsonConverter(typeof(CamelEnum<FogMode>))]
public enum FogMode { Off, Manual, Sight }

/// <summary>棋子。生命、状态和轮到谁从战斗与角色状态里取，这里不另存。敌人按名字对应战斗序列。</summary>
public sealed record MapToken
{
    /// <summary>角色为座位编号，其余由名字生成</summary>
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public int X { get; init; }
    public int Y { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Size { get; init; }
    public string? SeatId { get; init; }
    /// <summary>玩家看不到</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Hidden { get; init; }
    /// <summary>视野格数；为空表示不限</summary>
    public int? Sight { get; init; }
    /// <summary>每轮移动距离，为空时按规则计算</summary>
    public double? Speed { get; init; }
    /// <summary>Turn 那一回合里已经走了几格</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public int Moved { get; init; }
    public string? Turn { get; init; }
    /// <summary>不为空时是一件东西，不是人物</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public MapProp? Prop { get; init; }
    /// <summary>带着光源，照亮几格远</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Light { get; init; }

    [JsonIgnore] public Cell At => new(X, Y);
    [JsonIgnore] public int Side => Size ?? 1;
    [JsonIgnore] public IEnumerable<Cell> Cells => MapGrid.Footprint(At, Side);
}

/// <summary>
/// 地图的变化，只写有改动的部分。原始事件只有 KP 能看到；发给玩家的由 MapFog 另行生成，类型相同、内容经过过滤。
/// </summary>
/// <param name="MapId">空串表示收起地图</param>
public sealed record MapEvent(string MapId) : GameEvent
{
    public BattleMap? Map { get; init; }
    /// <summary>全部棋子</summary>
    public List<MapToken>? Tokens { get; init; }
    /// <summary>已探索和正看得见的格子，见 CellSet。空串表示全部</summary>
    public string? Explored { get; init; }
    public string? Visible { get; init; }
    /// <summary>各小图相同的开头。与原来不同时，旧的小图全部作废</summary>
    public string? TileHead { get; init; }
    /// <summary>底图按格切开的小图，键为格子坐标，值为去掉相同开头后的 base64</summary>
    public Dictionary<string, string>? Tiles { get; init; }
    /// <summary>切换到这张地图</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Active { get; init; }
    /// <summary>可以公开显示的说明</summary>
    public string? Note { get; init; }
    /// <summary>只给 KP 和 AI 主持看的说明，如谁走到了哪里</summary>
    public string? Detail { get; init; }
}

/// <summary>一组格子写成文字：每行每四格一个十六进制字符。空串表示全部。</summary>
public static class CellSet
{
    public static string Encode(int width, int height, Func<Cell, bool> has)
    {
        var sb = new StringBuilder();
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x += 4)
            {
                var v = 0;
                for (var i = 0; i < 4; i++) v = v * 2 + (x + i < width && has(new(x + i, y)) ? 1 : 0);
                sb.Append("0123456789abcdef"[v]);
            }
        return sb.ToString();
    }

    public static bool Has(string set, int width, Cell c)
    {
        if (set.Length == 0) return true;
        var i = c.Y * ((width + 3) / 4) + c.X / 4;
        return i < set.Length && (Convert.ToInt32(set[i].ToString(), 16) >> (3 - c.X % 4) & 1) == 1;
    }
}

/// <summary>一张地图现在的样子，由 MapEvent 依次推出。</summary>
public sealed record MapState
{
    public BattleMap Map { get; init; } = new();
    public List<MapToken> Tokens { get; init; } = [];
    public string Explored { get; init; } = "";
    public string Visible { get; init; } = "";
    public string TileHead { get; init; } = "";
    public Dictionary<string, string> Tiles { get; init; } = [];

    public bool IsExplored(Cell c) => CellSet.Has(Explored, Map.Width, c);
    public bool IsVisible(Cell c) => CellSet.Has(Visible, Map.Width, c);
    public MapToken? Token(string id) => Tokens.Find(t => t.Id == id);

    /// <summary>算上物件的网格：挡路的当作障碍，挡视线的当作实心。</summary>
    /// <param name="except">正在移动的那件东西自己不算</param>
    public MapGrid Grid(string? except = null)
    {
        var block = Tokens.Where(t => t.Id != except && t.Prop is { Block: not PropBlock.None }).SelectMany(t => t.Cells.Select(c => (Cell: c, t.Prop!.Block))).ToList();
        if (block.Count == 0) return new(Map);
        var rows = Map.Rows.Select(r => r.ToCharArray()).ToList();
        foreach (var (c, b) in block)
            if (c.X >= 0 && c.Y >= 0 && c.X < Map.Width && c.Y < Map.Height && rows[c.Y][c.X] is not (BattleMap.Solid or BattleMap.Unknown)) rows[c.Y][c.X] = b == PropBlock.Sight ? BattleMap.Solid : BattleMap.Obstacle;
        return new(Map with { Rows = [.. rows.Select(r => new string(r))] });
    }

    public static MapState Apply(MapState? old, MapEvent e)
    {
        var s = old ?? new();
        var fresh = e.TileHead is not null && e.TileHead != s.TileHead;
        return s with
        {
            Map = e.Map ?? s.Map, Tokens = e.Tokens ?? s.Tokens, Explored = e.Explored ?? s.Explored, Visible = e.Visible ?? s.Visible, TileHead = e.TileHead ?? s.TileHead,
            Tiles = fresh ? e.Tiles ?? [] : e.Tiles is not { Count: > 0 } more ? s.Tiles : s.Tiles.Count == 0 ? more : new(s.Tiles.Concat(more).GroupBy(x => x.Key).Select(g => g.Last())),
        };
    }

    /// <summary>按迷雾方式重新计算已探索和看得见的格子。via 为刚走过的格子，沿途看到的也算探索过。</summary>
    public MapState Look(MapToken? walker = null, IEnumerable<Cell>? via = null)
    {
        if (Map.Fog == FogMode.Off) return this with { Explored = "", Visible = "" };
        if (Map.Fog == FogMode.Manual) return this with { Visible = Explored };
        var grid = Grid();
        var lit = Map.Dark ? Tokens.Where(t => t.Light is > 0).SelectMany(t => grid.View(t.At, t.Side, t.Light)).ToHashSet() : null;
        // 走动的人带着光源时，沿途照亮的也算
        IEnumerable<Cell> Eyes(MapToken t, Cell at)
        {
            var all = grid.View(at, t.Side, t.Sight);
            if (lit is null) return all;
            var own = t.Light is > 0 && at != t.At ? grid.View(at, t.Side, t.Light).ToHashSet() : null;
            return all.Where(c => lit.Contains(c) || own?.Contains(c) == true || MapGrid.Distance(at, c, t.Side) <= 1);
        }
        var now = Tokens.Where(t => t.SeatId is not null).SelectMany(t => Eyes(t, t.At)).ToHashSet();
        var seen = walker is null ? now : (via ?? []).SelectMany(c => Eyes(walker, c)).Concat(now).ToHashSet();
        return this with
        {
            Visible = CellSet.Encode(Map.Width, Map.Height, now.Contains),
            Explored = CellSet.Encode(Map.Width, Map.Height, c => seen.Contains(c) || IsExplored(c)),
        };
    }

    /// <summary>从 old 变到这里的事件，只写有改动的部分。</summary>
    public MapEvent Since(MapState? old, string? note = null, string? detail = null) => new(Map.Id)
    {
        Map = old?.Map == Map ? null : Map, Tokens = old is not null && old.Tokens.SequenceEqual(Tokens) ? null : Tokens,
        Explored = old?.Explored == Explored ? null : Explored, Visible = old?.Visible == Visible ? null : Visible,
        TileHead = old?.TileHead == TileHead || (old is null && TileHead.Length == 0) ? null : TileHead, Tiles = ReferenceEquals(old?.Tiles, Tiles) || Tiles.Count == 0 ? null : Tiles,
        Note = note, Detail = detail,
    };

    /// <summary>玩家能知道的部分：没探索的格子、暗门、秘密标注和看不见的棋子都去掉。不含小图。</summary>
    public MapState Public()
    {
        bool Known(int x, int y) => x >= 0 && y >= 0 && x < Map.Width && y < Map.Height && IsExplored(new(x, y));
        return this with
        {
            Map = Map with
            {
                Rows = [.. Map.Rows.Select((r, y) => string.Concat(r.Select((c, x) => Known(x, y) ? c : BattleMap.Unknown)))],
                Edges = [.. Map.Edges.Where(e => Known(e.X, e.Y) || (e.Side == "n" ? Known(e.X, e.Y - 1) : Known(e.X - 1, e.Y)))
                    .Select(e => e.Secret ? e with { Secret = false, Open = false, Kind = EdgeKind.Wall } : e)],
                Labels = [.. Map.Labels.Where(l => !l.Secret && Known(l.X, l.Y))],
                Areas = [.. Map.Areas.Where(a => BattleMap.Box(a) is var (p, q) && Enumerable.Range(p.Y, q.Y - p.Y + 1).All(y => Enumerable.Range(p.X, q.X - p.X + 1).All(x => Known(x, y))))],
            },
            Tokens = [.. Tokens.Where(t => !t.Hidden && (t.SeatId is not null || t.Cells.Any(IsVisible))).Select(t => t.SeatId is null ? t with { Sight = null, Speed = null, Moved = 0, Turn = null } : t)],
            Tiles = [],
        };
    }
}

/// <summary>把只给 KP 的地图事件换成玩家能看的版本。全队共享视野，所以每名玩家看到的相同。</summary>
public static class MapFog
{
    /// <summary>按完整日志（含已撤回的和撤回本身）推算，只返回序号大于 after 的。</summary>
    public static List<MapEvent> Party(IEnumerable<GameEvent> log, int after = 0)
    {
        var result = new List<MapEvent>();
        // 每个仍然有效的地图事件之后的样子。撤回时退回去，之后揭开的格子会重新发送
        var past = new List<(int Seq, string Active, Dictionary<string, MapState> Maps)> { (0, "", []) };
        foreach (var ev in log)
        {
            if (ev is RetractEvent r)
            {
                while (past.Count > 1 && past[^1].Seq >= r.FromSeq) past.RemoveAt(past.Count - 1);
                continue;
            }
            if (ev is not MapEvent e) continue;
            var (_, active, maps) = past[^1];
            var old = maps.GetValueOrDefault(e.MapId);
            var next = e.MapId.Length == 0 ? null : MapState.Apply(old, e);
            past.Add((e.Seq, e.MapId.Length == 0 ? "" : e.Active ? e.MapId : active, next is null ? maps : new(maps) { [e.MapId] = next }));
            if (e.Seq <= after) continue;
            if (Show(e, old, next, active) is { } shown) result.Add(shown);
        }
        return result;
    }

    private static MapEvent? Show(MapEvent e, MapState? old, MapState? next, string active)
    {
        if (next is null) return active.Length == 0 ? null : e with { Vis = Visibility.Public, Detail = null };
        var (was, now) = (old?.Public(), next.Public());
        // 只有新探索的和换过图的格子才带小图
        var same = old is not null && old.TileHead == next.TileHead && old.Map.Id == next.Map.Id;
        var tiles = next.Tiles.Where(t => Cell.Parse(t.Key) is var c && next.IsExplored(c) && !(same && old!.IsExplored(c) && old.Tiles.GetValueOrDefault(t.Key) == t.Value)).ToDictionary();
        var alike = was is not null && Json.Write(was with { Tiles = [] }) == Json.Write(now);
        if (alike && tiles.Count == 0 && !e.Active && e.Note is null) return null;
        return new(e.MapId)
        {
            Id = e.Id, Seq = e.Seq, Ts = e.Ts, By = e.By, Vis = Visibility.Public,
            Map = now.Map, Tokens = now.Tokens, Explored = now.Explored, Visible = now.Visible, TileHead = now.TileHead.Length > 0 || old?.TileHead.Length > 0 ? now.TileHead : null,
            Tiles = tiles.Count > 0 ? tiles : null, Active = e.Active, Note = e.Note,
        };
    }

    /// <summary>玩家眼里当前展开的地图；没有时为空。</summary>
    public static MapState? Board(IEnumerable<GameEvent> log)
    {
        var active = "";
        var maps = new Dictionary<string, MapState>();
        foreach (var e in GameLog.Live(log).OfType<MapEvent>())
        {
            if (e.MapId.Length > 0) maps[e.MapId] = MapState.Apply(maps.GetValueOrDefault(e.MapId), e);
            active = e.MapId.Length == 0 ? "" : e.Active ? e.MapId : active;
        }
        return maps.GetValueOrDefault(active)?.Public();
    }
}
