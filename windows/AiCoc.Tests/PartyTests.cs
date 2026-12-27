using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.16：递纸条、分头行动、转述和公共桌面。重点是谁都不能看到不该看的。</summary>
public class PartyTests
{
    private const string Split = """{"action":"split","groups":[{"title":"诊所组","members":["林默","周岚"]},{"title":"后门组","members":["顾长风"]}]}""";
    private static Seat At(string id, string name, Control c = Control.Local) => new() { Id = id, Name = id, Control = c, Character = c == Control.Remote ? null : Character.Create(name) };

    private static (Services S, HostTable T) Open(MockLlm mock, Control kp, params Seat[] seats)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Game { Id = "g", Title = "雨夜诊所", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = kp }, .. seats] });
        return (s, new(s, "g"));
    }

    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);
    private static string Wire(HostTable t, string viewer) => Json.Write(GameLog.ForDevice(t.Session.Log, viewer));
    private static string Body(ChatRequest r) => string.Join('\n', r.Messages.Select(m => m is UserMessage u ? u.Content : m is AssistantMessage a ? a.Content : ""));
    private static bool IsMate(Seen r) => r.Json["messages"]![0]!["content"]!.ToString().Contains("跑团里扮演");
    private static string Last(Seen r) => r.Json["messages"]!.AsArray()[^1]!["content"]!.ToString();

    private static async Task<RoomGuest> Join(HostTable t, string? seat, string name = "")
    {
        if (t.Room is null) t.OpenRoom(0);
        var g = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, seat ?? "路人"), TimeSpan.FromMilliseconds(20));
        await Pump.Until(() => t.Joins.Count > 0, "加入请求");
        t.Joins[0].Reply(true);
        await Pump.Until(() => g.Status == GuestStatus.Lobby, "大厅");
        if (seat is null) g.Spectate();
        else g.Sit(seat, Character.Create(name));
        await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
        return g;
    }

    [Fact]
    public Task NotesReachOnlyTheirReaders() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, _) => new(IsMate(r) ? "REPLY_ZHOU" : "好。"));
        var (_, t) = Open(mock, Control.Ai, At("p1", "林默"), At("p2", "周岚", Control.Ai), At("p3", "顾长风", Control.Ai));
        using (t)
        {
            await t.Say("p1", Channel.Say, "NOTE_LIN", false, ["p2"]);
            // 只有收到纸条的 AI 队友私下回答，主持人不推进
            var asked = Assert.Single(mock.Requests);
            Assert.True(IsMate(asked));
            Assert.Contains("林默私下对周岚说了话", Last(asked));
            foreach (var viewer in new[] { "p3", Seat.SpectatorId }) Assert.DoesNotMatch("NOTE_LIN|REPLY_ZHOU", Wire(t, viewer));
            Assert.Matches("NOTE_LIN(.|\n)*REPLY_ZHOU", Wire(t, "p1"));
            await Assert.ThrowsAsync<CocException>(() => t.Say("p1", Channel.Say, "x", false, ["p9"]));
            // 导出、公共桌面和别的队友的提示词里都没有
            Assert.DoesNotContain("NOTE_LIN", Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log));
            Assert.DoesNotContain("NOTE_LIN", Json.Write(t.PublicView().Log));
            Assert.DoesNotContain("NOTE_LIN", Body(Prompts.Player(t.Game.Seats, t.Session.Log, "p3", new(32000, 1000))));
            Assert.Contains("NOTE_LIN", Body(Prompts.Kp(t.Session.State, t.Library, "", new(32000, 1000))));
        }
    });

    [Fact]
    public Task SplitGroupsNeverSeeEachOther() => Pump.Run(async () =>
    {
        var n = 0;
        var mock = new MockLlm((_, _) => ++n switch
        {
            1 => new("你们分头走。", [("split_party", Split), ("set_scene", """{"title":"SECRET_PHARMACY"}""")]),
            2 => new("SECRET_LEDGER 就在柜子里。", [("apply_damage", """{"investigator":"林默","damage":"2"}"""), ("split_party", """{"action":"focus","to":"顾长风"}""")]),
            3 => new("SECRET_ALLEY 里有人抽烟。"),
            _ => new("好。"),
        });
        var (_, t) = Open(mock, Control.Ai, At("p1", "林默"), At("p2", "空位", Control.Remote), At("p3", "空位", Control.Remote));
        using (t)
        {
            using var zhou = await Join(t, "p2", "周岚");
            using var gu = await Join(t, "p3", "顾长风");
            using var spec = await Join(t, null);
            var drafts = new List<string>();
            gu.Changed += () => { if (gu.Draft is { } d) drafts.Add(d.Text); };
            await t.Advance();
            await Pump.Until(() => gu.Log.Count > 0 && gu.Log[^1] is MessageEvent { Text: "SECRET_ALLEY 里有人抽烟。" }, "镜头切到后门组");
            string Seen(RoomGuest g) => Json.Write(g.Log);
            Assert.DoesNotMatch("SECRET_PHARMACY|SECRET_LEDGER", Seen(gu));
            Assert.DoesNotContain(drafts, d => d.Contains("LEDGER"));
            Assert.Contains("SECRET_LEDGER", Seen(zhou));
            Assert.DoesNotContain("SECRET_ALLEY", Seen(zhou));
            Assert.DoesNotContain("SECRET", Seen(spec));
            Assert.DoesNotContain("SECRET_ALLEY", Json.Write(t.View.Log));
            Assert.DoesNotContain("SECRET", Json.Write(t.PublicView().Log));
            // 受伤也不会让另一组知道
            Assert.Contains(t.Session.Log.OfType<StatusEvent>(), e => e.SeatId == "p1");
            Assert.DoesNotContain(gu.Log, e => e is StatusEvent { SeatId: "p1" });

            // 只等镜头所在那组；只有一个人时，说完就推进
            Assert.Equal(["p3"], t.ReadyTargets);
            await t.Say("p1", Channel.Action, "SECRET_LIN_WAITS", false);
            Assert.Equal(3, n);
            gu.Act(new SayMsg(Channel.Action, "我躲到垃圾桶后面"));
            await Pump.Until(() => n == 4 && !t.Busy, "后门组推进");
            Assert.Contains("镜头在“后门组”", Last(mock.Requests[^1]));

            // 共用地图不能动，也不能隔着两处转交东西
            Assert.Contains("分头行动", (await Assert.ThrowsAsync<CocException>(() => Do(t, "draw_map", """{"title":"x","width":5,"height":5}"""))).Message);
            await Do(t, "update_status", """{"investigator":"林默","add_items":["账本"]}""");
            Assert.Contains("不在这里", (await Assert.ThrowsAsync<CocException>(() => Do(t, "move_item", """{"investigator":"林默","action":"give","item":"账本","to":"顾长风"}"""))).Message);

            Assert.Contains("公共物品", (await Assert.ThrowsAsync<CocException>(() => Do(t, "move_item", """{"investigator":"林默","action":"stash","item":"账本"}"""))).Message);

            // 断线重连后仍然只有该看的
            using var again = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, "p3", gu.Token), TimeSpan.FromMilliseconds(20));
            await Pump.Until(() => again.Status == GuestStatus.Playing, "重连");
            Assert.DoesNotMatch("SECRET_PHARMACY|SECRET_LEDGER|SECRET_LIN|账本", Seen(again));

            // 会合：伤势补上，经历不补
            await Do(t, "split_party", """{"action":"join"}""");
            await Pump.Until(() => GameLog.Replay(again.Seats, again.Log.ToArray()).Split is null && again.Log.OfType<StatusEvent>().Any(e => e.SeatId == "p1"), "会合");
            Assert.Equal(t.Session.State.Status["p1"].Hp, GameLog.Replay(again.Seats, again.Log.ToArray()).Status["p1"].Hp);
            Assert.DoesNotMatch("SECRET_PHARMACY|SECRET_LEDGER|SECRET_LIN|账本", Seen(again));

            // 由玩家决定告诉大家什么
            var ledger = t.Session.State.Events.OfType<MessageEvent>().Single(e => e.Text.StartsWith("SECRET_LEDGER"));
            again.Act(new ShareMsg(ledger.Id));
            var before = t.Session.Log.Count;
            await Task.Delay(100);
            Assert.Equal(before, t.Session.Log.Count);
            zhou.Act(new ShareMsg(ledger.Id));
            await Pump.Until(() => Seen(again).Contains("SECRET_LEDGER"), "周岚转述");
            Assert.Contains(again.Log.OfType<MessageEvent>(), e => e.By == "p2" && e.Text.Contains("告诉了大家"));
        }
    });

    [Fact]
    public Task SharedCluesKeepTheirCard() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("好。")), Control.Local, At("p1", "林默"), At("p2", "周岚"), At("p3", "顾长风"));
        using (t)
        {
            await Do(t, "give_clue", """{"title":"药瓶","text":"标签被撕掉了","to":["林默"]}""");
            await Do(t, "split_party", Split);
            var clue = t.Session.State.Clues.Single();
            await t.Share("p1", clue.Id);
            // 分头时只告诉身边的人
            var now = t.Session.State.Clues.Single();
            Assert.Equal((clue.ClueId, "p1,p2"), (now.ClueId, string.Join(',', now.Vis.Seats)));
            await Assert.ThrowsAsync<CocException>(() => t.Share("p3", now.Id));
            await Do(t, "split_party", """{"action":"join"}""");
            await t.Share("p2", now.Id);
            Assert.True(t.Session.State.Clues.Single().Vis.IsPublic);
        }
    });

    /// <summary>新增事件类型时必须决定它在分头行动时算在谁那里，漏掉就会让另一组看到。</summary>
    [Fact]
    public void EveryEventTypeDecidesWhoSeesItWhileSplit()
    {
        // 收窄到发生地那一组
        HashSet<string> scoped = ["message", "roll", "check", "test", "san", "status", "clue", "handout", "scene", "combat", "draw", "ruling", "rulingAnswer", "standing", "prop", "boost", "downtime"];
        // 有意保持公开，或另有办法处理：地图、公共物品、据点和赶路在分头时锁住；回忆自带在场者；其余不属于剧情或只给 KP
        HashSet<string> open = ["stash", "map", "clock", "wall", "safety", "vote", "summary", "assistant", "seat", "retract", "rulingNote", "houseRule", "split", "memory", "consequence", "time", "travel", "place", "route", "base"];
        var all = typeof(GameEvent).GetCustomAttributes(typeof(System.Text.Json.Serialization.JsonDerivedTypeAttribute), false).Cast<System.Text.Json.Serialization.JsonDerivedTypeAttribute>().ToList();
        Assert.Equal(all.Select(x => (string)x.TypeDiscriminator!).Order(), scoped.Concat(open).Order());
        var s = new GameState { Events = [], Seats = [At("p1", "林默"), At("p3", "顾长风")], Split = new([new("g1", "诊所组", ["p1"]), new("g2", "后门组", ["p3"])], "g1") };
        foreach (var x in all)
        {
            var e = (GameEvent)System.Runtime.CompilerServices.RuntimeHelpers.GetUninitializedObject(x.DerivedType) with { Vis = Visibility.Public, By = Seat.KpId };
            if (x.DerivedType.GetProperty("SeatId") is { CanWrite: true } seat && x.DerivedType != typeof(RulingEvent)) seat.SetValue(e, "p1");
            else if (e is RulingEvent r) e = r with { SeatId = "p1" };
            var vis = Party.Scoped(s, e, Seat.KpId).Vis;
            Assert.True(scoped.Contains((string)x.TypeDiscriminator!) ? !vis.CanSee("p3") && vis.CanSee("p1") : vis.IsPublic, $"{x.TypeDiscriminator} 的可见范围不对");
        }
    }

    [Fact]
    public Task SplitRulesAreChecked() => Pump.Run(async () =>
    {
        var (_, t) = Open(new((_, _) => new("好。")), Control.Local, At("p1", "林默"), At("p2", "周岚"), At("p3", "顾长风", Control.Ai));
        using (t)
        {
            async Task Fails(string args, string why) => Assert.Contains(why, (await Assert.ThrowsAsync<CocException>(() => Do(t, "split_party", args))).Message);
            await Fails("""{"action":"join"}""", "没有分头行动");
            await Fails("""{"action":"split","groups":[{"title":"甲","members":["林默"]},{"title":"乙","members":["周岚"]}]}""", "顾长风");
            await Fails("""{"action":"split","groups":[{"title":"甲","members":["林默","周岚"]},{"title":"乙","members":["林默","顾长风"]}]}""", "同时在两组");
            await Do(t, "split_party", Split);
            // 战斗只有在场的人参加，打完才能会合或切换
            await Do(t, "combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""");
            Assert.Equal(["p1", "p2"], t.Session.State.Combat!.Order.Select(x => x.SeatId).OfType<string>().Order());
            await Fails("""{"action":"join"}""", "结束");
            await Fails("""{"action":"focus","to":"后门组"}""", "结束");
            Assert.DoesNotContain("护工", Wire(t, "p3"));
            await Do(t, "combat", """{"action":"end"}""");
            await Do(t, "split_party", """{"action":"focus","to":"后门组"}""");
            Assert.Equal("后门组", t.Session.State.FocusGroup!.Title);
        }
    });
}
