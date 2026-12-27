using System.Text.RegularExpressions;
using System.Windows.Automation;
using System.Windows.Documents;
using System.Windows.Media.Imaging;
using AiCoc.Core.Llm;
using Microsoft.Win32;

namespace AiCoc.App;

public sealed record Option(string Value, string Label);

/// <summary>控件工厂。颜色一律引用主题资源，切换主题时自动更新。</summary>
public static partial class Ui
{
    // ---------- 通用 ----------

    public static T Res<T>(this T e, DependencyProperty p, string key) where T : FrameworkElement
    {
        e.SetResourceReference(p, $"Coc.{key}");
        return e;
    }
    public static T Grow<T>(this T e, double min = 60) where T : FrameworkElement
    {
        e.SetValue(Flow.GrowProperty, true);
        e.MinWidth = min;
        return e;
    }
    public static T Wide<T>(this T e) where T : UIElement
    {
        e.SetValue(Columns.WideProperty, true);
        return e;
    }
    public static T Name<T>(this T e, string name) where T : DependencyObject
    {
        AutomationProperties.SetName(e, name);
        return e;
    }
    public static T Tip<T>(this T e, string tip) where T : FrameworkElement
    {
        e.ToolTip = tip;
        return e.Name(tip);
    }
    private static T Fill<T>(T p, IEnumerable<UIElement?> children) where T : Panel
    {
        foreach (var c in children)
            if (c is not null) p.Children.Add(c);
        return p;
    }
    public static VStack Col(double gap, params IEnumerable<UIElement?> children) => Fill(new VStack { Spacing = gap }, children);
    public static Flow Row(params IEnumerable<UIElement?> children) => Fill(new Flow(), children);
    public static Flow Right(params IEnumerable<UIElement?> children) => Fill(new Flow { AlignRight = true }, children);
    public static Columns Fields(params IEnumerable<UIElement?> children) => Fill(new Columns { MinColumn = 210 }, children);
    public static Columns List(params IEnumerable<UIElement?> children) => Fill(new Columns { MinColumn = 290, MaxColumn = 460 }, children);
    public static Columns Stats(double min, params IEnumerable<UIElement?> children) => Fill(new Columns { MinColumn = min, Spacing = 8 }, children);

    // ---------- 文字 ----------

    public static TextBlock Text(string s, double size = 14, bool bold = false, string color = "Ink") =>
        new TextBlock { Text = s, FontSize = size, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal, TextWrapping = TextWrapping.Wrap, LineHeight = size * 1.5, VerticalAlignment = VerticalAlignment.Center }
            .Res(TextBlock.ForegroundProperty, color);
    public static TextBlock Muted(string s, double size = 13) => Text(s, size, color: "Muted");
    public static TextBlock Head(string s, double size = 17) => Text(s, size, true).Res(TextBlock.FontFamilyProperty, "Head");
    public static TextBlock Num(string s, double size = 14, bool bold = false) => Text(s, size, bold).Res(TextBlock.FontFamilyProperty, "Num");
    /// <summary>故事内容使用玩家单独选择的字体。</summary>
    public static T Story<T>(this T e) where T : FrameworkElement => e.Res(TextElement.FontFamilyProperty, "Story");

    [GeneratedRegex(@"(\*\*[^*\n]+\*\*|\*[^*\n]+\*)")] private static partial Regex Emphasis();

    /// <summary>只处理 **粗体** 与 *斜体*，其余按原样显示。无 * 快路径与增量尾部更新。</summary>
    public static TextBlock Rich(string s, double size = 15)
    {
        var t = Text("", size).Story();
        t.LineHeight = size * 1.7;
        SetRich(t, s);
        return t;
    }
    public static void SetRich(TextBlock t, string s)
    {
        if (s.IndexOf('*') < 0)
        {
            if (t.Inlines.Count == 1 && t.Inlines.FirstInline is Run r)
            {
                if (r.Text != s) r.Text = s;
                return;
            }
            t.Inlines.Clear();
            if (s.Length > 0) t.Inlines.Add(new Run(s));
            return;
        }
        // 流式输出：仅在旧文本是新文本前缀且新增部分不含 * 时原地追加到末尾 Run
        if (t.Tag is string prev && s.StartsWith(prev, StringComparison.Ordinal) && s.Length > prev.Length && s.AsSpan(prev.Length).IndexOf('*') < 0)
        {
            if (t.Inlines.LastInline is Run tail && tail.GetType() == typeof(Run))
            {
                tail.Text += s[prev.Length..];
                t.Tag = s;
                return;
            }
        }
        t.Inlines.Clear();
        var i = 0;
        var len = s.Length;
        var plainStart = 0;
        void FlushPlain(int end)
        {
            if (end > plainStart) t.Inlines.Add(new Run(s[plainStart..end]));
        }
        while (i < len)
        {
            if (s[i] != '*') { i++; continue; }
            if (i + 1 < len && s[i + 1] == '*')
            {
                var close = s.IndexOf("**", i + 2, StringComparison.Ordinal);
                var nl = s.IndexOf('\n', i + 2);
                if (close > i + 2 && (nl < 0 || nl > close))
                {
                    FlushPlain(i);
                    t.Inlines.Add(new Bold(new Run(s[(i + 2)..close])));
                    i = close + 2;
                    plainStart = i;
                    continue;
                }
            }
            else
            {
                var close = s.IndexOf('*', i + 1);
                var nl = s.IndexOf('\n', i + 1);
                if (close > i + 1 && (nl < 0 || nl > close))
                {
                    FlushPlain(i);
                    t.Inlines.Add(new Italic(new Run(s[(i + 1)..close])));
                    i = close + 1;
                    plainStart = i;
                    continue;
                }
            }
            i++;
        }
        FlushPlain(len);
        t.Tag = s;
    }

