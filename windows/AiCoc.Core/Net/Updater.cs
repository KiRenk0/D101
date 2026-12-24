using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using AiCoc.Core.Data;

namespace AiCoc.Core.Net;

/// <param name="Sha256">GitHub 提供的校验值，没有时为空，不能自动安装</param>
public sealed record ReleaseFile(string Name, long Size, string Sha256, string Url);

public sealed record Release(string Version, string Notes, List<ReleaseFile> Files)
{
    public ReleaseFile? File(string suffix) => Files.Find(f => f.Name.EndsWith(suffix, StringComparison.Ordinal));
}

public sealed record UpdateState
{
    public long CheckedAt { get; init; }
    public Release? Found { get; init; }
    /// <summary>用户选择忽略的版本</summary>
    public string Skipped { get; init; } = "";
}

/// <summary>从 GitHub 发布页检查并下载新版本。只读取公开信息，不发送任何内容。</summary>
public sealed partial class Updater(HttpMessageHandler handler, Store store, string version)
{
    private const string Latest = "https://api.github.com/repos/KiRenk0/D101/releases/latest";
    public const string Page = "https://github.com/KiRenk0/D101/releases/latest";
    private const string Offline = "连不上 GitHub。可以稍后再试，或点“打开下载页”用浏览器下载";

    private readonly HttpClient _http = new(handler, false) { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>这么久没有收到数据就算断线</summary>
    public TimeSpan Idle { get; init; } = TimeSpan.FromSeconds(30);
    public TimeSpan RetryDelay { get; init; } = TimeSpan.FromSeconds(2);
    public string Version { get; } = version;
    public UpdateState State { get; private set; } = store.Setting<UpdateState>("update") ?? new();

    /// <summary>已经查到的新版本，不论是否忽略过</summary>
    public Release? Newest => State.Found is { } r && Newer(r.Version, Version) ? r : null;
    /// <summary>需要主动提醒的新版本</summary>
    public Release? Notice => Newest is { } r && r.Version != State.Skipped ? r : null;
    /// <summary>距离上次检查超过一天</summary>
    public bool Due => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - State.CheckedAt is < 0 or >= 86_400_000;

    private void Save(UpdateState s)
    {
        State = s;
        store.SetSetting("update", s);
    }
    public void Skip(Release r) => Save(State with { Skipped = r.Version });

    // ---------- 规则，与 Android 端一致 ----------

    [GeneratedRegex(@"\Av?([0-9]{1,6})\.([0-9]{1,6})(?:\.([0-9]{1,6}))?\z")] private static partial Regex VersionText();
    [GeneratedRegex(@"\A[A-Za-z0-9][A-Za-z0-9._-]*\z")] private static partial Regex SafeName();
    [GeneratedRegex(@"\Asha256:([0-9a-fA-F]{64})\z")] private static partial Regex Digest();
    [GeneratedRegex(@"\[([^\]\n]*)\]\([^)\n]*\)")] private static partial Regex Link();
    [GeneratedRegex(@"\A(?:#{1,6} +|> ?)")] private static partial Regex Mark();
    [GeneratedRegex(@"\A[-*] +")] private static partial Regex Bullet();

    private static int[]? Parts(string v) => VersionText().Match(v) is { Success: true } m ? [.. Enumerable.Range(1, 3).Select(i => m.Groups[i].Success ? int.Parse(m.Groups[i].Value) : 0)] : null;

    /// <summary>a 是否比 b 新。读不懂的版本号一律不算新。</summary>
    public static bool Newer(string a, string b)
    {
        if (Parts(a) is not { } x || Parts(b) is not { } y) return false;
        for (var i = 0; i < 3; i++)
            if (x[i] != y[i]) return x[i] > y[i];
        return false;
    }

    /// <summary>取“更新内容”一节，去掉标记符号和表格。没有这一节时用全文。</summary>
    public static string PlainNotes(string body)
    {
        var lines = body.Replace("\r\n", "\n").Split('\n').Select(l => l.Trim()).ToList();
        var at = lines.IndexOf("## 更新内容");
        if (at >= 0) lines = [.. lines.Skip(at + 1).TakeWhile(l => !l.StartsWith("## ", StringComparison.Ordinal))];
        var text = new StringBuilder();
        var blank = false;
        foreach (var l in lines)
        {
            if (l.StartsWith('|')) continue;
            var s = Bullet().Replace(Mark().Replace(l, ""), "• ");
            s = Link().Replace(s, "$1").Replace("**", "").Replace("`", "").Trim();
            if (s.Length == 0)
            {
                blank = text.Length > 0;
                continue;
            }
            if (text.Length > 0) text.Append(blank ? "\n\n" : "\n");
            text.Append(s);
            blank = false;
        }
        return text.Length > 2000 ? text.ToString(0, 2000) + "…" : text.ToString();
    }

    public static Release Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var d = doc.RootElement;
            string Str(JsonElement e, string key) => e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
            if (Parts(Str(d, "tag_name")) is not { } v) throw new CocException("读不出最新的版本号，请到下载页查看");
            var files = new List<ReleaseFile>();
            if (d.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
                foreach (var a in assets.EnumerateArray())
                {
                    var (name, url) = (Str(a, "name"), Str(a, "browser_download_url"));
                    if (!SafeName().IsMatch(name) || !url.StartsWith("https://", StringComparison.Ordinal)) continue;
                    var size = a.TryGetProperty("size", out var n) && n.ValueKind == JsonValueKind.Number ? n.GetInt64() : 0;
                    files.Add(new(name, size, Digest().Match(Str(a, "digest")).Groups[1].Value.ToLowerInvariant(), url));
                }
            return new(string.Join('.', v), PlainNotes(Str(d, "body")), files);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException)
        {
            throw new CocException("GitHub 返回的内容不完整，请稍后再试");
        }
    }

