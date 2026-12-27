using System.Collections.Concurrent;
using System.IO.Compression;
using System.Text;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>模拟界面线程：所有 await 之后的代码都回到同一个线程。</summary>
internal sealed class Pump : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback, object?)> _queue = [];
    public override void Post(SendOrPostCallback d, object? state)
    {
        if (!_queue.IsAddingCompleted)
            try { _queue.Add((d, state)); } catch (InvalidOperationException) { }
    }

    public static Task Run(Func<Task> test)
    {
        var done = new TaskCompletionSource();
        new Thread(() =>
        {
            var pump = new Pump();
            SetSynchronizationContext(pump);
            var task = test();
            task.ContinueWith(_ => pump._queue.CompleteAdding(), TaskScheduler.Default);
            foreach (var (d, s) in pump._queue.GetConsumingEnumerable())
            {
                try
                {
                    d(s);
                }
                catch (Exception e)
                {
                    done.TrySetException(e);
                    return;
                }
            }
            if (task.IsFaulted) done.TrySetException(task.Exception!.InnerExceptions);
            else done.TrySetResult();
        }) { IsBackground = true }.Start();
        return done.Task.WaitAsync(TimeSpan.FromSeconds(40));
    }

    public static async Task Until(Func<bool> ok, string what)
    {
        for (var i = 0; i < 500; i++)
        {
            if (ok()) return;
            await Task.Delay(10);
        }
        Assert.Fail($"等不到：{what}");
    }
}

public class PlayTests : IDisposable
{
    private readonly string _dir = Directory.CreateTempSubdirectory("aicoc-test-").FullName;
    private readonly List<Store> _stores = [];
    private Store NewStore()
    {
        var s = new Store(Path.Combine(_dir, $"{_stores.Count}.db"));
        _stores.Add(s);
        return s;
    }
    public void Dispose()
    {
        foreach (var s in _stores) s.Dispose();
        Directory.Delete(_dir, true);
    }