    // ---------- 容器 ----------

    public static Border Box(UIElement child, string bg = "Panel", string? line = "Line", double pad = 16, double radius = 8)
    {
        var b = new Border { Child = child, Padding = new(pad, pad * 0.75, pad, pad * 0.75), CornerRadius = new(radius) }.Res(Border.BackgroundProperty, bg);
        if (line is not null)
        {
            b.BorderThickness = new(1);
            b.Res(Border.BorderBrushProperty, line);
        }
        return b;
    }
    /// <summary>左侧带强调条的提示块。</summary>
    public static Border Note(UIElement child, string mark = "Mark")
    {
        var b = Box(child, "Panel2", mark, 14, 4);
        b.BorderThickness = new(4, 0, 0, 0);
        return b;
    }
    public static Border Panel(string? title, UIElement? right, params IEnumerable<UIElement?> children) =>
        Box(Col(12, new UIElement?[] { title is null ? null : right is null ? Head(title) : Row(Head(title).Grow(), right) }.Concat(children)));
    public static Border Empty(string text, UIElement? action = null)
    {
        var t = Muted(text, 14);
        t.TextAlignment = TextAlignment.Center;
        var body = Col(12, t, action);
        if (action is FrameworkElement f) f.HorizontalAlignment = HorizontalAlignment.Center;
        return Box(body, pad: 32);
    }
    public static ScrollViewer Scroll(UIElement child) =>
        new() { Content = child, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Focusable = false };
    public static Expander Fold(string title, UIElement body)
    {
        var e = new Wpf.Ui.Controls.CardExpander { Header = Text(title, 14, true), Content = body, ContentPadding = new(16) };
        return e.Name(title);
    }

    // ---------- 按钮 ----------

    /// <summary>执行操作，出错时提示用户。返回是否成功。</summary>
    public static async Task<bool> Attempt(Func<Task> run)
    {
        try
        {
            await run();
            return true;
        }
        catch (Exception e) when (e is LlmException { Kind: LlmErrorKind.Aborted } or OperationCanceledException)
        {
        }
        catch (CocException e)
        {
            Shell.Current.Toast(e.Message, true);
        }
        catch (Exception e)
        {
            Program.LogError(e);
            Shell.Current.Toast($"出了点问题：{e.Message}", true);
        }
        return false;
    }

    public static UiButton Btn(string text, Func<Task> run, Look look = Look.Secondary, Icon? icon = null, string? busy = null)
    {
        var b = new UiButton { Content = text, Appearance = look, VerticalAlignment = VerticalAlignment.Center };
        if (icon is { } i) b.Icon = new Wpf.Ui.Controls.SymbolIcon { Symbol = i };
        b.Name(text);
        b.Click += async (_, _) =>
        {
            var content = b.Content;
            b.IsEnabled = false;
            if (busy is not null) b.Content = busy;
            await Attempt(run);
            if (busy is not null) b.Content = content;
            b.IsEnabled = true;
        };
        return b;
    }
    public static UiButton Btn(string text, Action run, Look look = Look.Secondary, Icon? icon = null) => Btn(text, () =>
    {
        run();
        return Task.CompletedTask;
    }, look, icon);
    public static UiButton IconBtn(Icon icon, string name, Func<Task> run)
    {
        var b = Btn("", run, Look.Transparent, icon);
        b.Padding = new(8, 6, 8, 6);
        return b.Tip(name);
    }
    public static UiButton Enabled(this UiButton b, bool on)
    {
        b.IsEnabled = on;
        return b;
    }

