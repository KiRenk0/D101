using System.Diagnostics;
using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using Xunit;

namespace AiCoc.Tests;

public class MapTests
{
    private const string Cellar = """
        {"title":"地窖","width":10,"height":6,
         "rooms":[{"name":"前厅","from":"A1","to":"D6"},{"name":"SECRET_ROOM","from":"E1","to":"H6"}],
         "doors":[{"at":"D3","side":"e"},{"at":"H2","side":"e","kind":"window"}],
         "labels":[{"at":"G5","text":"SECRET_LABEL","secret":true},{"at":"F2","text":"HALL_LABEL"}],
         "tokens":[{"name":"林默","at":"A3"},{"name":"食尸鬼","at":"F3"},{"name":"潜伏者","at":"C6","hidden":true}]}
        """;

    private static Session Make(RuleSystem system = RuleSystem.Coc7)
    {
        var last = 0;
        Character Card(string name) => system == RuleSystem.Coc7 ? Character.Create(name) : SampleSet.Load(system).Characters[0] with { Id = name, Name = name };
        return new(new()
        {
            System = system,
            Seats = [new() { Id = Seat.KpId, Name = "KP" }, new() { Id = "p1", Name = "甲", Character = Card("林默") }, new() { Id = "p2", Name = "乙", Character = Card("周岚") }],
            Library = new(null, []), Rng = _ => 1, Limits = _ => new(32000, 1000),
            Append = (list, by) => Task.FromResult<IReadOnlyList<GameEvent>>([.. list.Select(e => GameLog.Stamp(last++, e, by, e.Vis))]),
            Chat = (_, _, _, _) => throw new InvalidOperationException(),
        });
    }

    private static Task<string> Do(Session s, string name, string args, string by = Seat.KpId) => s.Act(name, (JsonObject)JsonNode.Parse(args)!, by);
    private static MapState Player(Session s) => GameLog.Replay([], GameLog.ForDevice(s.Log, "p1")).Board!;

    [Fact]
    public async Task PlayersNeverReceiveWhatTheyHaveNotSeen()
    {
        var s = Make();
        var text = await Do(s, "draw_map", Cellar);
        Assert.Contains("SECRET_ROOM", text);
        // 没写位置的角色自动站到队友旁边
        Assert.NotNull(s.State.Board!.Token("p2"));

        var sent = Json.Write(GameLog.ForDevice(s.Log, "p1"));
        foreach (var secret in new[] { "SECRET_ROOM", "SECRET_LABEL", "HALL_LABEL", "食尸鬼", "潜伏者" }) Assert.DoesNotContain(secret, sent);
        Assert.Contains("前厅", sent);
        Assert.Equal("????", Player(s).Map.Rows[0][4..8]);
        // 旁观者、AI 队友和只看得见公开内容的地方都一样
        Assert.DoesNotContain("食尸鬼", Json.Write(GameLog.ForDevice(s.Log, Seat.SpectatorId)));
        var mate = Prompts.Player(s.State.Seats, s.Log, "p2", new(32000, 1000));
        var prompt = mate.System + ((UserMessage)mate.Messages[0]).Content;
        Assert.Contains("地图《地窖》", prompt);
        Assert.DoesNotContain("食尸鬼", prompt);
        Assert.DoesNotContain("SECRET", prompt);
        Assert.All(s.Log.OfType<MapEvent>(), e => Assert.True(e.Vis.IsKp));

        // 开门之后看得见门正对的地方，隐藏的仍然不出现
        await Do(s, "map_door", """{"at":"D3","side":"e","open":true}""");
        Assert.Contains(Player(s).Tokens, t => t.Name == "食尸鬼");
        Assert.DoesNotContain(Player(s).Tokens, t => t.Name == "潜伏者");
        Assert.DoesNotContain("SECRET_LABEL", Json.Write(GameLog.ForDevice(s.Log, "p1")));
        // 关门后敌人消失，走过的地形还在
        await Do(s, "map_door", """{"at":"D3","side":"e","open":false}""");
        Assert.DoesNotContain(Player(s).Tokens, t => t.Name == "食尸鬼");
        Assert.Equal('.', Player(s).Map.Rows[2][5]);
        await Do(s, "move_token", """{"token":"潜伏者","hidden":false}""");
        Assert.Contains(Player(s).Tokens, t => t.Name == "潜伏者" && t.At == new Cell(2, 5));
    }

