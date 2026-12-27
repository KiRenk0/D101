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
    private const string Hex = "0123456789abcdef";

    public static string Encode(int width, int height, Func<Cell, bool> has)
    {
        var span = (width + 3) / 4;
        var chars = new char[height * span];
        var pos = 0;
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x += 4)
            {
                var v = 0;
                for (var i = 0; i < 4; i++) v = (v << 1) | (x + i < width && has(new(x + i, y)) ? 1 : 0);
                chars[pos++] = Hex[v];
            }
        return new string(chars);
    }

    private static int HexVal(char c) =>
        (uint)(c - '0') < 10 ? c - '0'
        : (uint)(c - 'a') < 6 ? c - 'a' + 10
        : (uint)(c - 'A') < 6 ? c - 'A' + 10
        : 0;

    public static bool Has(string set, int width, Cell c)
    {
        if (set.Length == 0) return true;
        var i = c.Y * ((width + 3) >> 2) + (c.X >> 2);
        return (uint)i < (uint)set.Length && ((HexVal(set[i]) >> (3 - (c.X & 3))) & 1) == 1;
    }

    public static bool Has(string set, int width, int x, int y)
    {
        if (set.Length == 0) return true;
        var i = y * ((width + 3) >> 2) + (x >> 2);
        return (uint)i < (uint)set.Length && ((HexVal(set[i]) >> (3 - (x & 3))) & 1) == 1;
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
        Dictionary<string, string> tiles;
        if (fresh) tiles = e.Tiles ?? [];
        else if (e.Tiles is not { Count: > 0 } more) tiles = s.Tiles;
        else if (s.Tiles.Count == 0) tiles = more;
        else
        {
            tiles = new(s.Tiles);
            foreach (var (k, v) in more) tiles[k] = v;
        }
        return s with
        {
            Map = e.Map ?? s.Map, Tokens = e.Tokens ?? s.Tokens, Explored = e.Explored ?? s.Explored, Visible = e.Visible ?? s.Visible, TileHead = e.TileHead ?? s.TileHead,
            Tiles = tiles,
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
        var w = Map.Width;
        var h = Map.Height;
        var explored = Explored;
        var visible = Visible;
        bool Known(int x, int y) => (uint)x < (uint)w && (uint)y < (uint)h && CellSet.Has(explored, w, x, y);
        var rows = new List<string>(Map.Rows.Count);
        for (var y = 0; y < Map.Rows.Count; y++)
        {
            var r = Map.Rows[y];
            if (explored.Length == 0 && (uint)y < (uint)h)
            {
                rows.Add(r);
                continue;
            }
            if ((uint)y >= (uint)h)
            {
                rows.Add(r.Length > 0 ? new string(BattleMap.Unknown, r.Length) : r);
                continue;
            }
            var rowY = y;
            rows.Add(string.Create(r.Length, (r, rowY, w, explored), static (span, st) =>
            {
                for (var x = 0; x < span.Length; x++)
                    span[x] = (uint)x < (uint)st.w && CellSet.Has(st.explored, st.w, x, st.rowY) ? st.r[x] : BattleMap.Unknown;
            }));
        }

        var edges = new List<MapEdge>(Map.Edges.Count);
        for (var i = 0; i < Map.Edges.Count; i++)
        {
            var e = Map.Edges[i];
            if (!Known(e.X, e.Y) && !(e.Side == "n" ? Known(e.X, e.Y - 1) : Known(e.X - 1, e.Y))) continue;
            edges.Add(e.Secret ? e with { Secret = false, Open = false, Kind = EdgeKind.Wall } : e);
        }
        var labels = new List<MapLabel>();
        for (var i = 0; i < Map.Labels.Count; i++)
        {
            var l = Map.Labels[i];
            if (!l.Secret && Known(l.X, l.Y)) labels.Add(l);
        }
        var areas = new List<PlanRoom>();
        for (var i = 0; i < Map.Areas.Count; i++)
        {
            var a = Map.Areas[i];
            var (p, q) = BattleMap.Box(a);
            var allKnown = true;
            for (var y = p.Y; y <= q.Y && allKnown; y++)
                for (var x = p.X; x <= q.X; x++)
                    if (!Known(x, y)) { allKnown = false; break; }
            if (allKnown) areas.Add(a);
        }
        var tokens = new List<MapToken>();
        for (var i = 0; i < Tokens.Count; i++)
        {
            var t = Tokens[i];
            if (t.Hidden) continue;
            var see = t.SeatId is not null;
            if (!see)
            {
                var side = t.Side;
                for (var oy = 0; oy < side && !see; oy++)
                    for (var ox = 0; ox < side; ox++)
                        if (CellSet.Has(visible, w, t.X + ox, t.Y + oy)) { see = true; break; }
            }
            if (!see) continue;
            tokens.Add(t.SeatId is null ? t with { Sight = null, Speed = null, Moved = 0, Turn = null } : t);
        }
        return this with
        {
            Map = Map with { Rows = rows, Edges = edges, Labels = labels, Areas = areas },
            Tokens = tokens,
            Tiles = [],
        };
    }

    internal static bool ListEqual<T>(List<T> a, List<T> b)
    {
        if (ReferenceEquals(a, b)) return true;
        if (a.Count != b.Count) return false;
        var cmp = EqualityComparer<T>.Default;
        for (var i = 0; i < a.Count; i++)
            if (!cmp.Equals(a[i], b[i])) return false;
        return true;
    }

    /// <summary>无 JSON 序列化的结构相等比较（忽略 Tiles，供 MapFog.Show 使用）。</summary>
    internal static bool PublicEquals(MapState a, MapState b)
    {
        if (ReferenceEquals(a, b)) return true;
        if (a.Explored != b.Explored || a.Visible != b.Visible || a.TileHead != b.TileHead) return false;
        if (!ListEqual(a.Tokens, b.Tokens)) return false;
        var ma = a.Map;
        var mb = b.Map;
        if (ReferenceEquals(ma, mb)) return true;
        return ma.Id == mb.Id && ma.Title == mb.Title && ma.Width == mb.Width && ma.Height == mb.Height
            && ma.CellSize == mb.CellSize && ma.Unit == mb.Unit && ma.Fog == mb.Fog && ma.Dark == mb.Dark
            && ListEqual(ma.Rows, mb.Rows) && ListEqual(ma.Edges, mb.Edges)
            && ListEqual(ma.Labels, mb.Labels) && ListEqual(ma.Areas, mb.Areas);
    }
}

