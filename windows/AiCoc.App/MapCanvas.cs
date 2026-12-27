using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace AiCoc.App;

/// <summary>棋子怎样画。由使用者按战斗和角色状态算好。</summary>
/// <param name="Life">生命比例；不该知道时为空</param>
internal sealed record TokenLook(string Color, bool Current, bool Down, double? Life, ImageSource? Face, string Foot = "");

/// <summary>
/// 地图画布：底图、墙、迷雾画在底层，棋子和路线画在上层，拖动时只重画上层。
/// 只负责显示和换算坐标，做什么由使用者通过事件决定。
/// </summary>
internal sealed class MapCanvas : ZoomCanvas
{
    /// <summary>画布内部的单位：每格 40</summary>
    public const double Unit = 40;

    /// <summary>解码过的小图。内容也要对上，换底图后才不会沿用旧图</summary>
    private readonly Dictionary<string, (string Data, BitmapImage? Image)> _tiles = [];
    private string _head = "";
    private MapState? _state;
    private (string Name, Cell At)? _ping;
    private readonly DispatcherTimer _pingTimer = new() { Interval = TimeSpan.FromSeconds(4) };

    /// <summary>不按玩家视角：没探索的地方只蒙一层，仍看得见内容</summary>
    public bool ShowAll { get; set; }
    public Func<MapToken, TokenLook>? Look { get; set; }
    public string? Selected { get; set; }
    /// <summary>高亮的格子、路线和旁边的说明</summary>
    public (IReadOnlyCollection<Cell> Cells, string Color)? Highlight { get; set; }
    public (Cell From, IReadOnlyList<Cell> Cells, string Text, bool Good)? Route { get; set; }
    /// <summary>正在画的矩形，用于编辑和揭开迷雾</summary>
    public (Cell A, Cell B)? Box { get; set; }

    public MapState? State
    {
        get => _state;
        set
        {
            if (ReferenceEquals(_state, value)) return;
            var other = _state?.Map.Id != value?.Map.Id || _state?.Map.Width != value?.Map.Width || _state?.Map.Height != value?.Map.Height;
            _state = value;
            if (value is not null && value.TileHead != _head)
            {
                _tiles.Clear();
                _head = value.TileHead;
            }
            DrawBase();
            DrawTop();
            if (other) ResetView();
        }
    }

    /// <summary>坐标以格为单位，可以带小数，用来判断靠近哪条边</summary>
    protected override double Step => Unit;
    protected override Rect? Extent => _state is { Map: { Width: > 0 } m } ? new(-Unit / 2, -Unit / 2, (m.Width + 1) * Unit, (m.Height + 1) * Unit) : null;

    public MapCanvas()
    {
        RenderOptions.SetBitmapScalingMode(Base, BitmapScalingMode.LowQuality);
        _pingTimer.Tick += (_, _) =>
        {
            _pingTimer.Stop();
            _ping = null;
            DrawTop();
        };
    }

    private static readonly Dictionary<byte, Brush> ShadeCache = [];

    private static Brush Shade(byte alpha)
    {
        if (ShadeCache.TryGetValue(alpha, out var cached)) return cached;
        var b = new SolidColorBrush(Color.FromArgb(alpha, 12, 12, 16));
        b.Freeze();
        ShadeCache[alpha] = b;
        return b;
    }

    private static void DrawMergedRows(DrawingContext dc, int width, int height, Brush brush, Func<int, int, bool> match)
    {
        for (var y = 0; y < height; y++)
        {
            var start = -1;
            for (var x = 0; x <= width; x++)
            {
                var on = x < width && match(x, y);
                if (on && start < 0) start = x;
                else if (!on && start >= 0)
                {
                    dc.DrawRectangle(brush, null, new(start * Unit, y * Unit, (x - start) * Unit, Unit));
                    start = -1;
                }
            }
        }
    }

    /// <summary>格子中心在画布上的位置，界面测试用。</summary>
    public Point ToScreen(Cell c) => ToOuter(new((c.X + 0.5) * Unit, (c.Y + 0.5) * Unit));
    public static Cell CellAt(Point p) => new((int)Math.Floor(p.X), (int)Math.Floor(p.Y));

    // ---------- 绘制 ----------

    public void Ping(string name, Cell at)
    {
        _ping = (name, at);
        _pingTimer.Stop();
        _pingTimer.Start();
        DrawTop();
    }

