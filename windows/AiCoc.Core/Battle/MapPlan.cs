namespace AiCoc.Core;

// 都有默认值：模型漏写时按空文字处理，由后面的检查说明缺了什么

/// <summary>房间或走廊，两个对角格之间的矩形。</summary>
public sealed record PlanRoom(string Name = "", string From = "", string To = "");
/// <param name="Side">门窗在这一格的哪一边：n、e、s、w</param>
public sealed record PlanDoor(string At = "", string Side = "", EdgeKind Kind = EdgeKind.Door, bool Open = false, bool Secret = false);
/// <summary>沿着一排格子的同一边砌墙。</summary>
public sealed record PlanWall(string From = "", string To = "", string Side = "");
/// <param name="Kind">floor、rough、obstacle、solid</param>
public sealed record PlanTerrain(string Kind = "", string From = "", string To = "");
public sealed record PlanLabel(string At = "", string Text = "", bool Secret = false);

/// <summary>模型或人用房间、门和标注描述的地图，由程序检查并画成格子。</summary>
public sealed record MapPlan
{
    public string Title { get; init; } = "";
    public int Width { get; init; }
    public int Height { get; init; }
    public List<PlanRoom> Rooms { get; init; } = [];
    public List<PlanDoor> Doors { get; init; } = [];
    public List<PlanWall> Walls { get; init; } = [];
    public List<PlanTerrain> Terrain { get; init; } = [];
    public List<PlanLabel> Labels { get; init; } = [];

    private Cell At(string text)
    {
        var c = Cell.Parse(text);
        return c.X < Width && c.Y < Height ? c : throw new CocException($"{c} 超出了地图，右下角是 {new Cell(Width - 1, Height - 1)}");
    }

