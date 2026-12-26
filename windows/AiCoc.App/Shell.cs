using System.Text.Json;
using System.Windows.Input;
using AiCoc.App.Pages;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;
using Wpf.Ui.Controls;

namespace AiCoc.App;

/// <summary>一个页面。Refresh 在每次显示时调用，返回上一页时内容因此保持最新。</summary>
public abstract class PageView : ContentControl
{
    protected PageView() => Focusable = false;
    public abstract string Title { get; }
    public virtual string Subtitle => "";
    /// <summary>归属的导航项</summary>
    public virtual string Section => "home";
    /// <summary>页面自己管理滚动与边距</summary>
    public virtual bool Full => false;
    public virtual IEnumerable<UIElement> Actions => [];
    public abstract void Refresh();
    /// <summary>返回 false 则留在本页</summary>
    public virtual Task<bool> CanLeave() => Task.FromResult(true);
    public virtual void Closed() { }

    protected static Services S => Program.Services;
    protected static Shell Shell => Shell.Current;
}

public sealed class Shell : FluentWindow
{
    public static Shell Current { get; private set; } = null!;
    public bool IsDialogOpen { get; private set; }

    private static readonly (string Id, string Label, SymbolRegular Icon)[] Sections =
        [("home", "跑团", SymbolRegular.Home24), ("characters", "角色卡", SymbolRegular.Person24), ("library", "资料库", SymbolRegular.Library24), ("settings", "设置", SymbolRegular.Settings24)];

    private readonly NavigationView _nav = new() { PaneDisplayMode = NavigationViewPaneDisplayMode.Left, OpenPaneLength = 180, IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed, IsPaneToggleVisible = false };
    private readonly Dictionary<string, NavigationViewItem> _items = [];
    private readonly ContentControl _body = new() { Focusable = false };
    private readonly Flow _header = new();
    private readonly SnackbarPresenter _snackbars = new();
    private readonly ContentDialogHost _dialogs = new();
    /// <summary>确认框要能叠在对话框之上。每个窗口只允许一个 ContentDialogHost，所以这一层用普通容器。</summary>
    private readonly ContentPresenter _confirms = new();
    private readonly Grid _root = new();
    private readonly List<PageView> _stack = [];
    private sealed record WindowStateSave(double Left, double Top, double Width, double Height, bool Maximized);

    public Shell()
    {
        Current = this;
        Title = "D101";
        (Width, Height, MinWidth, MinHeight) = (1280, 840, 940, 620);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        RestoreWindow();
        ExtendsContentIntoTitleBar = true;
        Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri("pack://application:,,,/D101;component/icon.ico"));
        this.Res(FontFamilyProperty, "Body").Res(ForegroundProperty, "Ink");
        FontSize = 14;

        foreach (var (id, label, icon) in Sections)
        {
            var item = new NavigationViewItem { Content = label, Icon = new SymbolIcon { Symbol = icon } }.Name(label);
            item.Click += async (_, _) => await Ui.Attempt(() => Go(id));
            _items[id] = item;
            (id == "settings" ? _nav.FooterMenuItems : _nav.MenuItems).Add(item);
        }

        // 导航栏只用它的侧栏部分，页面内容放在右边自己的区域
        var main = new Grid { Margin = new(8, 0, 0, 0) };
        main.RowDefinitions.Add(new() { Height = GridLength.Auto });
        main.RowDefinitions.Add(new());
        _header.Margin = new(20, 8, 24, 12);
        main.Children.Add(_header);
        Grid.SetRow(_body, 1);
        main.Children.Add(_body);

        var columns = new Grid();
        columns.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        columns.ColumnDefinitions.Add(new());
        columns.Children.Add(_nav);
        Grid.SetColumn(main, 1);
        columns.Children.Add(main);