    [Fact]
    public Task SettlingMergesIntoLatestCard() => Pump.Run(async () =>
    {
        var store = NewStore();
        var card = Character.Create("林晚") with { Id = "c", Items = ["怀表"], Backstory = "旧背景", Luck = 50 };
        store.Save(card);
        store.Save(new Game { Id = "g", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = card }] });
        var services = new Services(store, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()));
        void Settle(Table t) => store.Save(Sheet.Settle(t.View.State.Seats[1].Character!, t.View.State.Status["p1"], latest: store.Character("c"), game: t.SettleKey).Character);
        using (var t = new HostTable(services, "g"))
        {
            Assert.Equal("", t.SettleKey);
            await t.Session.Act("update_status", new() { ["investigator"] = "p1", ["luck"] = -5, ["add_items"] = new System.Text.Json.Nodes.JsonArray("SECRET_KEY") });
            // 开局后又在角色卡里改过
            store.Save(card with { Backstory = "新背景", Items = ["怀表", "绷带"] });
            Settle(t);
            Settle(t);
        }
        // 存档改名、重新打开后仍认得这一局
        store.Save(store.Game("g")! with { Title = "改名" });
        using (var t = new HostTable(services, "g"))
        {
            Settle(t);
            await t.Session.Act("update_status", new() { ["investigator"] = "p1", ["luck"] = -1 });
            Settle(t);
        }
        var c = store.Character("c")!;
        Assert.Equal(("新背景", 44, "怀表,绷带,SECRET_KEY", 1), (c.Backstory, c.Luck, string.Join(',', c.Items), c.Settled!.Count));

        // 随备份带走；别的玩家看不到
        var copy = NewStore();
        Backup.Import(copy, Backup.Export(store));
        Assert.Equal(Json.Write(c), Json.Write(copy.Character("c")!));
        var seat = new Seat { Id = "p1", Name = "我", Character = c };
        Assert.Contains("SECRET", Json.Write(seat));
        Assert.DoesNotContain("SECRET", Json.Write(seat.PublicFor("p2")));
        // 没有结算过的卡不多写字段
        Assert.DoesNotContain("settled", Json.Write(card));
    });

    private static MessageEvent Msg(string text) => new(Channel.Narration, "KP", text);
    private static Game NewGame(string id, params Seat[] seats) => new() { Id = id, Title = $"局{id}", Seats = [.. seats], ModuleId = "sample-bell", CreatedAt = 1 };
    private static string[] Texts(IEnumerable<GameEvent> log) => [.. log.OfType<MessageEvent>().Select(e => e.Text)];

    // ---------- 存储与备份 ----------

    [Fact]
    public async Task ConcurrentAppendsNeverCollide()
    {
        var s = NewStore();
        s.Save(NewGame("a"));
        s.Save(NewGame("b"));
        await Task.WhenAll(Enumerable.Range(0, 20).Select(i => Task.Run(() => s.Append(i % 4 == 0 ? "b" : "a", [Msg("x"), Msg("y")], "kp"))));
        Assert.Equal(Enumerable.Range(1, 30), s.Log("a").Select(e => e.Seq));
        Assert.Equal(Enumerable.Range(1, 10), s.Log("b").Select(e => e.Seq));
        s.DeleteGame("a");
        Assert.Empty(s.Log("a"));
        Assert.Equal(10, s.Log("b").Count);
    }

    [Fact]
    public void KeepsBooksInUseAndRollsBackFailures()
    {
        var s = NewStore();
        s.InstallSamples();
        s.InstallSamples();
        Assert.Equal((2, 1), (s.Characters().Count, s.Books().Count));
        s.Save(NewGame("a"));
        Assert.Contains("局a", Assert.Throws<CocException>(() => s.DeleteBook("sample-bell")).Message);
        Assert.Throws<InvalidOperationException>(() => s.Transaction<int>(() =>
        {
            s.DeleteGame("a");
            throw new InvalidOperationException();
        }));
        Assert.NotNull(s.Game("a"));
        s.DeleteGame("a");
        s.DeleteBook("sample-bell");
        Assert.Empty(s.Books());
    }

    [Fact]
    public void AutoBackupKeepsRecentDaysAndRestores()
    {
        var (dir, secrets) = (Path.Combine(_dir, "backups"), new MemorySecrets());
        var day = new DateOnly(2026, 12, 25);
        Assert.False(AutoBackup.Run(NewStore(), dir, day));
        Assert.Empty(AutoBackup.List(dir));
        var s = Filled();
        for (var i = 0; i < 9; i++) Assert.True(AutoBackup.Run(s, dir, day.AddDays(i)));
        Assert.False(AutoBackup.Run(s, dir, day.AddDays(8)));
        var all = AutoBackup.List(dir);
        Assert.Equal(Enumerable.Range(2, 7).Reverse().Select(i => day.AddDays(i)), all.Select(x => x.Day));
        // 误删后找回；改过的默认不动，要求时才另存旧版本
        secrets.Set("llm-x", "k");
        var card = s.Characters()[0];
        s.Append("g", [Msg("新进度")], "kp");
        s.Save(card with { Backstory = "改过" });
        s.DeleteCharacter(s.Characters()[1].Id);
        s.DeleteProfile("x");
        Assert.Equal(new ImportReport(2, 0, 3), AutoBackup.Restore(s, secrets, all[0].Path));
        Assert.Equal((2, 1, true), (s.Characters().Count, s.Games().Count, s.Profile("x")!.HasKey));
        Assert.Equal("改过", s.Character(card.Id)!.Backstory);
        Assert.Equal(new ImportReport(0, 2, 3), AutoBackup.Restore(s, secrets, all[0].Path, true));
        Assert.Equal((3, 2), (s.Characters().Count, s.Games().Count));
    }

    [Fact]
    public void DamagedDatabaseIsRebuiltFromBackup()
    {
        var (dir, db, secrets) = (Path.Combine(_dir, "b2"), Path.Combine(_dir, "main.db"), new MemorySecrets());
        void Damage() => File.WriteAllText(db, new string('坏', 5000));
        Damage();
        // 没有备份时不碰原来的文件
        Assert.ThrowsAny<Exception>(() => AutoBackup.Open(db, dir, secrets, out _));
        Assert.StartsWith("坏", File.ReadAllText(db));
        AutoBackup.Run(Filled(), dir, new(2026, 12, 24));
        File.WriteAllText(Path.Combine(dir, "auto-2026-12-25.zip"), "读不了的备份");
        using (var s = AutoBackup.Open(db, dir, secrets, out var notice))
        {
            Assert.Contains("12月24日", notice);
            Assert.Equal(["起雾了"], Texts(s.Log("g")));
        }
        Assert.StartsWith("坏", File.ReadAllText(Directory.GetFiles(_dir, "main.db.damaged-*").Single()));
        using (AutoBackup.Open(db, dir, secrets, out var notice)) Assert.Null(notice);
        // 备份全都读不了时恢复原状
        Damage();
        File.Delete(Path.Combine(dir, "auto-2026-12-24.zip"));
        Assert.ThrowsAny<Exception>(() => AutoBackup.Open(db, dir, secrets, out _));
        Assert.StartsWith("坏", File.ReadAllText(db));
    }

    [Fact]
    public void UnsentTextStaysWithItsGame()
    {
        var s = Filled();
        s.Save(NewGame("h"));
        var services = new Services(s, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()));
        var text = new Unsent("SECRET_DRAFT") { Seat = "p1", Mode = Channel.Say, Secret = true };
        using (var t = new HostTable(services, "g")) t.Unsent = text;
        using (var t = new HostTable(services, "g")) Assert.Equal(text, t.Unsent);
        using (var t = new HostTable(services, "h")) Assert.Null(t.Unsent);
        using (var zip = new ZipArchive(new MemoryStream(Backup.Export(s))))
        using (var r = new StreamReader(zip.GetEntry("backup.json")!.Open())) Assert.DoesNotContain("SECRET_DRAFT", r.ReadToEnd());
        s.DeleteGame("g");
        Assert.Null(s.Setting<Unsent>("unsent:g"));
        // 换了房间就不放回
        using (var t = new GuestTable(services, new("127.0.0.1", 1, "11", "我"))) t.Unsent = text;
        using (var t = new GuestTable(services, new("127.0.0.1", 1, "22", "我"))) Assert.Null(t.Unsent);
        using (var t = new GuestTable(services, new("127.0.0.1", 1, "11", "我"))) Assert.Equal("SECRET_DRAFT", t.Unsent!.Text);
    }

    private Store Filled()
    {
        var s = NewStore();
        s.InstallSamples();
        s.Save(NewGame("g", new Seat { Id = "kp", Name = "KP", Control = Control.Ai }, new Seat { Id = "p1", Name = "我", Character = s.Characters()[0] }));
        s.Append("g", [Msg("起雾了"), new CheckEvent("c", "p1", "沈砚秋", "侦查", Rules.Check(60)) { Reason = "r" }], "kp");
        s.Save(new LlmProfile { Id = "x", Name = "n", BaseUrl = "http://a", Model = "m", HasKey = true });
        s.SetSetting("room:g", new RoomSave { Code = "1", Tokens = { ["SECRET_TOKEN"] = new("a", "p1") } });
        return s;
    }

    [Fact]
    public void BackupMovesEverythingExceptSecrets()
    {
        var file = Backup.Export(Filled());
        using (var zip = new ZipArchive(new MemoryStream(file)))
        using (var r = new StreamReader(zip.GetEntry("backup.json")!.Open()))
            Assert.DoesNotContain("SECRET_TOKEN", r.ReadToEnd());
        var s = NewStore();
        Assert.Equal(new ImportReport(5, 0, 0), Backup.Import(s, file));
        Assert.Equal(["起雾了"], Texts(s.Log("g")));
        Assert.IsType<CheckEvent>(s.Log("g")[1]);
        Assert.False(s.Profile("x")!.HasKey);
        Assert.Equal(new ImportReport(0, 0, 5), Backup.Import(s, file));
        // 两台设备在不同时间载入同一份示例，不应多出副本
        s.Save(s.Book("sample-bell")! with { CreatedAt = 12345 });
        Assert.Equal(new ImportReport(0, 0, 5), Backup.Import(s, file));
    }

    [Fact]
    public void ImportNeverOverwrites()
    {
        var s = Filled();
        var file = Backup.Export(s, "g");
        s.Append("g", [Msg("新进度")], "kp");
        s.Save(s.Book("sample-bell")! with { Text = "改过" });
        Assert.Equal(new ImportReport(0, 2, 0), Backup.Import(s, file));
        Assert.Equal(3, s.Log("g").Count);
        var copy = s.Games().Single(g => g.Id != "g");
        Assert.Equal(2, s.Log(copy.Id).Count);
        // 副本指向原来版本的模组
        Assert.Contains("陈阿四", s.Book(copy.ModuleId!)!.Text);
        Assert.Equal("改过", s.Book("sample-bell")!.Text);
        Assert.Contains("不是本软件", Assert.Throws<CocException>(() => Backup.Import(s, [1, 2, 3])).Message);
    }

    // ---------- 文件导入 ----------

    private static byte[] Pdf(string content)
    {
        string[] objs = ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 400]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>", $"<</Length {content.Length}>>stream\n{content}\nendstream", "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>"];
        var sb = new StringBuilder("%PDF-1.4\n");
        var at = objs.Select((x, i) =>
        {
            var p = sb.Length;
            sb.Append($"{i + 1} 0 obj{x}endobj\n");
            return p;
        }).ToArray();
        var xref = sb.Length;
        sb.Append("xref\n0 6\n0000000000 65535 f \n").Append(string.Concat(at.Select(p => $"{p:D10} 00000 n \n"))).Append($"trailer<</Size 6/Root 1 0 R>>\nstartxref\n{xref}\n%%EOF");
        return Encoding.ASCII.GetBytes(sb.ToString());
    }

    [Fact]
    public void ImportsByContent()
    {
        Assert.Contains("lighthouse went dark", Importer.Book("a.pdf", Pdf("BT /F1 12 Tf 20 300 Td (The lighthouse went dark in 1925.) Tj ET"), BookRole.Module).Text);
        string Fail(string name, byte[] data) => Assert.Throws<CocException>(() => Importer.Book(name, data, BookRole.Story)).Message;
        Assert.Contains("扫描图片", Fail("b.pdf", Pdf("")));
        Assert.Contains("已损坏", Fail("c.pdf", [1, 2, 3]));
        Assert.Contains("另存为 .docx", Fail("d.doc", [1]));
        Assert.Contains("是空的", Fail("e.txt", []));
        Assert.Contains("角色卡页面", Fail("f.json", Encoding.UTF8.GetBytes("""{"name":"甲","description":"x"}""")));
        var lore = Importer.Book("w.json", Encoding.UTF8.GetBytes("""{"name":"岛","entries":{"0":{"key":["灯塔"],"content":"红光"}}}"""), BookRole.Story);
        Assert.Equal((BookKind.Lorebook, "岛", 1), (lore.Kind, lore.Title, lore.Entries.Count));
        var card = Importer.Card("卡.st", Encoding.UTF8.GetBytes(".st 力量50体质60体型65敏捷55外貌45智力70意志60教育75幸运40侦查60"));
        Assert.Equal((false, 60), (card.NeedsAi, card.Draft.Skills["侦查"]));
    }

    [Fact]
    public void RoomLinks()
    {
        Assert.Equal(new RoomLink("192.168.1.2", 38917, "4821"), RoomLink.Parse(new RoomLink("192.168.1.2", 38917, "4821").ToString()));
        Assert.Null(RoomLink.Parse("https://a"));
        Assert.Null(RoomLink.Parse("aicoc://join?host=a/b&port=1&code=1"));
        Assert.Equal("192.168.1.2:38917", Dice.Address(" １９２.168。1.2：38917 "));
        Assert.Equal("https://a.b/v1", Dice.Address("https：／／a。b/v1"));
    }

    // ---------- 跑团与联机 ----------

    private Services NewServices(MockLlm mock, bool manual = true)
    {
        var s = NewStore();
        s.InstallSamples();
        s.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        var services = new Services(s, new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        services.SetPrefs(new() { ManualRoll = manual });
        return services;
    }
    private static Character Sample(Services s, string name) => s.Store.Characters().Single(c => c.Name == name);
    private static Seat Ai => new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai };

    [Fact]
    public Task SoloFlow() => Pump.Run(async () =>
    {
        var kp = 0;
        var mock = new MockLlm((r, _) =>
        {
            if (r.Json["messages"]![0]!["content"]!.ToString().Contains("跑团里扮演调查员")) return new("他侧身挡在门边。");
            if ((string)r.Json["messages"]!.AsArray()[^1]!["role"]! == "tool") return new("脚印通向灯塔。");
            return ++kp == 1 ? new("渡船靠岸。") : new("你凑近木板。", [("request_check", """{"investigator":"沈砚秋","skill":"侦查"}""")]);
        });
        var s = NewServices(mock);
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = Sample(s, "沈砚秋") }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = Sample(s, "顾长风") }));
        using var t = new HostTable(s, "g");
        var drafts = 0;
        t.Changed += () => drafts += t.Draft is null ? 0 : 1;
        await t.Advance();
        Assert.Equal(["渡船靠岸。"], Texts(t.View.Log));
        var turn = t.Say("p1", Channel.Action, "我检查木板", false);
        await Pump.Until(() => t.Gates.Count > 0, "掷骰确认");
        Assert.True(t.Busy);
        await Assert.ThrowsAsync<CocException>(t.Advance);
        while (!turn.IsCompleted)
        {
            if (t.Gates.Count > 0) t.Answer(t.Gates[0].Id, t.Gates[0].Kind == GateKind.Roll);
            await Task.Delay(5);
        }
        await turn;
        // AI 队友先行动，再由 KP 回应
        Assert.Equal(["渡船靠岸。", "我检查木板", "他侧身挡在门边。", "你凑近木板。", "脚印通向灯塔。"], Texts(t.View.Log));
        Assert.True(drafts > 0);
        Assert.Null(t.Draft);
        Assert.DoesNotContain("陈阿四", mock.Requests.Single(r => r.Body.Contains("跑团里扮演调查员")).Body);

        // 重新生成只作废 KP 最近一轮；这次改为自动掷骰
        s.SetPrefs(s.Prefs with { ManualRoll = false, UiFont = "KaiTi", TextFont = "SimHei" });
        Assert.Equal(("KaiTi", "SimHei"), (new Services(s.Store, s.Secrets, s.Llm).Prefs is var p ? (p.UiFont, p.TextFont) : default));
        // 加入字体选择之前保存的设置照样能读
        Assert.Equal(("", ""), Json.Read<Prefs>("""{"theme":"mythos","mode":"auto","scale":1.15,"manualRoll":false,"autoMates":true,"models":{}}""") is { Theme: ThemeName.Mythos } old ? (old.UiFont, old.TextFont) : default);
        var before = t.View.Log.Count;
        await t.Regenerate();
        Assert.Equal(["渡船靠岸。", "我检查木板", "他侧身挡在门边。", "你凑近木板。", "脚印通向灯塔。"], Texts(t.View.State.Events));
        Assert.True(t.View.Log.Count > before);
        using var again = new HostTable(s, "g");
        Assert.Equal(Texts(t.View.Log), Texts(again.View.Log));
    });

    [Fact]
    public Task LanFlow() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, n) => (string)r.Json["messages"]!.AsArray()[^1]!["role"]! == "tool" ? new("响声停了。")
            : new("木板断裂。", [
                ("whisper", """{"to":["沈砚秋"],"text":"WHISPER_SHEN"}"""), ("npc_check", """{"npc":"SECRET_NPC","skill":"潜行","value":60}"""),
                ("request_check", """{"investigator":"顾长风","skill":"敏捷"}"""), ("apply_damage", """{"investigator":"顾长风","damage":"2"}"""),
            ]));
        var s = NewServices(mock);
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = Sample(s, "沈砚秋") }, new() { Id = "p2", Name = "空位", Control = Control.Remote }));
        using var host = new HostTable(s, "g");
        host.OpenRoom(0);
        JoinInfo Info(string code, string? token = null) => new("127.0.0.1", host.RoomPort, code, "小李", token);
        var fast = TimeSpan.FromMilliseconds(20);

        using (var wrong = new RoomGuest(Info(host.RoomSave!.Code == "000000" ? "1" : "000000"), fast))
        {
            await Pump.Until(() => wrong.Status == GuestStatus.Denied, "拒绝错误的房间码");
            Assert.Equal("房间码不正确", wrong.Reason);
        }

        var g = new RoomGuest(Info(host.RoomSave.Code), fast);
        var errors = new List<string>();
        g.Failed += errors.Add;
        await Pump.Until(() => host.Joins.Count > 0 && g.Status == GuestStatus.Waiting, "加入请求");
        host.Joins[0].Reply(true);
        await Pump.Until(() => g.Status == GuestStatus.Lobby, "选座");
        g.Sit("p2", null);
        await Pump.Until(() => errors.Count == 1, "缺少角色卡的提示");
        g.Sit("p2", Sample(s, "沈砚秋") with { Id = "dup" });
        await Pump.Until(() => errors.Count == 2, "重名提示");
        Assert.Contains("已经有名叫", errors[1]);
        g.Sit("p2", Sample(s, "顾长风"));
        await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
        Assert.Equal("顾长风", host.Session.State.Seats[2].DisplayName);

        g.Act(new SayMsg(Channel.Action, "我扶着栏杆"));
        await Pump.Until(() => Texts(host.View.Log).Contains("我扶着栏杆"), "发言同步");
        g.Act(new AdvanceMsg());
        await Pump.Until(() => g.Gates.Count > 0, "由加入者掷骰");
        Assert.Empty(host.Gates);
        await Pump.Until(() =>
        {
            if (g.Gates.Count > 0) g.Answer(g.Gates[0].Id, g.Gates[0].Kind == GateKind.Roll);
            return Texts(g.Log).Contains("响声停了。");
        }, "叙述同步");
        var state = GameLog.Replay(g.Seats, g.Log.ToArray());
        Assert.Equal(11, state.Status["p2"].Hp);
        var wire = Json.Write(g.Log) + Json.Write(g.Seats);
        Assert.DoesNotMatch("WHISPER_SHEN|SECRET_NPC|陈阿四|兄长留下的怀表", wire);
        // 自己的卡是完整的
        Assert.NotEmpty(state.Seats[2].Character!.Skills);
        await Pump.Until(() => !host.Busy && !g.Busy, "结束");

        // 断线后自动重连，只补缺少的事件
        var port = host.RoomPort;
        await host.CloseRoom();
        await Pump.Until(() => g.Status == GuestStatus.Offline, "掉线");
        await host.Session.Narrate("掉线期间");
        host.OpenRoom(port);
        await Pump.Until(() => g.Status == GuestStatus.Playing && Texts(g.Log).Contains("掉线期间"), "重连补齐");
        Assert.Equal(g.Log.Select(e => e.Seq), GameLog.Visible(host.Session.Log, "p2").Select(e => e.Seq));

        // 重启后凭证直接回到座位
        var token = g.Token;
        g.Dispose();
        await Pump.Until(() => !host.Room!.Online("p2"), "离线");
        using var back = new RoomGuest(Info(host.RoomSave!.Code, token), fast);
        await Pump.Until(() => back.Status == GuestStatus.Playing, "免审批回到座位");
        host.Room!.Release("p2");
        await Pump.Until(() => back.Status == GuestStatus.Denied, "收回座位");
        Assert.Contains("收回", back.Reason);
        Assert.Single(host.Room.OpenSeats());
        await host.CloseRoom();
    });

    [Fact]
    public Task CorrectStatusMarksManualAndSkipsAutoChecks() => Pump.Run(async () =>
    {
        var s = NewServices(new MockLlm((_, _) => new("好。")));
        var card = Character.Create("陈默") with { Id = "c1", Hp = 12, San = 60, Mp = 10, Luck = 50, Items = ["钥匙", "钥匙", "绷带"] };
        s.Store.Save(NewGame("g", new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = card }));
        using var t = new HostTable(s, "g");
        var before = t.Session.State.Status["p1"];
        var target = before with { Hp = 2, San = 55, Luck = 40, Conditions = ["虚弱"], Items = ["钥匙", "火柴"] };
        await t.Session.CorrectStatus("p1", target, "AI 扣错");
        var ev = t.Session.State.Events.OfType<StatusEvent>().Single();
        Assert.Contains("（手动修正）", ev.Note);
        Assert.Contains("AI 扣错", ev.Note);
        var after = t.Session.State.Status["p1"];
        Assert.Equal(2, after.Hp);
        Assert.Equal(55, after.San);
        Assert.Equal(40, after.Luck);
        Assert.False(after.MajorWound);
        Assert.Equal(LifeState.Ok, after.Life);
        Assert.Equal(["虚弱"], after.Conditions);
        Assert.Equal(["钥匙", "火柴"], after.Items);
        Assert.Empty(t.Session.State.Events.OfType<CheckEvent>());
        // 没有变化时不写事件
        await t.Session.CorrectStatus("p1", after);
        Assert.Single(t.Session.State.Events.OfType<StatusEvent>());
    });

    [Fact]
    public Task UpdateGameAndSummaryTakeEffectNextTurn() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, n) => new("已收到。"));
        var s = NewServices(mock);
        s.Store.Save(new LlmProfile { Id = "m2", Name = "新模型", BaseUrl = "http://mock/v1", Model = "model-new" });
        var rulesBook = new Book { Id = "rb1", Role = BookRole.Rules, Kind = BookKind.Text, Title = "房规书", Text = "# 检定\n掷 2D6" };
        s.Store.Save(rulesBook);
        var card = Sample(s, "沈砚秋");
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = card }));
        using var t = new HostTable(s, "g");
        t.UpdateGame(t.Game with { Title = "改后局名", House = "多描写雨声", BookIds = ["rb1"], Models = new() { ["kp"] = "m2" } });
        await t.Session.SetSummary("旧线索已锁定灯塔。");
        Assert.Equal("改后局名", t.Title);
        Assert.Equal("旧线索已锁定灯塔。", t.Session.State.Summary!.Text);
        // 摘要强制仅 KP 可见，不会发往其他设备
        Assert.DoesNotContain(GameLog.ForDevice(t.Session.Log, "p1"), e => e is SummaryEvent);
        await t.Session.KpTurn();
        var req = mock.Requests.Last();
        Assert.Contains("多描写雨声", req.Body);
        Assert.Contains("房规书", req.Body);
        Assert.Contains("旧线索已锁定灯塔。", req.Body);
        Assert.Contains("model-new", req.Body);
        // 修改摘要保留 UpToSeq
        var seq = t.Session.State.Events.Last().Seq;
        await t.Session.SetSummary("修正后摘要");
        Assert.Equal("修正后摘要", t.Session.State.Summary!.Text);
        Assert.Equal(0, t.Session.State.Summary.UpToSeq);
        Assert.True(seq >= 0);
    });

    [Fact]
    public Task SeatManagementNeverReusesIdsAndSwitchesControl() => Pump.Run(async () =>
    {
        var s = NewServices(new MockLlm((_, _) => new("好。")));
        var c1 = Sample(s, "沈砚秋");
        var c2 = Sample(s, "顾长风");
        var c3 = Character.Create("林远") with { Id = "c3" };
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = c1 }));
        using var t = new HostTable(s, "g");
        await t.AddSeat(Control.Ai, "队友", c2);
        var p2 = t.Session.State.Seats.Single(x => x.Character?.Id == c2.Id);
        Assert.Equal("p2", p2.Id);
        await t.UpdateSeat(p2.Id, Control.Local, "小王", c3);
        Assert.Equal("林远", t.Session.State.Seats.Single(x => x.Id == p2.Id).DisplayName);
        Assert.Equal(Control.Local, t.Session.State.Seats.Single(x => x.Id == p2.Id).Control);
        await t.SetKpControl(Control.Local);
        Assert.True(t.IsKp);
        await t.RemoveSeat(p2.Id);
        Assert.DoesNotContain(t.Session.State.Seats, x => x.Id == p2.Id);
        await t.AddSeat(Control.Ai, "新队友", c2);
        Assert.Equal("p3", t.Session.State.Seats.Single(x => x.Character?.Id == c2.Id).Id);
    });

    [Fact]
    public Task RewriteKeepsDiceAndDisablesTools() => Pump.Run(async () =>
    {
        var step = 0;
        var mock = new MockLlm((r, n) =>
        {
            if ((string?)r.Json["messages"]!.AsArray()[^1]!["role"] == "tool") return new("第一版叙述。");
            return ++step == 1
                ? new("准备检定。", [("request_check", """{"investigator":"沈砚秋","skill":"侦查"}""")])
                : new("换种说法后的叙述。");
        });
        var s = NewServices(mock);
        s.SetPrefs(s.Prefs with { ManualRoll = false });
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = Sample(s, "沈砚秋") }));
        using var t = new HostTable(s, "g");
        await t.Say("p1", Channel.Action, "我查看地板", false);
        Assert.True(t.CanRewrite);
        Assert.True(t.TurnHasMechanics);
        var checkBefore = t.Session.State.Events.OfType<CheckEvent>().Single().Result.Roll.Value;
        await t.Rewrite();
        Assert.Equal(checkBefore, t.Session.State.Events.OfType<CheckEvent>().Single().Result.Roll.Value);
        Assert.Contains("换种说法后的叙述。", Texts(t.View.State.Events));
        Assert.DoesNotContain("第一版叙述。", Texts(t.View.State.Events));
        Assert.DoesNotContain("request_check", mock.Requests.Last().Body);
    });

    [Fact]
    public void TranscriptAndCardPackRoundTrip()
    {
        var c = Character.Create("沈砚秋") with { Id = "orig", Skills = new() { ["侦查"] = 70, ["聆听"] = 55 }, Settled = [new("g1", Status.Initial(Character.Create("沈砚秋")))] };
        var jsonBytes = CardPack.Write(c);
        var imported = Importer.Card("shen.json", jsonBytes);
        Assert.NotNull(imported.Direct);
        Assert.False(imported.NeedsAi);
        Assert.NotEqual("orig", imported.Direct!.Id);
        Assert.Null(imported.Direct.Settled);
        Assert.Equal(70, imported.Direct.Skills["侦查"]);

        var st = CardPack.ToSt(c);
        Assert.StartsWith(".st 沈砚秋--", st);
        var parsed = Drafts.ToCharacter(TextCard.Parse(st));
        Assert.Equal("沈砚秋", parsed.Name);
        Assert.Equal(70, parsed.Skills["侦查"]);

        var seats = new List<Seat> { new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Character = c } };
        var log = new List<GameEvent>
        {
            GameLog.Stamp(0, new SceneEvent("码头", "<b>雾气</b>"), Seat.KpId),
            GameLog.Stamp(1, new MessageEvent(Channel.Narration, "KP", "公开叙述 *斜体*"), Seat.KpId),
            GameLog.Stamp(2, new MessageEvent(Channel.Narration, "KP", "SECRET_KP"), Seat.KpId, Visibility.Kp),
        };
        var mdPub = Transcript.ToMarkdown("测试局", RuleSystem.Coc7, seats, log);
        Assert.Contains("公开叙述", mdPub);
        Assert.DoesNotContain("SECRET_KP", mdPub);
        var mdAll = Transcript.ToMarkdown("测试局", RuleSystem.Coc7, seats, log, includePrivate: true);
        Assert.Contains("SECRET_KP", mdAll);
        Assert.Contains("仅 KP 可见", mdAll);
        var html = Transcript.ToHtml("测试局", RuleSystem.Coc7, seats, log);
        Assert.Contains("&lt;b&gt;雾气&lt;/b&gt;", html);
        Assert.Contains("<em>斜体</em>", html);
        Assert.DoesNotContain("SECRET_KP", html);
        Assert.Equal("公开叙述 *斜体*", Transcript.Plain(log[1], seats));
    }

    [Fact]
    public Task FallbackErrorRetryAndUsage() => Pump.Run(async () =>
    {
        var calls = 0;
        var mock = new MockLlm((r, _) =>
        {
            calls++;
            var body = r.Body;
            if (body.Contains("\"bad-model\"")) return new(Status: 503);
            if (body.Contains("\"fail-model\"")) return new(Status: 400);
            const string ok = """
                data: {"choices":[{"delta":{"content":"备用回应。"},"finish_reason":"stop"}]}

                data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":400}}}


                """;
            return new(Raw: ok);
        });
        var s = NewServices(mock);
        s.SetPrefs(s.Prefs with { ManualRoll = false, Models = new() { ["kp"] = "bad", ["fallback"] = "good" } });
        s.Store.Save(new LlmProfile { Id = "bad", Name = "主接口", BaseUrl = "http://mock/v1", Model = "bad-model" });
        s.Store.Save(new LlmProfile { Id = "good", Name = "备用接口", BaseUrl = "http://mock/v1", Model = "good-model", PriceInput = 10, PriceCache = 2, PriceOutput = 20, PriceUnit = "¥" });
        s.Store.Save(NewGame("g", Ai, new() { Id = "p1", Name = "我", Character = Sample(s, "沈砚秋") }));
        var notices = new List<string>();
        using var t = new HostTable(s, "g");
        t.Notice += notices.Add;
        await t.Advance();
        Assert.Contains(notices, n => n.Contains("已自动切换到备用接口"));
        Assert.Contains("备用回应。", Texts(t.View.Log));
        var u = t.Usage;
        Assert.Equal(1000, u.TotalTokens.Input);
        Assert.Equal(400, u.TotalTokens.CacheRead);
        Assert.Equal(200, u.TotalTokens.Output);
        // (600*10 + 400*2 + 200*20) / 1M = 0.0108
        Assert.Equal(0.0108, u.TotalCosts["¥"], 6);

        // 不可重试错误留下 LastError，换模型后可点 Retry 接着来
        s.Store.Save(new LlmProfile { Id = "fail", Name = "坏接口", BaseUrl = "http://mock/v1", Model = "fail-model" });
        t.UpdateGame(t.Game with { Models = new() { ["kp"] = "fail" } });
        await Assert.ThrowsAsync<LlmException>(() => t.Advance());
        Assert.NotNull(t.LastError);
        Assert.Equal("坏接口", t.LastError.Model);
        t.StoreFallbackFixForTest(s, "good");
        await t.Retry();
        Assert.Null(t.LastError);
        Assert.Equal(2, t.Usage.Turns.Count);

        // 删除存档会一并清理用量
        s.Store.DeleteGame("g");
        Assert.Null(s.Store.Setting<GameUsage>("usage:g"));
    });

    [Fact]
    public Task CombatEnemiesFirearmMadnessTimedStatusAndPins() => Pump.Run(async () =>
    {
        var store = NewStore();
        var gun = new Weapon { Name = ".38 左轮", Skill = "射击:手枪", Damage = "1D10", Ammo = "6", Malfunction = "96" };
        var card1 = Character.Create("沈砚秋", new Attrs { DEX = 60, STR = 60, SIZ = 60, CON = 60, INT = 60, POW = 60, EDU = 60, APP = 60 },
            skills: new() { ["射击:手枪"] = 70, ["侦查"] = 65 }) with { Id = "c1", Weapons = [gun] };
        var card2 = Character.Create("顾长风", new Attrs { DEX = 80, STR = 60, SIZ = 60, CON = 60, INT = 60, POW = 60, EDU = 60, APP = 60 }) with { Id = "c2" };
        store.Save(card1);
        store.Save(card2);
        store.Save(new Game { Id = "g", Title = "战斗局", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = card1 }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = card2 }] });
        var services = new Services(store, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()));
        services.SetPrefs(services.Prefs with { ManualRoll = false });
        using var t = new HostTable(services, "g");

        // 1. 常用检定固定与取消固定
        t.TogglePin("c1", "侦查");
        t.TogglePin("c1", "射击:手枪");
        Assert.Equal(["侦查", "射击:手枪"], t.PinnedSkills("c1"));
        t.TogglePin("c1", "侦查");
        Assert.Equal(["射击:手枪"], t.PinnedSkills("c1"));

        // 2. 敌人数值入账与隐私过滤
        var startMsg = await t.Session.Act("combat", new()
        {
            ["action"] = "start",
            ["npcs"] = System.Text.Json.Nodes.JsonNode.Parse("""[{"name":"食尸鬼","dex":50,"hp":50,"armor":1}]"""),
        });
        Assert.Contains("顾长风", startMsg);
        var kpEnemy = t.Session.State.Combat!.Order.Single(x => x.SeatId is null);
        Assert.Equal((50, 50, 1, "未受伤"), (kpEnemy.Hp, kpEnemy.HpMax, kpEnemy.Armor, kpEnemy.Injury));
        var dev = GameLog.ForDevice(t.Session.Log, "p1");
        var plEnemy = dev.OfType<CombatEvent>().Last().Combat!.Order.Single(x => x.SeatId is null);
        Assert.Null(plEnemy.Hp);
        Assert.Null(plEnemy.HpMax);
        Assert.Null(plEnemy.Armor);
        Assert.Equal("未受伤", plEnemy.Injury);

        // 3. apply_damage 直接打击敌人并自动扣除护甲与血量
        var dmgMsg = await t.Session.Act("apply_damage", new() { ["investigator"] = "食尸鬼", ["damage"] = "26" });
        Assert.Contains("护甲挡下 1 点", dmgMsg);
        Assert.Contains("失去 25 点生命", dmgMsg);
        Assert.Contains("剩余 25/50", dmgMsg);
        Assert.Contains("重伤", dmgMsg);

        // 4. COC7 attack：射击消耗弹药、装填弹药
        var shotMsg = await t.Session.Act("attack", new() { ["investigator"] = "p1", ["weapon"] = ".38 左轮", ["target"] = "食尸鬼", ["shots"] = 2, ["mode"] = "multi" });
        // 骰子是真的：掷到故障值时会提前卡壳，少打一发
        var left = t.Session.State.Status["p1"].Ammo![".38 左轮"];
        if (shotMsg.Contains("卡壳")) Assert.InRange(left, 4, 5);
        else Assert.Equal(4, left);
        var reloadMsg = await t.Session.Act("attack", new() { ["investigator"] = "p1", ["weapon"] = ".38 左轮", ["target"] = "食尸鬼", ["reload"] = true });
        Assert.Contains("6/6", reloadMsg);
        Assert.Equal(6, t.Session.State.Status["p1"].Ammo![".38 左轮"]);

        // 5. 限时状态倒计时与跨轮自动解除
        await t.Session.Act("update_status", new() { ["investigator"] = "p1", ["add_conditions"] = new System.Text.Json.Nodes.JsonArray("中毒:1") });
        Assert.Equal(1, t.Session.State.Status["p1"].ConditionRounds!["中毒"]);
        await t.Session.Act("combat", new() { ["action"] = "update", ["target"] = "食尸鬼", ["condition_rounds"] = System.Text.Json.Nodes.JsonNode.Parse("""{"眩晕":1}""") });

        // 轮转到新一轮（顾长风→沈砚秋→食尸鬼→新一轮顾长风）
        await t.Session.Act("combat", new() { ["action"] = "next" });
        Assert.Null(t.CurrentCombatAiMate(t.Session.State));
        await Assert.ThrowsAsync<CocException>(() => t.Advance());
        await t.Session.Act("combat", new() { ["action"] = "next" });
        var nextRoundMsg = await t.Session.Act("combat", new() { ["action"] = "next" });
        Assert.Contains("第 2 轮", nextRoundMsg);
        Assert.Contains("中毒", nextRoundMsg);
        Assert.Contains("眩晕", nextRoundMsg);
        Assert.DoesNotContain("中毒", t.Session.State.Status["p1"].Conditions);
        Assert.Null(t.Session.State.Status["p1"].ConditionRounds);
        Assert.Null(t.Session.State.Combat!.Order.Single(x => x.SeatId is null).ConditionRounds);

        // 真人 KP 下战斗中轮到 AI 队友时 CurrentCombatAiMate 正确指向它
        Assert.Equal("p2", t.CurrentCombatAiMate(t.Session.State)?.Id);
    });

    [Fact]
    public Task CombatAiMateFollowsTurnOrder() => Pump.Run(async () =>
    {
        var store = NewStore();
        var c1 = Character.Create("沈砚秋", new Attrs { DEX = 90 }) with { Id = "c1" };
        var c2 = Character.Create("顾长风", new Attrs { DEX = 50 }) with { Id = "c2" };
        store.Save(c1);
        store.Save(c2);
        store.Save(new Game { Id = "g", Title = "顺序局", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Character = c1 }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = c2 }] });
        store.Save(new LlmProfile { Id = "m1", Name = "模拟", BaseUrl = "http://mock/v1", Model = "mock-1" });
        var mock = new MockLlm((r, _) =>
        {
            var sys = r.Json["messages"]![0]!["content"]!.ToString();
            return sys.Contains("跑团里扮演调查员") ? new("AI行动。") : new("KP回应。");
        });
        var s = new Services(store, new MemorySecrets(), new(mock, new MemorySecrets()));
        s.SetPrefs(s.Prefs with { ManualRoll = false });
        using var t = new HostTable(s, "g");
        await t.Session.Act("combat", new() { ["action"] = "start" });
        // 现在轮到沈砚秋（真人），她行动时顾长风（AI）不应抢跑
        await t.Say("p1", Channel.Action, "我先观察四周", false);
        Assert.DoesNotContain("AI行动。", Texts(t.View.Log));
        // 切到顾长风回合后再推进，顾长风才会行动
        await t.Session.Act("combat", new() { ["action"] = "next" });
        Assert.Equal("p2", t.CurrentCombatAiMate(t.Session.State)?.Id);
        await t.Advance();
        Assert.Contains("AI行动。", Texts(t.View.Log));
    });

    /// <summary>KP 在这一轮里开战并停在 AI 队友的回合时，队友接着行动，直到轮到真人。</summary>
    [Fact]
    public Task CombatStartedMidTurnDoesNotStallOnAiMate() => Pump.Run(async () =>
    {
        var store = NewStore();
        var (c1, c2) = (Character.Create("甲", new Attrs { DEX = 50 }) with { Id = "c1" }, Character.Create("乙", new Attrs { DEX = 90 }) with { Id = "c2" });
        store.Save(new Game { Id = "g", Title = "开战", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Character = c1 }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = c2 }] });
        store.Save(new LlmProfile { Id = "m1", Name = "模拟", BaseUrl = "http://mock/v1", Model = "mock-1" });
        var (mates, kp) = (0, 0);
        var mock = new MockLlm((r, _) =>
        {
            var m = r.Json["messages"]!;
            if (m[0]!["content"]!.ToString().Contains("跑团里扮演调查员")) return new($"队友行动{++mates}。");
            if (m.AsArray()[^1]!["role"]!.ToString() == "tool") return new("接着讲。");
            return ++kp switch
            {
                1 => new("开场。"),
                2 => new("怪物扑来。", [("combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":10,"hp":9}]}""")]),
                _ => new("轮到下一位。", [("combat", """{"action":"next"}""")]),
            };
        });
        var s = new Services(store, new MemorySecrets(), new(mock, new MemorySecrets()));
        s.SetPrefs(s.Prefs with { ManualRoll = false });
        using var t = new HostTable(s, "g");
        await t.Advance();
        await t.Say("p1", Channel.Action, "我冲上去", false);
        Assert.Equal(2, mates);
        var c = t.Session.State.Combat!;
        Assert.Equal("p1", c.Order[c.Turn].SeatId);
    });

    [Fact]
    public Task RpgCombatEnemyDamageAndArmorWear() => Pump.Run(async () =>
    {
        var store = NewStore();
        store.InstallSamples(RuleSystem.Dnd5e);
        store.InstallSamples(RuleSystem.Cpred);
        var dndCard = store.Characters().First(c => c.System == RuleSystem.Dnd5e);
        store.Save(new Game { Id = "gd", Title = "DND", System = RuleSystem.Dnd5e, Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = dndCard }] });
        var services = new Services(store, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()));
        services.SetPrefs(services.Prefs with { ManualRoll = false });
        using (var t = new HostTable(services, "gd"))
        {
            await t.Session.Act("combat", new() { ["action"] = "start", ["npcs"] = System.Text.Json.Nodes.JsonNode.Parse("""[{"name":"地精","initiative":0,"hp":10,"ac":15}]""") });
            var res = await t.Session.Act("apply_damage", new() { ["character"] = "地精", ["damage"] = "6" });
            Assert.Contains("剩余 4/10", res);
            Assert.Contains("重伤", res);
            Assert.Equal(15, t.Session.State.Combat!.Order.Single(x => x.SeatId is null).Armor);
        }

        // Cyberpunk RED 护甲磨损
        var cpCard = store.Characters().First(c => c.System == RuleSystem.Cpred);
        store.Save(new Game { Id = "gc", Title = "CP", System = RuleSystem.Cpred, Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = cpCard }] });
        using (var t = new HostTable(services, "gc"))
        {
            await t.Session.Act("combat", new() { ["action"] = "start", ["npcs"] = System.Text.Json.Nodes.JsonNode.Parse("""[{"name":"安保","initiative":4,"hp":25,"sp":7,"head_sp":7}]""") });
            var res = await t.Session.Act("apply_damage", new() { ["character"] = "安保", ["damage"] = "12" });
            Assert.Contains("失去 5 点生命", res);
            Assert.Contains("护甲磨损为 6", res);
            var npc = t.Session.State.Combat!.Order.Single(x => x.SeatId is null);
            Assert.Equal((20, 6, 7), (npc.Hp, npc.Armor, npc.HeadArmor));
        }
    });

    [Fact]
    public Task V08CampaignRecapWorldSearchBranchAndLongModule() => Pump.Run(async () =>
    {
        var store = NewStore();
        // 长篇原创示例模组：独立于 InstallSamples()，幂等载入
        store.InstallSamples();
        Assert.Single(store.Books());
        var set = SampleSet.Load(RuleSystem.Coc7);
        var manor = Assert.Single(set.ExtraModules ?? []);
        Assert.Equal("sample-manor", manor.Id);
        Assert.True(manor.Text.Length >= 5000);
        Assert.NotNull(manor.Index);
        Assert.True(manor.Index!.Scenes.Count >= 6 && manor.Index.Npcs.Count >= 6 && manor.Index.Clues.Count >= 6);
        store.InstallLongSample();
        store.InstallLongSample();
        Assert.Equal(2, store.Books().Count);
        Assert.NotNull(store.Book("sample-manor"));

        var shen = store.Character("sample-shen")!;
        var gu = store.Character("sample-gu")!;
        var camp = new Campaign
        {
            Id = "camp1", Title = "江南水脉", System = RuleSystem.Coc7,
            Facts = ["耳纹与水脉异象相关"], Relations = ["温砚冰愿意协助"], OpenClues = ["丙寅秋南洋潮声"],
        };
        store.Save(camp);
        store.Save(new Game
        {
            Id = "g08", Title = "长团局", ModuleId = "sample-manor", CampaignId = "camp1",
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai },
                new() { Id = "p1", Name = "我", Control = Control.Local, Character = shen },
                new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = gu },
            ],
        });
        store.Save(new LlmProfile { Id = "m1", Name = "模拟", BaseUrl = "http://mock/v1", Model = "mock-1" });

        var recapCalls = 0;
        var seenRecapPrompt = "";
        var mock = new MockLlm((r, _) =>
        {
            var body = string.Join('\n', r.Json["messages"]!.AsArray().Select(m => m!["content"]?.ToString() ?? ""));
            if (body.Contains("上次讲到"))
            {
                recapCalls++;
                seenRecapPrompt = body;
                return new("上次大家在青渚渡口遇到了徐老栓。");
            }
            if (body.Contains("战役档案"))
                return new("## 已知事实\n- 水闸下有青石碑\n## 人物关系\n- 徐老栓赠予铜楔\n## 遗留线索\n- 异常水样去向");
            return new("好。");
        });
        var s = new Services(store, new MemorySecrets(), new(mock, new MemorySecrets()));
        using var t = new HostTable(s, "g08");

        // 私人笔记与人物地点备注
        t.Notes = "先去诊所问问温医师";
        t.WorldNotes = new() { Npcs = { ["神秘邮差"] = "留下半张船票" }, Places = { ["青渚渡口"] = "水在倒流" } };
        Assert.Equal("先去诊所问问温医师", store.Setting<string>("notes:g08"));

        // 造日志：公开场景/NPC/线索/手书 + 仅 KP 备注 + 摘要（用于验证无剧透）
        await t.Session.Act("set_scene", new() { ["title"] = "青渚渡口", ["time"] = "戌时", ["description"] = "雾气初起" });
        await t.Session.Npc("徐老栓", "别碰井边的湿绳。");
        await t.Session.Act("give_clue", new() { ["title"] = "旧收条", ["text"] = "光绪二十二年沉碑" });
        await t.Session.Narrate("SECRET_KP_NOTE", Visibility.Kp);
        await t.Session.SetSummary("SECRET_SUMMARY_TEXT");
        var img = "data:image/jpeg;base64," + Convert.ToBase64String([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
        await t.Session.SendHandout("渡口时刻表", "泛黄的旧船票", img, Visibility.For("p1"));
        await Assert.ThrowsAsync<CocException>(() => t.Session.SendHandout("坏图", "", "http://bad", Visibility.Public));

        // 战役注入到 KP / Player 提示词
        var kpReq = Prompts.Kp(t.Session.State, t.Library, "", new(32000, 4000), system: RuleSystem.Coc7, campaign: camp);
        var plReq = Prompts.Player(t.Game.Seats, t.Session.Log, "p2", new(32000, 4000), RuleSystem.Coc7, camp);
        Assert.Contains("耳纹与水脉异象相关", kpReq.System);
        Assert.Contains("温砚冰愿意协助", plReq.System);
        Assert.Contains("渡口时刻表", kpReq.Messages.Last().ToString() + Json.Write(kpReq));
        Assert.DoesNotContain("渡口时刻表", Json.Write(plReq));
        Assert.DoesNotContain("base64,", Json.Write(kpReq));

        // 无剧透“上次讲到”与本地缓存
        var prev = t.TouchOpened();
        Assert.Equal(0, prev);
        var now = Store.Now;
        Assert.Equal(3, HostTable.DaysSince(now - 3L * 86_400_000L - 5000, now));
        var localRecap = Prompts.LocalRecap(t.Game.Seats, t.Session.Log, "p1");
        Assert.Contains("青渚渡口", localRecap);
        Assert.Contains("渡口时刻表", localRecap);
        Assert.DoesNotContain("SECRET_KP_NOTE", localRecap);
        Assert.DoesNotContain("SECRET_SUMMARY_TEXT", localRecap);
        var r1 = await t.GenerateRecap();
        var r2 = await t.GenerateRecap();
        Assert.Equal(r1, r2);
        Assert.Equal(1, recapCalls);
        Assert.DoesNotContain("SECRET_KP_NOTE", seenRecapPrompt);
        Assert.DoesNotContain("SECRET_SUMMARY_TEXT", seenRecapPrompt);

        // 战役事实提取
        var draft = await t.ExtractCampaignFacts(camp);
        Assert.Equal(["水闸下有青石碑"], draft.Facts);
        Assert.Equal(["徐老栓赠予铜楔"], draft.Relations);
        Assert.Equal(["异常水样去向"], draft.OpenClues);

        // 人物与地点目录（排除 PC，不剧透，含自定义备注）
        var world = WorldDirectory.Build(t.View.State, t.WorldNotes);
        Assert.Contains(world, x => x.Kind == "npc" && x.Name == "徐老栓" && !x.Custom);
        Assert.Contains(world, x => x.Kind == "npc" && x.Name == "神秘邮差" && x.Custom);
        Assert.Contains(world, x => x.Kind == "place" && x.Name == "青渚渡口" && x.Note == "水在倒流");
        Assert.DoesNotContain(world, x => x.Name == "沈砚秋" || x.Name == "顾长风");

        // 搜索记录与导出 HTML
        var hits = Transcript.Search(t.View.State.Events, t.View.State.Seats, "时刻表");
        Assert.Single(hits);
        Assert.Equal("手书", hits[0].Kind);
        var html = Transcript.ToHtml(t.Title, t.System, t.View.State.Seats, t.View.Log, includePrivate: true);
        Assert.Contains("data:image/jpeg;base64,", html);
        var md = Transcript.ToMarkdown(t.Title, t.System, t.View.State.Seats, t.View.Log, includePrivate: true);
        Assert.Contains("手书：渡口时刻表", md);
        Assert.DoesNotContain("base64,", md);

        // 存档分支（原存档不变，分支拥有独立 SettleKey）
        var origCount = t.Session.Log.Count;
        var branch = t.Branch(2, "青渚分支");
        Assert.Equal(origCount, store.Log("g08").Count);
        Assert.Equal(2, store.Log(branch.Id).Count);
        Assert.NotEqual(store.Log("g08")[0].Id, store.Log(branch.Id)[0].Id);
        Assert.Equal("先去诊所问问温医师", store.Setting<string>($"notes:{branch.Id}"));

        // 备份 v2（含战役、笔记、人地备注、手书二进制条目）与 v1 兼容
        var file = Backup.Export(store);
        using (var zip = new ZipArchive(new MemoryStream(file)))
        {
            Assert.Contains(zip.Entries, e => e.FullName.StartsWith("handouts/", StringComparison.Ordinal) && e.FullName.EndsWith(".jpg", StringComparison.Ordinal));
            using var sr = new StreamReader(zip.GetEntry("backup.json")!.Open());
            var txt = sr.ReadToEnd();
            Assert.Contains("\"version\":2", txt);
            Assert.DoesNotContain("data:image/jpeg;base64,", txt);
        }
        var target = NewStore();
        Backup.Import(target, file);
        Assert.NotNull(target.Campaign("camp1"));
        Assert.Equal("先去诊所问问温医师", target.Setting<string>("notes:g08"));
        Assert.Equal("水在倒流", target.Setting<WorldNotes>("world:g08")!.Places["青渚渡口"]);
        var importedHandout = target.Log("g08").OfType<HandoutEvent>().Single();
        Assert.Equal(img, importedHandout.Image);

        // v1 旧备份兼容
        byte[] v1Zip;
        using (var ms = new MemoryStream())
        {
            using (var z = new ZipArchive(ms, ZipArchiveMode.Create, true))
            using (var w = new StreamWriter(z.CreateEntry("backup.json").Open()))
                w.Write("""{"format":"aicoc-backup","version":1,"characters":[],"books":[],"games":[],"events":[],"profiles":[]}""");
            v1Zip = ms.ToArray();
        }
        Assert.Equal(new ImportReport(0, 0, 0), Backup.Import(target, v1Zip));

        // 联机协议 v3 手书可见性隔离
        var sentTo = new List<(string Id, string Msg)>();
        var save = new RoomSave { Code = "123456" };
        var host = new RoomHost(new()
        {
            Save = save, SaveChanged = () => { }, Send = (id, data) => sentTo.Add((id, data)), Kick = _ => { },
            Title = () => "联机测试", BaseSeats = () => t.Game.Seats, Seats = () => t.Session.State.Seats, Log = () => t.Session.Log, Busy = () => false,
            Approve = (_, _, _) => Task.FromResult(true), Assign = (_, _, _) => Task.CompletedTask, Act = (_, _) => Task.CompletedTask,
        });
        save.Tokens["tok-p1"] = new("甲", "p1");
        save.Tokens["tok-p2"] = new("乙", "p2");
        host.Connect("c1", "127.0.0.1");
        host.Connect("c2", "127.0.0.1");
        await host.Message("c1", Json.Write<GuestMsg>(new JoinMsg(GuestMsg.Version, "123456", "甲", "tok-p1")));
        await host.Message("c2", Json.Write<GuestMsg>(new JoinMsg(GuestMsg.Version, "123456", "乙", "tok-p2")));
        var c1Welcome = sentTo.Last(x => x.Id == "c1").Msg;
        var c2Welcome = sentTo.Last(x => x.Id == "c2").Msg;
        Assert.Contains("渡口时刻表", c1Welcome);
        Assert.DoesNotContain("渡口时刻表", c2Welcome);
    });

    [Fact]
    public Task V09SpectatorReadyAndDiscovery() => Pump.Run(async () =>
    {
        var kpCalls = 0;
        var mock = new MockLlm((_, _) =>
        {
            kpCalls++;
            return new($"第{kpCalls}次推进。");
        });
        var s = NewServices(mock);
        s.Store.Save(NewGame("g9", Ai,
            new() { Id = "p1", Name = "我", Control = Control.Local, Character = Sample(s, "沈砚秋") },
            new() { Id = "p2", Name = "空位", Control = Control.Remote }));
        using var host = new HostTable(s, "g9");
        await host.Session.Narrate("公开消息", Visibility.Public);
        await host.Session.Narrate("KP内幕", Visibility.Kp);
        await host.Session.Narrate("私密给p1", Visibility.For("p1"));
        await host.Session.SetSummary("SUMMARY_SECRET");
        await host.Session.Ask("ASSISTANT_SECRET");
        var img = "data:image/jpeg;base64," + Convert.ToBase64String([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
        await host.Session.SendHandout("私密手书", "不可外传", img, Visibility.For("p1"));

        var discoPort = 48918;
        host.OpenRoom(0, discoPort, ["127.0.0.1"]);
        var code = host.RoomSave!.Code;
        var fast = TimeSpan.FromMilliseconds(20);
        JoinInfo Info(string? token = null) => new("127.0.0.1", host.RoomPort, code, "旁观者", token);

        // 自动发现信标：先验原始报文不含房间码，再启动扫描器（单播仅投递给一个复用端口的套接字）
        using (var rawUdp = new System.Net.Sockets.UdpClient(discoPort))
        {
            var pkt = await rawUdp.ReceiveAsync().WaitAsync(TimeSpan.FromSeconds(5));
            var rawText = Encoding.UTF8.GetString(pkt.Buffer);
            Assert.DoesNotContain(code, rawText);
        }
        List<DiscoveredRoom> found = [];
        using (var scanner = new RoomScanner(list => found = list, discoPort, timeoutMs: 1200))
        {
            await Pump.Until(() => found.Any(r => r.Port == host.RoomPort && r.Host == "127.0.0.1"), "自动发现房间");
            Assert.Equal(1, found.First(r => r.Port == host.RoomPort).Open);
        }

        // 旁观者：不占座位，仅看公开内容，所有操作被拒绝
        using var spec = new RoomGuest(Info(), fast);
        var specErrors = new List<string>();
        spec.Failed += specErrors.Add;
        await Pump.Until(() => host.Joins.Count == 1, "旁观加入请求");
        host.Joins[0].Reply(true);
        await Pump.Until(() => spec.Status == GuestStatus.Lobby, "旁观者进入大厅");
        spec.Spectate();
        await Pump.Until(() => spec.Status == GuestStatus.Playing, "旁观者开始观看");
        Assert.Equal(Seat.SpectatorId, spec.SeatId);
        Assert.Equal(0, host.Room!.SeatedCount);
        Assert.Equal(1, host.Room.SpectatorCount);
        Assert.Single(host.Room.OpenSeats());
        var specWire = Json.Write(spec.Log) + Json.Write(spec.Seats);
        Assert.Contains("公开消息", specWire);
        Assert.DoesNotMatch("KP内幕|私密给p1|SUMMARY_SECRET|ASSISTANT_SECRET|私密手书|兄长留下的怀表", specWire);
        spec.Act(new SayMsg(Channel.Say, "我想说话"));
        spec.SetStance(Stance.Done);
        await Pump.Until(() => specErrors.Count >= 2 && specErrors.All(e => e.Contains("旁观者")), "旁观者操作被拒");

        // 远程玩家入座并测试“我说完了”全员准备自动推进
        using var guest = new RoomGuest(new("127.0.0.1", host.RoomPort, code, "乙"), fast);
        await Pump.Until(() => host.Joins.Count == 1, "乙加入请求");
        host.Joins[0].Reply(true);
        await Pump.Until(() => guest.Status == GuestStatus.Lobby, "乙进入大厅");
        guest.Sit("p2", Sample(s, "顾长风"));
        await Pump.Until(() => guest.Status == GuestStatus.Playing && host.Room.Online("p2"), "乙入座");

        kpCalls = 0;
        await host.Say("p1", Channel.Action, "我查看门锁", false);
        Assert.Equal(0, kpCalls); // 双真人不自动推进
        await host.SetReady("p1", true);
        await Pump.Until(() => guest.Ready.ContainsKey("p1"), "同步p1准备状态");
        Assert.Equal(0, kpCalls);
        guest.SetStance(Stance.Done);
        await Pump.Until(() => kpCalls == 1 && !host.Busy && host.ReadySeats.Count == 0, "全员准备自动推进并清空");

        // 房主强制推进也清空准备
        await host.SetReady("p1", true);
        Assert.Contains("p1", host.ReadySeats);
        await host.Advance();
        Assert.Equal(2, kpCalls);
        Assert.Empty(host.ReadySeats);

        // 远程掉线仅移除准备状态，不自动触发推进
        guest.SetStance(Stance.Done);
        await Pump.Until(() => host.ReadySeats.Contains("p2"), "p2已准备");
        guest.Dispose();
        await Pump.Until(() => !host.Room.Online("p2"), "p2掉线");
        Assert.DoesNotContain("p2", host.ReadySeats);
        Assert.Equal(2, kpCalls);

        await host.CloseRoom();

        // Backup.IsBackup 识别
        var validZip = Backup.Export(s.Store);
        Assert.True(Backup.IsBackup(validZip));
        Assert.False(Backup.IsBackup([]));
        Assert.False(Backup.IsBackup(Encoding.UTF8.GetBytes("not a zip")));
        byte[] otherZip;
        using (var ms = new MemoryStream())
        {
            using (var z = new ZipArchive(ms, ZipArchiveMode.Create, true))
            using (var w = new StreamWriter(z.CreateEntry("hello.txt").Open())) w.Write("hi");
            otherZip = ms.ToArray();
        }
        Assert.False(Backup.IsBackup(otherZip));
    });

    /// <summary>行动灵感：只看得到该座位知道的事，不进记录，局面一变就作废，可以取消。</summary>
    [Fact]
    public Task V10Ideas() => Pump.Run(async () =>
    {
        var store = NewStore();
        store.InstallSamples();
        store.Save(new LlmProfile { Id = "m1", Name = "模拟", BaseUrl = "http://mock/v1", Model = "mock-1" });
        Game Make(string id, Control second) => new()
        {
            Id = id, Title = "灵感", House = "SECRET_HOUSE", ModuleId = store.Books()[0].Id,
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai },
                new() { Id = "p1", Name = "我", Control = Control.Local, Character = store.Character("sample-shen") },
                new() { Id = "p2", Name = "乙", Control = second, Character = store.Character("sample-gu") },
            ],
        };
        store.Save(Make("g10", Control.Ai));
        store.Save(Make("g10s", Control.Local));
        var delay = 0;
        var reply = "好的：\n1. 翻看柜台后的账本\n2. 向掌柜打听昨夜的客人\n3. 躲在楼梯下等一等\n4. 推开后院的门";
        var prompts = new List<string>();
        var mock = new MockLlm((r, _) =>
        {
            prompts.Add(string.Join('\n', r.Json["messages"]!.AsArray().Select(m => m!["content"]?.ToString() ?? "")));
            return new(reply, DelayMs: delay);
        });
        var s = new Services(store, new MemorySecrets(), new(mock, new MemorySecrets()));

        async Task Fill(HostTable t)
        {
            await t.Session.Act("set_scene", new() { ["title"] = "客栈大堂" });
            await t.Session.Narrate("掌柜低头拨着算盘。");
            await t.Session.Narrate("SECRET_KP_NOTE", Visibility.Kp);
            await t.Session.Narrate("ONLY_P1", Visibility.For("p1"));
            await t.Session.Narrate("ONLY_P2", Visibility.For("p2"));
            await t.Session.SetSummary("SECRET_SUMMARY");
        }

        using (var t = new HostTable(s, "g10"))
        {
            await Fill(t);
            var before = t.Session.Log.Count;
            await t.Ponder("p1");
            Assert.Equal(["翻看柜台后的账本", "向掌柜打听昨夜的客人", "躲在楼梯下等一等", "推开后院的门"], t.IdeasFor("p1"));
            Assert.Empty(t.IdeasFor("p2"));
            Assert.Equal(before, t.Session.Log.Count);
            Assert.Contains("掌柜低头拨着算盘", prompts[^1]);
            Assert.Contains("客栈大堂", prompts[^1]);
            Assert.Contains("ONLY_P1", prompts[^1]);
            Assert.DoesNotContain("SECRET_", prompts[^1]);
            Assert.DoesNotContain("ONLY_P2", prompts[^1]);
            Assert.DoesNotContain(store.Books()[0].Text[..40], prompts[^1]);

            // 换一批时告诉模型不要重复
            Assert.DoesNotContain("不要重复", prompts[^1]);
            await t.Ponder("p1");
            Assert.Contains("推开后院的门", prompts[^1]);

            // 收起；局面变化后作废
            t.ClearIdeas();
            Assert.Empty(t.IdeasFor("p1"));
            await t.Ponder("p1");
            Assert.Equal(4, t.IdeasFor("p1").Count);
            await t.Session.Narrate("门外传来马蹄声。");
            Assert.Empty(t.IdeasFor("p1"));

            // 想的期间有人发言，迟到的建议不显示
            delay = 30;
            var late = t.Ponder("p1");
            Assert.True(t.Pondering);
            Assert.False(t.Busy);
            await Assert.ThrowsAsync<CocException>(() => t.Ponder("p1"));
            await t.Session.Narrate("掌柜抬起头。");
            await late;
            Assert.False(t.Pondering);
            Assert.Empty(t.IdeasFor("p1"));

            // 取消不算出错
            var cancelled = t.Ponder("p1");
            t.StopPondering();
            await cancelled;
            Assert.False(t.Pondering);
            Assert.Empty(t.IdeasFor("p1"));
            delay = 0;

            // 不能替 KP 或 AI 队友想；没有可用内容时说明原因
            await Assert.ThrowsAsync<CocException>(() => t.Ponder(Seat.KpId));
            await Assert.ThrowsAsync<CocException>(() => t.Ponder("p2"));
            reply = "## 建议";
            await Assert.ThrowsAsync<CocException>(() => t.Ponder("p1"));
            Assert.False(t.Pondering);
            reply = "- 看看窗外";
        }

        // 两名玩家共用屏幕：连自己的私密内容也不用，免得写进建议被旁人看到
        using (var t = new HostTable(s, "g10s"))
        {
            await Fill(t);
            await t.Ponder("p1");
            Assert.Equal(["看看窗外"], t.IdeasFor("p1"));
            Assert.Contains("掌柜低头拨着算盘", prompts[^1]);
            Assert.DoesNotContain("ONLY_", prompts[^1]);
            Assert.DoesNotContain("SECRET_", prompts[^1]);
        }
    });
}

internal static class FallbackTestExt
{
    public static void StoreFallbackFixForTest(this HostTable t, Services s, string goodId)
    {
        // 通过修改同名 profile 模拟服务恢复后就地 Retry
        s.Store.Save(new LlmProfile { Id = "fail", Name = "坏接口", BaseUrl = "http://mock/v1", Model = "good-model" });
    }
}
