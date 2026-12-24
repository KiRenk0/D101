using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using AiCoc.App;

namespace AiCoc.UiTests;

/// <summary>在进程内驱动界面。窗口在屏幕外，不抢焦点，也不动鼠标。</summary>
internal static class Driver
{
    private static readonly MethodInfo OnClick = typeof(ButtonBase).GetMethod("OnClick", BindingFlags.Instance | BindingFlags.NonPublic)!;
    private static int _failed;
    public static int ExitCode => _failed > 0 ? 1 : 0;
    public static string Shots { get; set; } = "";

    public static void Check(string name, bool ok, string extra = "")
    {
        if (!ok) _failed++;
        Console.WriteLine($"{(ok ? "PASS" : "FAIL")} {name}{(extra.Length > 0 ? $"  {extra}" : "")}");
    }

    /// <summary>等布局、动画和排队的刷新完成。</summary>
    public static async Task Settle(int ms = 60)
    {
        await Task.Delay(ms);
        await Dispatcher.CurrentDispatcher.InvokeAsync(() => { }, DispatcherPriority.ContextIdle);
    }

    public static IEnumerable<T> All<T>(DependencyObject? root = null) where T : DependencyObject
    {
        root ??= Shell.Current;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var c = VisualTreeHelper.GetChild(root, i);
            if (c is UIElement { Visibility: not Visibility.Visible }) continue;
            if (c is T t) yield return t;
            foreach (var x in All<T>(c)) yield return x;
        }
    }

    public static string NameOf(DependencyObject e) => AutomationProperties.GetName(e) is { Length: > 0 } n ? n : (e as ContentControl)?.Content as string ?? "";
    public static string Texts(DependencyObject? root = null) => string.Join('\n', All<TextBlock>(root).Select(t => new System.Windows.Documents.TextRange(t.ContentStart, t.ContentEnd).Text).Where(t => t.Length > 0));

    public static async Task<T> Find<T>(string name, int nth = 0) where T : FrameworkElement
    {
        for (var i = 0; i < 150; i++)
        {
            // 对话框里的同名控件优先：它在可视树里排在页面之后
            var found = All<T>().Where(e => NameOf(e) == name).ToList();
            if (found.Count > nth) return nth == 0 && typeof(ButtonBase).IsAssignableFrom(typeof(T)) ? found[^1] : found[nth];
            await Settle(30);
        }
        throw new InvalidOperationException($"找不到 {typeof(T).Name}“{name}”。当前按钮：{string.Join(" | ", All<ButtonBase>().Select(NameOf).Where(x => x.Length > 0).Distinct().Take(60))}");
    }

    public static async Task Until(Func<bool> ok, string what, int ms = 8000)
    {
        for (var t = 0; t < ms; t += 40)
        {
            if (ok()) return;
            await Settle(40);
        }
        throw new InvalidOperationException($"等不到：{what}");
    }
    public static Task UntilText(string text) => Until(() => Texts().Contains(text), $"文字“{text}”");

    public static async Task Click(string name)
    {
        var b = await Find<ButtonBase>(name);
        await Until(() => b.IsEnabled || !b.IsLoaded, $"“{name}”可以点击");
        OnClick.Invoke(b, null);
        await Settle();
    }
    public static async Task Fill(string name, string text, int nth = 0)
    {
        (await Find<TextBox>(name, nth)).Text = text;
        await Settle(20);
    }
    public static async Task Choose(string name, string label, int nth = 0)
    {
        var c = await Find<ComboBox>(name, nth);
        c.SelectedItem = c.Items.Cast<Option>().FirstOrDefault(o => o.Label == label) ?? throw new InvalidOperationException($"{name} 没有选项 {label}：{string.Join(" | ", c.Items.Cast<Option>().Select(o => o.Label))}");
        await Settle();
    }
    public static bool Has(string name) => All<ButtonBase>().Any(b => NameOf(b) == name);

    public static async Task Shot(string name)
    {
        await Settle(350);
        var root = (FrameworkElement)Shell.Current.Content;
        var (w, h) = ((int)Shell.Current.ActualWidth, (int)Shell.Current.ActualHeight);
        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            dc.DrawRectangle((Brush)Application.Current.Resources["Coc.Bg"], null, new(0, 0, w, h));
            dc.DrawRectangle(new VisualBrush(root) { Stretch = Stretch.None, AlignmentX = AlignmentX.Left, AlignmentY = AlignmentY.Top }, null, new(0, 0, w, h));
        }
        var bmp = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
        bmp.Render(dv);
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(bmp));
        Directory.CreateDirectory(Shots);
        await using var f = File.Create(Path.Combine(Shots, $"{name}.png"));
        enc.Save(f);
    }
}