        _root.RowDefinitions.Add(new() { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new());
        _root.Children.Add(new TitleBar { Title = "D101", Icon = new ImageIcon { Source = Icon, Width = 18, Height = 18 } });
        Grid.SetRow(columns, 1);
        _root.Children.Add(columns);
        foreach (var layer in new FrameworkElement[] { _dialogs, _confirms, _snackbars })
        {
            Grid.SetRowSpan(layer, 2);
            _root.Children.Add(layer);
        }
        // 放在上方，避免挡住对话框和页面底部的按钮
        _snackbars.VerticalAlignment = VerticalAlignment.Top;
        _snackbars.Margin = new(0, 36, 0, 0);
        _snackbars.MaxWidth = 560;
        Content = _root;

        PreviewKeyDown += async (_, e) =>
        {
            if (e.Key == Key.System && e.SystemKey == Key.Left && _stack.Count > 1)
            {
                e.Handled = true;
                await Ui.Attempt(Back);
            }
        };
        AllowDrop = true;
        PreviewDragOver += (_, e) =>
        {
            if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
        };
        Drop += (_, e) =>
        {
            if (e.Data.GetData(DataFormats.FileDrop) is not string[] files || files.Length == 0) return;
            e.Handled = true;
            _ = Ui.Attempt(() => ImportDroppedFiles(files));
        };
        Closing += async (_, e) =>
        {
            if (_asking && !_leaving) e.Cancel = true;
            if (_asking) return;
            var ask = _leaving ? Task.FromResult(true) : MayClose();
            if (ask.IsCompleted && ask.Result)
            {
                SaveWindow();
                foreach (var p in _stack) p.Closed();
                return;
            }
            // 要等用户回答，先不关
            e.Cancel = true;
            _asking = true;
            try
            {
                if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
                Activate();
                _leaving = await ask;
            }
            finally
            {
                _asking = false;
            }
            if (_leaving) Close();
        };
        // 系统关机或注销时来不及问
        Application.Current.SessionEnding += (_, _) => _leaving = true;
    }

    private bool _asking, _leaving;

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool FlashWindowEx(ref FLASHWINFO pwfi);

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct FLASHWINFO
    {
        public uint cbSize;
        public IntPtr hwnd;
        public uint dwFlags;
        public uint uCount;
        public uint dwTimeout;
    }

    /// <summary>窗口不在前台时闪动任务栏提醒用户。</summary>
    public void FlashIfInactive()
    {
        if (!IsLoaded || IsActive || Left <= -10000) return;
        var hwnd = new System.Windows.Interop.WindowInteropHelper(this).Handle;
        if (hwnd == IntPtr.Zero) return;
        var info = new FLASHWINFO
        {
            cbSize = (uint)System.Runtime.InteropServices.Marshal.SizeOf<FLASHWINFO>(),
            hwnd = hwnd,
            dwFlags = 3 | 12, // FLASHW_ALL | FLASHW_TIMERNOFG
            uCount = 0,
            dwTimeout = 0,
        };
        FlashWindowEx(ref info);
    }

    private void RestoreWindow()
    {
        var saved = Program.Services.Store.Setting<WindowStateSave>("window");
        if (saved is null || !double.IsFinite(saved.Width) || !double.IsFinite(saved.Height)) return;
        var w = Math.Clamp(saved.Width, MinWidth, Math.Max(MinWidth, SystemParameters.VirtualScreenWidth));
        var h = Math.Clamp(saved.Height, MinHeight, Math.Max(MinHeight, SystemParameters.VirtualScreenHeight));
        (Width, Height) = (w, h);
        if (double.IsFinite(saved.Left) && double.IsFinite(saved.Top))
        {
            var vl = SystemParameters.VirtualScreenLeft;
            var vt = SystemParameters.VirtualScreenTop;
            var vr = vl + SystemParameters.VirtualScreenWidth;
            var vb = vt + SystemParameters.VirtualScreenHeight;
            // 确保窗口至少有一部分在可见屏幕上
            if (saved.Left + 100 <= vr && saved.Left + w - 100 >= vl && saved.Top + 60 <= vb && saved.Top >= vt - 20)
            {
                WindowStartupLocation = WindowStartupLocation.Manual;
                (Left, Top) = (saved.Left, saved.Top);
            }
        }
        if (saved.Maximized) WindowState = WindowState.Maximized;
    }

    private void SaveWindow()
    {
        if (Left <= -10000) return;
        var b = WindowState == WindowState.Normal ? new Rect(Left, Top, Width, Height) : RestoreBounds;
        if (b.Width < MinWidth || b.Height < MinHeight || !double.IsFinite(b.Left) || !double.IsFinite(b.Top)) return;
        try
        {
            Program.Services.Store.SetSetting("window", new WindowStateSave(b.Left, b.Top, b.Width, b.Height, WindowState == WindowState.Maximized));
        }
        catch (System.Data.Common.DbException e)
        {
            Program.LogError(e);
        }
    }

    /// <summary>与“返回”用同一套确认，从最上面的页面问起。</summary>
    private async Task<bool> MayClose()
    {
        foreach (var p in _stack.AsEnumerable().Reverse().ToList())
            if (!await p.CanLeave()) return false;
        return true;
    }

    // ---------- 导航 ----------

    private PageView Page => _stack[^1];

