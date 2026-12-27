using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;
using AiCoc.Core.Llm;
using Xunit;

namespace AiCoc.Tests;

public class EngineTests
{
    private sealed class Gates : IGates
    {
        public List<string> Asked { get; } = [];
        public Func<int, bool> Luck { get; init; } = _ => false;
        public Task ConfirmRoll(Seat seat, string what, CancellationToken ct)
        {
            Asked.Add(seat.Name + what);
            return Task.CompletedTask;
        }
        public Task<bool> OfferLuck(Seat seat, CheckResult result, int cost, CancellationToken ct) => Task.FromResult(Luck(cost));
    }

    private delegate ChatResult Reply(Role role, ChatRequest r);
    private static Reply Say(string text, params (string Name, JsonObject Args)[] calls) =>
        (_, _) => new(text, [.. calls.Select((c, i) => new ToolCall($"c{i}", c.Name, c.Args))], calls.Length > 0 ? StopReason.Tool : StopReason.End);

    private static Character Card(string name, int dex = 55) =>
        Character.Create(name, new() { STR = 50, CON = 60, SIZ = 60, DEX = dex, APP = 45, INT = 70, POW = 60, EDU = 75 }, 25, new() { ["侦查"] = 60 }) with { Luck = 40, Backstory = $"BACK_{name}" };

    private static readonly Book Module = new() { Id = "m", Title = "雾港", Text = "# 真相\nSECRET_TRUTH 镇长献祭了守塔人。\n# 灯塔\n地下室藏着祭坛。" };

    private sealed class Table
    {
        public required Session S { get; init; }
        public List<(Role Role, ChatRequest R)> Seen { get; } = [];
        public string Sent(int i) => Seen[i].R.System + string.Join('\n', Seen[i].R.Messages.Select(m => m switch { UserMessage u => u.Content, AssistantMessage a => a.Content, ToolMessage t => t.Content, _ => "" }));
        public Status P1 => S.State.Status["p1"];
        public Task<string> Act(string name, string args) => S.Act(name, (JsonObject)JsonNode.Parse(args)!);
    }

    private static Table Make(int[]? rolls = null, Reply[]? replies = null, IGates? gates = null, Control kp = Control.Ai, Book? module = null, Book[]? books = null, int context = 32000, List<GameEvent>? log = null)
    {
        var used = 0;
        int Rng(int sides) => rolls is not null && used < rolls.Length && rolls[used] <= sides ? rolls[used++] : throw new InvalidOperationException($"第 {used + 1} 次掷骰没有给定点数或超出 D{sides}");
        Table t = null!;
        var last = log?[^1].Seq ?? 0;
        t = new()
        {
            S = new(new()
            {
                Seats =
                [
                    new() { Id = Seat.KpId, Name = "KP", Control = kp },
                    new() { Id = "p1", Name = "甲", Control = Control.Local, Character = Card("林默") },
                    new() { Id = "p2", Name = "乙", Control = Control.Ai, Character = Card("周岚", 70) },
                ],
                Log = log ?? [], Library = new(module ?? Module, books ?? []), Rng = Rng, Gates = gates,
                Limits = _ => new(context, 1000),
                Append = (items, by) => Task.FromResult<IReadOnlyList<GameEvent>>([.. items.Select(e => GameLog.Stamp(last++, e, by, e.Vis))]),
                Chat = (role, r, onText, ct) =>
                {
                    t.Seen.Add((role, r));
                    var res = (replies is not null && t.Seen.Count <= replies.Length ? replies[t.Seen.Count - 1] : throw new InvalidOperationException("脚本用完"))(role, r);
                    if (res.Text.Length > 0) onText?.Invoke(res.Text);
                    ct.ThrowIfCancellationRequested();
                    return Task.FromResult(res);
                },
            }),
        };
        return t;
    }

    // ---------- 动作 ----------

    [Fact]
    public async Task ChecksAskHumansAndTickSkills()
    {
        var gates = new Gates();
        var t = Make([5, 3, 5, 3], gates: gates);
        Assert.Contains("通过", await t.Act("request_check", """{"investigator":"林默","skill":"侦察","reason":"地板"}"""));
        await t.Act("request_check", """{"investigator":"周岚","skill":"侦查"}""");
        Assert.Equal(["甲侦查检定：地板"], gates.Asked);
        Assert.Equal(["侦查"], t.P1.Ticked);
    }

