using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <summary>格子坐标，从 0 起。给人和模型看时写作“C5”：列用字母，行从 1 起。</summary>
public readonly partial record struct Cell(int X, int Y)
{
    [GeneratedRegex(@"^([A-Za-z]{1,2})([1-9][0-9]?)$")] private static partial Regex Pattern();

    public override string ToString() => $"{(X >= 26 ? ((char)('A' + X / 26 - 1)).ToString() : "")}{(char)('A' + X % 26)}{Y + 1}";

    public static Cell Parse(string text)
    {
        if (Pattern().Match(text.Trim()) is not { Success: true } m) throw new CocException($"“{text}”不是格子坐标，写法例如 C5");
        var x = 0;
        foreach (var c in m.Groups[1].Value.ToUpperInvariant()) x = x * 26 + (c - 'A' + 1);
        return new(x - 1, int.Parse(m.Groups[2].Value) - 1);
    }
}

[JsonConverter(typeof(CamelEnum<EdgeKind>))]
public enum EdgeKind { Wall, Door, Window }

/// <summary>格子边上的墙、门或窗。只记上边（n）和左边（w），下边和右边属于相邻的格子。</summary>
/// <param name="Side">n 或 w</param>
public sealed record MapEdge(int X, int Y, string Side, EdgeKind Kind)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Open { get; init; }
    /// <summary>暗门：玩家发现之前看起来是墙</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Secret { get; init; }
}

public sealed record MapLabel(int X, int Y, string Text)
{
    /// <summary>只有 KP 能看到</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Secret { get; init; }
}

public sealed record BattleMap
{
    public const int MaxSide = 60;
    /// <summary>地面、困难地形、挡路但不挡视线的障碍、实心；最后一个只出现在发给玩家的地图里，表示还没探索</summary>
    public const char Floor = '.', Rough = '~', Obstacle = 'o', Solid = '#', Unknown = '?';

    public string Id { get; init; } = "";
    public string Title { get; init; } = "";
    public int Width { get; init; }
    public int Height { get; init; }
    /// <summary>每格的距离</summary>
    public double CellSize { get; init; } = 1;
    public string Unit { get; init; } = "";
    /// <summary>每行一个字符串，每格一个字符</summary>
    public List<string> Rows { get; init; } = [];
    public List<MapEdge> Edges { get; init; } = [];
    public List<MapLabel> Labels { get; init; } = [];
    /// <summary>有名字的房间或区域</summary>
    public List<PlanRoom> Areas { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public FogMode Fog { get; init; }
    /// <summary>一片漆黑：只有光源照到的地方和身边一格看得清</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Dark { get; init; }

    public static (Cell A, Cell B) Box(PlanRoom r)
    {
        var (a, b) = (Cell.Parse(r.From), Cell.Parse(r.To));
        return (new(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y)), new(Math.Max(a.X, b.X), Math.Max(a.Y, b.Y)));
    }
}

/// <summary>寻路结果。Cost 按格计，困难地形每格算两格；Cells 不含起点。</summary>
public sealed record MapPath(int Cost, List<Cell> Cells);

/// <summary>地图上的全部计算，只用整数，保证各端结果相同。</summary>
public sealed class MapGrid
{
    // 先直后斜，同样长的路优先走直线
    private static readonly (int X, int Y)[] Steps = [(0, -1), (1, 0), (0, 1), (-1, 0), (1, -1), (1, 1), (-1, 1), (-1, -1)];

    private readonly BattleMap _map;
    private readonly bool[] _moveN, _moveW, _sightN, _sightW;

    public int Width => _map.Width;
    public int Height => _map.Height;

    public MapGrid(BattleMap map)
    {
        _map = map;
        // 多一行一列，最外侧的下边和右边也有位置
        var size = (map.Width + 1) * (map.Height + 1);
        (_moveN, _moveW, _sightN, _sightW) = (new bool[size], new bool[size], new bool[size], new bool[size]);
        foreach (var e in map.Edges)
        {
            if (e.X < 0 || e.Y < 0 || e.X > map.Width || e.Y > map.Height) continue;
            var i = Edge(e.X, e.Y);
            var shut = e.Kind != EdgeKind.Door || !e.Open;
            (e.Side == "n" ? _moveN : _moveW)[i] |= shut;
            (e.Side == "n" ? _sightN : _sightW)[i] |= shut && e.Kind != EdgeKind.Window;
        }
    }

