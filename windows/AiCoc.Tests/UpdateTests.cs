using System.Net;
using System.Security.Cryptography;
using System.Text;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Net;
using Xunit;

namespace AiCoc.Tests;

public sealed class UpdateTests : IDisposable
{
    private const string Api = "https://api.github.com/repos/KiRenk0/D101/releases/latest";
    private static readonly byte[] Data = [.. Enumerable.Range(0, 200_000).Select(i => (byte)(i * 7))];
    private static readonly ReleaseFile Good = new("D101-9.0.0-win-setup.exe", Data.Length, Convert.ToHexStringLower(SHA256.HashData(Data)), "https://github.com/KiRenk0/D101/releases/download/v9.0.0/D101-9.0.0-win-setup.exe");

    private readonly string _dir = Directory.CreateTempSubdirectory("d101-update-").FullName;
    private readonly Store _store;

    public UpdateTests() => _store = new(Path.Combine(_dir, "t.db"));
    public void Dispose()
    {
        _store.Dispose();
        Directory.Delete(_dir, true);
    }

    private sealed class Web(Func<HttpRequestMessage, int, HttpResponseMessage> reply) : HttpMessageHandler
    {
        public List<string> Seen { get; } = [];
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken ct)
        {
            Seen.Add($"{req.RequestUri} {req.Headers.Range}".Trim());
            return Task.FromResult(reply(req, Seen.Count));
        }
    }
    /// <summary>读完给定内容后模拟断线</summary>
    private sealed class Cut(byte[] data) : MemoryStream(data)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default) =>
            await base.ReadAsync(buffer, ct) is > 0 and var n ? n : throw new IOException("断线");
    }

    private Updater Make(HttpMessageHandler web, string version = "0.4.0") => new(web, _store, version) { RetryDelay = TimeSpan.Zero, Idle = TimeSpan.FromSeconds(5) };
    private static HttpResponseMessage Json(string tag) => new(HttpStatusCode.OK) { Content = new StringContent($$"""{"tag_name":"{{tag}}","body":"说明"}""", Encoding.UTF8) };
    private static HttpResponseMessage Go(string to) => new(HttpStatusCode.Found) { Headers = { Location = new(to) } };
    private string Files => string.Join(',', Directory.GetFiles(Path.Combine(_dir, "u")).Select(Path.GetFileName).Order());

    [Fact]
    public async Task ChecksAndRemembers()
    {
        var web = new Web((_, _) => Json("v9.0.0"));
        var u = Make(web);
        Assert.True(u.Due);
        Assert.Equal("9.0.0", (await u.Check())?.Version);
        Assert.Equal([Api], web.Seen);
        Assert.False(u.Due);

        // 重新打开后仍记得，忽略后只是不再主动提醒
        u = Make(web);
        Assert.Equal("9.0.0", u.Notice?.Version);
        u.Skip(u.Notice!);
        Assert.Null(u.Notice);
        Assert.Equal("9.0.0", u.Newest?.Version);
        // 升级之后不再提示
        Assert.Null(Make(web, "9.0.0").Newest);
        Assert.Null(await Make(new Web((_, _) => Json("v0.4.0"))).Check());
    }

    [Theory]
    [InlineData(403, "限制了查询次数")]
    [InlineData(404, "没有找到已发布的版本")]
    [InlineData(502, "连不上 GitHub")]
    public async Task ExplainsFailures(int status, string text)
    {
        var u = Make(new Web((_, _) => new((HttpStatusCode)status)));
        Assert.Contains(text, (await Assert.ThrowsAsync<CocException>(() => u.Check())).Message);
        Assert.True(u.Due);
    }

    [Theory]
    [InlineData("https://example.com/x.exe")]
    [InlineData("http://github.com/x.exe")]
    [InlineData("https://evilgithubusercontent.com/x.exe")]
    public async Task RefusesOtherSites(string to)
    {
        var web = new Web((_, _) => Go(to));
        await Assert.ThrowsAsync<CocException>(() => Make(web).Download(Good, Path.Combine(_dir, "u"), _ => { }));
        Assert.Single(web.Seen);
    }

    [Fact]
    public async Task ResumesAfterBreaks()
    {
        const string cdn = "https://release-assets.githubusercontent.com/a?sig=1";
        var web = new Web((r, n) => r.RequestUri!.Host == "github.com" ? Go(cdn) : n switch
        {
            2 => new(HttpStatusCode.OK) { Content = new StreamContent(new Cut(Data[..70_000])) },
            4 => new(HttpStatusCode.ServiceUnavailable),
            _ => new(HttpStatusCode.PartialContent) { Content = new ByteArrayContent(Data[70_000..]) },
        });
        var dir = Path.Combine(_dir, "u");
        Directory.CreateDirectory(dir);
        File.WriteAllText(Path.Combine(dir, "D101-8.0.0-win-setup.exe"), "旧安装包");
        var seen = new List<double>();
        var path = await Make(web).Download(Good, dir, seen.Add);
        Assert.Equal(Data, File.ReadAllBytes(path));
        Assert.Equal(Good.Name, Files);
        Assert.EndsWith("bytes=70000-", web.Seen[^1]);
        Assert.Equal(1, seen[^1]);
        Assert.Equal(seen.Order(), seen);
        // 已下载好的直接使用
        var count = web.Seen.Count;
        await Make(web).Download(Good, dir, _ => { });
        Assert.Equal(count, web.Seen.Count);
    }

    [Fact]
    public async Task RejectsWrongContent()
    {
        var bad = Data.ToArray();
        bad[5]++;
        var dir = Path.Combine(_dir, "u");
        foreach (var body in new[] { bad, [.. Data, 1] })
        {
            var u = Make(new Web((_, _) => new(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }));
            Assert.Contains("校验不通过", (await Assert.ThrowsAsync<CocException>(() => u.Download(Good, dir, _ => { }))).Message);
            Assert.Equal("", Files);
        }
        var web = new Web((_, _) => Go("https://github.com"));
        Assert.Contains("没有提供校验值", (await Assert.ThrowsAsync<CocException>(() => Make(web).Download(Good with { Sha256 = "" }, dir, _ => { }))).Message);
        Assert.Empty(web.Seen);
    }

    [Fact]
    public async Task GivesUpAndCleansUp()
    {
        var web = new Web((_, _) => throw new HttpRequestException("断网"));
        var u = Make(web);
        var dir = Path.Combine(_dir, "u");
        Assert.Contains("连不上 GitHub", (await Assert.ThrowsAsync<CocException>(() => u.Download(Good, dir, _ => { }))).Message);
        Assert.Equal(3, web.Seen.Count);
        u.CleanUp(dir);
        Assert.False(Directory.Exists(dir));
    }
}