    [Fact]
    public async Task SecretDoorsLookLikeWalls()
    {
        var s = Make();
        await Do(s, "draw_map", """{"title":"书房","width":6,"height":3,"rooms":[{"name":"书房","from":"A1","to":"C3"},{"name":"暗室","from":"D1","to":"F3"}],"doors":[{"at":"C2","side":"e","secret":true}]}""");
        Assert.DoesNotContain("door", Json.Write(GameLog.ForDevice(s.Log, "p1")));
        await Do(s, "map_door", """{"at":"C2","side":"e","reveal":true}""");
        Assert.Contains(Player(s).Map.Edges, e => e is { Kind: EdgeKind.Door, Open: false });
    }

    [Fact]
    public async Task TilesFollowExplorationAndSurviveRetract()
    {
        var s = Make();
        await Do(s, "draw_map", Cellar);
        var tiles = new JsonObject();
        for (var y = 0; y < 6; y++)
            for (var x = 0; x < 10; x++) tiles[new Cell(x, y).ToString()] = $"T{x}_{y}";
        var before = s.State.LastSeq;
        await s.Act("edit_map", new() { ["map"] = JsonNode.Parse(Json.Write(s.State.Board!.Map)), ["tiles"] = tiles, ["tile_head"] = "HEAD" });
        Assert.Equal("T0_0", Player(s).Tiles["A1"]);
        Assert.DoesNotContain("T5_2", Json.Write(GameLog.ForDevice(s.Log, "p1")));

        // 每次只补发新看到的小图
        var seq = s.State.LastSeq;
        await Do(s, "map_door", """{"at":"D3","side":"e","open":true}""");
        var delta = GameLog.ForDevice(s.Log, "p1", seq).OfType<MapEvent>().Single();
        Assert.Contains("F3", delta.Tiles!.Keys);
        Assert.DoesNotContain("A1", delta.Tiles.Keys);

        // 撤回开门后再开一次，小图重新发送；分批收到的与一次收到的结果相同
        await s.RetractFrom(seq + 1);
        Assert.DoesNotContain("F3", Player(s).Tiles.Keys);
        await Do(s, "map_door", """{"at":"D3","side":"e","open":true}""");
        List<GameEvent> steps = [];
        for (var i = 0; i < s.State.LastSeq; i++) steps.AddRange(GameLog.ForDevice(s.Log.Where(e => e.Seq <= i + 1), "p1", i));
        var piecewise = GameLog.Replay([], steps).Board!;
        Assert.Equal("T5_2", piecewise.Tiles["F3"]);
        Assert.Equal(Json.Write(Player(s)), Json.Write(piecewise));
        // 换成开头相同的另一张底图：已探索的格子也要重发
        var last = s.State.LastSeq;
        await s.Act("edit_map", new() { ["map"] = JsonNode.Parse(Json.Write(s.State.Board!.Map)), ["tiles"] = new JsonObject(tiles.Select(t => KeyValuePair.Create(t.Key, (JsonNode?)$"N{t.Value}"))), ["tile_head"] = "HEAD" });
        Assert.Equal("NT0_0", GameLog.ForDevice(s.Log, "p1", last).OfType<MapEvent>().Single().Tiles!["A1"]);
        Assert.Equal("NT0_0", Player(s).Tiles["A1"]);
        // 撤回到导入之前，底图也没有了
        await s.RetractFrom(before + 1);
        Assert.Empty(s.State.Board!.Tiles);
    }

