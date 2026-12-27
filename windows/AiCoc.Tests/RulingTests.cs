using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.15：先问清再掷骰、桌规、加入者的行动灵感。</summary>
public class RulingTests
{
    private const string Offer = """{"investigator":"林默","skill":"潜行","difficulty":"hard","goal":"躲进送药推车混进去","risk":"被护工撞见会挨盘问","fail":"SECRET_BOILER"}""";
    private static Seat At(string id, string name, Control c = Control.Local) => new() { Id = id, Name = id, Control = c, Character = Character.Create(name) };

    private static (Services S, HostTable T) Open(MockLlm mock, Control kp = Control.Ai, int? ideas = null, params Seat[] more)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Game { Id = "g", Title = "雨夜诊所", GuestIdeas = ideas, Seats = [new() { Id = Seat.KpId, Name = "KP", Control = kp }, At("p1", "林默"), .. more] });
        return (s, new(s, "g"));
    }

    private static string Last(Seen r) => r.Json["messages"]!.AsArray()[^1]!["content"]!.ToString();
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);

    private static async Task<RoomGuest> Join(HostTable t)
    {
        t.OpenRoom(0);
        var g = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, "小李"), TimeSpan.FromMilliseconds(20));
        await Pump.Until(() => t.Joins.Count > 0, "加入请求");
        t.Joins[0].Reply(true);
        await Pump.Until(() => g.Status == GuestStatus.Lobby, "大厅");
        g.Sit("p2", Character.Create("周岚"));
        await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
        return g;
    }

    [Fact]
    public Task OfferStopsTheTurnThenRollsOnlyWhenAccepted() => Pump.Run(async () =>
    {
        var n = 0;
        var mock = new MockLlm((_, _) => ++n == 1 ? new("推车就停在后门。", [("offer_ruling", Offer), ("set_scene", """{"title":"诊所内"}""")]) : new("雨声盖住了轮子的响动。"));
        var (_, t) = Open(mock);
        using (t)
        {
            await t.Say("p1", Channel.Action, "我躲进送药推车混进去", false);
            // 问完就停：没有掷骰，也没有先把人写进诊所
            Assert.Equal(1, n);
            Assert.False(t.Busy);
            var r = Assert.Single(t.View.State.Rulings);
            Assert.Equal(("躲进送药推车混进去", "潜行（困难）", "被护工撞见会挨盘问"), (r.Goal, r.Check, r.Risk));
            Assert.Null(t.Session.State.Scene);
            Assert.Empty(t.Session.State.Events.OfType<CheckEvent>());
            // 失败的后果只有 KP 知道
            Assert.DoesNotContain("SECRET_BOILER", Json.Write(t.View.Log));
            Assert.DoesNotContain("SECRET_BOILER", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            Assert.DoesNotContain("SECRET_BOILER", Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log));

            await Assert.ThrowsAsync<CocException>(() => t.AnswerRuling("p9", r.RulingId, RulingChoice.Do));
            await t.AnswerRuling("p1", r.RulingId, RulingChoice.Do);
            var check = Assert.Single(t.Session.State.Events.OfType<CheckEvent>().Select(e => (e.SkillName, e.Result.Difficulty, e.Reason)).Distinct());
            Assert.Equal(("潜行", Difficulty.Hard, "躲进送药推车混进去"), check);
            Assert.Contains("林默决定照做", Last(mock.Requests[^1]));
            Assert.Contains("SECRET_BOILER", Last(mock.Requests[^1]));
            Assert.Empty(t.View.State.Rulings);
            await Assert.ThrowsAsync<CocException>(() => t.AnswerRuling("p1", r.RulingId, RulingChoice.Do));
        }
    });

    [Fact]
    public Task SafetyStopsEvenWhileWaitingForTheRoll() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("天亮了。"));
        var (s, t) = Open(mock);
        s.SetPrefs(new() { ManualRoll = true });
        using (t)
        {
            await Do(t, "offer_ruling", Offer);
            var turn = t.AnswerRuling("p1", t.View.State.Rulings[0].RulingId, RulingChoice.Do);
            await Pump.Until(() => t.Gates.Count > 0, "等待掷骰");
            await t.Safety(SafetyKind.Pause);
            await Assert.ThrowsAnyAsync<LlmException>(() => turn);
            Assert.True(t.Session.State.Paused);
            Assert.False(t.Busy);
            Assert.Empty(t.Session.Log.OfType<CheckEvent>());
            Assert.Empty(mock.Requests);
        }
    });

    [Fact]
    public Task HostCannotDecideForAPlayerOrSilentlyAddHouseRules() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, n) => n == 1 ? new(Calls: [("house_rule", """{"text":"玩家必须答应"}"""),
            ("answer_ruling", """{"ruling":"known","seat":"kp","choice":"do"}""")]) : new("你可以再想想。"));
        var (s, t) = Open(mock);
        using (t)
        {
            s.Store.Append("g", [new RulingEvent("known", "p1", "进药房") { Risk = "会被看见" }], Seat.KpId);
            using var reopened = new HostTable(s, "g");
            await reopened.Advance();
            Assert.Single(reopened.Session.State.Rulings);
            Assert.Empty(reopened.Session.State.HouseRules);
            Assert.Empty(reopened.Session.Log.OfType<RulingAnswerEvent>());
        }
    });

    [Fact]
    public Task RetryAfterAnErrorDoesNotRollAgain() => Pump.Run(async () =>
    {
        var n = 0;
        var mock = new MockLlm((_, _) => ++n == 1 ? new(Status: 400) : new("好。"));
        var (_, t) = Open(mock);
        using (t)
        {
            await Do(t, "offer_ruling", Offer);
            await Assert.ThrowsAnyAsync<LlmException>(() => t.AnswerRuling("p1", t.View.State.Rulings[0].RulingId, RulingChoice.Do));
            var rolled = t.Session.Log.OfType<CheckEvent>().Count();
            await t.Retry();
            Assert.Equal(rolled, t.Session.Log.OfType<CheckEvent>().Count());
            Assert.Contains("林默决定照做", Last(mock.Requests[^1]));
        }
    });

    [Fact]
    public Task ChangingMindHelpAndDrop() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("好。"));
        var (_, t) = Open(mock, more: At("p2", "周岚", Control.Ai));
        using (t)
        {
            // AI 队友不用征求同意；写错技能时马上报错，不会等到答应之后
            await Assert.ThrowsAsync<CocException>(() => Do(t, "offer_ruling", Offer.Replace("林默", "周岚")));
            await Assert.ThrowsAsync<CocException>(() => Do(t, "offer_ruling", """{"investigator":"林默","goal":"敲门","fail":""}"""));
            await Do(t, "offer_ruling", Offer);
            await t.AnswerRuling("p1", t.View.State.Rulings[0].RulingId, RulingChoice.Drop);
            Assert.Empty(mock.Requests);
            await Do(t, "offer_ruling", Offer);
            await t.AnswerRuling("p1", t.View.State.Rulings[0].RulingId, RulingChoice.Help, "p2");
            Assert.Contains("林默想请周岚帮忙", Last(mock.Requests[^1]));
            Assert.Empty(t.Session.Log.OfType<CheckEvent>());
            // 直接改口：重新写行动就算
            await Do(t, "offer_ruling", Offer);
            await t.Say("p1", Channel.Action, "算了，我去敲门", false);
            Assert.Empty(t.View.State.Rulings);
            // 只有代价、不用掷骰
            await Do(t, "offer_ruling", """{"investigator":"林默","goal":"翻过后墙","risk":"衣服会湿透","fail":""}""");
            await t.AnswerRuling("p1", t.View.State.Rulings[0].RulingId, RulingChoice.Do);
            Assert.Contains("不用掷骰，直接叙述结果", Last(mock.Requests[^1]));
        }
    });

    [Fact]
    public Task HumanKpRulesOnceAndKeepsTheHouseRule() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("好。"));
        var (_, t) = Open(mock, Control.Local, more: new Seat { Id = "p2", Name = "空位", Control = Control.Remote });
        using (t)
        {
            using var g = await Join(t);
            await Do(t, "offer_ruling", Offer.Replace("林默", "周岚"));
            await Pump.Until(() => g.Log.OfType<RulingEvent>().Any(), "加入者看到裁定");
            Assert.DoesNotContain(g.Log, e => e is RulingNoteEvent);
            g.Act(new RulingMsg(g.Log.OfType<RulingEvent>().Single().RulingId, RulingChoice.Do));
            await Pump.Until(() => t.Session.State.Events.OfType<CheckEvent>().Any() || g.Gates.Count > 0, "由加入者掷骰");
            if (g.Gates.Count > 0) g.Answer(g.Gates[0].Id, true);
            await Pump.Until(() => t.Session.State.Events.OfType<CheckEvent>().Any(), "照做后掷骰");
            await Pump.Until(() => !t.Busy || g.Gates.Any(x => x.Kind == GateKind.Luck), "等候幸运或结算完毕");
            if (g.Gates.FirstOrDefault(x => x.Kind == GateKind.Luck) is { } luck) g.Answer(luck.Id, false);
            await Pump.Until(() => !t.Busy, "裁定已完成");
            Assert.Empty(mock.Requests);

            await Do(t, "house_rule", """{"text":"推车里只能藏一个人"}""");
            await Assert.ThrowsAsync<CocException>(() => Do(t, "house_rule", """{"text":"推车里只能藏一个人"}"""));
            // 撤回剧情不会丢掉桌规，之后换 AI 主持也照此处理
            await t.Session.RetractFrom(1);
            var rule = Assert.Single(t.Session.State.HouseRules);
            await Pump.Until(() => GameLog.Replay([], g.Log.ToArray()).HouseRules.Count == 1, "加入者看到桌规");
            await t.SetKpControl(Control.Ai);
            await t.Advance();
            Assert.Contains("推车里只能藏一个人", mock.Requests[^1].Body);
            await t.Session.Act("house_rule", new() { ["id"] = rule.RuleId, ["remove"] = true });
            Assert.Empty(t.Session.State.HouseRules);
        }
    });

    [Fact]
    public Task GuestsGetTheirOwnIdeasWithinTheHostsLimit() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("- 翻看登记簿\n- 向沈医生搭话", DelayMs: 5));
        var (_, t) = Open(mock, ideas: 1, more: new Seat { Id = "p2", Name = "空位", Control = Control.Remote });
        using (t)
        {
            await Do(t, "whisper", """{"to":["林默"],"text":"WHISPER_LIN"}""");
            using var g = await Join(t);
            var errors = new List<string>();
            g.Failed += errors.Add;
            await Pump.Until(() => g.Ideas.Left == 1, "还能用一次");
            g.Act(new PonderMsg());
            await Pump.Until(() => g.Ideas is { Pondering: false, Items.Count: 2 }, "收到灵感");
            Assert.Equal(["翻看登记簿", "向沈医生搭话"], g.Ideas.Items);
            Assert.Equal(0, g.Ideas.Left);
            // 只用本人看得到的内容；房主自己的灵感互不影响
            Assert.DoesNotContain("WHISPER_LIN", mock.Requests.Single().Body);
            Assert.Empty(t.IdeasFor("p1"));
            g.Act(new PonderMsg());
            await Pump.Until(() => errors.Count == 1, "次数用完");
            Assert.Contains("次数用完", errors[0]);
            Assert.Single(mock.Requests);
            t.UpdateGame(t.Game with { GuestIdeas = 0 });
            await Pump.Until(() => g.Ideas.Left == 0, "关闭");
            t.UpdateGame(t.Game with { GuestIdeas = 5 });
            await Pump.Until(() => g.Ideas.Left == 4, "放宽后可以再用");
        }
    });

    [Fact]
    public void EveryRuleSystemHasItsOwnRulingTool()
    {
        foreach (var s in Enum.GetValues<RuleSystem>())
        {
            var tool = Assert.Single(Actions.ToolsFor(s), t => t.Name == "offer_ruling");
            Assert.Contains(s switch { RuleSystem.Coc7 => "difficulty", RuleSystem.Dnd5e => "dc", RuleSystem.Cpred => "dv", _ => "dice" }, Json.Write(tool));
        }
    }
}