    /// <summary>几个互斥选项并排显示。</summary>
    public static Flow Segments(IEnumerable<Option> options, string value, Action<string> onChange)
    {
        var row = new Flow { Spacing = 4 };
        var buttons = new List<(string Value, System.Windows.Controls.Primitives.ToggleButton Button)>();
        foreach (var o in options)
        {
            var b = new System.Windows.Controls.Primitives.ToggleButton { Content = o.Label, IsChecked = o.Value == value }.Name(o.Label);
            b.Click += (_, _) =>
            {
                foreach (var (v, x) in buttons) x.IsChecked = v == o.Value;
                onChange(o.Value);
            };
            buttons.Add((o.Value, b));
            row.Children.Add(b);
        }
        return row;
    }

    // ---------- 输入 ----------

    public static UiTextBox Input(string value, Action<string> onChange, string placeholder = "", int max = 0, bool multiline = false)
    {
        var t = new UiTextBox { Text = value, PlaceholderText = placeholder, MaxLength = max, ClearButtonEnabled = false, VerticalAlignment = VerticalAlignment.Center };
        if (multiline)
        {
            t.AcceptsReturn = true;
            t.TextWrapping = TextWrapping.Wrap;
            t.MinHeight = 96;
            t.MaxHeight = 420;
            t.VerticalContentAlignment = VerticalAlignment.Top;
            t.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        }
        t.TextChanged += (_, _) => onChange(t.Text);
        return t;
    }

