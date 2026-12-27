using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.18：后果、口碑、没人管的事、结局回访，以及分支互不影响。</summary>
public class WorldTests
{
    private static readonly Character Lin = Character.Create("林默"), Zhou = Character.Create("周岚");

    private static Services New(MockLlm mock)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        s.Store.Save(new Campaign { Id = "c", Title = "诊所" });
        return s;
    }
    private static HostTable Start(Services s, string id)
    {
        s.Store.Save(new Game { Id = id, Title = id, CampaignId = "c", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Character = Lin }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = Zhou }] });
        return new(s, id);
    }
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);
    private static void Save(Services s, HostTable t) => s.Store.Save(Ledger.Save(s.Store.Campaign("c")!, t.Session.State));

    [Fact]
    public Task ChoicesChangeLaterTreatmentButStaySecret() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("好。"));
        var s = New(mock);
        using (var t = Start(s, "one"))
        {
            await Do(t, "set_scene", """{"title":"街口"}""");
            await Do(t, "consequence", """{"cause":"烧掉账本","effect":"SECRET_沈医生拒绝看诊","knows":"沈医生","when":"scene","at":"诊所"}""");
            await Do(t, "consequence", """{"cause":"放走护工","effect":"SECRET_护工回来报信","when":"next_game"}""");
            // 不知道的人不会改变态度
            Assert.Contains("怎么知道", (await Assert.ThrowsAsync<CocException>(() => Do(t, "standing", """{"who":"镇长","change":-1,"reason":"账本烧了","heard":""}"""))).Message);
            await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"SECRET_账本烧了","heard":"闻到烟味"}""");
            await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"又来打听","heard":"当面"}""");
            Assert.Equal(-3, t.Session.State.Standings.Single().Item.Level);
            Assert.Contains("可以兑现", await Do(t, "set_scene", """{"title":"诊所大厅"}"""));
            await t.Advance();
            Assert.Contains("【可以兑现】烧掉账本", mock.Requests[^1].Body);
            Assert.Contains("沈医生（诊所）：势不两立", mock.Requests[^1].Body);
            foreach (var viewer in new[] { "p1", "p2", Seat.SpectatorId }) Assert.DoesNotContain("SECRET", Json.Write(GameLog.ForDevice(t.Session.Log, viewer)));
            Assert.DoesNotContain("SECRET", Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log));
            await Do(t, "consequence", $$"""{"action":"done","id":"{{t.Session.State.Consequences[0].Item.Id[..8]}}"}""");
            Save(s, t);
        }
        using (var t = Start(s, "two"))
        {
            await t.Advance();
            Assert.Contains("【可以兑现】放走护工", mock.Requests[^1].Body);
            Assert.DoesNotContain("烧掉账本 →", mock.Requests[^1].Body);
            Assert.Equal(-3, t.Session.State.Standings.Single().Item.Level);
        }
    });

    [Fact]
    public Task BranchesDoNotAffectEachOther() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        using var a = Start(s, "a");
        await a.Say("p1", Channel.Action, "我拿着账本", false);
        await a.Memory("p1", new("add", Kind: MemoryKind.Promise, Text: "分开前的承诺", Present: ["p1", "p2"]));
        var copy = a.Branch(a.Session.State.LastSeq, "另一条路");
        await Do(a, "consequence", """{"cause":"交出账本","effect":"沈医生欠你们一次"}""");
        await a.Memory("p1", new("add", Kind: MemoryKind.Joke, Text: "只在甲分支的笑话", Present: ["p1"]));
        Save(s, a);
        using var b = new HostTable(s, copy.Id);
        await b.Advance();
        Assert.Equal(a.Session.State.Story, b.Session.State.Story);
        Assert.Empty(b.Session.State.Consequences);
        Assert.Equal(["分开前的承诺"], b.Session.State.Memories.Select(m => m.Memory.Text));
        // “看原文”指向新存档里的那一条
        Assert.Contains(b.Session.State.Events, e => e.Id == b.Session.State.Memories[0].Memory.EventId);
        await Do(b, "consequence", """{"cause":"烧掉账本","effect":"再也没人看诊"}""");
        Save(s, b);
        // 以最后保存的那条分支为准，不会混在一起
        var c = s.Store.Campaign("c")!;
        Assert.Equal(["烧掉账本"], c.Consequences!.Select(x => x.Cause));
        Assert.Equal(["分开前的承诺"], c.Memories!.Select(x => x.Text));
        Assert.Equal(["交出账本"], a.Session.State.Consequences.Select(x => x.Item.Cause));
    });

    [Fact]
    public Task RedoingTheOpeningKeepsTheSameStory() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        using var t = Start(s, "g");
        await t.Advance();
        await Do(t, "consequence", """{"cause":"交出账本","effect":"沈医生欠你们一次"}""");
        var story = t.Session.State.Story;
        Save(s, t);
        await t.Session.RetractFrom(1);
        await t.Advance();
        Assert.Equal(story, t.Session.State.Story);
        Assert.Empty(t.Session.State.Consequences);
    });

    [Fact]
    public Task ImportedCampaignStillKnowsRenumberedCards() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        s.Store.Save(Lin);
        s.Store.Save(s.Store.Campaign("c")! with { Memories = [new("m", MemoryKind.Joke, "推车会自己走") { Who = [Lin.Id], Names = ["林默"] }] });
        var file = Backup.Export(s.Store);
        using var other = new Store(":memory:");
        other.Save(Lin with { Occupation = "另一个版本" });
        Backup.Import(other, file);
        var copy = other.Characters().Single(c => c.Id != Lin.Id);
        Assert.Equal([Lin.Id, copy.Id], other.Campaign("c")!.Memories!.Single().Who);
        await Task.CompletedTask;
    });

    [Fact]
    public Task IgnoredTroubleGrowsWithEveryScene() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        using var t = Start(s, "g");
        await Do(t, "clock", """{"action":"start","title":"SECRET_病人转移","size":3,"each_scene":2,"hidden":true}""");
        await Do(t, "set_scene", """{"title":"旅店"}""");
        Assert.Equal(0, t.Session.State.Clocks[0].Clock.Filled);
        await Do(t, "set_scene", """{"title":"码头"}""");
        Assert.Contains("已满", await Do(t, "set_scene", """{"title":"酒馆"}"""));
        Assert.Equal(3, t.Session.State.Clocks[0].Clock.Filled);
        Assert.DoesNotContain("SECRET", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
    });

    [Fact]
    public Task EndingUsesOnlyWhatPlayersLived() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("你们烧掉了账本，诊所从此闭门。"));
        var s = New(mock);
        using var t = Start(s, "g");
        await t.Session.Narrate("账本在炉子里卷曲。");
        await t.Session.Act("whisper", (JsonObject)JsonNode.Parse("""{"to":["周岚"],"text":"SECRET_只有周岚知道"}""")!);
        await Do(t, "consequence", """{"cause":"偷听","effect":"SECRET_还没发生"}""");
        await Do(t, "remember", """{"kind":"goal","text":"查清送药推车","due":"周五天亮前"}""");
        await Do(t, "consequence", """{"cause":"偷听","effect":"SECRET_只有一组见过"}""");
        await Do(t, "consequence", $$"""{"action":"done","id":"{{t.Session.State.Consequences[^1].Item.Id}}"}""");
        await t.Session.Say("p1", Channel.Say, "SECRET_只告诉主持人", true);
        await t.ExtractCampaignFacts(null);
        Assert.DoesNotContain("SECRET_", mock.Requests[^1].Body);
        var text = await t.WriteEnding();
        Assert.DoesNotContain("SECRET", mock.Requests[^1].Body);
        var c = s.Store.Campaign("c")! with { Endings = [new("g", "雨夜诊所", text)] };
        Assert.Contains("之前几局的结局", c.ToContext());
        Assert.Contains("（期限：周五天亮前）", Memories.Line(t.Session.State.Memories.Single().Memory));
    });

    [Fact]
    public Task HiddenStandingBecomingPublicDoesNotLeakOldReasons() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        using var t = Start(s, "g");
        await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":-1,"reason":"SECRET_暗中举报","heard":"线人"}""");
        await Do(t, "standing", """{"who":"沈医生","place":"诊所","change":-1,"reason":"当面质问","heard":"争吵","shown":true}""");
        var p1 = GameLog.Replay([], GameLog.ForDevice(t.Session.Log, "p1"));
        var standing = p1.Standings.Single().Item;
        Assert.True(standing.Shown);
        Assert.DoesNotContain("SECRET", Json.Write(GameLog.ForDevice(t.Session.Log, "p1")));
        Assert.Equal(["当面质问（争吵）"], standing.Reasons);
    });
}