    private int Edge(int x, int y) => y * (Width + 1) + x;
    public bool Inside(Cell c) => c.X >= 0 && c.Y >= 0 && c.X < Width && c.Y < Height;
    public char At(Cell c) => _map.Rows[c.Y][c.X];
    private bool Passable(Cell c) => Inside(c) && At(c) is not (BattleMap.Solid or BattleMap.Obstacle or BattleMap.Unknown);

    /// <summary>相邻两格之间的边是否挡住。只用于上下左右。</summary>
    private bool Shut(bool sight, Cell c, int dx, int dy)
    {
        var (n, w) = sight ? (_sightN, _sightW) : (_moveN, _moveW);
        return dx != 0 ? w[Edge(dx > 0 ? c.X + 1 : c.X, c.Y)] : n[Edge(c.X, dy > 0 ? c.Y + 1 : c.Y)];
    }

    // ---------- 距离 ----------

    /// <summary>两个棋子之间最近的格数，斜走算一格。大体型以左上角为准。</summary>
    public static int Distance(Cell a, Cell b, int sizeA = 1, int sizeB = 1)
    {
        static int Gap(int a, int sa, int b, int sb) => Math.Max(0, Math.Max(b - (a + sa - 1), a - (b + sb - 1)));
        return Math.Max(Gap(a.X, sizeA, b.X, sizeB), Gap(a.Y, sizeA, b.Y, sizeB));
    }

    public static IEnumerable<Cell> Footprint(Cell at, int size)
    {
        for (var y = 0; y < size; y++)
            for (var x = 0; x < size; x++) yield return new(at.X + x, at.Y + y);
    }

    // ---------- 移动 ----------

    private bool Step(Cell c, int dx, int dy, IReadOnlySet<Cell> blocked)
    {
        var to = new Cell(c.X + dx, c.Y + dy);
        if (!Passable(to) || blocked.Contains(to)) return false;
        if (dx == 0 || dy == 0) return !Shut(false, c, dx, dy);
        // 斜走不能擦过墙角
        Cell h = new(c.X + dx, c.Y), v = new(c.X, c.Y + dy);
        bool Corner(Cell x) => Inside(x) && At(x) is not (BattleMap.Solid or BattleMap.Unknown);
        return Corner(h) && Corner(v) && !Shut(false, c, dx, 0) && !Shut(false, c, 0, dy) && !Shut(false, h, 0, dy) && !Shut(false, v, dx, 0);
    }

    /// <summary>从起点出发的最短路。goal 为空时走遍 budget 以内的格子。</summary>
    private (Dictionary<Cell, int> Cost, Dictionary<Cell, Cell> From) Walk(Cell start, int size, IReadOnlySet<Cell> blocked, int budget, Cell? goal)
    {
        const int unit = 4096;
        var best = new Dictionary<Cell, int> { [start] = 0 };
        var from = new Dictionary<Cell, Cell>();
        var done = new HashSet<Cell>();
        var queue = new PriorityQueue<Cell, (int, int)>();
        queue.Enqueue(start, (0, 0));
        while (queue.TryDequeue(out var c, out _))
        {
            if (!done.Add(c)) continue;
            if (c == goal) break;
            foreach (var (dx, dy) in Steps)
            {
                if (!Footprint(c, size).All(x => Step(x, dx, dy, blocked))) continue;
                var to = new Cell(c.X + dx, c.Y + dy);
                var rough = Footprint(to, size).Any(x => At(x) == BattleMap.Rough);
                // 低位记斜走次数，同样长时少走斜线
                var cost = best[c] + (rough ? 2 : 1) * unit + (dx != 0 && dy != 0 ? 1 : 0);
                if (cost / unit > budget || (best.TryGetValue(to, out var old) && old <= cost)) continue;
                (best[to], from[to]) = (cost, c);
                queue.Enqueue(to, (cost, to.Y * Width + to.X));
            }
        }
        return (best.Where(x => done.Contains(x.Key)).ToDictionary(x => x.Key, x => x.Value / unit), from);
    }

    /// <param name="blocked">不能穿过的格子，如敌人所在处</param>
    /// <param name="occupied">可以穿过、但不能停下的格子，如队友所在处</param>
    /// <returns>走不到时为空</returns>
    public MapPath? Path(Cell start, Cell goal, int size = 1, IReadOnlySet<Cell>? blocked = null, IReadOnlySet<Cell>? occupied = null)
    {
        if (!Footprint(goal, size).All(c => Passable(c) && occupied?.Contains(c) != true)) return null;
        var (cost, from) = Walk(start, size, blocked ?? new HashSet<Cell>(), 100_000, goal);
        if (!cost.TryGetValue(goal, out var total)) return null;
        var cells = new List<Cell>();
        for (var c = goal; c != start; c = from[c]) cells.Add(c);
        cells.Reverse();
        return new(total, cells);
    }