/// <summary>增量追踪 MapFog.Party 状态，避免每次同步从头重放地图。</summary>
internal sealed class MapFogTracker
{
    private readonly List<(int Seq, string Active, Dictionary<string, MapState> Maps)> _past = [(0, "", [])];
    private readonly List<MapEvent> _party = [];
    private int _processed;

    public void Feed(IReadOnlyList<GameEvent> log)
    {
        if (log.Count < _processed)
        {
            _past.Clear();
            _past.Add((0, "", []));
            _party.Clear();
            _processed = 0;
        }
        for (var i = _processed; i < log.Count; i++)
        {
            var ev = log[i];
            if (ev is RetractEvent r)
            {
                while (_past.Count > 1 && _past[^1].Seq >= r.FromSeq) _past.RemoveAt(_past.Count - 1);
                continue;
            }
            if (ev is not MapEvent e) continue;
            var (_, active, maps) = _past[^1];
            var old = maps.GetValueOrDefault(e.MapId);
            var next = e.MapId.Length == 0 ? null : MapState.Apply(old, e);
            _past.Add((e.Seq, e.MapId.Length == 0 ? "" : e.Active ? e.MapId : active, next is null ? maps : new(maps) { [e.MapId] = next }));
            if (MapFog.Show(e, old, next, active) is { } shown) _party.Add(shown);
        }
        _processed = log.Count;
    }

    public List<MapEvent> After(int after)
    {
        if (_party.Count == 0) return [];
        var start = 0;
        if (after > 0)
        {
            int lo = 0, hi = _party.Count;
            while (lo < hi)
            {
                var mid = (lo + hi) >>> 1;
                if (_party[mid].Seq <= after) lo = mid + 1;
                else hi = mid;
            }
            start = lo;
        }
        if (start >= _party.Count) return [];
        var result = new List<MapEvent>(_party.Count - start);
        for (var i = start; i < _party.Count; i++) result.Add(_party[i]);
        return result;
    }
}

/// <summary>把只给 KP 的地图事件换成玩家能看的版本。全队共享视野，所以每名玩家看到的相同。</summary>
public static class MapFog
{
    /// <summary>按完整日志（含已撤回的和撤回本身）推算，只返回序号大于 after 的。</summary>
    public static List<MapEvent> Party(IEnumerable<GameEvent> log, int after = 0)
    {
        var tracker = new MapFogTracker();
        tracker.Feed(log as IReadOnlyList<GameEvent> ?? [.. log]);
        return tracker.After(after);
    }

    internal static MapEvent? Show(MapEvent e, MapState? old, MapState? next, string active)
    {
        if (next is null) return active.Length == 0 ? null : e with { Vis = Visibility.Public, Detail = null };
        var (was, now) = (old?.Public(), next.Public());
        // 只有新探索的和换过图的格子才带小图
        var same = old is not null && old.TileHead == next.TileHead && old.Map.Id == next.Map.Id;
        Dictionary<string, string>? tiles = null;
        if (next.Tiles.Count > 0)
        {
            foreach (var (k, v) in next.Tiles)
            {
                var c = Cell.Parse(k);
                if (!next.IsExplored(c)) continue;
                if (same && old!.IsExplored(c) && old.Tiles.TryGetValue(k, out var ov) && ov == v) continue;
                (tiles ??= [])[k] = v;
            }
        }
        var alike = was is not null && MapState.PublicEquals(was, now);
        if (alike && tiles is null && !e.Active && e.Note is null) return null;
        return new(e.MapId)
        {
            Id = e.Id, Seq = e.Seq, Ts = e.Ts, By = e.By, Vis = Visibility.Public,
            Map = now.Map, Tokens = now.Tokens, Explored = now.Explored, Visible = now.Visible, TileHead = now.TileHead.Length > 0 || old?.TileHead.Length > 0 ? now.TileHead : null,
            Tiles = tiles, Active = e.Active, Note = e.Note,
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
