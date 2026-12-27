using System.Windows.Input;

namespace AiCoc.App;

/// <summary>可以平移和缩放的自绘画布，地图与线索墙共用。底层与上层分开，拖动时只重画上层。</summary>
internal abstract class ZoomCanvas : FrameworkElement
{
    private readonly VisualCollection _layers;
    private readonly MatrixTransform _view = new();
    /// <summary>用户还没有自己缩放或平移，画布变大变小时继续显示全部内容</summary>
    private bool _auto = true;
    private Point? _pan;

    protected DrawingVisual Base { get; } = new();
    protected DrawingVisual Top { get; } = new();
    /// <summary>交给使用者的坐标以多少绘制单位为 1</summary>
    protected virtual double Step => 1;
    protected virtual double MaxFit => double.MaxValue;
    /// <summary>全部内容的范围；没有内容时为空</summary>
    protected abstract Rect? Extent { get; }

    /// <summary>按下、拖动和松开</summary>
    public event Action<Point>? Pressed, Dragged, Released;
    /// <summary>返回 true 表示这次按下由使用者处理，否则用来平移画面</summary>
    public Func<Point, bool>? Grab { get; set; }

    private static readonly Dictionary<(string Key, double Opacity), Brush> FadeCache = [];
    private static readonly Dictionary<(string Key, double Width, DashStyle? Dash), Pen> PenCache = [];
    private static int _cacheThemeGen;
    private static int _themeGen;

    protected ZoomCanvas()
    {
        _layers = new(this) { Base, Top };
        Base.Transform = Top.Transform = _view;
        ClipToBounds = true;
        Focusable = true;
        FocusVisualStyle = null;
        SizeChanged += (_, _) =>
        {
            if (_auto) Fit();
        };
        Theme.Changed += OnThemeChanged;
        Unloaded += (_, _) => Theme.Changed -= OnThemeChanged;
    }

    private void OnThemeChanged()
    {
        _themeGen++;
        Redraw();
    }

    private static void SyncThemeCache()
    {
        if (_cacheThemeGen == _themeGen) return;
        FadeCache.Clear();
        PenCache.Clear();
        _cacheThemeGen = _themeGen;
    }

    protected abstract void DrawBase();
    /// <summary>选中、拖动等变化后调用。</summary>
    public abstract void DrawTop();

    protected override int VisualChildrenCount => _layers.Count;
    protected override Visual GetVisualChild(int index) => _layers[index];
    protected override void OnRender(DrawingContext dc) => dc.DrawRectangle(Res("Panel2"), null, new(0, 0, ActualWidth, ActualHeight));

    protected static Brush Res(string key) => (Brush)Application.Current.Resources[$"Coc.{key}"];
    protected static Brush Fade(string key, double opacity)
    {
        SyncThemeCache();
        if (FadeCache.TryGetValue((key, opacity), out var cached)) return cached;
        var b = Res(key).Clone();
        b.Opacity = opacity;
        b.Freeze();
        FadeCache[(key, opacity)] = b;
        return b;
    }

    protected static Pen CachedPen(string key, double width, DashStyle? dash = null)
    {
        SyncThemeCache();
        if (PenCache.TryGetValue((key, width, dash), out var cached)) return cached;
        var p = new Pen(Res(key), width) { DashStyle = dash ?? DashStyles.Solid };
        p.Freeze();
        PenCache[(key, width, dash)] = p;
        return p;
    }

    protected void Redraw()
    {
        InvalidateVisual();
        DrawBase();
        DrawTop();
    }

    protected static void Sign(DrawingContext dc, string text, Point center, string color, double size = 13)
    {
        var f = MapImages.Text(text, size, Res(color));
        dc.DrawRoundedRectangle(Fade("Panel", 0.82), null, new(center.X - f.Width / 2 - 4, center.Y - f.Height / 2 - 1, f.Width + 8, f.Height + 2), 4, 4);
        dc.DrawText(f, new(center.X - f.Width / 2, center.Y - f.Height / 2));
    }

    // ---------- 缩放 ----------

    public void Fit()
    {
        if (Extent is not { Width: > 0, Height: > 0 } r || ActualWidth < 40 || ActualHeight < 40) return;
        var k = Math.Min(MaxFit, Math.Min(ActualWidth / r.Width, ActualHeight / r.Height));
        _view.Matrix = new(k, 0, 0, k, (ActualWidth - r.Width * k) / 2 - r.X * k, (ActualHeight - r.Height * k) / 2 - r.Y * k);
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

    private Point ToInner(Point p)
    {
        var m = _view.Matrix;
        m.Invert();
        var q = m.Transform(p);
        return new(q.X / Step, q.Y / Step);
    }
    protected Point ToOuter(Point p) => _view.Matrix.Transform(p);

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
        var p = ToInner(at);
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
        else Dragged?.Invoke(ToInner(at));
    }
    internal void Release(Point at)
    {
        if (_pan is null) Released?.Invoke(ToInner(at));
        _pan = null;
    }

    protected void Refit()
    {
        if (_auto) Fit();
    }

    protected void ResetView()
    {
        _auto = true;
        Fit();
    }
}
