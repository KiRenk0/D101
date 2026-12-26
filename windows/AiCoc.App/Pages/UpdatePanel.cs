using System.Diagnostics;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>检查更新的界面：设置里的面板、首页提醒和新版本对话框。</summary>
internal static class UpdatePanel
{
    private static Updater Updater => Program.Updater;
    private static string Dir => Path.Combine(Program.DataDir, "update");

    /// <summary>安装版带有卸载程序；便携版没有，只能手动替换。界面测试会改掉这两项。</summary>
    internal static Func<bool> Installed { get; set; } = () => File.Exists(Path.Combine(AppContext.BaseDirectory, "uninstall.exe"));
    internal static Action<string> Install { get; set; } = setup =>
    {
        // /D 必须放在最后，而且不能加引号
        Process.Start(new ProcessStartInfo(setup, $"/UPDATE /D={Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory)}") { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(setup) })?.Dispose();
        Shell.Current.Close();
    };

    private static void OpenPage() => Browse(Updater.Page);
    private static void Browse(string url) => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();

    /// <summary>启动时调用。失败不打扰用户；发现未忽略的新版本时自动弹窗提示。</summary>
    public static async Task CheckQuietly()
    {
        Updater.CleanUp(Dir);
        if (!Program.Services.Prefs.AutoUpdate) return;
        if (Updater.Due)
        {
            try
            {
                await Updater.Check();
            }
            catch (CocException)
            {
            }
        }
        if (Updater.Notice is { } r)
        {
            Shell.Current.RefreshHome();
            if (Shell.Current.IsLoaded && !Shell.Current.IsDialogOpen)
                await Show(r, allowSkip: true);
        }
    }

    public static Border? Banner(Action refresh) => Updater.Notice is not { } r ? null : Ui.Note(Ui.Row(Ui.Text($"D101 {r.Version} 可以更新了。").Grow(200),
        Ui.Btn("查看更新", () => Show(r)), Ui.Btn("忽略这个版本", () =>
        {
            Updater.Skip(r);
            refresh();
        }, Look.Transparent)));

    public static Border Panel(Action refresh)
    {
        var newest = Updater.Newest;
        var at = Updater.State.CheckedAt;
        var status = newest is not null ? $"发现新版本 {newest.Version}。" : at > 0 ? $"已是最新版本，上次检查：{DateTimeOffset.FromUnixTimeMilliseconds(at).ToLocalTime():M月d日 HH:mm}" : "还没有检查过更新。";
        return Ui.Panel("软件更新", null,
            Ui.Col(0, Ui.Text($"当前版本 {Updater.Version}", 14, true), Ui.Muted(status)),
            Ui.Row(
                newest is null ? null : Ui.Btn("查看更新", () => Show(newest), Look.Primary, Icon.ArrowDownload24),
                Ui.Btn("检查更新", async () =>
                {
                    var r = await Updater.Check();
                    refresh();
                    if (r is null) Shell.Current.Toast("已是最新版本");
                    else await Show(r);
                }, icon: Icon.ArrowSync24, busy: "正在检查…"),
                Ui.Btn("打开下载页", OpenPage, icon: Icon.Open24)),
            Ui.Toggle("自动检查更新", "启动时向 GitHub 查询新版本，每天最多一次。不会上传你的内容，也不会自动安装。", Program.Services.Prefs.AutoUpdate, v => Program.Services.SetPrefs(Program.Services.Prefs with { AutoUpdate = v })));
    }

    private static async Task Show(Release r, bool allowSkip = false)
    {
        var installed = Installed();
        var file = r.File(installed ? "-win-setup.exe" : "-win-portable.zip");
        var notes = r.Notes.Length > 0 ? Ui.Text(r.Notes) : Ui.Muted("这个版本没有写更新说明。");
        var size = file is { Size: > 0 } ? $"安装包 {file.Size / 1048576.0:0.#} MB。" : "";
        var hint = file is null ? "这个版本没有适合这台电脑的文件，请到下载页查看。"
            : installed ? $"{size}下载后会关闭 D101 并开始安装，完成后自动重新打开。角色卡和存档会保留。"
            : $"{size}你用的是便携版：下载并解压新版，关闭 D101，再把旧文件夹里的 data 移进新文件夹。";
        var bar = new ProgressBar { Maximum = 1, Height = 6 }.Name("下载进度");
        var done = Ui.Muted("正在连接…");
        var progress = Ui.Col(6, bar, done);
        progress.Visibility = Visibility.Collapsed;
        using var stop = new CancellationTokenSource();
        Action closeDialog = () => { };

        async Task Run()
        {
            if (!installed)
            {
                Browse(file!.Url);
                return;
            }
            progress.Visibility = Visibility.Visible;
            try
            {
                var setup = await Updater.Download(file!, Dir, p =>
                {
                    bar.Value = p;
                    done.Text = $"已下载 {p:P0}";
                }, stop.Token);
                done.Text = "正在启动安装程序…";
                Install(setup);
            }
            catch
            {
                progress.Visibility = Visibility.Collapsed;
                throw;
            }
        }
        var footer = Ui.Row(
            Ui.Btn("打开下载页", OpenPage, icon: Icon.Open24),
            allowSkip ? Ui.Btn("忽略这个版本", () =>
            {
                Updater.Skip(r);
                Shell.Current.RefreshHome();
                closeDialog();
            }, Look.Transparent) : null);
        await Shell.Current.Dialog(allowSkip ? $"发现新版本 D101 {r.Version}" : $"D101 {r.Version}", Ui.Col(14, notes, Ui.Note(Ui.Muted(hint)), progress, footer),
            file is null ? null : installed ? "下载并安装" : "下载便携版", file is null ? null : Run, 560, "以后再说", opened: c => closeDialog = c);
        // 关掉对话框就停止下载，已下载的部分留着下次接着用
        await stop.CancelAsync();
    }
}
