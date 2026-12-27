using System.Windows.Input;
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
internal sealed class MapCanvas : FrameworkElement
{
    /// <summary>画布内部的单位：每格 40</summary>
    public const double Unit = 40;

    private readonly VisualCollection _layers;
    private readonly DrawingVisual _base = new(), _top = new();
    private readonly MatrixTransform _view = new();
    /// <summary>解码过的小图。内容也要对上，换底图后才不会沿用旧图</summary>
    private readonly Dictionary<string, (string Data, BitmapImage? Image)> _tiles = [];
    private string _head = "";
    private MapState? _state;
    /// <summary>用户还没有自己缩放或平移，画布变大变小时继续显示整张地图</summary>
    private bool _auto = true;
    private Point? _pan;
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

    /// <summary>按下、拖动和松开，坐标为格子（可以带小数，用来判断靠近哪条边）</summary>
    public event Action<Point>? Pressed, Dragged, Released;
    /// <summary>返回 true 表示这次按下由使用者处理，否则用来平移画面</summary>
    public Func<Point, bool>? Grab { get; set; }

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
            if (other) _auto = true;
            DrawBase();
            DrawTop();
            if (other) Fit();
        }
    }

    public MapCanvas()
    {
        _layers = new(this) { _base, _top };
        _base.Transform = _top.Transform = _view;
        RenderOptions.SetBitmapScalingMode(_base, BitmapScalingMode.LowQuality);
        ClipToBounds = true;
        Focusable = true;
        FocusVisualStyle = null;
        SizeChanged += (_, _) =>
        {
            if (_auto) Fit();
        };
        Theme.Changed += Redraw;
        Unloaded += (_, _) => Theme.Changed -= Redraw;
        _pingTimer.Tick += (_, _) =>
        {
            _pingTimer.Stop();
            _ping = null;
            DrawTop();
        };
    }

    protected override int VisualChildrenCount => _layers.Count;
    protected override Visual GetVisualChild(int index) => _layers[index];
    protected override void OnRender(DrawingContext dc) => dc.DrawRectangle(Res("Panel2"), null, new(0, 0, ActualWidth, ActualHeight));

    private static Brush Res(string key) => (Brush)Application.Current.Resources[$"Coc.{key}"];
    private static Brush Fade(string key, double opacity)
    {
        var b = Res(key).Clone();
        b.Opacity = opacity;
        return b;
    }
    private static Brush Shade(byte alpha) => new SolidColorBrush(Color.FromArgb(alpha, 12, 12, 16));

    private void Redraw()
    {
        InvalidateVisual();
        DrawBase();
        DrawTop();
    }

    // ---------- 缩放 ----------

    public void Fit()
    {
        if (_state is not { } s || ActualWidth < 40 || ActualHeight < 40) return;
        var k = Math.Min(ActualWidth / ((s.Map.Width + 1) * Unit), ActualHeight / ((s.Map.Height + 1) * Unit));
        _view.Matrix = new(k, 0, 0, k, (ActualWidth - s.Map.Width * Unit * k) / 2, (ActualHeight - s.Map.Height * Unit * k) / 2);
        _auto = true;
    }

    public void Zoom(double by, Point? at = null)
    {
        var m = _view.Matrix;
        var k = Math.Clamp(m.M11 * by, 0.12, 3);
        var p = at ?? new(ActualWidth / 2, ActualHeight / 2);
        m.ScaleAt(k / m.M11, k / m.M11, p.X, p.Y);
        _view.Matrix = m;
        _auto = false;
    }

    private Point ToMap(Point p)
    {
        var m = _view.Matrix;
        m.Invert();
        var q = m.Transform(p);
        return new(q.X / Unit, q.Y / Unit);
    }

    /// <summary>格子中心在画布上的位置，界面测试用。</summary>
    public Point ToScreen(Cell c) => _view.Matrix.Transform(new Point((c.X + 0.5) * Unit, (c.Y + 0.5) * Unit));
    public static Cell CellAt(Point p) => new((int)Math.Floor(p.X), (int)Math.Floor(p.Y));

    // ---------- 鼠标 ----------

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        Zoom(e.Delta > 0 ? 1.2 : 1 / 1.2, e.GetPosition(this));
        e.Handled = true;
    }

    protected override void OnMouseDown(MouseButtonEventArgs e)
    {
        Focus();
        var at = e.GetPosition(this);
        if (e.ChangedButton == MouseButton.Left) Press(at);
        else _pan = at;
        CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (IsMouseCaptured) Drag(e.GetPosition(this));
    }

    protected override void OnMouseUp(MouseButtonEventArgs e)
    {
        if (!IsMouseCaptured) return;
        ReleaseMouseCapture();
        Release(e.GetPosition(this));
    }

    internal void Press(Point at)
    {
        var p = ToMap(at);
        if (Grab?.Invoke(p) == true) Pressed?.Invoke(p);
        else _pan = at;
    }
    internal void Drag(Point at)
    {
        if (_pan is { } from)
        {
            var m = _view.Matrix;
            m.Translate(at.X - from.X, at.Y - from.Y);
            _view.Matrix = m;
            (_pan, _auto) = (at, false);
        }
        else Dragged?.Invoke(ToMap(at));
    }
    internal void Release(Point at)
    {
        if (_pan is null) Released?.Invoke(ToMap(at));
        _pan = null;
    }

    // ---------- 绘制 ----------

    public void Ping(string name, Cell at)
    {
        _ping = (name, at);
        _pingTimer.Stop();
        _pingTimer.Start();
        DrawTop();
    }

    private static Rect RectOf(Cell c, int size = 1) => new(c.X * Unit, c.Y * Unit, size * Unit, size * Unit);

    private void DrawBase()
    {
        using var dc = _base.RenderOpen();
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
        for (var x = 0; x <= m.Width; x++) dc.DrawLine(grid, new(x * Unit, 0), new(x * Unit, m.Height * Unit));
        for (var y = 0; y <= m.Height; y++) dc.DrawLine(grid, new(0, y * Unit), new(m.Width * Unit, y * Unit));
        for (var y = 0; y < m.Height; y++)
            for (var x = 0; x < m.Width; x++)
            {
                var c = new Cell(x, y);
                switch (m.Rows[y][x])
                {
                    case BattleMap.Solid: dc.DrawRectangle(solid, null, RectOf(c)); break;
                    case BattleMap.Rough: dc.DrawRectangle(rough, null, RectOf(c)); break;
                    case BattleMap.Obstacle: dc.DrawRoundedRectangle(block, null, Rect.Inflate(RectOf(c), -6, -6), 5, 5); break;
                }
            }
        var wall = new Pen(ink, 5) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        var door = new Pen(Res("Mark"), 8);
        var window = new Pen(Res("Accent"), 4) { DashStyle = DashStyles.Dash };
        var secret = new Pen(Res("Danger"), 6) { DashStyle = DashStyles.Dot };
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
        for (var y = 0; y < m.Height; y++)
            for (var x = 0; x < m.Width; x++)
            {
                var c = new Cell(x, y);
                var shade = !s.IsExplored(c) ? (byte)(ShowAll ? 130 : 235) : !s.IsVisible(c) ? (byte)(ShowAll ? 40 : 90) : (byte)0;
                if (shade > 0) dc.DrawRectangle(Shade(shade), null, RectOf(c));
            }
        foreach (var l in m.Labels) Sign(dc, l.Text, new((l.X + 0.5) * Unit, (l.Y + 0.5) * Unit), l.Secret ? "Danger" : "Ink");
        foreach (var a in m.Areas)
        {
            var (p, q) = BattleMap.Box(a);
            Sign(dc, a.Name, new((p.X + q.X + 1) * Unit / 2, p.Y * Unit + 11), "Muted");
        }
    }

    private static void Sign(DrawingContext dc, string text, Point center, string color, double size = 13)
    {
        var f = MapImages.Text(text, size, Res(color));
        dc.DrawRoundedRectangle(Fade("Panel", 0.82), null, new(center.X - f.Width / 2 - 4, center.Y - f.Height / 2 - 1, f.Width + 8, f.Height + 2), 4, 4);
        dc.DrawText(f, new(center.X - f.Width / 2, center.Y - f.Height / 2));
    }

    /// <summary>选中、路线等变化后调用。</summary>
    public void DrawTop()
    {
        using var dc = _top.RenderOpen();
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
        dc.DrawEllipse(fill, edge, mid, radius, radius);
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