    [Fact]
    public async Task LuckTurnsFailureIntoSuccessWithoutTick()
    {
        var t = Make([7, 6], gates: new Gates { Luck = cost => cost == 7 });
        Assert.Contains("花费 7 点幸运", await t.Act("request_check", """{"investigator":"林默","skill":"侦查"}"""));
        Assert.Equal((33, 0), (t.P1.Luck, t.P1.Ticked.Count));
        var checks = t.S.State.Events.OfType<CheckEvent>().ToList();
        Assert.Equal(2, checks.Count);
        Assert.Equal(checks[0].CheckId, checks[1].CheckId);
        Assert.NotEmpty(checks[0].CheckId);
    }

    [Fact]
    public async Task HiddenChecksNeverReachPlayers()
    {
        var gates = new Gates();
        var t = Make([5, 3], gates: gates);
        await t.Act("request_check", """{"investigator":"林默","skill":"侦查","hidden":true,"reason":"SECRET"}""");
        Assert.Empty(gates.Asked);
        Assert.Empty(GameLog.Visible(t.S.Log, "p1"));
    }

    [Fact]
    public async Task PushOnlyOnceAndNotForAutomaticChecks()
    {
        var t = Make([7, 8, 9, 9]);
        await t.Act("request_check", """{"investigator":"林默","skill":"侦查"}""");
        var id = t.S.State.Events.OfType<CheckEvent>().Single().CheckId;
        Assert.Contains("未通过", await t.S.Push(id, "我趴下来细看"));
        Assert.Contains("只能孤注一掷一次", (await Assert.ThrowsAsync<CocException>(() => t.S.Push(id, ""))).Message);

        // 重伤后的体质检定不能孤注一掷
        t = Make([6, 9, 9]);
        await t.Act("apply_damage", """{"investigator":"林默","damage":"1D6"}""");
        id = t.S.State.Events.OfType<CheckEvent>().Single().CheckId;
        Assert.Contains("不能孤注一掷", (await Assert.ThrowsAsync<CocException>(() => t.S.Push(id, ""))).Message);
    }

    [Fact]
    public async Task SanityAndInjuryFollowRules()
    {
        // 失败 99；损失 6；智力 11 成功；疯狂症状 4（偏执猜忌）；疯狂 4 轮
        var t = Make([9, 9, 6, 1, 1, 4, 4]);
        var text = await t.Act("san_check", """{"investigator":"林默","loss":"1/1D6"}""");
        Assert.Contains("理智 60 → 54", text);
        Assert.Contains("偏执猜忌", text);
        Assert.Contains("持续 4 轮", text);
        Assert.Equal((54, 6, Sanity.Temporary), (t.P1.San, t.P1.SanLostToday, t.P1.Sanity));
        Assert.Equal(4, t.P1.ConditionRounds!["疯狂发作：偏执猜忌"]);

        t = Make([6, 9, 9]);
        Assert.Contains("昏迷", await t.Act("apply_damage", """{"investigator":"林默","damage":"1D6"}"""));
        Assert.Equal((6, true, LifeState.Unconscious), (t.P1.Hp, t.P1.MajorWound, t.P1.Life));
        await t.Act("update_status", """{"investigator":"林默","hp":"3","add_items":["绷带"],"heal_major_wound":true}""");
        Assert.Equal((9, false, LifeState.Ok, "绷带"), (t.P1.Hp, t.P1.MajorWound, t.P1.Life, t.P1.Items.Single()));

        // 神话知识增长会压低理智上限
        t = Make();
        await t.Act("update_status", """{"investigator":"林默","mythos":45,"san":10}""");
        Assert.Equal((54, 45), (t.P1.San, t.P1.Skills[Skills.Mythos]));
    }

    [Fact]
    public async Task AiAttackWaitsForRegisteredHpBeforeRolling()
    {
        var hit = ("attack", new JsonObject { ["investigator"] = "p1", ["target"] = "守卫", ["weapon"] = "徒手" });
        var start = ("combat", (JsonObject)JsonNode.Parse("""{"action":"start","npcs":[{"name":"守卫","dex":10,"hp":9}]}""")!);
        var incomplete = ("combat", (JsonObject)JsonNode.Parse("""{"action":"start","npcs":[{"name":"守卫","dex":10}]}""")!);
        var t = Make([5, 1, 2], replies: [Say("", hit), Say("", incomplete), Say("", start, hit), Say("守卫踉跄了一下。")]);
        await t.S.KpTurn();
        Assert.Contains("先用 combat start", t.Sent(1));
        Assert.Contains("填写 hp", t.Sent(2));
        Assert.Single(t.S.Log.OfType<CheckEvent>());
        Assert.Single(t.S.Log.OfType<RollEvent>());
        Assert.Equal(7, Actions.FindEnemy(t.S.State, "守卫")?.Hp);
    }