    // ---------- 网络 ----------

    /// <summary>底层不自动跳转，这里只跟随到 GitHub 自己的域名。</summary>
    private static bool Trusted(Uri u) => u.Scheme == "https" && (u.Host is "github.com" or "api.github.com" || u.Host.EndsWith(".githubusercontent.com", StringComparison.Ordinal));

    private async Task<HttpResponseMessage> Get(string url, long from, CancellationToken ct)
    {
        var u = new Uri(url);
        for (var i = 0; i < 6; i++)
        {
            if (!Trusted(u)) break;
            using var req = new HttpRequestMessage(HttpMethod.Get, u);
            req.Headers.Add("User-Agent", "D101");
            if (from > 0) req.Headers.Range = new(from, null);
            var r = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
            var status = (int)r.StatusCode;
            if (status is 200 or 206) return r;
            var next = r.Headers.Location;
            r.Dispose();
            if (status is 301 or 302 or 303 or 307 or 308 && next is not null)
            {
                u = new Uri(u, next);
                continue;
            }
            if (status >= 500) throw new HttpRequestException($"{status}");
            throw new CocException(status switch
            {
                403 or 429 => "GitHub 暂时限制了查询次数，请过一小时再试，或点“打开下载页”",
                404 => "没有找到已发布的版本，请到下载页查看",
                _ => $"GitHub 拒绝了请求（{status}），请稍后再试",
            });
        }
        throw new CocException("更新地址不正确，请到下载页手动下载");
    }

    /// <returns>比当前新的版本；已是最新时为 null</returns>
    public async Task<Release?> Check(CancellationToken ct = default)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(Idle);
        string text;
        try
        {
            using var r = await Get(Latest, 0, limit.Token);
            text = await r.Content.ReadAsStringAsync(limit.Token);
        }
        catch (Exception e) when (e is HttpRequestException or IOException || (e is OperationCanceledException && !ct.IsCancellationRequested))
        {
            throw new CocException(Offline);
        }
        Save(State with { CheckedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Found = Parse(text) });
        return Newest;
    }

    private static async Task<string> Hash(string path, CancellationToken ct)
    {
        await using var f = File.OpenRead(path);
        return Convert.ToHexStringLower(await SHA256.HashDataAsync(f, ct));
    }

    /// <summary>读网络出错算断线，可以重试；写磁盘出错则照常报告。</summary>
    private static async Task<int> Read(Stream from, byte[] buffer, CancellationToken ct)
    {
        try
        {
            return await from.ReadAsync(buffer, ct);
        }
        catch (IOException e)
        {
            throw new HttpRequestException(e.Message, e);
        }
    }

    /// <summary>下载并核对校验值。断线后从断点继续；已经下载好的不再重复下载。</summary>
    /// <param name="progress">0 到 1</param>
    public async Task<string> Download(ReleaseFile file, string dir, Action<double> progress, CancellationToken ct = default)
    {
        if (file.Sha256.Length == 0 || file.Size <= 0) throw new CocException("这个版本没有提供校验值，请到下载页手动下载");
        Directory.CreateDirectory(dir);
        var (path, part) = (Path.Combine(dir, file.Name), Path.Combine(dir, file.Name + ".part"));
        foreach (var old in Directory.GetFiles(dir))
            if (Path.GetFileName(old) != file.Name && Path.GetFileName(old) != file.Name + ".part") File.Delete(old);
        if (File.Exists(path))
        {
            if (await Hash(path, ct) == file.Sha256) return path;
            File.Delete(path);
        }
        if (File.Exists(part) && new FileInfo(part).Length > file.Size) File.Delete(part);

        for (var stuck = 0; ;)
        {
            var start = File.Exists(part) ? new FileInfo(part).Length : 0;
            if (start == file.Size) break;
            var got = start;
            try
            {
                using var idle = CancellationTokenSource.CreateLinkedTokenSource(ct);
                idle.CancelAfter(Idle);
                using var r = await Get(file.Url, start, idle.Token);
                if ((int)r.StatusCode == 200) got = 0;
                await using var to = new FileStream(part, got == 0 ? FileMode.Create : FileMode.Append);
                await using var from = await r.Content.ReadAsStreamAsync(idle.Token);
                var buffer = new byte[81920];
                for (int n; (n = await Read(from, buffer, idle.Token)) > 0;)
                {
                    idle.CancelAfter(Idle);
                    got += n;
                    if (got > file.Size) break;
                    await to.WriteAsync(buffer.AsMemory(0, n), ct);
                    progress((double)got / file.Size);
                }
            }
            catch (Exception e) when (e is HttpRequestException || (e is OperationCanceledException && !ct.IsCancellationRequested))
            {
            }
            if (got >= file.Size) break;
            stuck = got > start ? 0 : stuck + 1;
            if (stuck >= 3) throw new CocException($"{Offline}。已下载的部分会保留");
            await Task.Delay(RetryDelay, ct);
        }
        if (await Hash(part, ct) != file.Sha256)
        {
            File.Delete(part);
            throw new CocException("下载的文件校验不通过，已删除，请重新下载");
        }
        File.Move(part, path, true);
        return path;
    }

    /// <summary>升级完成后清掉安装包。还有新版本待装时保留，方便接着下载。</summary>
    public void CleanUp(string dir)
    {
        try
        {
            if (Newest is null && Directory.Exists(dir)) Directory.Delete(dir, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // 安装程序可能还没退出，下次启动再删
        }
    }
}
