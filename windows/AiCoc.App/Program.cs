using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using AiCoc.Core.Data;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using Microsoft.Win32;
using Wpf.Ui.Appearance;
using Wpf.Ui.Markup;

namespace AiCoc.App;

public static class Program
{
    public static Services Services { get; private set; } = null!;
    public static Updater Updater { get; private set; } = null!;
    public static string DataDir { get; private set; } = "";
    public static string BackupDir => Path.Combine(DataDir, "backups");

    [STAThread]
    public static int Main() => Run(FindDataDir(), LlmClient.DefaultHandler());

    /// <param name="prepare">仅供界面测试：在窗口显示前调整它</param>
    internal static int Run(string dataDir, HttpMessageHandler http, Action<Shell>? prepare = null)
    {
        DataDir = dataDir;
        using var single = new Mutex(true, $"AiCoc-{Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(DataDir.ToLowerInvariant())))[..16]}", out var first);
        if (!first)
        {
            MessageBox.Show("D101 已经在运行。", "D101");
            return 0;
        }
        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        app.DispatcherUnhandledException += (_, e) =>
        {
            LogError(e.Exception);
            if (app.MainWindow is Shell { IsLoaded: true } s)
            {
                s.Toast($"出了点问题：{e.Exception.Message}", true);
                e.Handled = true;
            }
        };
        Store store;
        string? notice;
        var secrets = new DpapiSecrets(Path.Combine(DataDir, "secrets.json"));
        try
        {
            store = AutoBackup.Open(Path.Combine(DataDir, "aicoc.db"), BackupDir, secrets, out notice);
        }
        catch (Exception e)
        {
            LogError(e);
            MessageBox.Show($"无法打开本地数据：{e.Message}\n\n位置：{DataDir}", "D101", MessageBoxButton.OK, MessageBoxImage.Error);
            return 1;
        }
        using (store)
        {
            Services = new(store, secrets, new(http, secrets)) { DrawPicture = MapImages.Picture };
            Updater = new(http, store, typeof(Program).Assembly.GetName().Version!.ToString(3));
            app.Resources.MergedDictionaries.Add(new ThemesDictionary { Theme = ApplicationTheme.Light });
            app.Resources.MergedDictionaries.Add(new ControlsDictionary());
            Theme.Apply(Services.Prefs, null);
            var shell = new Shell();
            app.MainWindow = shell;
            shell.ApplyPrefs();
            Services.PrefsChanged += shell.ApplyPrefs;
            SystemEvents.UserPreferenceChanged += (_, e) =>
            {
                if (e.Category == UserPreferenceCategory.General) shell.Dispatcher.BeginInvoke(shell.ApplyPrefs);
            };
            shell.Loaded += async (_, _) =>
            {
                await shell.Go("home");
                if (notice is not null) await shell.Dialog("数据已从备份恢复", Ui.Text(notice));
                await BackUpToday();
                await Pages.UpdatePanel.CheckQuietly();
            };
            prepare?.Invoke(shell);
            shell.Show();
            return app.Run();
        }
    }

    /// <summary>每天第一次打开时自动备份。平时不打扰，失败才提示。</summary>
    internal static async Task BackUpToday()
    {
        try
        {
            await Task.Run(() => AutoBackup.Run(Services.Store, BackupDir, DateOnly.FromDateTime(DateTime.Now)));
        }
        catch (Exception e)
        {
            LogError(e);
            Shell.Current.Toast($"今天的自动备份没有成功：{e.Message}", true);
        }
    }

    /// <summary>数据放在程序旁边的 data 文件夹，不写入 C 盘；目录不可写时才用系统默认位置。</summary>
    private static string FindDataDir()
    {
        if (Environment.GetEnvironmentVariable("AICOC_USER_DATA") is { Length: > 0 } custom) return Path.GetFullPath(custom);
        var dir = Path.Combine(AppContext.BaseDirectory, "data");
        try
        {
            Directory.CreateDirectory(dir);
            var probe = Path.Combine(dir, ".write-test");
            File.WriteAllText(probe, "");
            File.Delete(probe);
            return dir;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AiCoc");
        }
    }

    public static void LogError(Exception e)
    {
        try
        {
            var file = Path.Combine(DataDir, "error.log");
            Directory.CreateDirectory(DataDir);
            if (File.Exists(file) && new FileInfo(file).Length > 1_000_000) File.Delete(file);
            File.AppendAllText(file, $"{DateTime.Now:s} {e}\n\n");
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException)
        {
        }
    }
}

/// <summary>用 Windows 账户加密保存密钥，换电脑或换用户都无法解开。</summary>
public sealed class DpapiSecrets(string file) : ISecretStore
{
    private readonly Lock _lock = new();

    private Dictionary<string, string> Read() => File.Exists(file) ? Json.Read<Dictionary<string, string>>(File.ReadAllText(file)) : [];
    private void Write(Dictionary<string, string> d)
    {
        File.WriteAllText(file + ".tmp", Json.Write(d));
        File.Move(file + ".tmp", file, true);
    }

    public void Set(string id, string value)
    {
        lock (_lock)
        {
            var d = Read();
            d[id] = Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(value), null, DataProtectionScope.CurrentUser));
            Write(d);
        }
    }
    public void Delete(string id)
    {
        lock (_lock)
        {
            var d = Read();
            if (d.Remove(id)) Write(d);
        }
    }
    public string? Get(string id)
    {
        lock (_lock)
        {
            try
            {
                return Read().TryGetValue(id, out var v) ? Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(v), null, DataProtectionScope.CurrentUser)) : null;
            }
            catch (CryptographicException)
            {
                return null;
            }
        }
    }
}