    [Fact]
    public async Task CombatOrderSkipsTheFallen()
    {
        var t = Make([10, 8, 10, 2]);
        Assert.Contains("深潜者命中", await t.Act("opposed_check", """{"investigator":"林默","skill":"闪避","npc":"深潜者","npc_skill":"爪击","npc_value":50,"kind":"melee"}"""));
        Assert.Contains("周岚(70) → 食尸鬼(65) → 林默(55)", await t.Act("combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":65}]}"""));
        await t.Act("update_status", """{"investigator":"林默","hp":-99}""");
        await t.Act("combat", """{"action":"next"}""");
        Assert.Contains("第 2 轮，轮到 周岚", await t.Act("combat", """{"action":"next"}"""));
        await t.Act("combat", """{"action":"end"}""");
        Assert.Null(t.S.State.Combat);
    }

    [Theory]
    [InlineData("request_check", """{"investigator":"路人","skill":"侦查"}""", "林默、周岚")]
    [InlineData("request_check", """{"skill":"侦查"}""", "参数不正确")]
    [InlineData("request_check", """{"investigator":"林默","skill":"侦查","bonus":9}""", "须在 -2–2 之间")]
    [InlineData("whisper", """{"to":[],"text":"x"}""", "参数不正确")]
    [InlineData("roll_dice", """{"expr":"999D9"}""", "无法识别")]
    [InlineData("constructor", "{}", "没有名为")]
    public async Task BadArgumentsAreExplained(string name, string args, string expected)
    {
        var t = Make();
        Assert.Contains(expected, (await Assert.ThrowsAsync<CocException>(() => t.Act(name, args))).Message);
        Assert.Empty(t.S.Log);
    }

    // ---------- AI KP ----------

    [Fact]
    public async Task KpAlternatesNarrationAndTools()
    {
        var t = Make([5, 3], [
            Say("你俯身查看。", ("set_scene", new() { ["title"] = "码头" }), ("request_check", new() { ["investigator"] = "林默", ["skill"] = "侦查" }), ("request_check", new() { ["investigator"] = "无名", ["skill"] = "侦查" })),
            Say("木板下有一枚铜扣。"),
        ]);
        await t.S.Say("p1", Channel.Action, "我检查地板");
        Assert.False(await t.S.KpTurn());
        Assert.Equal(["MessageEvent", "MessageEvent", "SceneEvent", "CheckEvent", "StatusEvent", "MessageEvent"], t.S.State.Events.Select(e => e.GetType().Name));
        var tools = t.Seen[1].R.Messages.OfType<ToolMessage>().ToList();
        Assert.Equal([false, false, true], tools.Select(x => x.IsError));
        Assert.Contains("掷出 35", tools[1].Content);
        Assert.False(t.S.Busy);
    }

    [Fact]
    public async Task KpSeesModuleAndGroupedHistory()
    {
        var t = Make(replies: [Say("开场。"), Say("继续。")]);
        await t.S.KpTurn();
        await t.S.Say("p1", Channel.Say, "有人吗");
        await t.S.KpTurn();
        Assert.Contains("SECRET_TRUTH", t.Seen[0].R.System);
        Assert.Contains("请开场", t.Sent(0));
        Assert.Equal(["UserMessage", "AssistantMessage", "UserMessage"], t.Seen[1].R.Messages.Select(m => m.GetType().Name));
    }

    [Fact]
    public async Task LongModulesSendIndexAndRelevantParts()
    {
        var module = new Book
        {
            Id = "l", Title = "长", Text = $"# 前言\n{string.Concat(Enumerable.Repeat("无关内容。", 3000))}\n# 灯塔\n地下室藏着祭坛，钥匙在钟里。",
            Index = new() { Scenes = [new("灯塔", "废弃")] },
        };
        var t = Make(module: module, replies: [Say("好。")], context: 16000);
        await t.S.Say("p1", Channel.Action, "我去灯塔的地下室");
        await t.S.KpTurn();
        Assert.Contains("灯塔：废弃", t.Seen[0].R.System);
        Assert.True(t.Seen[0].R.System.Length < 6000);
        Assert.Contains("钥匙在钟里", t.Sent(0));
    }

    [Fact]
    public async Task StoppingKeepsWrittenText()
    {
        Table t = null!;
        t = Make(replies: [(_, _) =>
        {
            t.S.Stop();
            return new("写到一半", [], StopReason.End);
        }]);
        Assert.Equal(LlmErrorKind.Aborted, (await Assert.ThrowsAsync<LlmException>(() => t.S.KpTurn())).Kind);
        Assert.Equal("写到一半", Assert.IsType<MessageEvent>(t.S.State.Events[^1]).Text);
        Assert.False(t.S.Busy);
    }

    [Fact]
    public async Task LongHistoryIsSummarizedAndRetractable()
    {
        var log = new List<GameEvent>();
        for (var i = 0; i < 60; i++) log.Add(GameLog.Stamp(i, new MessageEvent(Channel.Action, "林默", $"第{i}句{new string('走', 150)}"), "p1"));
        var t = Make(log: log, context: 9000, replies: [.. Enumerable.Repeat<Reply>((role, _) => new(role == Role.Summary ? "早先的经过" : "继续。", [], StopReason.End), 8)]);
        await t.S.KpTurn();
        Assert.Equal(Role.Summary, t.Seen[0].Role);
        Assert.Equal(Role.Kp, t.Seen[^1].Role);
        var sent = t.Sent(t.Seen.Count - 1);
        Assert.Contains("<前情摘要>\n早先的经过", sent);
        Assert.Contains("第59句", sent);
        Assert.DoesNotContain("第0句", sent);
        Assert.Equal(61, t.S.Log.OfType<MessageEvent>().Count());
        await t.S.RetractFrom(1);
        Assert.Null(t.S.State.Summary);
    }

    // ---------- 信息边界 ----------

    [Fact]
    public async Task AiTeammatesOnlySeeWhatTheirSeatSees()
    {
        var lore = new Book { Id = "s", Role = BookRole.Story, Kind = BookKind.Lorebook, Entries = [new() { Id = "1", Content = "SECRET_LORE", Constant = true }] };
        var t = Make([5, 3], [Say("SECRET_ADVICE"), Say("周岚：她举起提灯。")], kp: Control.Local, books: [lore]);
        await t.S.Narrate("PUBLIC_FOG");
        await t.S.Narrate("SECRET_NOTE", Visibility.Kp);
        await t.Act("whisper", """{"to":["林默"],"text":"SECRET_WHISPER"}""");
        await t.Act("give_clue", """{"title":"信","text":"SECRET_CLUE","to":["林默"]}""");
        await t.Act("request_check", """{"investigator":"周岚","skill":"侦查","hidden":true,"reason":"SECRET_ROLL"}""");
        await t.S.Say("p1", Channel.Action, "SECRET_ACTION", true);
        await t.S.Ask("真相是什么");
        Assert.Contains("SECRET_TRUTH", t.Sent(0));
        Assert.Contains("SECRET_LORE", t.Sent(0));
        await t.S.PlayerTurn("p2");
        Assert.Contains("PUBLIC_FOG", t.Sent(1));
        Assert.DoesNotContain("SECRET", t.Sent(1));
        // 队友的背景故事也不公开
        Assert.DoesNotContain("BACK_林默", t.Sent(1));
        Assert.Equal("她举起提灯。", Assert.IsType<MessageEvent>(t.S.State.Events[^1]).Text);
        Assert.DoesNotContain("SECRET", Json.Write(GameLog.ForDevice(t.S.Log, "p2")));
        Assert.Contains("SECRET_ACTION", Json.Write(GameLog.ForDevice(t.S.Log, "p1")));
    }

    [Fact]
    public async Task AssistantCannotChangeTheGame()
    {
        var t = Make(kp: Control.Local, replies: [Say("", ("apply_damage", new() { ["investigator"] = "林默", ["damage"] = "5" })), Say("建议如下")]);
        await t.S.Ask("怎么办");
        Assert.Equal(12, t.P1.Hp);
        Assert.All(t.S.State.Events, e => Assert.IsType<AssistantEvent>(e));
    }

    // ---------- AI 车卡与整理 ----------

    private static (Ask Ask, List<ChatRequest> Seen) Script(params string[] replies)
    {
        var seen = new List<ChatRequest>();
        return (r =>
        {
            seen.Add(r);
            return Task.FromResult(new ChatResult(replies[seen.Count - 1], [], StopReason.End));
        }, seen);
    }
    private static string LastUser(ChatRequest r) => ((UserMessage)r.Messages[^1]).Content;
    private static string Persona(string job) => $$"""{"name":"周岚","age":"28","gender":"女","occupation":"{{job}}","residence":"上海","birthplace":"苏州","backstory":"追查失踪案。","items":["相机"]}""";

    [Fact]
    public async Task AiCardErrorsAreFedBackThenFitted()
    {
        const string bad = """{"occupation":{"侦查":9999},"interest":{}}""";
        var (ask, seen) = Script(Persona("猎魔人"), $"```json\n{Persona("记者")}\n```", bad, bad, """{"occupation":{"侦查":50,"话术":40},"interest":{"聆听":30}}""");
        var (c, notes) = await AiLibrary.CreateCard(ask, new() { Concept = "不信邪的女记者" });
        Assert.Equal(("周岚", "记者", CardSource.Ai, "相机"), (c.Name, c.Occupation, c.Source, c.Items.Single()));
        Assert.Equal(c.Attrs.POW, c.San);
        Assert.Contains("猎魔人", LastUser(seen[1]));
        Assert.Contains("职业点超支", LastUser(seen[3]));
        Assert.Contains(notes, n => n.Contains("由程序按它的意图调整"));
        Assert.True(c.Skills["侦查"] > 50 && c.Skills[Skills.Credit] >= 9);
        c.Validated();
    }

    [Fact]
    public async Task ValidAllocationIsUsedAsIs()
    {
        var n = 0;
        Task<ChatResult> Ask(ChatRequest r)
        {
            if (n++ == 0) return Task.FromResult(new ChatResult(Persona("记者"), [], StopReason.End));
            var text = LastUser(r);
            int op = int.Parse(Regex.Match(text, @"职业点 (\d+)").Groups[1].Value), ip = int.Parse(Regex.Match(text, @"兴趣点 (\d+)").Groups[1].Value);
            var x = (op - 20) / 6;
            return Task.FromResult(new ChatResult($$$"""
                {"occupation":{"信用评级":{{{op - x * 6}}},"历史":{{{x}}},"图书馆":{{{x}}},"心理学":{{{x}}},"技艺（摄影）":{{{x}}},"话术":{{{x}}},"侦查":{{{x}}}},
                 "interest":{"聆听":{{{ip / 3}}},"急救":{{{ip / 3}}},"潜行":{{{ip - ip / 3 * 2}}}}}
                """, [], StopReason.End));
        }
        var (_, notes) = await AiLibrary.CreateCard(Ask, new() { Keep = new() { Name = "苏晚", Backstory = "原有背景" } });
        Assert.Equal(2, n);
        Assert.Single(notes);
    }

    [Fact]
    public async Task ExtractionNeverInventsNumbers()
    {
        var (ask, _) = Script("""{"name":"林默","age":null,"attrs":{"STR":"50","敏捷":55},"luck":null,"skills":{"射击（手枪）":50,"家传剑法":30},"weapons":[{"name":"左轮","damage":"1D10","range":15}]}""");
        var d = await AiLibrary.ExtractCard(ask, "原文", CardSource.Document);
        Assert.Equal((50, 55, 2), (d.Attrs[Attr.STR], d.Attrs[Attr.DEX], d.Attrs.Count));
        Assert.Equal((50, 30), (d.Skills["射击:手枪"], d.Skills["家传剑法"]));
        Assert.Null(d.Age);
        Assert.Null(d.Luck);
        Assert.Equal("15", d.Weapons.Single().Range);
    }

    [Fact]
    public async Task FailuresAreExplained()
    {
        Task<ChatResult> Stop(StopReason s) => Task.FromResult(new ChatResult("{", [], s));
        async Task<string> Fail(Ask ask) => (await Assert.ThrowsAsync<LlmException>(() => AiLibrary.AskJson(ask, "", "", v => v))).Message;
        Assert.Contains("连续 3 次", await Fail(Script("不会", "不会", "不会").Ask));
        Assert.Contains("拒绝", await Fail(_ => Stop(StopReason.Refusal)));
        Assert.Contains("截断", await Fail(_ => Stop(StopReason.Length)));
    }

    [Fact]
    public async Task IndexesLongModulesInBatches()
    {
        static string Part(string note) => $$"""{"npcs":[{"name":"陈四","note":"{{note}}"}],"scenes":[{"name":"{{note}}"}]}""";
        var (ask, seen) = Script(Part("守塔人"), Part("已失踪"));
        var r = await AiLibrary.IndexModule(ask, Retrieval.SplitChunks($"第一章 雾\n{new string('甲', 600)}\n第二章 塔\n{new string('乙', 600)}"), null, 800);
        Assert.Equal(2, seen.Count);
        Assert.Equal(new IndexItem("陈四", "守塔人 已失踪"), r.Npcs.Single());
        Assert.Equal(["守塔人", "已失踪"], r.Scenes.Select(x => x.Name));
    }

    [Fact]
    public void SamplesLoad()
    {
        var s = SampleSet.Load();
        Assert.Equal(2, s.Characters.Count);
        Assert.All(s.Characters, c => c.Validated());
        Assert.Equal(BookRole.Module, s.Module.Role);
        Assert.Contains("陈阿四", s.Module.Text);
    }
}