    private static Rect RectOf(Cell c, int size = 1) => new(c.X * Unit, c.Y * Unit, size * Unit, size * Unit);

    protected override void DrawBase()
    {
        using var dc = Base.RenderOpen();
        if (_state is not { } s) return;
        var m = s.Map;
        var picture = s.Tiles.Count > 0;
        var ink = Res("Ink");
        dc.DrawRectangle(Res("Panel"), null, new(0, 0, m.Width * Unit, m.Height * Unit));
        foreach (var (key, rest) in s.Tiles)
        {
            if (!_tiles.TryGetValue(key, out var had) || had.Data != rest) _tiles[key] = had = (rest, MapImages.Tile(s.TileHead, rest));
            // 略微放大，免得缩放后露出缝隙
            if (had.Image is { } img) dc.DrawImage(img, Rect.Inflate(RectOf(Cell.Parse(key)), 0.4, 0.4));
        }
        var solid = picture ? Fade("Ink", 0.12) : Fade("Ink", 0.55);
        var rough = Fade("Mark", picture ? 0.18 : 0.28);
        var block = Fade("Muted", picture ? 0.25 : 0.5);
        var grid = new Pen(Fade("Line", picture ? 0.6 : 0.9), 1);
        grid.Freeze();
        for (var x = 0; x <= m.Width; x++) dc.DrawLine(grid, new(x * Unit, 0), new(x * Unit, m.Height * Unit));
        for (var y = 0; y <= m.Height; y++) dc.DrawLine(grid, new(0, y * Unit), new(m.Width * Unit, y * Unit));
        DrawMergedRows(dc, m.Width, m.Height, solid, (x, y) => m.Rows[y][x] == BattleMap.Solid);
        DrawMergedRows(dc, m.Width, m.Height, rough, (x, y) => m.Rows[y][x] == BattleMap.Rough);
        for (var y = 0; y < m.Height; y++)
            for (var x = 0; x < m.Width; x++)
                if (m.Rows[y][x] == BattleMap.Obstacle)
                    dc.DrawRoundedRectangle(block, null, Rect.Inflate(RectOf(new(x, y)), -6, -6), 5, 5);
        var wall = new Pen(ink, 5) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        var door = CachedPen("Mark", 8);
        var window = CachedPen("Accent", 4, DashStyles.Dash);
        var secret = CachedPen("Danger", 6, DashStyles.Dot);
        wall.Freeze();
        foreach (var e in m.Edges)
        {
            Point a = new(e.X * Unit, e.Y * Unit), b = e.Side == "n" ? new(a.X + Unit, a.Y) : new(a.X, a.Y + Unit);
            if (e.Kind == EdgeKind.Wall) dc.DrawLine(wall, a, b);
            else if (e.Kind == EdgeKind.Window) dc.DrawLine(window, a, b);
            else if (e.Open)
            {
                // 开着的门画成向一侧转开
                var to = e.Side == "n" ? new Point(a.X + Unit * 0.35, a.Y + Unit * 0.75) : new Point(a.X + Unit * 0.75, a.Y + Unit * 0.35);
                dc.DrawLine(e.Secret ? secret : door, a, to);
            }
            else dc.DrawLine(e.Secret ? secret : door, a, b);
        }
        // 迷雾：没探索的地方对玩家全黑，对 KP 半透明；探索过但现在看不见的略暗
        DrawMergedRows(dc, m.Width, m.Height, Shade((byte)(ShowAll ? 130 : 235)), (x, y) => !CellSet.Has(s.Explored, m.Width, x, y));
        DrawMergedRows(dc, m.Width, m.Height, Shade((byte)(ShowAll ? 40 : 90)), (x, y) => CellSet.Has(s.Explored, m.Width, x, y) && !CellSet.Has(s.Visible, m.Width, x, y));
        foreach (var l in m.Labels) Sign(dc, l.Text, new((l.X + 0.5) * Unit, (l.Y + 0.5) * Unit), l.Secret ? "Danger" : "Ink");
        foreach (var a in m.Areas)
        {
            var (p, q) = BattleMap.Box(a);
            Sign(dc, a.Name, new((p.X + q.X + 1) * Unit / 2, p.Y * Unit + 11), "Muted");
        }
    }