    [Fact]
    public async Task MovingObeysTurnsWallsAndSpeed()
    {
        var s = Make();
        await Do(s, "draw_map", Cellar);
        // 没有战斗时随意走，但不能穿墙，也不能去没探索过的地方
        await Do(s, "step_token", """{"character":"p1","to":"D3"}""", "p1");
        Assert.Contains("没有探索", (await Assert.ThrowsAsync<CocException>(() => Do(s, "step_token", """{"character":"p1","to":"F3"}""", "p1"))).Message);
        await Do(s, "combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":99,"hp":8},{"name":"深潜者","dex":1}]}""");
        Assert.Contains("走不到", (await Assert.ThrowsAsync<CocException>(() => Do(s, "move_token", """{"token":"食尸鬼","to":"B1"}"""))).Message);
        // 开战时没有棋子的敌人自动放好；没轮到的玩家不能动
        Assert.NotNull(s.State.Board!.Tokens.Find(t => t.Name == "深潜者"));
        Assert.Contains("轮到 食尸鬼", (await Assert.ThrowsAsync<CocException>(() => Do(s, "step_token", """{"character":"p1","to":"C3"}""", "p1"))).Message);
        await Do(s, "combat", """{"action":"next"}""");
        // MOV 8：每轮 40 码，每格 2 码，共 20 格
        var me = s.State.Combat!.Order[s.State.Combat.Turn].SeatId!;
        var start = s.State.Board.Token(me)!;
        Assert.Equal(20, MapRules.Left(start, s.State.Seats.Find(x => x.Id == me)!.Character, s.State.Board.Map, s.State.Combat));
        var target = start.At == new Cell(1, 0) ? "C1" : "B1";
        await Do(s, "step_token", $$"""{"character":"{{me}}","to":"{{target}}"}""", me);
        var used = s.State.Board!.Token(me)!.Moved;
        Assert.InRange(used, 1, 6);
        Assert.Equal(20 - used, MapRules.Left(s.State.Board.Token(me)!, s.State.Seats.Find(x => x.Id == me)!.Character, s.State.Board.Map, s.State.Combat));
        // 速度改小后就走不远；KP 可以强制
        await Do(s, "move_token", $$"""{"token":"{{me}}","speed":2}""");
        Assert.Contains("还能走 0 格", (await Assert.ThrowsAsync<CocException>(() => Do(s, "step_token", $$"""{"character":"{{me}}","to":"D6"}""", me))).Message);
        await Do(s, "move_token", $$"""{"token":"{{me}}","to":"D6","force":true}""");
        Assert.Equal(new Cell(3, 5), s.State.Board!.Token(me)!.At);
    }

    [Fact]
    public async Task AreasAndAttacksReportPositions()
    {
        var s = Make(RuleSystem.Dnd5e);
        await Do(s, "draw_map", """{"title":"空地","width":12,"height":12,"tokens":[{"name":"林默","at":"A1"},{"name":"地精","at":"D1"},{"name":"狼","at":"L12"}]}""");
        Assert.Equal((5, "尺"), (s.State.Board!.Map.CellSize, s.State.Board.Map.Unit));
        Assert.Contains("地精", await Do(s, "map_area", """{"shape":"circle","origin":"地精","length":20}"""));
        Assert.DoesNotContain("狼", await Do(s, "map_area", """{"shape":"circle","origin":"地精","length":20}"""));
        var weapon = s.State.Seats[1].Character!.Weapons[0].Name;
        Assert.Contains("相距 3 格（15 尺）", await s.Act("attack", new() { ["character"] = "林默", ["weapon"] = weapon, ["target"] = "地精", ["target_ac"] = 10 }));
        // 画错时说明怎样改，不留下半张地图
        var seq = s.State.LastSeq;
        await Assert.ThrowsAsync<CocException>(() => Do(s, "draw_map", """{"title":"坏图","width":12,"height":12,"tokens":[{"name":"狼","at":"Z99"}]}"""));
        await Assert.ThrowsAsync<CocException>(() => Do(s, "draw_map", """{"title":"坏图","width":12,"height":12,"rooms":"两间"}"""));
        await Assert.ThrowsAsync<CocException>(() => Do(s, "draw_map", """{"title":"坏图","width":12,"height":12,"rooms":null}"""));
        await Assert.ThrowsAsync<CocException>(() => Do(s, "draw_map", """{"title":"坏图","width":12,"height":12,"rooms":[{"from":"A1"}],"labels":[{"at":"A1"}]}"""));
        Assert.Equal(seq, s.State.LastSeq);
        await Do(s, "switch_map", "{}");
        Assert.Null(s.State.Board);
        Assert.Null(GameLog.Replay([], GameLog.ForDevice(s.Log, "p1")).Board);
        await Do(s, "switch_map", """{"title":"空地"}""");
        Assert.Equal(new Cell(3, 0), s.State.Board!.Token("地精")!.At);
    }

    [Fact]
    public async Task BiggestMapStaysFast()
    {
        var s = Make();
        await Do(s, "draw_map", """{"title":"原野","width":60,"height":60,"tokens":[{"name":"林默","at":"A1"}]}""");
        var clock = Stopwatch.StartNew();
        await Do(s, "step_token", """{"character":"p1","to":"BH60"}""", "p1");
        var step = clock.ElapsedMilliseconds;
        for (var i = 0; i < 200; i++) await Do(s, "move_token", $$"""{"token":"狼","to":"{{new Cell(i % 50, 30)}}"}""");
        clock.Restart();
        _ = GameLog.ForDevice(s.Log, "p1", s.State.LastSeq - 1);
        var sync = clock.ElapsedMilliseconds;
        Assert.True(step < 4000 && sync < 1000, $"移动 {step} 毫秒，同步 {sync} 毫秒");
        Assert.True(Json.Write(s.Log[^1]).Length < 4000);
    }

    [Theory]
    [InlineData(ProviderKind.Openai, "messages[1].content[0].image_url.url", "data:image/jpeg;base64,QUJD")]
    [InlineData(ProviderKind.Anthropic, "messages[0].content[0].source.data", "QUJD")]
    [InlineData(ProviderKind.Gemini, "contents[0].parts[0].inlineData.data", "QUJD")]
    public async Task PicturesAreSentInEachFormat(ProviderKind kind, string where, string want)
    {
        var mock = new MockLlm((_, _) => new("""好的：{"rooms":[{"name":"厅","from":"A1","to":"C3"},{"name":"坏","from":"B2","to":"D4"}],"doors":[{"at":"C2","side":"e"}],"labels":[{"at":"Z9","text":"x"}]}"""));
        var client = new LlmClient(mock, new MemorySecrets());
        var r = await client.Chat(new() { Id = "x", Kind = kind, BaseUrl = "http://mock/v1", Model = "m" }, Prompts.ReadMap("data:image/jpeg;base64,QUJD", 6, 4));
        JsonNode? at = mock.Requests[0].Json;
        foreach (var part in where.Replace("[", ".[").Split('.')) at = part[0] == '[' ? at![int.Parse(part[1..^1])] : at![part];
        Assert.Equal(want, (string?)at);
        // 重叠的房间和越界的标注跳过并说明，其余照常画出
        var (map, notes) = Prompts.ParseMap(r.Text, 6, 4);
        Assert.Equal(["厅"], map.Areas.Select(x => x.Name));
        Assert.Equal(2, notes.Count);
        Assert.Contains(map.Edges, e => e.Kind == EdgeKind.Door);
        Assert.Throws<CocException>(() => Prompts.ParseMap("看不清", 6, 4));
        // 没有图片时照旧发纯文字
        await client.Chat(new() { Id = "x", Kind = kind, BaseUrl = "http://mock/v1", Model = "m" }, new("", [new UserMessage("你好")]));
        Assert.DoesNotContain("image", mock.Requests[1].Json.ToJsonString());
        if (kind == ProviderKind.Openai) Assert.Equal("你好", (string?)mock.Requests[1].Json["messages"]![0]!["content"]);
    }

    [Fact]
    public void GuestMessagesAreChecked()
    {
        new TokenMsg("C5").Validate();
        Assert.Throws<CocException>(new TokenMsg("C5;").Validate);
        Assert.Throws<CocException>(new PointMsg("").Validate);
    }
}
