namespace AiCoc.App;

/// <summary>纵向排列，自带间距。</summary>
public sealed class VStack : Panel
{
    public double Spacing { get; init; } = 8;

    private IEnumerable<UIElement> Shown => InternalChildren.Cast<UIElement>().Where(c => c.Visibility != Visibility.Collapsed);

    protected override Size MeasureOverride(Size s)
    {
        double w = 0, h = 0;
        var n = 0;
        foreach (UIElement c in InternalChildren)
        {
            c.Measure(new(s.Width, double.PositiveInfinity));
            if (c.Visibility == Visibility.Collapsed) continue;
            w = Math.Max(w, c.DesiredSize.Width);
            h += c.DesiredSize.Height + (n++ > 0 ? Spacing : 0);
        }
        return new(w, h);
    }

    protected override Size ArrangeOverride(Size s)
    {
        double y = 0;
        foreach (var c in Shown)
        {
            c.Arrange(new(0, y, s.Width, c.DesiredSize.Height));
            y += c.DesiredSize.Height + Spacing;
        }
        return s;
    }
}

/// <summary>横向排列，放不下就换行。标记 Grow 的子项占满本行剩余宽度。</summary>
public sealed class Flow : Panel
{
    public double Spacing { get; init; } = 8;
    public bool AlignRight { get; init; }

    public static readonly DependencyProperty GrowProperty = DependencyProperty.RegisterAttached("Grow", typeof(bool), typeof(Flow));

    private sealed record Line(List<UIElement> Items, List<double> Widths, double Height);
    private List<Line> _lines = [];

    private static bool Grows(UIElement e) => (bool)e.GetValue(GrowProperty);
    /// <summary>略放宽一点：正好等于所需宽度时，文字会因取整误差多折一行。</summary>
    private static double Natural(UIElement e, double max) => Math.Min(Math.Ceiling(e.DesiredSize.Width) + 1, max);
    private static double MinOf(UIElement e) => e is FrameworkElement { MinWidth: > 0 } f ? f.MinWidth : 60;

    protected override Size MeasureOverride(Size s)
    {
        _lines = [];
        var items = new List<UIElement>();
        double used = 0, total = 0, widest = 0;
        void Break()
        {
            if (items.Count == 0) return;
            var grow = items.Count(Grows);
            var spare = double.IsInfinity(s.Width) || grow == 0 ? 0 : Math.Max(0, s.Width - used) / grow;
            var widths = new List<double>();
            foreach (var c in items)
            {
                var w = Grows(c) ? MinOf(c) + spare : Natural(c, s.Width);
                c.Measure(new(w, double.PositiveInfinity));
                widths.Add(w);
            }
            var h = items.Max(c => c.DesiredSize.Height);
            total += h + (_lines.Count > 0 ? Spacing : 0);
            widest = Math.Max(widest, grow > 0 && !double.IsInfinity(s.Width) ? s.Width : used);
            _lines.Add(new(items, widths, h));
            items = [];
            used = 0;
        }
        foreach (UIElement c in InternalChildren)
        {
            if (c.Visibility == Visibility.Collapsed) continue;
            c.Measure(new(s.Width, double.PositiveInfinity));
            var w = Grows(c) ? MinOf(c) : Natural(c, s.Width);
            if (items.Count > 0 && used + Spacing + w > s.Width) Break();
            used += w + (items.Count > 0 ? Spacing : 0);
            items.Add(c);
        }
        Break();
        return new(Math.Min(widest, s.Width), total);
    }

    protected override Size ArrangeOverride(Size s)
    {
        double y = 0;
        foreach (var line in _lines)
        {
            var x = AlignRight ? Math.Max(0, s.Width - line.Widths.Sum() - Spacing * (line.Items.Count - 1)) : 0;
            for (var i = 0; i < line.Items.Count; i++)
            {
                line.Items[i].Arrange(new(x, y, line.Widths[i], line.Height));
                x += line.Widths[i] + Spacing;
            }
            y += line.Height + Spacing;
        }
        return s;
    }
}

/// <summary>等宽多列，按最小列宽自动决定列数。标记 Wide 的子项独占一行。</summary>
public sealed class Columns : Panel
{
    public double MinColumn { get; init; } = 200;
    public double Spacing { get; init; } = 12;
    /// <summary>项目很少时也不拉伸到超过这个宽度</summary>
    public double MaxColumn { get; init; } = double.PositiveInfinity;

    public static readonly DependencyProperty WideProperty = DependencyProperty.RegisterAttached("Wide", typeof(bool), typeof(Columns));

    private List<(UIElement Item, Rect Slot)> _slots = [];

    protected override Size MeasureOverride(Size s)
    {
        var width = double.IsInfinity(s.Width) ? MinColumn * 3 : s.Width;
        var n = Math.Max(1, (int)((width + Spacing) / (MinColumn + Spacing)));
        var col = Math.Min(MaxColumn, (width - Spacing * (n - 1)) / n);
        _slots = [];
        var row = new List<UIElement>();
        double y = 0;
        void Break()
        {
            if (row.Count == 0) return;
            var h = row.Max(c => c.DesiredSize.Height);
            for (var i = 0; i < row.Count; i++) _slots.Add((row[i], new(i * (col + Spacing), y, col, h)));
            y += h + Spacing;
            row.Clear();
        }
        foreach (UIElement c in InternalChildren)
        {
            if (c.Visibility == Visibility.Collapsed) continue;
            if ((bool)c.GetValue(WideProperty))
            {
                Break();
                c.Measure(new(width, double.PositiveInfinity));
                _slots.Add((c, new(0, y, width, c.DesiredSize.Height)));
                y += c.DesiredSize.Height + Spacing;
                continue;
            }
            c.Measure(new(col, double.PositiveInfinity));
            row.Add(c);
            if (row.Count == n) Break();
        }
        Break();
        return new(double.IsInfinity(s.Width) ? width : s.Width, Math.Max(0, y - Spacing));
    }

    protected override Size ArrangeOverride(Size s)
    {
        foreach (var (item, slot) in _slots) item.Arrange(slot);
        return s;
    }
}
