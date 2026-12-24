using Wpf.Ui.Controls;

namespace AiCoc.App;

public static partial class Ui
{
    /// <summary>可点击的列表项。</summary>
    public static CardAction Item(UIElement content, string name, Action open)
    {
        var b = new CardAction { Content = content, HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new(14, 12, 14, 12) }.Name(name);
        b.Click += async (_, _) => await Attempt(() =>
        {
            open();
            return Task.CompletedTask;
        });
        return b;
    }

    /// <summary>展开时才生成内容，条目很多时也不卡。</summary>
    public static Expander LazyFold(string title, Func<UIElement> body)
    {
        var e = new CardExpander { Header = Text(title, 14, true), ContentPadding = new(16) }.Name(title);
        e.Expanded += (_, _) => e.Content ??= body();
        return e;
    }

    public static void Pick(ComboBox c, string value) => c.SelectedItem = c.Items.Cast<Option>().FirstOrDefault(o => o.Value == value);

    public static Border? Notes(string title, IReadOnlyCollection<string> lines) =>
        lines.Count == 0 ? null : Note(Col(4, lines.Select(UIElement? (l) => Text($"· {l}")).Prepend(Text(title, 14, true))));

    /// <summary>列表中的一行：左侧内容占满，右侧是操作。</summary>
    public static Border Line(FrameworkElement content, params IEnumerable<UIElement?> actions) =>
        Box(Row(actions.Prepend(content.Grow(140))), "Panel2", null, 12, 6);

    public static Border StatBox(string label, UIElement value, UIElement? foot = null)
    {
        var name = Text(label, 13);
        name.TextAlignment = TextAlignment.Center;
        if (value is TextBlock v) v.TextAlignment = TextAlignment.Center;
        if (foot is TextBlock f) f.TextAlignment = TextAlignment.Center;
        return Box(Col(2, name, value, foot), "Panel2", null, 8, 6);
    }

    public static string HalfFifth(int v) => $"{v / 2} / {v / 5}";
}
