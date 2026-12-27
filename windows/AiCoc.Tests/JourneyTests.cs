using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.20：时间、赶路、休整、据点，以及跨局延续。</summary>
public class JourneyTests
{
    private static readonly Character Lin = Character.Create("林默") with { Items = ["账本"] }, Zhou = Character.Create("周岚");

    private static Services New()
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Campaign { Id = "c", Title = "诊所" });
        return s;
    }
    private static HostTable Start(Services s, string id, RuleSystem system = default, params Character[] cards)
    {
        if (cards.Length == 0) cards = [Lin, Zhou];
        s.Store.Save(new Game { Id = id, Title = id, System = system, CampaignId = "c", Seats = [new() { Id = Seat.KpId, Name = "KP" }, .. cards.Select((c, i) => new Seat { Id = $"p{i + 1}", Name = "玩家", Character = c })] });
        return new(s, id);
    }
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);
    private static async Task Map(HostTable t, int risk = 0)
    {
        await Do(t, "region", """{"action":"place","name":"旅店"}""");
        await Do(t, "region", """{"action":"place","name":"码头"}""");
        await Do(t, "region", """{"action":"place","name":"诊所"}""");
        await Do(t, "region", """{"action":"place","name":"SECRET_地下室","hidden":true}""");
        await Do(t, "region", """{"action":"route","name":"旅店","to":"码头","hours":10}""");
        await Do(t, "region", $$"""{"action":"route","name":"码头","to":"诊所","hours":20,"risk":{{risk}}}""");
        await Do(t, "region", """{"action":"route","name":"诊所","to":"SECRET_地下室","hours":1}""");
    }

    [Fact]
    public Task DetoursCostTimeAndTheWorldMovesOn() => Pump.Run(async () =>
    {
        var s = New();
        using var t = Start(s, "g");
        await Do(t, "clock", """{"action":"start","title":"转移病人","size":3,"each_day":1}""");
        await Do(t, "consequence", """{"cause":"绕路救人","effect":"沈医生先走了","when":"day","after_days":1}""");
        await Do(t, "remember", """{"kind":"goal","text":"赶在天亮前到诊所","due_days":1}""");
        await Map(t);
        Assert.Equal("旅店", t.Session.State.Places.Single(p => p.Item.Id == t.Session.State.Here).Item.Name);
        var text = await Do(t, "travel", """{"to":"诊所"}""");
        Assert.Equal(30, t.Session.State.Hours);
        Assert.Contains("到了诊所", text);
        Assert.Contains("可以兑现的后果", text);
        Assert.Contains("已经过了期限", text);
        Assert.Equal(1, t.Session.State.Clocks[0].Clock.Filled);
        var kp = ((UserMessage)Prompts.Kp(t.Session.State, t.Library, "", new(32000, 1000)).Messages[^1]).Content;
        Assert.Contains("时间：第 2 天上午", kp);
        // 玩家不知道的地点和通往那里的路都不露出来
        Assert.DoesNotContain("SECRET", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
        Assert.Single(GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1")).Routes, r => r.Item.Hours == 20);
        await Assert.ThrowsAsync<CocException>(() => Do(t, "travel", """{"to":"诊所"}"""));
    });

    [Fact]
    public Task HidingAndFindingPlaces() => Pump.Run(async () =>
    {
        var s = New();
        using var t = Start(s, "g");
        await Map(t);
        (string[] Places, int Routes) Known() => GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1")) is var p ? ([.. p.Places.Select(x => x.Item.Name)], p.Routes.Count) : default;
        // 藏起来之后，玩家那边的地点和路一起消失
        await Do(t, "region", """{"action":"place","name":"码头","hidden":true}""");
        Assert.Equal((2, 0), (Known().Places.Length, Known().Routes));
        await Assert.ThrowsAsync<CocException>(() => Do(t, "region", """{"action":"place","name":"旅店","hidden":true}"""));
        // 走到原先不知道的地方，就知道了
        await Do(t, "travel", """{"to":"SECRET_地下室"}""");
        Assert.Contains("SECRET_地下室", Known().Places);
        Assert.Equal(3, Known().Routes);
        // 重新填几天之内，自动写的期限文字跟着变；自己写的保留
        await Do(t, "remember", """{"kind":"goal","text":"救人","due_days":1}""");
        var id = t.Session.State.Memories[0].Memory;
        await t.Memory("p1", new("edit", id.Id, Due: id.Due, DueDays: 5));
        Assert.Equal(($"第 {Journey.Day(t.Session.State.Hours + 120)} 天", t.Session.State.Hours + 120), (t.Session.State.Memories[0].Memory.Due, t.Session.State.Memories[0].Memory.DueAt));
        await Do(t, "base", """{"action":"set","name":"阁楼","place":"旅店"}""");
        await Do(t, "base", """{"action":"set","name":"阁楼","place":""}""");
        Assert.Equal("", t.Session.State.Bases[0].Item.Place);
    });

    [Fact]
    public Task EncountersInterruptTheRoad() => Pump.Run(async () =>
    {
        var s = New();
        // 风险 3 时，1D6 掷出 1–3 就有遭遇：多走几趟，两种结果都会出现，时间始终对得上
        var (met, clear) = (0, 0);
        for (var i = 0; i < 40 && (met == 0 || clear == 0); i++)
        {
            using var t = Start(s, $"g{i}");
            await Map(t, 3);
            var text = await Do(t, "travel", """{"to":"诊所"}""");
            Assert.Equal(30, t.Session.State.Hours);
            var at = t.Session.State.Places.Single(p => p.Item.Id == t.Session.State.Here).Item.Name;
            if (text.Contains("有遭遇"))
            {
                met++;
                Assert.Equal("码头", at);
                Assert.Contains(Journey.Encounters, text.Contains);
            }
            else
            {
                clear++;
                Assert.Equal("诊所", at);
            }
        }
        Assert.True(met > 0 && clear > 0);
    });

    [Fact]
    public Task RestCannotBeTakenTwice() => Pump.Run(async () =>
    {
        var s = New();
        using var t = Start(s, "g");
        await Do(t, "apply_damage", """{"investigator":"林默","damage":"4"}""");
        var hurt = t.Session.State.Status["p1"].Hp;
        await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", """{"character":"林默","days":1}"""));
        await Do(t, "pass_time", """{"days":3}""");
        await Do(t, "downtime", """{"character":"林默","days":2}""");
        Assert.Equal(hurt + 2, t.Session.State.Status["p1"].Hp);
        Assert.Contains("只有 1 天空闲", (await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", """{"character":"林默","days":2}"""))).Message);
        // 训练攒够天数后，结团时多一次成长检定，再练也不会重复
        await Do(t, "downtime", """{"character":"周岚","action":"work","project":"练习摄影","need":3,"days":3,"skill":"技艺:摄影"}""");
        Assert.Contains("技艺:摄影", t.Session.State.Status["p2"].Ticked);
        await Do(t, "pass_time", """{"days":3}""");
        Assert.Contains("已经完成", (await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", """{"character":"周岚","action":"work","project":"练习摄影","days":3}"""))).Message);
        // 中途加入的人不能拿走之前的空闲
        await t.AddSeat(Control.Local, "丙", Character.Create("顾长风"));
        Assert.Equal(0, Actions.FreeDays(t.Session.State, "p3"));
    });

    [Fact]
    public Task EverythingCarriesOverAndSettlesOnce() => Pump.Run(async () =>
    {
        var s = New();
        using (var t = Start(s, "one"))
        {
            await Map(t);
            await Do(t, "pass_time", """{"days":5}""");
            await Do(t, "base", """{"action":"set","name":"阁楼","place":"旅店"}""");
            await Do(t, "base", """{"action":"guest","who":"沈医生"}""");
            await t.BaseItem("p1", new("store", t.Session.State.Bases[0].Item.Id, "账本"));
            Assert.Empty(t.Session.State.Status["p1"].Items);
            await Do(t, "downtime", """{"character":"周岚","action":"work","project":"打听消息","need":9,"days":4}""");
            s.Store.Save(Ledger.Save(s.Store.Campaign("c")!, t.Session.State));
            s.Store.Save(Ledger.Save(s.Store.Campaign("c")!, t.Session.State));
        }
        using (var t = Start(s, "two", default, Lin with { Items = [] }, Zhou))
        {
            await t.Session.Narrate("几天后。");
            await t.Session.Recall();
            await t.Session.Recall();
            var now = t.Session.State;
            Assert.Equal(120, now.Hours);
            Assert.Equal([0, 0], new[] { "p1", "p2" }.Select(p => Actions.FreeDays(now, p)));
            Assert.Equal((4, 9), (now.Projects.Single().Done, now.Projects.Single().Need));
            var home = now.Bases.Single().Item;
            Assert.Equal(("阁楼", "沈医生", "账本"), (home.Name, home.People.Single(), home.Items.Single().Name));
            // 人不在那里就取不到
            await Do(t, "region", """{"action":"here","name":"诊所"}""");
            await Assert.ThrowsAsync<CocException>(() => t.BaseItem("p1", new("take", home.Id, "账本")));
            await Do(t, "region", """{"action":"here","name":"旅店"}""");
            await t.BaseItem("p1", new("take", home.Id, "账本"));
            Assert.Equal(["账本"], t.Session.State.Status["p1"].Items);
            Assert.Empty(t.Session.State.Bases.Single().Item.Items);
        }
    });

    [Fact]
    public Task HumanKpCarriesTheCampaignIntoTheFirstScene() => Pump.Run(async () =>
    {
        var s = New();
        s.Store.Save(s.Store.Campaign("c")! with { Time = new(72, "previous"), Places = [new("inn", "旅店")],
            Bases = [new("loft", "阁楼") { Place = "inn" }] });
        using var t = Start(s, "g");
        await t.Session.Narrate("药房的灯还亮着。");
        Assert.Equal(72, t.Session.State.Hours);
        Assert.Equal(0, Actions.FreeDays(t.Session.State, "p1"));
        await Assert.ThrowsAsync<CocException>(() => t.BaseItem("p1", new("store", "loft", "账本")));
        await Do(t, "region", """{"action":"here","name":"旅店"}""");
        await t.BaseItem("p1", new("store", "loft", "账本"));
        Assert.Single(t.Session.State.Bases.Single().Item.Items);
    });

    [Fact]
    public Task OtherSystemsRecoverByTheirOwnRules() => Pump.Run(async () =>
    {
        var s = New();
        var card = RpgChargen.Blank(RuleSystem.Cpred, "阿迅");
        card = card with { HpMax = 40, Hp = 40, Rpg = card.Rpg! with { Stats = new(card.Rpg!.Stats) { ["体格"] = 6 } } };
        using var t = Start(s, "g", RuleSystem.Cpred, card);
        await Do(t, "update_status", """{"character":"阿迅","hp":-15}""");
        await Do(t, "pass_time", """{"days":2}""");
        await Do(t, "downtime", """{"character":"阿迅","days":2}""");
        Assert.Equal(37, t.Session.State.Status["p1"].Hp);
        await Do(t, "pass_time", """{"days":1}""");
        await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", """{"character":"阿迅","action":"work","project":"练枪","need":1,"days":1,"skill":"手枪"}"""));
    });

    [Fact]
    public Task DowntimeGuardsCombatAndOwnerAndMajorWoundRemainder() => Pump.Run(async () =>
    {
        var s = New();
        using var t = Start(s, "g");
        await Do(t, "pass_time", """{"days":5}""");
        await Do(t, "downtime", """{"character":"周岚","action":"work","project":"打听消息","need":10,"days":2}""");
        var pid = t.Session.State.Projects.Single().Id;
        // 不能用其他角色的项目编号操作或放弃
        await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", $$"""{"character":"林默","action":"drop","project":"{{pid}}"}"""));
        await Do(t, "downtime", $$"""{"character":"林默","action":"work","project":"{{pid}}","need":5,"days":1}""");
        Assert.Equal(2, t.Session.State.Projects.Count);
        Assert.Equal(2, t.Session.State.Projects.Single(p => p.Id == pid).Done);
        // 战斗中不能休整
        await Do(t, "combat", """{"action":"start","npcs":[{"name":"护工","dex":40,"hp":10}]}""");
        await Assert.ThrowsAsync<CocException>(() => Do(t, "downtime", """{"character":"林默","days":1}"""));
        await Do(t, "combat", """{"action":"end"}""");
        // 重伤第 1 周极难成功痊愈后，余下 3 天按轻伤每天恢复 1 点（2 → 7 → 10）
        var card = Character.Create("林默") with { Attrs = new() { STR = 50, CON = 60, SIZ = 60, DEX = 50, APP = 50, INT = 50, POW = 50, EDU = 50 }, Hp = 11, Mp = 10, San = 50 };
        var st = Status.Initial(card) with { Hp = 2, MajorWound = true };
        var rolls = new Queue<int>([8, 10, 3, 2]);
        var (patch, note) = Journey.Heal(card, st, 10, _ => rolls.Dequeue());
        Assert.Equal(10, patch.Hp);
        Assert.Equal(false, patch.MajorWound);
        Assert.Contains("重伤痊愈", note);
    });

    [Fact]
    public Task RainyClinicEndToEndFlow() => Pump.Run(async () =>
    {
        var s = New();
        using (var t = Start(s, "clinic1"))
        {
            await Do(t, "set_scene", """{"title":"雨夜诊所后巷"}""");
            await Do(t, "region", """{"action":"place","name":"诊所"}""");
            await Do(t, "region", """{"action":"place","name":"药房"}""");
            await Do(t, "region", """{"action":"route","name":"诊所","to":"药房","hours":1,"risk":0}""");
            await Do(t, "draw_map", """{"title":"后门","width":8,"height":6,"tokens":[{"name":"林默","at":"B2"},{"name":"护工","at":"G2"}]}""");
            await Do(t, "prop", """{"name":"送药推车","at":"C2","blocks":"move","state":"停着"}""");
            await Do(t, "split_party", """{"action":"split","groups":[{"title":"门内","members":["林默"]},{"title":"放风","members":["周岚"]}]}""");
            await t.Session.Act("whisper", (JsonObject)JsonNode.Parse("""{"to":["周岚"],"text":"SECRET_暗号三长一短"}""")!);
            await Do(t, "set_scene", """{"title":"药房"}""");
            await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":-1,"reason":"SECRET_怀疑偷窥","heard":"窗外"}""");
            await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":1,"reason":"替我保密","heard":"当面","shown":true}""");
            await Do(t, "consequence", """{"cause":"留着推车挡门","effect":"SECRET_护工明天会报案","when":"day","after_days":1}""");
            await Do(t, "clock", """{"action":"start","title":"换班","size":4,"each_day":1}""");
            await Do(t, "pass_time", """{"days":1}""");
            // 放风组与旁观者看不到私密口碑原因和未兑现后果
            var spectate = GameLog.ForDevice(t.Session.Log, Seat.SpectatorId);
            Assert.DoesNotContain("SECRET_", Json.Write(spectate));
            // 分头行动期间的公开口碑仅镜头所在组（门内 p1）可见，不会泄露给放风组（p2）
            var zhou = GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p2"));
            Assert.Empty(zhou.Standings);
            // 桌面断线重连后与回放一致
            var p1Replay = GameLog.Replay(s.Store.Game("clinic1")!.Seats, GameLog.ForDevice(t.Session.Log, "p1"));
            Assert.Equal(["替我保密（当面）"], p1Replay.Standings.Single().Item.Reasons);
            Assert.Equal(24, p1Replay.Hours);
            Assert.Equal(1, p1Replay.Clocks.Single().Clock.Filled);
            s.Store.Save(Ledger.Save(s.Store.Campaign("c")!, t.Session.State));
        }
        using (var t = Start(s, "clinic2"))
        {
            await t.Session.Narrate("次日夜里，雨停了。");
            Assert.Equal(24, t.Session.State.Hours);
            Assert.Single(t.Session.State.Standings);
            Assert.Single(t.Session.State.Consequences);
            Assert.Single(t.Session.State.Places, p => p.Item.Name == "诊所");
        }
    });

    [Fact]
    public Task ReleaseV1BranchSettleAndPrivacyFlow() => Pump.Run(async () =>
    {
        var s = New();
        var card = Character.Create("林默") with { Id = "lin-v1", Items = ["账本"], Luck = 50 };
        s.Store.Save(card);
        using var t = Start(s, "v1a", RuleSystem.Coc7, card, Zhou);
        await Do(t, "set_scene", """{"title":"雨夜诊所"}""");
        await t.Session.Act("whisper", (JsonObject)JsonNode.Parse("""{"to":["林默"],"text":"SECRET_密信"}""")!);
        await Do(t, "give_clue", """{"title":"门牌","text":"后门朝巷"}""");
        await Do(t, "consequence", """{"cause":"拿走账本","effect":"护工盘查","when":"day","after_days":1}""");
        await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":1,"reason":"替我保密","heard":"当面","shown":true}""");
        await Do(t, "region", """{"action":"place","name":"诊所"}""");
        await Do(t, "base", """{"action":"set","name":"阁楼","place":"诊所"}""");
        await Do(t, "update_status", """{"investigator":"林默","hp":-2,"luck":-5,"tick":["侦查"]}""");

        // 分支独立：改动分支不影响原存档
        var branchGame = t.Branch(t.Session.State.LastSeq, "分支线");
        using (var b = new HostTable(s, branchGame.Id))
        {
            await Do(b, "pass_time", """{"days":2}""");
            await Do(b, "standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"失约","heard":"传闻","shown":true}""");
            Assert.Equal(48, b.Session.State.Hours);
            Assert.Equal(-1, b.Session.State.Standings.Single().Item.Level);
        }
        Assert.Equal(0, t.Session.State.Hours);
        Assert.Equal(1, t.Session.State.Standings.Single().Item.Level);

        // 重复结团不重复计算
        void Settle() => s.Store.Save(Sheet.Settle(t.View.State.Seats[1].Character!, t.View.State.Status["p1"], _ => 99, latest: s.Store.Character("lin-v1"), game: t.SettleKey).Character);
        Settle();
        var afterFirst = s.Store.Character("lin-v1")!;
        Settle();
        var afterSecond = s.Store.Character("lin-v1")!;
        Assert.Equal(afterFirst.Luck, afterSecond.Luck);
        Assert.Equal(afterFirst.Hp, afterSecond.Hp);
        Assert.Single(afterSecond.Settled!);

        // 私密内容不泄露给队友或旁观者
        Assert.DoesNotContain("SECRET_", Json.Write(GameLog.ForDevice(t.Session.Log, Seat.SpectatorId)));
        Assert.DoesNotContain("SECRET_", Json.Write(GameLog.ForDevice(t.Session.Log, "p2")));
    });
}