    private (Cell A, Cell B) Box(string from, string to)
    {
        var (a, b) = (At(from), At(to));
        return (new(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y)), new(Math.Max(a.X, b.X), Math.Max(a.Y, b.Y)));
    }

    internal static (int X, int Y, string Side) Edge(Cell c, string side) => side switch
    {
        "n" => (c.X, c.Y, "n"), "w" => (c.X, c.Y, "w"), "s" => (c.X, c.Y + 1, "n"), "e" => (c.X + 1, c.Y, "w"),
        _ => throw new CocException($"“{side}”不是方向，只能是 n、e、s、w"),
    };

    /// <summary>
    /// 画成地图。有房间时，房间以外都是实心；没有房间就是一片空地。
    /// 越界、房间重叠、门不在墙上、房间走不到时抛出，说明怎样改。
    /// </summary>
    /// <param name="skipped">不为空时按草稿处理：有问题的内容逐项跳过并记在这里，也不要求房间连通</param>
    public BattleMap Build(List<string>? skipped = null)
    {
        void Try(Action run)
        {
            if (skipped is null)
            {
                run();
                return;
            }
            try
            {
                run();
            }
            catch (CocException e)
            {
                skipped.Add(e.Message);
            }
        }
        if (Width is < 3 or > BattleMap.MaxSide || Height is < 3 or > BattleMap.MaxSide) throw new CocException($"地图的宽和高应在 3–{BattleMap.MaxSide} 格之间");
        var cells = new char[Width * Height];
        Array.Fill(cells, Rooms.Count > 0 ? BattleMap.Solid : BattleMap.Floor);
        var owner = new int[Width * Height];
        Array.Fill(owner, -1);
        var edges = new Dictionary<(int Y, int X, string Side), MapEdge>();
        void Wall((int X, int Y, string Side) e) => edges[(e.Y, e.X, e.Side)] = new(e.X, e.Y, e.Side, EdgeKind.Wall);

        for (var n = 0; n < Rooms.Count; n++)
        {
            var r = n;
            Try(() => Carve(r));
        }
        void Carve(int r)
        {
            var (a, b) = Box(Rooms[r].From, Rooms[r].To);
            for (var y = a.Y; y <= b.Y; y++)
                for (var x = a.X; x <= b.X; x++)
                {
                    var i = y * Width + x;
                    if (owner[i] >= 0) throw new CocException($"“{Rooms[r].Name}”和“{Rooms[owner[i]].Name}”在 {new Cell(x, y)} 重叠了，请让房间互不相交");
                    (owner[i], cells[i]) = (r, BattleMap.Floor);
                    if (x == a.X) Wall(Edge(new(x, y), "w"));
                    if (x == b.X) Wall(Edge(new(x, y), "e"));
                    if (y == a.Y) Wall(Edge(new(x, y), "n"));
                    if (y == b.Y) Wall(Edge(new(x, y), "s"));
                }
        }
        foreach (var w in Walls) Try(() =>
        {
            var (a, b) = Box(w.From, w.To);
            if (a.X != b.X && a.Y != b.Y) throw new CocException($"墙 {w.From}–{w.To} 必须在同一行或同一列");
            for (var y = a.Y; y <= b.Y; y++)
                for (var x = a.X; x <= b.X; x++) Wall(Edge(new(x, y), w.Side));
        });
        foreach (var t in Terrain) Try(() =>
        {
            var mark = t.Kind switch
            {
                "floor" => BattleMap.Floor, "rough" => BattleMap.Rough, "obstacle" => BattleMap.Obstacle, "solid" => BattleMap.Solid,
                _ => throw new CocException($"“{t.Kind}”不是地形，只能是 floor、rough、obstacle、solid"),
            };
            var (a, b) = Box(t.From, t.To);
            for (var y = a.Y; y <= b.Y; y++)
                for (var x = a.X; x <= b.X; x++) cells[y * Width + x] = mark;
        });
        foreach (var d in Doors) Try(() =>
        {
            var e = Edge(At(d.At), d.Side);
            if (!edges.ContainsKey((e.Y, e.X, e.Side))) throw new CocException($"{d.At} 的 {d.Side} 边没有墙，门窗要开在墙上");
            edges[(e.Y, e.X, e.Side)] = new(e.X, e.Y, e.Side, d.Kind) { Open = d.Kind == EdgeKind.Door && d.Open, Secret = d.Secret };
        });
        var labels = new List<MapLabel>();
        foreach (var l in Labels) Try(() =>
        {
            var c = At(l.At);
            if (l.Text.Trim().Length is 0 or > 80) throw new CocException($"{c} 的标注应为 1–80 字");
            labels.Add(new(c.X, c.Y, l.Text) { Secret = l.Secret });
        });
        var map = new BattleMap
        {
            Title = Title, Width = Width, Height = Height, Rows = [.. Enumerable.Range(0, Height).Select(y => new string(cells, y * Width, Width))],
            Edges = [.. edges.OrderBy(x => x.Key.Y).ThenBy(x => x.Key.X).ThenBy(x => x.Key.Side, StringComparer.Ordinal).Select(x => x.Value)],
            Labels = labels,
        };
        if (skipped is null) Connected(map, owner);
        return map with { Areas = [.. Rooms.Where((r, i) => r.Name.Length > 0 && owner.Contains(i))] };
    }

    /// <summary>门全部打开后，每个房间都要能从第一个房间走到。</summary>
    private void Connected(BattleMap map, int[] owner)
    {
        if (Rooms.Count < 2) return;
        var grid = new MapGrid(map with { Edges = [.. map.Edges.Select(e => e.Kind == EdgeKind.Door ? e with { Open = true } : e)] });
        var first = Enumerable.Range(0, owner.Length).Where(i => owner[i] == 0).Select(i => new Cell(i % Width, i / Width)).Where(c => grid.At(c) is BattleMap.Floor or BattleMap.Rough).ToList();
        if (first.Count == 0) throw new CocException($"“{Rooms[0].Name}”里没有可以站立的格子");
        var seen = grid.Reach(first[0], 100_000).Append(first[0]).Select(c => owner[c.Y * Width + c.X]).ToHashSet();
        var lost = Enumerable.Range(0, Rooms.Count).Where(r => !seen.Contains(r)).Select(r => Rooms[r].Name).ToList();
        if (lost.Count > 0) throw new CocException($"从“{Rooms[0].Name}”走不到：{string.Join('、', lost)}。请用门把相邻的房间连起来");
    }
}
