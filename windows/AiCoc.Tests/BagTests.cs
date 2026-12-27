using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;
using Xunit;

namespace AiCoc.Tests;

public class BagTests
{
    private static Session Make(List<string>? items = null, List<GameEvent>? store = null)
    {
        var last = 0;
        Character Card(string name) => Character.Create(name) with { Items = items ?? ["绷带×3", "怀表"] };
        return new(new()
        {
            Seats = [new() { Id = Seat.KpId, Name = "KP" }, new() { Id = "p1", Name = "甲", Character = Card("林默") }, new() { Id = "p2", Name = "乙", Character = Card("周岚") }],
            Library = new(null, []), Rng = _ => 1, Limits = _ => new(32000, 1000),
            // 写入要等一会儿，才能看出同时操作会不会互相覆盖
            Append = async (list, by) =>
            {
                await Task.Delay(5);
                GameEvent[] done = [.. list.Select(e => GameLog.Stamp(last++, e, by, e.Vis))];
                store?.AddRange(done);
                return done;
            },
            Chat = (_, _, _, _) => throw new InvalidOperationException(),
        });
    }

    private static Task<string> Move(Session s, string who, string args)
    {
        var o = (JsonObject)JsonNode.Parse(args)!;
        o["investigator"] = who;
        return s.Act("move_item", o, who);
    }
    private static int Total(Session s, string name) => s.State.Status.Values.SelectMany(x => x.Held).Concat(s.State.Stash).Where(x => x.Name == name).Sum(x => x.Count);

    [Fact]
    public async Task ManyHandsNeverLoseOrCopyItems()
    {
        var s = Make(["绷带×50"]);
        await Task.WhenAll(Enumerable.Range(0, 20).SelectMany(_ => new[]
        {
            Move(s, "p1", """{"action":"give","item":"绷带","count":2,"to":"p2"}"""),
            Move(s, "p2", """{"action":"give","item":"绷带","count":1,"to":"p1"}"""),
            Move(s, "p1", """{"action":"stash","item":"绷带","count":1}"""),
        }));
        Assert.Equal(100, Total(s, "绷带"));
        Assert.Equal((10, 70, 20), (s.State.Status["p1"].Held[0].Count, s.State.Status["p2"].Held[0].Count, s.State.Stash[0].Count));
    }

    [Fact]
    public async Task OnlyOneCanTakeTheLastItem()
    {
        var s = Make();
        await Move(s, "p1", """{"action":"stash","item":"怀表"}""");
        var both = new[] { Move(s, "p1", """{"action":"take","item":"怀表"}"""), Move(s, "p2", """{"action":"take","item":"怀表"}""") };
        await Assert.ThrowsAsync<CocException>(() => Task.WhenAll(both));
        Assert.Equal(1, both.Count(x => x.IsFaulted));
        Assert.Equal(2, Total(s, "怀表"));
    }

    [Fact]
    public async Task UsingEquippingAndPacking()
    {
        var s = Make(["绷带×2", "背包", "匕首"]);
        Assert.Contains("还剩 1", await Move(s, "p1", """{"action":"use","item":"绷带"}"""));
        Assert.Contains("用完", await Move(s, "p1", """{"action":"use","item":"绷带"}"""));
        await Move(s, "p1", """{"action":"use","item":"匕首"}""");
        Assert.Equal(["背包", "匕首"], s.State.Status["p1"].Items);
        await Move(s, "p1", """{"action":"edit","item":"背包","is_container":true,"capacity":"5"}""");
        await Move(s, "p1", """{"action":"store","item":"匕首","container":"背包"}""");
        Assert.Contains("内有 匕首", Prompts.StatusLine(s.State.Seats[1], s.State.Status["p1"]));
        // 装备时自动拿出来
        await Move(s, "p1", """{"action":"equip","item":"匕首"}""");
        Assert.Contains("匕首（装备中）", Prompts.StatusLine(s.State.Seats[1], s.State.Status["p1"]));
        // 物品名写错时不能先把伤害写进去
        var hp = s.State.Status["p1"].Hp;
        await Assert.ThrowsAsync<CocException>(() => s.Act("update_status", new() { ["investigator"] = "p1", ["hp"] = -3, ["remove_items"] = new JsonArray("飞船") }));
        Assert.Equal(hp, s.State.Status["p1"].Hp);
    }

    [Fact]
    public async Task OthersCannotSeeSecretHandoversOrDetails()
    {
        var s = Make();
        await Move(s, "p1", """{"action":"edit","item":"怀表","note":"SECRET_NOTE"}""");
        await Move(s, "p1", """{"action":"give","item":"怀表","to":"p2","secret":true}""");
        var third = Json.Write(GameLog.ForDevice(s.Log, "p3"));
        Assert.DoesNotContain("SECRET_NOTE", third);
        Assert.DoesNotContain("怀表", third);
        Assert.Contains("SECRET_NOTE", Json.Write(GameLog.ForDevice(s.Log, "p2")));
        Assert.Equal(2, s.State.Status["p2"].Held.Count(x => x.Name == "怀表"));
    }

    [Fact]
    public void GuestMessagesAreChecked()
    {
        new ItemMsg("give", "绷带", 1, "p2").Validate();
        foreach (var bad in new ItemMsg[] { new("add", "金条"), new("discard", "绷带"), new("use", ""), new("use", "绷带", 0), new("edit", "绷带"), new("use", "绷带", Detail: new() { Id = "a", Name = "a" }) })
            Assert.Throws<CocException>(bad.Validate);
    }
}