    public async Task Go(string section)
    {
        if (_stack.Count > 0 && !await Page.CanLeave()) return;
        foreach (var p in _stack) p.Closed();
        _stack.Clear();
        _stack.Add(section switch { "characters" => new CharactersPage(), "library" => new LibraryPage(), "settings" => new SettingsPage(), _ => new HomePage() });
        Render();
    }
    public void Open(PageView page)
    {
        _stack.Add(page);
        Render();
    }
    /// <summary>用新页面替换当前页，返回时不会回到已完成的表单。</summary>
    public void Replace(PageView page)
    {
        Page.Closed();
        _stack[^1] = page;
        Render();
    }
    public async Task Back()
    {
        if (_stack.Count < 2 || !await Page.CanLeave()) return;
        Page.Closed();
        _stack.RemoveAt(_stack.Count - 1);
        Render();
    }

    /// <summary>只在停留在首页时重画，不打断其他页面。</summary>
    public void RefreshHome()
    {
        if (_stack is [HomePage]) Render();
    }

    private void Render()
    {
        var page = Page;
        page.Refresh();
        foreach (var (id, item) in _items)
        {
            if (id == page.Section) item.Activate(_nav);
            else item.Deactivate(_nav);
        }
        _nav.IsPaneOpen = !page.Full;
        UpdateHeader();
        if (page.Full) _body.Content = page;
        else
        {
            page.MaxWidth = 1080;
            page.Margin = new(20, 0, 24, 32);
            page.HorizontalAlignment = HorizontalAlignment.Stretch;
            // 旧的滚动容器仍持有页面，先断开
            if (page.Parent is ScrollViewer old) old.Content = null;
            _body.Content = Ui.Scroll(page);
        }
    }

    public void UpdateHeader()
    {
        var page = Page;
        _header.Children.Clear();
        if (_stack.Count > 1) _header.Children.Add(Ui.IconBtn(Wpf.Ui.Controls.SymbolRegular.ArrowLeft24, "返回", Back));
        var title = Ui.Head(page.Title, page.Full ? 20 : 26);
        _header.Children.Add((page.Subtitle.Length > 0 ? (FrameworkElement)Ui.Col(0, title, Ui.Muted(page.Subtitle)) : title).Grow(160));
        // 按钮可能仍挂在上一次的标题栏里
        foreach (var a in page.Actions)
        {
            if (a is FrameworkElement { Parent: Panel p }) p.Children.Remove(a);
            _header.Children.Add(a);
        }
    }

    public void ApplyPrefs()
    {
        Theme.Apply(Program.Services.Prefs, this);
        _root.LayoutTransform = Program.Services.Prefs.Scale is var s && s == 1 ? Transform.Identity : new ScaleTransform(s, s);
    }

    // ---------- 提示与对话框 ----------

    public void Toast(string text, bool bad = false) => new Snackbar(_snackbars)
    {
        Content = Ui.Text(text), Appearance = bad ? ControlAppearance.Danger : ControlAppearance.Secondary,
        Icon = new SymbolIcon { Symbol = bad ? SymbolRegular.ErrorCircle24 : SymbolRegular.CheckmarkCircle24 },
        Timeout = TimeSpan.FromSeconds(bad ? 9 : 3.5),
    }.Show(true);

    /// <summary>主按钮的操作失败时，对话框保持打开。</summary>
    public async Task Dialog(string title, UIElement content, string? primary = null, Func<Task>? onPrimary = null, double width = 560, string close = "关闭", Action<Action>? opened = null)
    {
        content.SetValue(MarginProperty, new Thickness(0, 0, 14, 0));
        var d = new ContentDialog(_dialogs)
        {
            Title = title, Content = Ui.Scroll(content), DialogMaxWidth = width, DialogWidth = width, DialogMaxHeight = Math.Max(420, ActualHeight - 90),
            CloseButtonText = close, PrimaryButtonText = primary ?? "", DefaultButton = ContentDialogButton.Close,
        };
        var done = false;
        var running = false;
        var closed = false;
        d.Closing += async (_, e) =>
        {
            if (done || e.Result != ContentDialogResult.Primary) return;
            e.Cancel = true;
            if (running) return;
            running = true;
            d.IsPrimaryButtonEnabled = false;
            done = onPrimary is null || await Ui.Attempt(onPrimary);
            running = false;
            // 等待期间用户已关掉对话框，不能再关一次
            if (closed) return;
            d.IsPrimaryButtonEnabled = true;
            if (done) d.Hide(ContentDialogResult.Primary);
        };
        opened?.Invoke(() =>
        {
            if (closed) return;
            done = true;
            d.Hide(ContentDialogResult.None);
        });
        try
        {
            IsDialogOpen = true;
            await d.ShowAsync();
        }
        finally
        {
            IsDialogOpen = false;
            closed = true;
        }
    }