    public static UiTextBox Number(int value, Action<int> onChange, int min = 0, int max = 999, string? name = null)
    {
        var t = new UiTextBox { Text = value.ToString(), ClearButtonEnabled = false, MaxLength = 8, MinWidth = 64, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        if (name is not null) t.Name(name);
        t.PreviewTextInput += (_, e) => e.Handled = !e.Text.All(c => char.IsAsciiDigit(c) || (c == '-' && min < 0));
        t.GotKeyboardFocus += (_, _) => t.Dispatcher.BeginInvoke(t.SelectAll);
        t.TextChanged += (_, _) =>
        {
            if (int.TryParse(t.Text, out var n) && n >= min && n <= max) onChange(n);
        };
        t.LostKeyboardFocus += (_, _) =>
        {
            var n = Math.Clamp(int.TryParse(t.Text, out var x) ? x : min, min, max);
            if (t.Text != n.ToString()) t.Text = n.ToString();
        };
        return t;
    }

    public static ComboBox Select(IEnumerable<Option> options, string value, Action<string> onChange)
    {
        var all = options.ToList();
        var c = new ComboBox { ItemsSource = all, DisplayMemberPath = nameof(Option.Label), SelectedItem = all.Find(o => o.Value == value), MinWidth = 90, VerticalAlignment = VerticalAlignment.Center };
        c.SelectionChanged += (_, _) =>
        {
            if (c.SelectedItem is Option o) onChange(o.Value);
        };
        return c;
    }

    public static CheckBox Check(string label, bool value, Action<bool> onChange)
    {
        var c = new CheckBox { Content = Text(label), IsChecked = value, VerticalAlignment = VerticalAlignment.Center }.Name(label);
        c.Click += (_, _) => onChange(c.IsChecked == true);
        return c;
    }
    /// <summary>设置项：左侧说明，右侧开关。</summary>
    public static Border Toggle(string label, string hint, bool value, Action<bool> onChange)
    {
        var t = new Wpf.Ui.Controls.ToggleSwitch { IsChecked = value, OnContent = "开", OffContent = "关" }.Name(label);
        t.Click += (_, _) => onChange(t.IsChecked == true);
        return Box(Row(Col(2, Text(label), Muted(hint)).Grow(200), t), "Panel2", null);
    }

    public static VStack Field(string label, FrameworkElement input, string? hint = null)
    {
        if (string.IsNullOrEmpty(AutomationProperties.GetName(input))) input.Name(label);
        return Col(4, Muted(label), input, hint is null ? null : Muted(hint, 12));
    }

    // ---------- 图片与文件 ----------

    public static BitmapImage Image(byte[] data)
    {
        var b = new BitmapImage();
        b.BeginInit();
        b.CacheOption = BitmapCacheOption.OnLoad;
        b.StreamSource = new MemoryStream(data);
        b.EndInit();
        b.Freeze();
        return b;
    }

    private static readonly object ImageCacheLock = new();
    private static readonly Dictionary<string, LinkedListNode<(string Key, BitmapImage Img)>> ImageCache = [];
    private static readonly LinkedList<(string Key, BitmapImage Img)> ImageLru = [];
    private const int MaxImageCache = 128;

    public static BitmapImage? DecodeDataUrl(string url)
    {
        if (string.IsNullOrEmpty(url)) return null;
        lock (ImageCacheLock)
        {
            if (ImageCache.TryGetValue(url, out var node))
            {
                ImageLru.Remove(node);
                ImageLru.AddFirst(node);
                return node.Value.Img;
            }
        }
        if (url.IndexOf("base64,", StringComparison.Ordinal) is not (> 0 and var i)) return null;
        BitmapImage bmp;
        try
        {
            bmp = Image(Convert.FromBase64String(url[(i + 7)..]));
        }
        catch (Exception e) when (e is FormatException or NotSupportedException or IOException or ArgumentException)
        {
            return null;
        }
        lock (ImageCacheLock)
        {
            if (!ImageCache.ContainsKey(url))
            {
                if (ImageLru.Count >= MaxImageCache && ImageLru.Last is { } last)
                {
                    ImageLru.RemoveLast();
                    ImageCache.Remove(last.Value.Key);
                }
                var added = ImageLru.AddFirst((url, bmp));
                ImageCache[url] = added;
            }
        }
        return bmp;
    }

    public static Border Avatar(Character c, double size = 44)
    {
        var b = new Border { Width = size, Height = size, CornerRadius = new(Theme.IsPlain ? size / 2 : 4), VerticalAlignment = VerticalAlignment.Top }.Res(Border.BackgroundProperty, "Panel2");
        if (c.Avatar is { } url && DecodeDataUrl(url) is { } img)
        {
            b.Background = new ImageBrush(img) { Stretch = Stretch.UniformToFill };
            return b;
        }
        var t = Head(c.Name[..1], size * 0.45);
        t.HorizontalAlignment = HorizontalAlignment.Center;
        b.Child = t;
        return b;
    }

    /// <summary>缩放并压缩手书图片（保持长宽比，长边最多 1600px），返回 data:image/jpeg;base64,...</summary>
    public static string MakeHandout(byte[] data)
    {
        const int maxSide = 1600;
        BitmapImage src;
        try
        {
            src = Image(data);
        }
        catch (Exception e) when (e is NotSupportedException or IOException or ArgumentException)
        {
            throw new CocException("无法读取这张图片");
        }
        BitmapSource frame = src;
        var longest = Math.Max(src.PixelWidth, src.PixelHeight);
        if (longest > maxSide)
        {
            var scale = (double)maxSide / longest;
            frame = new TransformedBitmap(src, new ScaleTransform(scale, scale));
        }
        string Encode(int quality)
        {
            var enc = new JpegBitmapEncoder { QualityLevel = quality };
            enc.Frames.Add(BitmapFrame.Create(frame));
            using var ms = new MemoryStream();
            enc.Save(ms);
            return $"data:image/jpeg;base64,{Convert.ToBase64String(ms.ToArray())}";
        }
        var url = Encode(85);
        if (url.Length > 1_100_000) url = Encode(72);
        if (url.Length > 1_600_000) throw new CocException("图片压缩后仍然过大，请换一张分辨率更低的图片");
        return url;
    }

    /// <summary>缩成小图，避免头像拖慢存储和联机。</summary>
    public static string MakeAvatar(byte[] data)
    {
        const int size = 256;
        BitmapImage src;
        try
        {
            src = Image(data);
        }
        catch (Exception e) when (e is NotSupportedException or IOException or ArgumentException)
        {
            throw new CocException("无法读取这张图片");
        }
        var side = Math.Min(src.PixelWidth, src.PixelHeight);
        // 立绘通常头在上方，竖图从顶部裁
        var crop = new CroppedBitmap(src, new((src.PixelWidth - side) / 2, src.PixelHeight > src.PixelWidth ? 0 : (src.PixelHeight - side) / 2, side, side));
        var enc = new JpegBitmapEncoder { QualityLevel = 85 };
        enc.Frames.Add(BitmapFrame.Create(new TransformedBitmap(crop, new ScaleTransform((double)size / side, (double)size / side))));
        using var ms = new MemoryStream();
        enc.Save(ms);
        return $"data:image/jpeg;base64,{Convert.ToBase64String(ms.ToArray())}";
    }

    public static string[] PickFiles(string title, IEnumerable<string> types, bool multiple = false)
    {
        var d = new OpenFileDialog { Title = title, Multiselect = multiple, Filter = $"支持的文件|{string.Join(';', types.Select(t => $"*{t}"))}|所有文件|*.*" };
        return d.ShowDialog(Shell.Current) == true ? d.FileNames : [];
    }
    public static bool SaveFile(string name, byte[] data, string filter = "备份文件|*.zip")
    {
        var d = new SaveFileDialog { FileName = string.Concat(name.Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '_' : c)), Filter = filter };
        if (d.ShowDialog(Shell.Current) != true) return false;
        File.WriteAllBytes(d.FileName, data);
        return true;
    }
}
