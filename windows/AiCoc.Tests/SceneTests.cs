using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.19：物件、光与声、配合，以及不打也能过。</summary>
public class SceneTests
{
    private static (Services S, HostTable T) Open(RuleSystem system = default, Character? a = null, Character? b = null)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Game { Id = "g", Title = "雨夜诊所", System = system, Seats = [new() { Id = Seat.KpId, Name = "KP" }, new() { Id = "p1", Name = "甲", Character = a ?? Character.Create("林默") }, new() { Id = "p2", Name = "乙", Character = b ?? Character.Create("周岚") }] });
        return (s, new(s, "g"));
    }
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);
    private static MapState Player(HostTable t) => GameLog.Replay(t.Game.Seats, GameLog.ForDevice(t.Session.Log, "p1")).Board!;
    private const string Clinic = """{"title":"诊所","width":9,"height":3,"tokens":[{"name":"林默","at":"A2"},{"name":"周岚","at":"A1"},{"name":"护工","at":"H2"},{"name":"SECRET_GUARD","at":"I3","hidden":true}]}""";

    [Fact]
    public Task CartBlocksTheDoorAndDarknessHidesTheEscape() => Pump.Run(async () =>
    {
        var (_, t) = Open();
        using (t)
        {
            await Do(t, "draw_map", Clinic);
            Assert.Contains(Player(t).Tokens, x => x.Name == "护工");
            // 拉闸：远处看不清了
            await Do(t, "prop", """{"name":"配电箱","at":"B1","state":"拉下"}""");
            await Do(t, "set_light", """{"dark":true}""");
            Assert.DoesNotContain(Player(t).Tokens, x => x.Name == "护工");
            Assert.True(Player(t).Map.Dark);
            // 点起提灯又看得见；放下就看不见
            await Do(t, "prop", """{"name":"林默","light":9}""");
            Assert.Contains(Player(t).Tokens, x => x.Name == "护工");
            await Do(t, "prop", """{"name":"林默","light":0}""");
            // 三辆推车把走廊堵死：挡路，也挡视线
            foreach (var at in new[] { "E1", "E2", "E3" }) await Do(t, "prop", $$"""{"name":"推车{{at}}","at":"{{at}}","blocks":"sight","state":"横过来"}""");
            Assert.Contains("视线被挡", MapRules.Describe(t.Session.State.Board!, true));
            Assert.DoesNotContain("SECRET_GUARD", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            Assert.Matches("走不到|有东西挡着|还没有探索", (await Assert.ThrowsAsync<CocException>(() => t.StepToken("p1", "G2"))).Message);
            await Do(t, "combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""");
            Assert.Contains("走不到", (await Assert.ThrowsAsync<CocException>(() => Do(t, "move_token", """{"token":"护工","to":"B2"}"""))).Message);
            // 挪开一辆就能过；不挡路的东西可以直接走过去
            await Do(t, "prop", """{"name":"推车E2","at":"E2","blocks":"none","state":"翻倒"}""");
            await Do(t, "move_token", """{"token":"护工","to":"D2","force":false,"speed":99}""");
            await Do(t, "prop", """{"name":"推车E1","remove":true}""");
            Assert.DoesNotContain(t.Session.State.Board!.Tokens, x => x.Name == "推车E1");
            Assert.Equal("战斗结束：成功撤离", await Do(t, "combat", """{"action":"end","outcome":"fled"}"""));
        }
    });

    [Fact]
    public Task NoiseReachesOnlyThoseNearbyAndRaisesTheAlarm() => Pump.Run(async () =>
    {
        var (_, t) = Open();
        using (t)
        {
            await Do(t, "draw_map", Clinic);
            await Do(t, "clock", """{"action":"start","title":"警戒","size":4,"hidden":true}""");
            Assert.Contains("附近没有人", await Do(t, "noise", """{"what":"低语","at":"A2","loud":"quiet"}"""));
            await Assert.ThrowsAsync<CocException>(() => Do(t, "noise", """{"what":"撞门","at":"Z9","alarm":"警戒"}"""));
            Assert.Equal(0, t.Session.State.Clocks.Single().Clock.Filled);
            var heard = await Do(t, "noise", """{"what":"推车撞上铁门","at":"C2","alarm":"警戒","by":2}""");
            Assert.Contains("护工", heard);
            Assert.Contains("SECRET_GUARD（隐藏）", heard);
            Assert.Equal(2, t.Session.State.Clocks[0].Clock.Filled);
            Assert.DoesNotContain("SECRET_GUARD", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            // 没有地图也能用
            await Do(t, "switch_map", "{}");
            Assert.Contains("请按距离和遮挡判断", await Do(t, "noise", """{"what":"枪声","loud":"loud"}"""));
            await Do(t, "set_scene", """{"title":"药房"}""");
            await Do(t, "prop", """{"name":"药柜","state":"锁被撬开"}""");
            await Do(t, "prop", """{"name":"夹层","state":"SECRET_账本在里面","hidden":true}""");
            var kp = Prompts.Kp(t.Session.State, t.Library, "", new(32000, 1000));
            Assert.Contains("药柜（锁被撬开）", ((UserMessage)kp.Messages[^1]).Content);
            Assert.DoesNotContain("SECRET_账本", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            // 只改可见范围也要生效；重新藏起来时，玩家那边随之消失，新样子不说出去
            List<string> Known() => [.. GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1")).Props.Select(p => p.Prop.Name)];
            await Do(t, "prop", """{"name":"夹层","hidden":false}""");
            Assert.Contains("夹层", Known());
            await Do(t, "prop", """{"name":"夹层","state":"SECRET_换了锁","hidden":true}""");
            Assert.DoesNotContain("夹层", Known());
            Assert.DoesNotContain("SECRET_换了锁", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            await Do(t, "switch_map", """{"title":"诊所"}""");
            await Do(t, "prop", """{"name":"药瓶","at":"B2","state":"满的"}""");
            await Do(t, "prop", """{"name":"药瓶","state":"SECRET_被掉包","hidden":true}""");
            Assert.DoesNotContain("SECRET_被掉包", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
            await Assert.ThrowsAsync<CocException>(() => Do(t, "prop", """{"name":"不存在","at":"B2","remove":true}"""));
        }
    });

    [Fact]
    public Task HelpFollowsEachRuleSystemAndIsSpentOnce() => Pump.Run(async () =>
    {
        var (_, t) = Open();
        using (t)
        {
            await Do(t, "assist", """{"helper":"周岚","target":"林默","how":"托着梯子"}""");
            await Assert.ThrowsAsync<CocException>(() => Do(t, "assist", """{"helper":"周岚","target":"林默","how":"再托一次"}"""));
            await Do(t, "assist", """{"helper":"周岚","target":"林默","kind":"cover","how":"推车挡着"}""");
            await t.Check("p1", "攀爬");
            await t.Check("p1", "攀爬");
            Assert.Equal([1, 0], t.Session.Log.OfType<CheckEvent>().Select(e => e.Result.Roll.Bonus));
            Assert.Equal(BoostKind.Cover, t.Session.State.Boosts.Values.Single().Kind);
            await Do(t, "set_scene", """{"title":"屋顶"}""");
            Assert.Empty(t.Session.State.Boosts);
            await Assert.ThrowsAsync<CocException>(() => Do(t, "assist", """{"helper":"林默","target":"林默","how":"自己来"}"""));
        }
    });
}