    /// <summary>移动力以内能停下的格子，不含起点，按行列排序。</summary>
    public List<Cell> Reach(Cell start, int budget, int size = 1, IReadOnlySet<Cell>? blocked = null, IReadOnlySet<Cell>? occupied = null) =>
        [.. Walk(start, size, blocked ?? new HashSet<Cell>(), budget, null).Cost.Keys
            .Where(c => c != start && Footprint(c, size).All(x => occupied?.Contains(x) != true)).OrderBy(c => c.Y).ThenBy(c => c.X)];

    // ---------- 视线 ----------

    /// <summary>两格中心的连线是否畅通。正好经过格角时，两侧有一侧通就算看得见。来回结果相同。</summary>
    public bool Sees(Cell a, Cell b)
    {
        int nx = Math.Abs(b.X - a.X), ny = Math.Abs(b.Y - a.Y), sx = Math.Sign(b.X - a.X), sy = Math.Sign(b.Y - a.Y), ix = 0, iy = 0;
        bool Clear(Cell c) => c == b || At(c) != BattleMap.Solid;
        var p = a;
        while (ix < nx || iy < ny)
        {
            var side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx;
            if (side == 0)
            {
                Cell h = new(p.X + sx, p.Y), v = new(p.X, p.Y + sy);
                var one = !Shut(true, p, sx, 0) && Clear(h) && !Shut(true, h, 0, sy);
                var two = !Shut(true, p, 0, sy) && Clear(v) && !Shut(true, v, sx, 0);
                if (!one && !two) return false;
                (p, ix, iy) = (new(p.X + sx, p.Y + sy), ix + 1, iy + 1);
            }
            else if (side < 0)
            {
                if (Shut(true, p, sx, 0)) return false;
                (p, ix) = (new(p.X + sx, p.Y), ix + 1);
            }
            else
            {
                if (Shut(true, p, 0, sy)) return false;
                (p, iy) = (new(p.X, p.Y + sy), iy + 1);
            }
            if (!Clear(p)) return false;
        }
        return true;
    }

    private IEnumerable<Cell> All()
    {
        for (var y = 0; y < Height; y++)
            for (var x = 0; x < Width; x++) yield return new(x, y);
    }

    /// <summary>从 at 看得见的格子，range 为视野格数，空表示不限。</summary>
    public List<Cell> View(Cell at, int size = 1, int? range = null)
    {
        var eyes = Footprint(at, size).Where(Inside).ToList();
        return [.. All().Where(c => (range is null || Distance(at, c, size) <= range) && eyes.Any(e => Sees(e, c)))];
    }

    // ---------- 范围 ----------

    /// <summary>法术、爆炸等影响到的格子；被墙挡住的部分不算。</summary>
    /// <param name="shape">circle 圆形、square 方形、cone 锥形、line 直线</param>
    /// <param name="length">半径或长度，按格计</param>
    /// <param name="toward">锥形和直线的方向</param>
    public List<Cell> Area(string shape, Cell origin, int length, Cell? toward = null)
    {
        if (!Inside(origin)) throw new CocException($"{origin} 不在地图里");
        if (length < 0) throw new CocException("范围不能是负数");
        var directed = shape is "cone" or "line";
        if (directed && (toward is null || toward == origin)) throw new CocException("锥形和直线需要指明朝向哪一格");
        var (ux, uy) = directed ? (toward!.Value.X - origin.X, toward.Value.Y - origin.Y) : (0, 0);
        bool Hit(Cell c)
        {
            int dx = c.X - origin.X, dy = c.Y - origin.Y;
            var near = 4 * (dx * dx + dy * dy) <= (2 * length + 1) * (2 * length + 1);
            int along = dx * ux + dy * uy, off = Math.Abs(dx * uy - dy * ux);
            return shape switch
            {
                "circle" => near,
                "square" => Math.Max(Math.Abs(dx), Math.Abs(dy)) <= length,
                // 锥形的宽度等于所在处到顶点的距离
                "cone" => near && along > 0 && 2 * off <= along,
                "line" => near && along > 0 && 4 * off * off <= ux * ux + uy * uy,
                _ => throw new CocException("范围形状只能是 circle、square、cone 或 line"),
            };
        }
        return [.. All().Where(c => Hit(c) && Sees(origin, c))];
    }
}