    /// <summary>支持将备份、角色卡、模组、故事书或规则书拖入窗口导入。</summary>
    public async Task ImportDroppedFiles(string[] paths)
    {
        var files = paths.Where(File.Exists).ToList();
        if (files.Count == 0) return;
        foreach (var file in files)
        {
            var name = Path.GetFileName(file);
            var ext = Path.GetExtension(name).ToLowerInvariant();
            var data = await File.ReadAllBytesAsync(file);
            if (ext == ".zip")
            {
                if (!Backup.IsBackup(data)) throw new CocException("这不是本软件导出的备份文件");
                if (!await Confirm("导入备份？", $"确定导入备份文件“{name}”？导入不会覆盖现有内容。", "导入")) return;
                var r = await Task.Run(() => Backup.Import(Program.Services.Store, data));
                Toast($"导入完成：新增 {r.Added}，相同跳过 {r.Skipped}{(r.Copied > 0 ? $"，内容不同另存副本 {r.Copied}" : "")}");
                Page.Refresh();
                continue;
            }
            if (ext is ".xlsx" or ".xlsm" or ".st")
            {
                var r = await Task.Run(() => Importer.Card(name, data));
                Open(ReviewPage.Imported(r, RpgText.Guess(r.Text)));
                return;
            }
            if (ext == ".png")
            {
                if (!Tavern.IsPng(data)) throw new CocException("这张图片不是酒馆角色卡，如需发手书请在跑团页“主持 → 发手书”使用");
                var r = await Task.Run(() => Importer.Card(name, data));
                r.Draft.Avatar = Ui.MakeAvatar(data);
                Open(ReviewPage.Imported(r, RpgText.Guess(r.Text)));
                return;
            }
            if (ext == ".json")
            {
                JsonElement el;
                try
                {
                    el = JsonDocument.Parse(Documents.Decode(data)).RootElement;
                }
                catch (JsonException)
                {
                    throw new CocException("JSON 文件格式不正确");
                }
                if (CardPack.Is(el) || Tavern.IsCard(el))
                {
                    var r = await Task.Run(() => Importer.Card(name, data));
                    Open(ReviewPage.Imported(r, RpgText.Guess(r.Text)));
                    return;
                }
                if (RulePack.Is(el) || Lorebook.IsLorebook(el))
                {
                    var role = RulePack.Is(el) ? BookRole.Rules : BookRole.Story;
                    var book = await Task.Run(() => Importer.Book(name, data, role));
                    Program.Services.Store.Save(book);
                    Toast($"已导入“{book.Title}”");
                    Open(new BookPage(book.Id));
                    return;
                }
            }
            var kind = Page is CharactersPage ? "card" : "module";
            await Dialog("导入文件", Ui.Col(12,
                Ui.Text($"选择“{name}”的用途："),
                Ui.Segments([new("card", "角色卡"), new("module", "模组"), new("story", "故事书"), new("rules", "规则书")], kind, v => kind = v)), "导入", async () =>
            {
                if (kind == "card")
                {
                    var r = await Task.Run(() => Importer.Card(name, data));
                    Open(ReviewPage.Imported(r, RpgText.Guess(r.Text)));
                }
                else
                {
                    var role = kind switch { "story" => BookRole.Story, "rules" => BookRole.Rules, _ => BookRole.Module };
                    var book = await Task.Run(() => Importer.Book(name, data, role));
                    Program.Services.Store.Save(book);
                    Toast($"已导入“{book.Title}”");
                    Open(new BookPage(book.Id));
                }
            }, close: "取消");
            return;
        }
    }

    public async Task<bool> Confirm(string title, string body = "", string ok = "确定", bool danger = false)
    {
#pragma warning disable CS0618 // 叠在对话框之上只能用这个旧构造函数，新写法限制每个窗口一个容器
        var d = new ContentDialog(_confirms)
#pragma warning restore CS0618
        {
            Title = title, Content = Ui.Text(body), PrimaryButtonText = ok, CloseButtonText = "取消", DialogMaxWidth = 460,
            PrimaryButtonAppearance = danger ? ControlAppearance.Danger : ControlAppearance.Primary,
        };
        return await d.ShowAsync() == ContentDialogResult.Primary;
    }
}
