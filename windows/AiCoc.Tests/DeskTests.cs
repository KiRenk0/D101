using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

public class DeskTests
{
    private static readonly TimeSpan Fast = TimeSpan.FromMilliseconds(20);

    private static (Services S, HostTable T) Open(MockLlm mock, Control kp = Control.Ai, params Seat[] more)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.Store.InstallTables();
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Game
        {
            Id = "g", Title = "桌", TableIds = ["sample-poker", "sample-night"], Lines = "虐待动物", Veils = "血腥",
            Seats = [new() { Id = Seat.KpId, Name = "KP", Control = kp }, new() { Id = "p1", Name = "甲", Character = Character.Create("林默") }, .. more],
        });
        return (s, new(s, "g"));
    }
    private static Seat Second(Control c) => new() { Id = "p2", Name = "乙", Control = c, Character = c == Control.Remote ? null : Character.Create("周岚") };
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);

    private static async Task<RoomGuest> Join(HostTable t, string name, string? seat)
    {
        var g = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, name), Fast);
        await Pump.Until(() => t.Joins.Count > 0, "加入请求");
        t.Joins[0].Reply(true);
        await Pump.Until(() => g.Status == GuestStatus.Lobby, "大厅");
        if (seat is null) g.Spectate();
        else g.Sit(seat, Character.Create("周岚"));
        await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
        return g;
    }

    [Fact]
    public Task DecksNeverRepeatAndModelsCannotChooseTheCard() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("好。")));
        using (t)
        {
            for (var i = 0; i < 6; i++) await Do(t, "draw_table", """{"table":"扑克牌","count":9,"hidden":true}""");
            var drawn = t.Session.State.Events.OfType<DrawEvent>().ToList();
            Assert.Equal(54, drawn.Select(d => d.Text).Distinct().Count());
            Assert.Equal(0, drawn[^1].Left);
            var next = await Do(t, "draw_table", """{"table":"扑克牌","text":"大王","result":"大王"}""");
            Assert.Contains("重新洗牌", next);
            Assert.Contains("还剩 53 张", next);
            // 玩家看不到暗抽，也看不到表里有什么
            var wire = Json.Write(GameLog.ForDevice(t.Session.Log, "p1"));
            Assert.Single(GameLog.ForDevice(t.Session.Log, "p1").OfType<DrawEvent>());
            Assert.DoesNotContain("钟敲了十三下", wire);
            await Do(t, "draw_table", """{"table":"扑克牌","count":0,"shuffle":true}""");
            Assert.Empty(Desk.Drawn(t.Session.State.Events, "sample-poker"));
            await Assert.ThrowsAsync<CocException>(() => Do(t, "draw_table", """{"table":"不存在"}"""));
            // 撤回之后，抽出的牌回到牌堆
            await Do(t, "draw_table", """{"table":"扑克牌"}""");
            await t.Session.RetractFrom(t.Session.State.LastSeq);
            Assert.Empty(Desk.Drawn(t.Session.State.Events, "sample-poker"));
        }
    });

    [Fact]
    public Task CombatStepLimitOffersContinuationWithoutRepeatingActions() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, n) => n <= 12 ? new(Calls: [("combat", """{"action":"next"}""")]) : new("战斗继续。"));
        var (_, t) = Open(mock);
        using (t)
        {
            var notices = new List<string>();
            t.Notice += notices.Add;
            await Do(t, "combat", """{"action":"start","npcs":[{"name":"守卫","dex":99,"hp":9}]}""");
            await t.Advance();
            Assert.Equal(12, mock.Requests.Count);
            Assert.Contains("KP 继续", Assert.Single(notices));
            var fight = t.Session.State.Combat!;
            Assert.Null(fight.Order[fight.Turn].SeatId);
            Assert.Equal(7, fight.Round);
            await t.Advance();
            Assert.Single(notices);
            Assert.Equal(13, mock.Requests.Count);
            Assert.Equal(13, t.Session.Log.OfType<CombatEvent>().Count());
        }
    });

    [Fact]
    public Task ClocksAdvanceWithRoundsAndStayHidden() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("好。")));
        using (t)
        {
            await Do(t, "clock", """{"action":"start","title":"SECRET_RITUAL","size":3,"each_round":1,"hidden":true}""");
            await Do(t, "clock", """{"action":"start","title":"涨潮","by":2}""");
            await Do(t, "combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":1}]}""");
            await Do(t, "combat", """{"action":"next"}""");
            Assert.Equal(0, t.Session.State.Clocks[0].Clock.Filled);
            Assert.Contains("SECRET_RITUAL", await Do(t, "combat", """{"action":"next"}"""));
            Assert.Equal(1, t.Session.State.Clocks[0].Clock.Filled);
            Assert.Contains("已满", await Do(t, "clock", """{"action":"advance","title":"SECRET_RITUAL","by":9}"""));
            var kp = Prompts.Kp(t.Session.State, t.Library, "", new(32000, 1000), safety: t.Game.Limits);
            var tail = ((UserMessage)kp.Messages[^1]).Content;
            Assert.Contains("SECRET_RITUAL 3/3（已满）（仅KP）", tail);
            Assert.Contains("扑克牌（牌堆，剩 54 张）", tail);
            Assert.DoesNotContain("钟敲了十三下", tail);
            Assert.Contains("绝不出现，也不要暗示：虐待动物", kp.System);
            Assert.DoesNotContain("SECRET_RITUAL", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            // 公开的改为只给 KP 后，玩家那边消失
            await Do(t, "clock", """{"action":"edit","title":"涨潮","hidden":true}""");
            Assert.Empty(GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1")).Clocks);
            Assert.Equal(2, t.Session.State.Clocks.Count);
            await Do(t, "clock", """{"action":"edit","title":"涨潮","hidden":false}""");
            Assert.Equal(2, GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1")).Clocks.Single().Clock.Filled);
        }
    });

    [Fact]
    public Task SafetyStopsAtOnceAndNeverSaysWho() => Pump.Run(async () =>
    {
        var calls = 0;
        var mock = new MockLlm((_, _) => ++calls == 1 ? new(string.Concat(Enumerable.Repeat("长长的叙述。", 400)), DelayMs: 20) : new("画面一转，天亮了。"));
        var (_, t) = Open(mock, Control.Ai, Second(Control.Remote));
        using (t)
        {
            t.OpenRoom(0);
            using var g = await Join(t, "小李", "p2");
            using var spec = await Join(t, "路人", null);
            var errors = new List<string>();
            spec.Failed += errors.Add;
            var turn = t.Advance();
            await Pump.Until(() => t.Draft is not null, "开始输出");
            spec.Act(new SafetyMsg(SafetyKind.Skip));
            await Assert.ThrowsAnyAsync<LlmException>(() => turn);
            await Pump.Until(() => !t.Busy && calls == 2, "换个方向接着讲");
            var said = mock.Requests[^1].Body;
            Assert.Contains("有人按了“跳过”", said);
            // 写到一半的内容正是不想看的，一并清掉
            Assert.Equal(["画面一转，天亮了。"], t.Session.Log.OfType<MessageEvent>().Select(m => m.Text));
            Assert.DoesNotContain("长长的叙述", said);
            // 记录、发出的数据和导出里都没有是谁
            var e = t.Session.Log.OfType<SafetyEvent>().Single();
            Assert.Equal((Desk.Anyone, SafetyKind.Skip), (e.By, e.Kind));
            Assert.True(e.Vis.IsPublic);
            Assert.Contains("安全牌：跳过", Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log));

            // 暂停后谁也不能推进，在座的人可以继续，旁观者不行
            g.Act(new SafetyMsg(SafetyKind.Pause));
            await Pump.Until(() => spec.Log.OfType<SafetyEvent>().Count() == 2, "旁观者也看到暂停");
            Assert.Contains("暂停", (await Assert.ThrowsAsync<CocException>(t.Advance)).Message);
            spec.Act(new SafetyMsg(SafetyKind.Resume));
            await Pump.Until(() => errors.Count == 1, "旁观者不能继续");
            Assert.True(t.Session.State.Paused);
            Assert.All(t.Session.Log.OfType<SafetyEvent>(), x => Assert.Equal(Desk.Anyone, x.By));
            g.Act(new SafetyMsg(SafetyKind.Resume));
            await Pump.Until(() => !t.Session.State.Paused, "继续");
            Assert.Equal(2, calls);
        }
    });

    [Fact]
    public Task WallKeepsPrivateCluesPrivateAndSurvivesRetract() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("重写。")), Control.Ai, Second(Control.Local));
        using (t)
        {
            await Do(t, "give_clue", """{"title":"CLUE_A","text":"TEXT_A","to":["林默"]}""");
            await Do(t, "give_clue", """{"title":"CLUE_B","text":"TEXT_B","to":["周岚"]}""");
            await t.Session.Narrate("一段叙述");
            var clues = t.Session.State.Clues;
            Task Pin(string seat, PinKind kind, string? id = null, string? title = null, string? text = null) => t.Wall(seat, new("pin") { Kind = kind, Ref = id, Title = title, Text = text, X = 10, Y = 20 });
            await Pin("p1", PinKind.Clue, clues[0].ClueId);
            await Pin("p2", PinKind.Clue, clues[1].ClueId);
            await Pin("p1", PinKind.Note, text: "管家在说谎");
            await Assert.ThrowsAsync<CocException>(() => Pin("p1", PinKind.Clue, clues[1].ClueId));
            string Id(string title) => t.Session.State.Pins.Single(p => p.Pin!.Title == title).Pin!.Id;
            // KP 看得到两张，但不能替大家连起来
            Assert.Contains("泄露", (await Assert.ThrowsAsync<CocException>(() => t.Wall(Seat.KpId, new("link") { From = Id("CLUE_A"), To = Id("CLUE_B") }))).Message);
            Assert.Contains("不在墙上", (await Assert.ThrowsAsync<CocException>(() => t.Wall("p1", new("move") { Id = Id("CLUE_B"), X = 1, Y = 1 }))).Message);
            await t.Wall("p1", new("link") { From = Id("CLUE_A"), To = Id(""), Text = "LINK_A" });
            var other = Json.Write(GameLog.ForDevice(t.Session.Log, "p2"));
            Assert.DoesNotMatch("CLUE_A|TEXT_A|LINK_A", other);
            Assert.Contains("管家在说谎", other);
            // 提示词里有推理，记录和导出里没有零碎的移动
            Assert.Contains("CLUE_A — ：LINK_A", Desk.Notes(t.Session.State));
            Assert.DoesNotContain("管家在说谎", Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log, true));

            // 贴了便签仍能换个说法，墙上的内容还在，发起者不变
            Assert.True(t.CanRewrite);
            await t.Rewrite();
            Assert.Equal(["重写。"], t.Session.State.Events.OfType<MessageEvent>().Select(e => e.Text));
            Assert.Equal(3, t.Session.State.Pins.Count);
            Assert.Single(t.Session.State.Links);
            Assert.Contains(t.Session.State.Pins, p => p.By == "p2");
            Assert.Equal(["管家在说谎"], GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p2")).Pins.Where(p => p.Pin!.Kind == PinKind.Note).Select(p => p.Pin!.Text));
            // 线索后来公开了：别人再钉时沿用同一张
            await Do(t, "give_clue", """{"title":"CLUE_A","text":"TEXT_A"}""");
            await Pin("p2", PinKind.Clue, clues[0].ClueId);
            Assert.Equal(3, t.Session.State.Pins.Count);
            Assert.True(t.Session.State.Pins.Single(p => p.Pin!.Title == "CLUE_A").Vis.IsPublic);
            await t.Wall("p1", new("remove") { Id = Id("CLUE_A") });
            Assert.Empty(t.Session.State.Links);
        }
    });

    [Fact]
    public Task VotesStaySecretUntilCounted() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("好。")), Control.Ai, Second(Control.Remote));
        using (t)
        {
            t.OpenRoom(0);
            using var g = await Join(t, "小李", "p2");
            var timers = new List<(string, int)>();
            g.Timer += (title, s) => timers.Add((title, s));
            await Assert.ThrowsAsync<CocException>(() => t.StartVote("往哪走", ["左", "左"]));
            await t.StartVote("往哪走", ["左", "右"]);
            var id = t.Session.State.Vote!.VoteId;
            await Pump.Until(() => g.Ballots is { Count: 0, Total: 2 }, "开始投票");
            await t.Cast("p1", id, 0);
            await t.Cast("p1", id, 1);
            await Pump.Until(() => g.Ballots is { Count: 1 }, "只看到人数");
            Assert.DoesNotContain("counts", Json.Write(t.Session.Log));
            await Assert.ThrowsAsync<CocException>(() => t.Cast("p9", id, 0));
            g.Act(new BallotMsg(id, 1));
            await Pump.Until(() => g.Log.OfType<VoteEvent>().Any(e => e.Counts is [0, 2]), "到齐后公布");
            Assert.Null(t.Session.State.Vote);
            Assert.Contains("右 2 票", Prompts.EventText(t.Session.Log.OfType<VoteEvent>().Last(), []));

            // 倒计时发的是剩余秒数，后来的人也能收到
            t.StartTimer("沙漏", 90);
            await Pump.Until(() => timers.Count == 1, "倒计时");
            Assert.Equal(("沙漏", 90), timers[0]);
            using var late = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, "路人"), Fast);
            var got = 0;
            late.Timer += (_, s) => got = s;
            await Pump.Until(() => t.Joins.Count > 0, "加入请求");
            t.Joins[0].Reply(true);
            await Pump.Until(() => late.Status == GuestStatus.Lobby, "大厅");
            late.Spectate();
            await Pump.Until(() => got is > 80 and <= 90, "补发剩余时间");
            t.StopTimer();
            await Pump.Until(() => timers.Count == 2 && timers[1].Item2 == 0, "停止");
        }
    });

    [Fact]
    public Task TablesTravelWithBackups() => Pump.Run(async () =>
    {
        var (s, t) = Open(new((_, _) => new("好。")));
        using (t)
        {
            var file = Backup.Export(s.Store, "g");
            using var other = new Store(":memory:");
            other.Save(RandomTable.Parse("晴\n雨", false, "sample-night", "别的表"));
            Backup.Import(other, file);
            Assert.Equal(3, other.Tables().Count);
            var g = other.Game("g")!;
            Assert.Equal("雨夜的小插曲（导入）", other.Table(g.TableIds![1])!.Title);
            Assert.Equal(("虐待动物", "血腥"), (g.Lines, g.Veils));
            Assert.Equal(0, Backup.Import(other, Backup.Export(other)).Copied);
        }
        await Task.CompletedTask;
    });
}