    public override void DrawTop()
    {
        using var dc = Top.RenderOpen();
        if (_state is not { } s) return;
        if (Highlight is { } h)
        {
            var b = Fade(h.Color, 0.3);
            foreach (var c in h.Cells) dc.DrawRectangle(b, null, RectOf(c));
        }
        if (Box is { } box)
        {
            var r = Rect.Union(RectOf(box.A), RectOf(box.B));
            dc.DrawRectangle(Fade("Accent", 0.25), new Pen(Res("Accent"), 3), r);
        }
        foreach (var t in s.Tokens) Token(dc, t);
        if (Route is { } route)
        {
            var color = route.Good ? "Accent" : "Danger";
            var pen = new Pen(Res(color), 5) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Triangle };
            var last = route.From;
            foreach (var c in route.Cells)
            {
                dc.DrawLine(pen, Center(last), Center(c));
                last = c;
            }
            Sign(dc, route.Text, new(Center(last).X, Center(last).Y - Unit * 0.95), color);
        }
        if (_ping is { } p)
        {
            var pulse = new DoubleAnimation(8, Unit * 1.3, TimeSpan.FromSeconds(0.9)) { RepeatBehavior = RepeatBehavior.Forever }.CreateClock();
            dc.DrawEllipse(null, new Pen(Res("Danger"), 4), Center(p.At), null, 8, pulse, 8, pulse);
            Sign(dc, p.Name, new(Center(p.At).X, Center(p.At).Y - Unit * 0.8), "Danger");
        }
    }

    private static Point Center(Cell c) => new((c.X + 0.5) * Unit, (c.Y + 0.5) * Unit);

    private void Token(DrawingContext dc, MapToken t)
    {
        var look = Look?.Invoke(t) ?? new("Accent", false, false, null, null);
        var r = RectOf(t.At, t.Side);
        var mid = new Point(r.X + r.Width / 2, r.Y + r.Height / 2);
        var radius = r.Width / 2 - 4;
        dc.PushOpacity(t.Hidden ? 0.5 : look.Down ? 0.55 : 1);
        if (look.Current) dc.DrawEllipse(Fade("Mark", 0.35), new Pen(Res("Mark"), 3), mid, radius + 5, radius + 5);
        var edge = new Pen(Res(look.Color), 4) { DashStyle = t.Hidden ? DashStyles.Dash : DashStyles.Solid };
        Brush fill = look.Face is null ? Res("Panel") : new ImageBrush(look.Face) { Stretch = Stretch.UniformToFill };
        // 物件画成方块，和人物一眼分得开
        if (t.Prop is { } prop) dc.DrawRoundedRectangle(prop.Block == PropBlock.None ? Fade("Panel", 0.7) : fill, edge, new(mid.X - radius, mid.Y - radius, radius * 2, radius * 2), 6, 6);
        else dc.DrawEllipse(fill, edge, mid, radius, radius);
        if (t.Light is > 0) dc.DrawEllipse(null, new Pen(Res("Mark"), 2) { DashStyle = DashStyles.Dot }, mid, radius + 3, radius + 3);
        if (look.Face is null)
        {
            var f = MapImages.Text(t.Name[..1], radius * 0.95, Res(look.Color), true);
            dc.DrawText(f, new(mid.X - f.Width / 2, mid.Y - f.Height / 2));
        }
        if (look.Down)
        {
            var cross = new Pen(Res("Danger"), 4);
            dc.DrawLine(cross, new(mid.X - radius * 0.6, mid.Y - radius * 0.6), new(mid.X + radius * 0.6, mid.Y + radius * 0.6));
            dc.DrawLine(cross, new(mid.X + radius * 0.6, mid.Y - radius * 0.6), new(mid.X - radius * 0.6, mid.Y + radius * 0.6));
        }
        if (look.Life is { } life)
        {
            dc.DrawRectangle(Shade(140), null, new(r.X + 4, r.Bottom - 6, r.Width - 8, 5));
            dc.DrawRectangle(Res(life > 0.5 ? "Good" : "Danger"), null, new(r.X + 4, r.Bottom - 6, (r.Width - 8) * Math.Clamp(life, 0, 1), 5));
        }
        dc.Pop();
        if (Selected == t.Id) dc.DrawRectangle(null, new Pen(Res("Accent"), 2) { DashStyle = DashStyles.Dash }, r);
        // 相邻棋子的名字容易互相压住：平时只写名字，选中才加说明
        Sign(dc, look.Foot.Length > 0 && Selected == t.Id ? $"{t.Name} · {look.Foot}" : t.Name, new(mid.X, r.Bottom + 6), "Ink", 11);
    }
}
