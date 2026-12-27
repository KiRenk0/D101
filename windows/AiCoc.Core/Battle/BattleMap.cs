using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <summary>格子坐标，从 0 起。给人和模型看时写作“C5”：列用字母，行从 1 起。</summary>
public readonly partial record struct Cell(int X, int Y)
{
    [GeneratedRegex(@"^([A-Za-z]{1,2})([1-9][0-9]?)$")] private static partial Regex Pattern();

    public override string ToString() => $"{(X >= 26 ? ((char)('A' + X / 26 - 1)).ToString() : "")}{(char)('A' + X % 26)}{Y + 1}";

    /// <summary>无正则 ASCII 解析格子坐标。</summary>
    public static Cell Parse(string text)
    {
        var s = text.AsSpan().Trim();
        if (s.Length is < 2 or > 4) throw new CocException($"“{text}”不是格子坐标，写法例如 C5");
        var i = 0;
        var x = 0;
        while (i < s.Length && i < 2)
        {
            var c = s[i];
            int d;
            if ((uint)(c - 'A') < 26) d = c - 'A' + 1;
            else if ((uint)(c - 'a') < 26) d = c - 'a' + 1;
            else break;
            x = x * 26 + d;
            i++;
        }
        if (i == 0 || i >= s.Length) throw new CocException($"“{text}”不是格子坐标，写法例如 C5");
        var digits = s.Length - i;
        if (digits is < 1 or > 2 || s[i] is < '1' or > '9') throw new CocException($"“{text}”不是格子坐标，写法例如 C5");
        var y = s[i] - '0';
        if (digits == 2)
        {
            if (s[i + 1] is < '0' or > '9') throw new CocException($"“{text}”不是格子坐标，写法例如 C5");
            y = y * 10 + (s[i + 1] - '0');
        }
        return new(x - 1, y - 1);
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
    private readonly byte[] _cells;
    private readonly bool[] _moveN, _moveW, _sightN, _sightW;

    public int Width => _map.Width;
    public int Height => _map.Height;

    public MapGrid(BattleMap map)
    {
        _map = map;
        var w = map.Width;
        var h = map.Height;
        _cells = new byte[w * h];
        for (var y = 0; y < h; y++)
        {
            var row = map.Rows[y];
            var off = y * w;
            for (var x = 0; x < w; x++) _cells[off + x] = (byte)row[x];
        }
        // 多一行一列，最外侧的下边和右边也有位置
        var size = (w + 1) * (h + 1);
        (_moveN, _moveW, _sightN, _sightW) = (new bool[size], new bool[size], new bool[size], new bool[size]);
        foreach (var e in map.Edges)
        {
            if (e.X < 0 || e.Y < 0 || e.X > w || e.Y > h) continue;
            var i = Edge(e.X, e.Y);
            var shut = e.Kind != EdgeKind.Door || !e.Open;
            (e.Side == "n" ? _moveN : _moveW)[i] |= shut;
            (e.Side == "n" ? _sightN : _sightW)[i] |= shut && e.Kind != EdgeKind.Window;
        }
    }

    private int Edge(int x, int y) => y * (Width + 1) + x;
    public bool Inside(Cell c) => (uint)c.X < (uint)Width && (uint)c.Y < (uint)Height;
    private bool Inside(int x, int y) => (uint)x < (uint)Width && (uint)y < (uint)Height;
    public char At(Cell c) => (char)_cells[c.Y * Width + c.X];
    private byte AtByte(int x, int y) => _cells[y * Width + x];
    private bool Passable(int x, int y) => Inside(x, y) && _cells[y * Width + x] is not ((byte)BattleMap.Solid or (byte)BattleMap.Obstacle or (byte)BattleMap.Unknown);
    private bool Passable(Cell c) => Passable(c.X, c.Y);

    /// <summary>相邻两格之间的边是否挡住。只用于上下左右。</summary>
    private bool Shut(bool sight, int cx, int cy, int dx, int dy)
    {
        var (n, w) = sight ? (_sightN, _sightW) : (_moveN, _moveW);
        return dx != 0 ? w[Edge(dx > 0 ? cx + 1 : cx, cy)] : n[Edge(cx, dy > 0 ? cy + 1 : cy)];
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

    private bool StepOne(int cx, int cy, int dx, int dy, bool[]? blockedMask)
    {
        var tx = cx + dx;
        var ty = cy + dy;
        if (!Passable(tx, ty)) return false;
        if (blockedMask is not null && blockedMask[ty * Width + tx]) return false;
        if (dx == 0 || dy == 0) return !Shut(false, cx, cy, dx, dy);
        // 斜走不能擦过墙角
        bool Corner(int x, int y) => Inside(x, y) && AtByte(x, y) is not ((byte)BattleMap.Solid or (byte)BattleMap.Unknown);
        return Corner(tx, cy) && Corner(cx, ty) && !Shut(false, cx, cy, dx, 0) && !Shut(false, cx, cy, 0, dy) && !Shut(false, tx, cy, 0, dy) && !Shut(false, cx, ty, dx, 0);
    }

    private bool StepSize(int cx, int cy, int size, int dx, int dy, bool[]? blockedMask)
    {
        if (size == 1) return StepOne(cx, cy, dx, dy, blockedMask);
        for (var oy = 0; oy < size; oy++)
            for (var ox = 0; ox < size; ox++)
                if (!StepOne(cx + ox, cy + oy, dx, dy, blockedMask)) return false;
        return true;
    }

    private bool IsRough(int cx, int cy, int size)
    {
        if (size == 1) return AtByte(cx, cy) == (byte)BattleMap.Rough;
        for (var oy = 0; oy < size; oy++)
            for (var ox = 0; ox < size; ox++)
                if (Inside(cx + ox, cy + oy) && AtByte(cx + ox, cy + oy) == (byte)BattleMap.Rough) return true;
        return false;
    }

    private bool[]? BuildMask(IReadOnlySet<Cell>? set)
    {
        if (set is null || set.Count == 0) return null;
        var mask = new bool[Width * Height];
        foreach (var c in set)
            if (Inside(c.X, c.Y)) mask[c.Y * Width + c.X] = true;
        return mask;
    }

    /// <summary>扁平数组 Dijkstra/A* 最短路（unit=4096 严格一致启发式）。goal 为空时走遍 budget 以内的格子。</summary>
    private (int[] Best, int[] From, bool[] Done) WalkFlat(Cell start, int size, bool[]? blockedMask, int budget, Cell? goal)
    {
        const int unit = 4096;
        var w = Width;
        var total = w * Height;
        var best = new int[total];
        Array.Fill(best, int.MaxValue);
        var from = new int[total];
        Array.Fill(from, -1);
        var done = new bool[total];
        var startIdx = start.Y * w + start.X;
        var goalIdx = goal is { } g ? g.Y * w + g.X : -1;
        best[startIdx] = 0;

        // 最小堆存 (f, idx)；无目标时 f = g，有目标时 f = g + chebyshev(to, goal) * unit
        var heapKey = new long[Math.Max(16, Math.Min(total, 256))];
        var heapIdx = new int[heapKey.Length];
        var heapLen = 0;
        void Push(long key, int idx)
        {
            if (heapLen == heapKey.Length)
            {
                Array.Resize(ref heapKey, heapKey.Length * 2);
                Array.Resize(ref heapIdx, heapIdx.Length * 2);
            }
            var i = heapLen++;
            while (i > 0)
            {
                var p = (i - 1) >> 1;
                if (heapKey[p] < key || (heapKey[p] == key && heapIdx[p] <= idx)) break;
                heapKey[i] = heapKey[p];
                heapIdx[i] = heapIdx[p];
                i = p;
            }
            heapKey[i] = key;
            heapIdx[i] = idx;
        }
        int Pop()
        {
            var res = heapIdx[0];
            var last = --heapLen;
            if (last > 0)
            {
                var key = heapKey[last];
                var idx = heapIdx[last];
                var i = 0;
                while (true)
                {
                    var l = (i << 1) + 1;
                    if (l >= last) break;
                    var r = l + 1;
                    var c = (r < last && (heapKey[r] < heapKey[l] || (heapKey[r] == heapKey[l] && heapIdx[r] < heapIdx[l]))) ? r : l;
                    if (heapKey[c] > key || (heapKey[c] == key && heapIdx[c] >= idx)) break;
                    heapKey[i] = heapKey[c];
                    heapIdx[i] = heapIdx[c];
                    i = c;
                }
                heapKey[i] = key;
                heapIdx[i] = idx;
            }
            return res;
        }

        var useAStar = false; // 扁平数组 Dijkstra 保证同代价路径 100% 与原实现逐格一致
        var gx = goal?.X ?? 0;
        var gy = goal?.Y ?? 0;
        Push(useAStar ? (long)Math.Max(Math.Abs(gx - start.X), Math.Abs(gy - start.Y)) * unit : 0, startIdx);
        while (heapLen > 0)
        {
            var idx = Pop();
            if (done[idx]) continue;
            done[idx] = true;
            if (idx == goalIdx) break;
            var cx = idx % w;
            var cy = idx / w;
            var curCost = best[idx];
            for (var s = 0; s < 8; s++)
            {
                var (dx, dy) = Steps[s];
                if (!StepSize(cx, cy, size, dx, dy, blockedMask)) continue;
                var tx = cx + dx;
                var ty = cy + dy;
                var toIdx = ty * w + tx;
                if (done[toIdx]) continue;
                var rough = IsRough(tx, ty, size);
                var cost = curCost + (rough ? 2 : 1) * unit + (dx != 0 && dy != 0 ? 1 : 0);
                if (cost / unit > budget || cost >= best[toIdx]) continue;
                best[toIdx] = cost;
                from[toIdx] = idx;
                long priority = useAStar ? cost + (long)Math.Max(Math.Abs(gx - tx), Math.Abs(gy - ty)) * unit : cost;
                Push(priority, toIdx);
            }
        }
        return (best, from, done);
    }

    /// <param name="blocked">不能穿过的格子，如敌人所在处</param>
    /// <param name="occupied">可以穿过、但不能停下的格子，如队友所在处</param>
    /// <returns>走不到时为空</returns>
    public MapPath? Path(Cell start, Cell goal, int size = 1, IReadOnlySet<Cell>? blocked = null, IReadOnlySet<Cell>? occupied = null)
    {
        for (var oy = 0; oy < size; oy++)
            for (var ox = 0; ox < size; ox++)
            {
                var c = new Cell(goal.X + ox, goal.Y + oy);
                if (!Passable(c.X, c.Y) || occupied?.Contains(c) == true) return null;
            }
        var (best, from, done) = WalkFlat(start, size, BuildMask(blocked), 100_000, goal);
        var goalIdx = goal.Y * Width + goal.X;
        if (!done[goalIdx]) return null;
        var cells = new List<Cell>();
        var startIdx = start.Y * Width + start.X;
        for (var idx = goalIdx; idx != startIdx; idx = from[idx])
            cells.Add(new(idx % Width, idx / Width));
        cells.Reverse();
        return new(best[goalIdx] / 4096, cells);
    }

    /// <summary>移动力以内能停下的格子，不含起点，按行列排序。</summary>
    public List<Cell> Reach(Cell start, int budget, int size = 1, IReadOnlySet<Cell>? blocked = null, IReadOnlySet<Cell>? occupied = null)
    {
        var (best, _, done) = WalkFlat(start, size, BuildMask(blocked), budget, null);
        var occMask = BuildMask(occupied);
        var startIdx = start.Y * Width + start.X;
        var result = new List<Cell>();
        for (var y = 0; y < Height; y++)
            for (var x = 0; x < Width; x++)
            {
                var idx = y * Width + x;
                if (!done[idx] || idx == startIdx) continue;
                if (occMask is not null)
                {
                    var hit = false;
                    for (var oy = 0; oy < size && !hit; oy++)
                        for (var ox = 0; ox < size; ox++)
                            if (Inside(x + ox, y + oy) && occMask[(y + oy) * Width + (x + ox)]) { hit = true; break; }
                    if (hit) continue;
                }
                result.Add(new(x, y));
            }
        return result;
    }

    // ---------- 视线 ----------

    /// <summary>两格中心的连线是否畅通。正好经过格角时，两侧有一侧通就算看得见。来回结果相同。</summary>
    public bool Sees(Cell a, Cell b) => Sees(a.X, a.Y, b.X, b.Y);

    private bool Sees(int ax, int ay, int bx, int by)
    {
        int nx = Math.Abs(bx - ax), ny = Math.Abs(by - ay), sx = Math.Sign(bx - ax), sy = Math.Sign(by - ay), ix = 0, iy = 0;
        int px = ax, py = ay;
        bool Clear(int x, int y) => (x == bx && y == by) || AtByte(x, y) != (byte)BattleMap.Solid;
        while (ix < nx || iy < ny)
        {
            var side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx;
            if (side == 0)
            {
                var one = !Shut(true, px, py, sx, 0) && Clear(px + sx, py) && !Shut(true, px + sx, py, 0, sy);
                var two = !Shut(true, px, py, 0, sy) && Clear(px, py + sy) && !Shut(true, px, py + sy, sx, 0);
                if (!one && !two) return false;
                px += sx; py += sy; ix++; iy++;
            }
            else if (side < 0)
            {
                if (Shut(true, px, py, sx, 0)) return false;
                px += sx; ix++;
            }
            else
            {
                if (Shut(true, px, py, 0, sy)) return false;
                py += sy; iy++;
            }
            if (!Clear(px, py)) return false;
        }
        return true;
    }

    /// <summary>从 at 看得见的格子，range 为视野格数，空表示不限。</summary>
    public List<Cell> View(Cell at, int size = 1, int? range = null)
    {
        int minX = 0, maxX = Width - 1, minY = 0, maxY = Height - 1;
        if (range is { } r)
        {
            minX = Math.Max(0, at.X - r);
            maxX = Math.Min(Width - 1, at.X + size - 1 + r);
            minY = Math.Max(0, at.Y - r);
            maxY = Math.Min(Height - 1, at.Y + size - 1 + r);
        }
        var result = new List<Cell>();
        if (size == 1)
        {
            if (!Inside(at.X, at.Y)) return result;
            for (var y = minY; y <= maxY; y++)
                for (var x = minX; x <= maxX; x++)
                    if (Sees(at.X, at.Y, x, y)) result.Add(new(x, y));
            return result;
        }
        var eyes = new List<Cell>(size * size);
        for (var oy = 0; oy < size; oy++)
            for (var ox = 0; ox < size; ox++)
                if (Inside(at.X + ox, at.Y + oy)) eyes.Add(new(at.X + ox, at.Y + oy));
        if (eyes.Count == 0) return result;
        for (var y = minY; y <= maxY; y++)
            for (var x = minX; x <= maxX; x++)
            {
                var c = new Cell(x, y);
                if (range is { } rng && Distance(at, c, size) > rng) continue;
                for (var i = 0; i < eyes.Count; i++)
                    if (Sees(eyes[i].X, eyes[i].Y, x, y)) { result.Add(c); break; }
            }
        return result;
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
        var mode = shape switch
        {
            "circle" => 0,
            "square" => 1,
            "cone" => 2,
            "line" => 3,
            _ => throw new CocException("范围形状只能是 circle、square、cone 或 line"),
        };
        var (ux, uy) = directed ? (toward!.Value.X - origin.X, toward.Value.Y - origin.Y) : (0, 0);
        var ulen2 = ux * ux + uy * uy;
        var rad2 = (2 * length + 1) * (2 * length + 1);
        var minX = Math.Max(0, origin.X - length);
        var maxX = Math.Min(Width - 1, origin.X + length);
        var minY = Math.Max(0, origin.Y - length);
        var maxY = Math.Min(Height - 1, origin.Y + length);
        var result = new List<Cell>();
        for (var y = minY; y <= maxY; y++)
            for (var x = minX; x <= maxX; x++)
            {
                int dx = x - origin.X, dy = y - origin.Y;
                var hit = mode switch
                {
                    0 => 4 * (dx * dx + dy * dy) <= rad2,
                    1 => true,
                    2 => 4 * (dx * dx + dy * dy) <= rad2 && (dx * ux + dy * uy) is > 0 and var along && 2 * Math.Abs(dx * uy - dy * ux) <= along,
                    _ => 4 * (dx * dx + dy * dy) <= rad2 && (dx * ux + dy * uy) > 0 && 4 * (long)(dx * uy - dy * ux) * (dx * uy - dy * ux) <= ulen2,
                };
                if (hit && Sees(origin.X, origin.Y, x, y)) result.Add(new(x, y));
            }
        return result;
    }
}
