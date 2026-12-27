using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.17：共同回忆、立场、谈心和跨局延续。</summary>
public class MemoryTests
{
    private static readonly Character Lin = Character.Create("林默"), Gu = Character.Create("顾长风");
    private static readonly Character Zhou = Character.Create("周岚") with { Persona = new() { Cares = "SECRET_妹妹", Line = "不伤害病人", Want = "找回父亲的怀表" } };

    private static Services New(MockLlm mock)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = false });
        return s;
    }
    private static HostTable Start(Services s, string id, string? campaign = null, Control third = Control.Ai)
    {
        s.Store.Save(new Game
        {
            Id = id, Title = id, CampaignId = campaign, Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Character = Lin }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = Zhou },
                new() { Id = "p3", Name = "丙", Control = third, Character = third == Control.Remote ? null : Gu },
            ],
        });
        return new(s, id);
    }
    private static Task<string> Do(HostTable t, string name, string args) => t.Session.Act(name, (JsonObject)JsonNode.Parse(args)!);
    private static string Mate(HostTable t, string seat) => Text(Prompts.Player(t.Game.Seats, t.Session.Log, seat, new(32000, 1000)));
    private static string Text(ChatRequest r) => $"{r.System}\n{string.Join('\n', r.Messages.OfType<UserMessage>().Select(m => m.Content))}";
    private static string Wire(HostTable t, string viewer) => Json.Write(GameLog.ForDevice(t.Session.Log, viewer));

    [Fact]
    public Task OnlyWitnessesRememberAcrossGames() => Pump.Run(async () =>
    {
        var n = 0;
        var mock = new MockLlm((_, _) => ++n == 1 ? new("沈医生压低声音。", [("remember", """{"kind":"promise","text":"PROMISE_替沈医生保密","present":["林默","周岚"]}""")]) : new("好。"));
        var s = New(mock);
        s.Store.Save(new Campaign { Id = "c", Title = "诊所" });
        using (var t = Start(s, "one", "c"))
        {
            await t.Advance();
            var m = t.Session.State.Memories.Single();
            Assert.Equal((MemoryKind.Promise, "林默、周岚"), (m.Memory.Kind, string.Join('、', m.Memory.Names)));
            Assert.Equal(t.Session.State.Events[0].Id, m.Memory.EventId);
            Assert.Contains("PROMISE_", Mate(t, "p2"));
            foreach (var text in new[] { Mate(t, "p3"), Wire(t, "p3"), Wire(t, Seat.SpectatorId), Transcript.ToMarkdown("t", default, t.Session.State.Seats, t.Session.Log, true) }) Assert.DoesNotContain("PROMISE_", text);
            var camp = s.Store.Campaign("c")!;
            s.Store.Save(camp with { Memories = Memories.Merge(camp.Memories, t.Session.State) });
        }
        // 下一局：主持人开场就知道，在场的人记得，别人仍不知道
        using (var t = Start(s, "two", "c"))
        {
            await t.Advance();
            Assert.Contains("PROMISE_", mock.Requests[^1].Body);
            Assert.True(t.Session.Log[0].Vis.IsPublic);
            Assert.Contains("PROMISE_", Mate(t, "p2"));
            Assert.DoesNotContain("PROMISE_", Mate(t, "p3"));
            // 兑现之后写明已了结；玩家删掉记错的，撤回剧情、重开、存回战役都不会再冒出来
            var id = t.Session.State.Memories.Single().Memory.Id;
            await Do(t, "remember", $$"""{"action":"close","id":"{{id[..8]}}"}""");
            Assert.Contains("已了结", Mate(t, "p2"));
            await Assert.ThrowsAsync<CocException>(() => t.Memory("p3", new("remove", id)));
            await t.Memory("p1", new("remove", id));
            await t.Session.RetractFrom(1);
            await t.Session.Recall();
            Assert.Empty(t.Session.State.Memories);
            Assert.Empty(Memories.Merge(s.Store.Campaign("c")!.Memories, t.Session.State));
        }
        using var again = new HostTable(s, "two");
        Assert.Empty(again.Session.State.Memories);
    });

    [Fact]
    public Task RetractedRecallComesBack() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        s.Store.Save(new Campaign { Id = "c", Memories = [new("m1", MemoryKind.Joke, "推车会自己走") { Who = [Lin.Id], Names = ["林默"] }] });
        using var t = Start(s, "g", "c");
        await t.Advance();
        Assert.Single(t.Session.State.Memories);
        await t.Session.RetractFrom(1);
        Assert.Empty(t.Session.State.Memories);
        await t.Advance();
        Assert.Single(t.Session.State.Memories);
    });

    [Fact]
    public Task OneQuestAtATimeAndModelsCannotRewrite() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        using var t = Start(s, "g");
        await Do(t, "remember", """{"kind":"quest","text":"找回怀表","present":["周岚"]}""");
        Assert.Contains("还有一件心事", (await Assert.ThrowsAsync<CocException>(() => Do(t, "remember", """{"kind":"quest","text":"寄出那封信","present":["顾长风"]}"""))).Message);
        // 没在场的人不能替别人记
        await Assert.ThrowsAsync<CocException>(() => t.Memory("p1", new("add", Kind: MemoryKind.Joke, Text: "x", Present: ["p2"])));
        await t.Memory("p1", new("add", Kind: MemoryKind.Joke, Text: "推车会自己走", Present: ["p1", "p2"]));
        var joke = t.Session.State.Memories[1].Memory;
        // 改成只有自己在场后，周岚那边随之消失
        await t.Memory("p1", new("edit", joke.Id, Text: "推车自己滚下坡", Present: ["p1"]));
        Assert.DoesNotContain("推车", Mate(t, "p2"));
        Assert.Equal("推车自己滚下坡", GameLog.Replay(t.Game.Seats, GameLog.ForDevice(t.Session.Log, "p1")).Memories.Single().Memory.Text);
        var ctx = Assert.Single(Actions.ToolsFor(default), x => x.Name == "remember");
        Assert.DoesNotContain("remove", Json.Write(ctx));
    });

    [Fact]
    public Task TalkStaysInCharacterAndDoesNotMoveThePlot() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("“怀表是父亲留下的。”"));
        var s = New(mock);
        using var t = Start(s, "g", third: Control.Remote);
        await t.Talk("p1", "p2", "你一直在摸口袋，丢了什么？");
        var asked = Assert.Single(mock.Requests).Body;
        Assert.Contains("林默来找周岚聊天", asked);
        Assert.Contains("找回父亲的怀表", asked);
        Assert.Contains("最后怎么做由真人玩家决定", asked);
        Assert.Equal(["p1", "p2"], t.Session.Log.Select(e => e.By));
        await Assert.ThrowsAsync<CocException>(() => t.Talk("p1", "p3", "在吗"));
        await Do(t, "combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""");
        await Assert.ThrowsAsync<CocException>(() => t.Talk("p1", "p2", "在吗"));
        // 立场只有本人和 KP 知道
        Assert.DoesNotContain("SECRET_妹妹", Json.Write(t.Game.Seats.Select(x => x.PublicFor("p1"))));
        Assert.Contains("SECRET_妹妹", Prompts.Kp(t.Session.State, t.Library, "", new(32000, 1000)).System);
        Assert.Throws<CocException>(() => (Zhou with { Persona = new() { Want = new('长', 301) } }).Validated());
    });

    [Fact]
    public Task LateSeatsRecallTheirOwnPast() => Pump.Run(async () =>
    {
        var s = New(new((_, _) => new("好。")));
        s.Store.Save(new Campaign { Id = "c", Memories = [new("m1", MemoryKind.Favor, "FAVOR_顾长风救过林默") { Who = [Lin.Id, Gu.Id], Names = ["林默", "顾长风"] }] });
        using var t = Start(s, "g", "c", Control.Remote);
        await t.Advance();
        Assert.DoesNotContain("FAVOR_", Wire(t, "p3"));
        t.OpenRoom(0);
        using var g = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, "小顾"), TimeSpan.FromMilliseconds(20));
        await Pump.Until(() => t.Joins.Count > 0, "加入请求");
        t.Joins[0].Reply(true);
        await Pump.Until(() => g.Status == GuestStatus.Lobby, "大厅");
        g.Sit("p3", Gu);
        await Pump.Until(() => Json.Write(g.Log).Contains("FAVOR_"), "入座后想起往事");
    });
}
