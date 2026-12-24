using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>D&amp;D、赛博朋克与通用规则。期望值均按规则手算。</summary>
public class RpgTests
{
    private static Character Make(RuleSystem s, string cls, string origin = "", int level = 0, string name = "甲") => RpgChargen.Build(RpgChargen.Suggest(s, cls, origin, level) with { Name = name });
    private static Character Fighter(int level = 1) => Make(RuleSystem.Dnd5e, "战士", "人类", level);
    private static Character Solo(string name = "甲") => Make(RuleSystem.Cpred, "独狼", "东亚", 0, name);
    private static Character Free() => RpgChargen.Blank(RuleSystem.Custom, "甲") is var c ? c with { Rpg = c.Rpg! with { Stats = new() { ["力量"] = 3 }, Skills = new() { ["潜行"] = 60 }, Resources = [new("法力", 4, 6)] } } : null!;

    private sealed class Table
    {
        public required Session S { get; init; }
        public List<ChatRequest> Seen { get; } = [];
        public Status P1 => S.State.Status["p1"];
        public string Name => S.State.Seats[1].DisplayName;
        public Task<string> Act(string name, string args) => S.Act(name, (JsonObject)JsonNode.Parse(args.Replace("@", Name))!);
        public T Last<T>() where T : GameEvent => S.Log.OfType<T>().Last();
    }

    private static Table Play(Character me, int[] rolls, params ChatResult[] replies) => Play(me, rolls, new Library(null, []), replies);
    private static Table Play(Character me, int[] rolls, Library library, params ChatResult[] replies)
    {
        var used = 0;
        var last = 0;
        Table t = null!;
        t = new()
        {
            S = new(new()
            {
                System = me.System,
                Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Control = Control.Local, Character = me }, new() { Id = "p2", Name = "AI", Control = Control.Ai, Character = me with { Id = "b", Name = "乙" } }],
                Log = [], Library = library, Limits = _ => new(32000, 1000),
                Rng = sides => used < rolls.Length && rolls[used] <= sides ? rolls[used++] : throw new InvalidOperationException($"第 {used + 1} 次掷骰（D{sides}）没有给定点数"),
                Append = (items, by) => Task.FromResult<IReadOnlyList<GameEvent>>([.. items.Select(e => GameLog.Stamp(last++, e, by, e.Vis))]),
                Chat = (_, r, _, _) =>
                {
                    t.Seen.Add(r);
                    return Task.FromResult(replies[t.Seen.Count - 1]);
                },
            }),
        };
        return t;
    }

    // ---------- 数值 ----------

    [Fact]
    public void DndNumbers()
    {
        Assert.Equal([-5, -1, -1, 0, 0, 2, 5], new[] { 1, 8, 9, 10, 11, 15, 20 }.Select(RpgRules.Mod));
        Assert.Equal([2, 2, 3, 4, 5, 6], new[] { 1, 4, 5, 9, 13, 17 }.Select(RpgRules.Proficiency));
        Assert.Equal((27, 27, null), (RpgChargen.PointCost([15, 15, 15, 8, 8, 8]), RpgChargen.PointCost([15, 14, 13, 12, 10, 8]), RpgChargen.PointCost([16, 8, 8, 8, 8, 8])));

        var f = Fighter();
        Assert.Equal((16, 15, 14, 12, 18), (f.Rpg!.Stats["力量"], f.Rpg.Stats["体质"], f.Rpg.Stats["敏捷"], f.Hp, f.Rpg.Armor));
        Assert.Equal((5, "1D8+3"), (RpgRules.WeaponHit(f, f.Weapons[0]).Modifier, RpgRules.WeaponDamage(f, f.Weapons[0])));
        Assert.Equal((5, 2), (RpgRules.Resolve(f, "力量豁免").Modifier, RpgRules.Resolve(f, "敏捷豁免").Modifier));

        var five = Fighter(5);
        Assert.Equal((18, 44), (five.Rpg!.Stats["力量"], five.HpMax));
        Assert.Contains(new RpgResource("动作如潮", 1, 1, RestKind.Short), five.Rpg.Resources);

        static string Slots(string cls) => string.Join(' ', Make(RuleSystem.Dnd5e, cls, "人类", 5).Rpg!.Resources.Where(x => x.Name.Contains("法术位")).Select(x => $"{x.Name[0]}:{x.Max}"));
        Assert.Equal(("1:4 2:3 3:2", "1:4 2:2", "3:2"), (Slots("法师"), Slots("圣武士"), Slots("邪术师")));
    }

    [Fact]
    public void LevelUpMatchesBuildingAtThatLevel()
    {
        foreach (var cls in RpgSystem.Of(RuleSystem.Dnd5e).Classes)
        {
            var c = Make(RuleSystem.Dnd5e, cls.Name, "丘陵矮人");
            for (var level = 2; level <= 20; level++)
            {
                var before = c.HpMax;
                (c, _) = RpgChargen.LevelUp(c);
                Assert.Equal(before + cls.Hd / 2 + 1 + 1 + RpgRules.Mod(c.Rpg!.Stats["体质"]), c.HpMax);
            }
            // 升级不改属性，取决于属性的资源除外
            var direct = Make(RuleSystem.Dnd5e, cls.Name, "丘陵矮人", 20);
            var fixedOnes = cls.Resources.Where(x => x.Stat is not null).Select(x => x.Name).ToList();
            Assert.Equal(direct.Rpg!.Resources.Where(x => !fixedOnes.Contains(x.Name)).Select(x => (x.Name, x.Max)), c.Rpg!.Resources.Where(x => !fixedOnes.Contains(x.Name)).Select(x => (x.Name, x.Max)));
            c.Validated();
        }
    }

    [Fact]
    public void EveryClassAndOriginBuildsAValidCard()
    {
        foreach (var s in new[] { RuleSystem.Dnd5e, RuleSystem.Cpred })
            foreach (var cls in RpgSystem.Of(s).Classes)
                foreach (var o in RpgSystem.Of(s).Origins)
                {
                    var x = RpgChargen.Suggest(s, cls.Name, o.Name);
                    Assert.Empty(RpgChargen.Check(x));
                    var c = RpgChargen.Build(x).Validated();
                    foreach (var w in c.Weapons) Dice.Range(RpgRules.WeaponDamage(c, w));
                    // 离谱的选择也要能修成合规
                    var wild = x with { Stats = x.Stats.ToDictionary(p => p.Key, _ => 99), Skills = new() { ["不存在"] = 5, [x.Skills.Keys.First()] = 99 }, Weapons = ["烧火棍"], Armor = "纸甲", Level = 99 };
                    Assert.NotEmpty(RpgChargen.Check(wild));
                    Assert.Empty(RpgChargen.Check(RpgChargen.Fit(wild)));
                    Assert.Empty(RpgChargen.Check(RpgChargen.Fit(new() { System = s, Class = cls.Name })));
                }
    }

    [Fact]
    public void CyberpunkNumbers()
    {
        var c = Solo();
        var r = c.Rpg!;
        Assert.Equal((8, 7, 7, 45, 5, 11, 11), (r.Stats["反应"], r.Stats["体格"], r.Stats["意志"], c.HpMax, c.Luck, r.Armor, r.HeadArmor));
        Assert.Equal((62, 86), (r.Stats.Values.Sum(), RpgChargen.SkillCost(RuleSystem.Cpred, r.Skills)));
        Assert.Equal(14, RpgRules.WeaponHit(c, c.Weapons[0]).Modifier);
        var hurt = Status.Initial(c) with { Hp = 22, MajorWound = true };
        Assert.Equal(12, RpgRules.WeaponHit(c, c.Weapons[0], hurt).Modifier);
        // 45 点生命的重伤线是 23：22 算重伤，23 不算
        Assert.True(RpgRules.Hurt(c, Status.Initial(c), 23, new() { IgnoreArmor = true }).Set.MajorWound);
        Assert.False(RpgRules.Hurt(c, Status.Initial(c), 22, new() { IgnoreArmor = true }).Set.MajorWound);
    }

    // ---------- 动作 ----------

    [Fact]
    public async Task DndCombat()
    {
        var t = Play(Fighter(), [20, 5, 6, 14, 4, 13, 1, 20, 1]);
        Assert.Contains("造成 14 点伤害", await t.Act("attack", """{"character":"@","weapon":"长剑","target":"地精","target_ac":13}"""));
        await t.Act("npc_attack", """{"character":"@","npc":"地精","attack":"弯刀","to_hit":4,"damage":"1D6+2"}""");
        Assert.Equal(6, t.P1.Hp);
        Assert.Contains("没有命中", await t.Act("npc_attack", """{"character":"@","npc":"地精","attack":"弯刀","to_hit":4,"damage":"1D6+2"}"""));
        await t.Act("apply_damage", """{"character":"@","damage":"31","half":true}""");
        Assert.Equal((0, LifeState.Dying), (t.P1.Hp, t.P1.Life));
        await t.Act("death_save", """{"character":"@"}""");
        Assert.Equal(2, t.P1.Rpg!.DeathFails);
        await t.Act("death_save", """{"character":"@"}""");
        Assert.Equal((1, LifeState.Ok, 0), (t.P1.Hp, t.P1.Life, t.P1.Rpg!.DeathFails));
        // 短休花一颗生命骰：1D10 掷 1，体质 +2；满血的乙不消耗
        await t.Act("rest", """{"kind":"short","hit_dice":1}""");
        Assert.Equal((4, 0, 1), (t.P1.Hp, t.P1.Rpg!.Resources[RpgRules.HitDice], t.S.State.Status["p2"].Rpg!.Resources[RpgRules.HitDice]));
        await t.Act("update_status", """{"character":"@","hp":3,"temp_hp":5,"resources":{"回气":-1},"add_items":["钥匙"]}""");
        Assert.Equal((7, 5, 0, "钥匙"), (t.P1.Hp, t.P1.Rpg!.TempHp, t.P1.Rpg.Resources["回气"], t.P1.Items[^1]));
        await Assert.ThrowsAsync<CocException>(() => t.Act("update_status", """{"character":"@","resources":{"回气":-1}}"""));
        await t.Act("apply_damage", """{"character":"@","damage":"6"}""");
        Assert.Equal((6, 0), (t.P1.Hp, t.P1.Rpg!.TempHp));
        await t.Act("rest", """{"kind":"long"}""");
        Assert.Equal((12, 1), (t.P1.Hp, t.P1.Rpg!.Resources["回气"]));
        // 溢出伤害达到生命上限，当场死亡
        await t.Act("apply_damage", """{"character":"@","damage":"24"}""");
        Assert.Equal(LifeState.Dead, t.P1.Life);
    }

    [Fact]
    public async Task DndChecks()
    {
        var t = Play(Fighter(), [4, 17, 17, 4, 9, 12, 10]);
        Assert.Contains("成功", await t.Act("request_check", """{"character":"@","name":"运动","dc":20,"advantage":1}"""));
        Assert.Equal((17, 22), (t.Last<TestEvent>().Result.Kept, t.Last<TestEvent>().Result.Total));
        await t.Act("request_check", """{"character":"@","name":"dex 豁免","dc":10,"advantage":-1,"hidden":true}""");
        Assert.Equal((4, 6, Outcome.Fail, "敏捷豁免"), (t.Last<TestEvent>().Result.Kept, t.Last<TestEvent>().Result.Total, t.Last<TestEvent>().Result.Outcome, t.Last<TestEvent>().SkillName));
        Assert.DoesNotContain(GameLog.ForDevice(t.S.Log, "p1"), e => e is TestEvent { SkillName: "敏捷豁免" });
        // 9+3 对 12+0
        Assert.Contains("平手", await t.Act("opposed_check", """{"character":"@","name":"力量","npc":"食人魔","npc_name":"力量","npc_modifier":0}"""));
        Assert.Contains("敏捷豁免", (await Assert.ThrowsAsync<CocException>(() => t.Act("request_check", """{"character":"@","name":"侦探直觉","dc":10}"""))).Message.Replace("属性有", "敏捷豁免"));
        await Assert.ThrowsAsync<CocException>(() => t.Act("san_check", """{"investigator":"@","loss":"0/1"}"""));
        await t.Act("request_check", """{"character":"@","name":"察觉"}""");
        Assert.Equal(Outcome.None, t.Last<TestEvent>().Result.Outcome);
    }

    [Fact]
    public async Task CyberpunkCombat()
    {
        // 1 再掷 4：1-4+14=11；5+14=19 平手算失败；10 再掷 6：30
        var t = Play(Solo(), [1, 4, 5, 10, 6, 6, 6, 1, 1, 1, 2, 7, 5, 5, 4, 5, 6, 6]);
        const string shoot = """{"character":"@","weapon":"突击步枪","target":"安保","dv":DV,"target_sp":11}""";
        Assert.Contains("没有命中", await t.Act("attack", shoot.Replace("DV", "15")));
        Assert.Contains("没有命中", await t.Act("attack", shoot.Replace("DV", "19")));
        var hit = await t.Act("attack", shoot.Replace("DV", "15"));
        Assert.Contains("实际失去 9 点生命", hit);
        Assert.Contains("重创", hit);
        // 闪避 14+2=16，对方 10+7=17 命中；14 点伤害减 11 护甲
        await t.Act("npc_attack", """{"character":"@","npc":"安保","attack":"手枪","base":10,"damage":"3D6"}""");
        Assert.Equal((42, 1), (t.P1.Hp, t.P1.Rpg!.ArmorLost));
        // 隐匿 8+2=10，加 3 点幸运，掷 5 = 18
        await t.Act("request_check", """{"character":"@","name":"隐匿","dv":17,"luck":3}""");
        Assert.Equal((18, Outcome.Success, 2, 3), (t.Last<TestEvent>().Result.Total, t.Last<TestEvent>().Result.Outcome, t.P1.Luck, t.Last<TestEvent>().LuckSpent));
        await Assert.ThrowsAsync<CocException>(() => t.Act("request_check", """{"character":"@","name":"隐匿","dv":17,"luck":3}"""));
        await t.Act("apply_damage", """{"character":"@","damage":"30","ignore_armor":true}""");
        Assert.Equal((12, true), (t.P1.Hp, t.P1.MajorWound));
        await t.Act("apply_damage", """{"character":"@","damage":"30"}""");
        Assert.Equal((0, LifeState.Dying), (t.P1.Hp, t.P1.Life));
        Assert.Contains("仍然濒死", await t.Act("death_save", """{"character":"@"}"""));
        // 第二次有 +1 减值：6+1 不低于体格 7
        Assert.Contains("死亡", await t.Act("death_save", """{"character":"@"}"""));
        Assert.Equal(LifeState.Dead, t.P1.Life);
    }

    [Fact]
    public async Task CustomRules()
    {
        var t = Play(Free(), [45, 61, 12, 3]);
        Assert.Contains("成功", await t.Act("request_check", """{"character":"@","name":"潜行","dice":"1D100","compare":"at_most"}"""));
        Assert.Contains("失败", await t.Act("request_check", """{"character":"@","name":"潜行","dice":"1D100","compare":"at_most"}"""));
        await t.Act("request_check", """{"character":"@","name":"力量","dice":"1D20","target":15}""");
        Assert.Equal((15, Outcome.Success), (t.Last<TestEvent>().Result.Total, t.Last<TestEvent>().Result.Outcome));
        await t.Act("apply_damage", """{"character":"@","damage":"1D6+2","armor":1}""");
        Assert.Equal(6, t.P1.Hp);
        await t.Act("update_status", """{"character":"@","resources":{"法力":-3}}""");
        await t.Act("apply_damage", """{"character":"@","damage":"9"}""");
        Assert.Equal((0, LifeState.Unconscious), (t.P1.Hp, t.P1.Life));
        await t.Act("rest", "{}");
        Assert.Equal((10, LifeState.Ok, 6), (t.P1.Hp, t.P1.Life, t.P1.Rpg!.Resources["法力"]));
    }

    [Fact]
    public async Task InitiativeAndDyingTurns()
    {
        // 甲 5+2，乙 18+2，地精 10+2
        var t = Play(Fighter(), [5, 18, 10]);
        Assert.Contains("乙(20) → 地精(12) → 甲(7)", await t.Act("combat", """{"action":"start","npcs":[{"name":"地精","initiative":2}]}"""));
        await t.Act("apply_damage", """{"character":"@","damage":"12"}""");
        await t.Act("combat", """{"action":"next"}""");
        Assert.Contains("death_save", await t.Act("combat", """{"action":"next"}"""));
    }

    // ---------- 规则书 ----------

    [Fact]
    public async Task RuleBookDrivesTheGame()
    {
        var book = RulePack.Sample();
        var me = book.Sheet!.NewCard("甲");
        Assert.Equal((12, 1, 0, 3), (me.HpMax, me.Rpg!.Stats["体魄"], me.Rpg.Skills["搏斗"], me.Rpg.Resources.Single().Max));
        me.Validated();
        ChatResult Tool(string name, JsonObject args) => new("", [new("c", name, args)], StopReason.Tool);
        ChatResult Say(string text) => new(text, [], StopReason.End);
        var t = Play(me, [4, 4, 1, 2, 6, 5], new Library(null, [book]), Tool("lookup_rules", new() { ["query"] = "灯油 重掷" }), Tool("request_check", new() { ["character"] = "甲", ["name"] = "体魄" }), Say("门开了。"), Say("书里写着目标为 8。"));
        await t.S.KpTurn();
        Assert.Contains("以规则书为准", t.Seen[0].System);
        Assert.Contains("总值正好是 7 时", t.Seen[0].System);
        Assert.Contains(t.Seen[0].Tools!, x => x.Name == "lookup_rules");
        Assert.Contains("必须接受新的结果", ((ToolMessage)t.Seen[1].Messages[^1]).Content);
        // 模型没有指明骰子和目标，按规则书：2D6 = 8，加体魄 1
        var r = t.Last<TestEvent>().Result;
        Assert.Equal(("2D6", 9, 8, Outcome.Success), (r.Dice, r.Total, r.Target, r.Outcome));
        await t.Act("npc_check", """{"npc":"狼","name":"扑咬","value":1}""");
        Assert.Equal((4, Outcome.Fail), (t.Last<TestEvent>().Result.Total, t.Last<TestEvent>().Result.Outcome));
        // 指明了就按指明的
        await t.Act("request_check", """{"character":"@","name":"体魄","dice":"1D20","target":7}""");
        Assert.Equal(("1D20", 7, 7), (t.Last<TestEvent>().Result.Dice, t.Last<TestEvent>().Result.Total, t.Last<TestEvent>().Result.Target));
        await t.S.Ask("目标是多少？");
        Assert.Contains(t.Seen[3].Tools!, x => x.Name == "lookup_rules");
        // 没有选规则书时不给查阅工具
        var plain = Play(Free(), [], Say("开场。"));
        await plain.S.KpTurn();
        Assert.DoesNotContain(plain.Seen[0].Tools!, x => x.Name == "lookup_rules");
        Assert.DoesNotContain("# 规则书", plain.Seen[0].System);
    }

    [Fact]
    public void LongRuleBookIsNotSentWhole()
    {
        var pages = string.Join('\n', Enumerable.Range(1, 400).Select(i => $"# 条目{i}\n{string.Concat(Enumerable.Repeat($"第{i}号条文写明了一种情况。", 20))}"));
        var book = new Book { Id = "r", Role = BookRole.Rules, Title = "大书", Text = pages, Sheet = new() { Dice = "1D100", Low = true, Summary = "摘要在此" } };
        var lib = new Library(null, [book]);
        var s = GameLog.Replay([new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "我", Control = Control.Local, Character = Free() }], []);
        var limits = new Limits(16000, 2000);
        var q = Prompts.Kp(s, lib, "", limits, null, RuleSystem.Custom);
        Assert.Contains("摘要在此", q.System);
        Assert.Contains("条目12、条目13", q.System);
        Assert.DoesNotContain("第300号条文", q.System);
        Assert.True(Retrieval.EstimateTokens(q.System + string.Concat(q.Messages.OfType<UserMessage>().Select(m => m.Content))) < 16000 * 0.6);
        Assert.Contains("第300号条文", lib.SearchRules("条目300 第300号条文"));
        // 其他规则也能附加规则书；AI 队友看不到
        Assert.Contains("摘要在此", Prompts.Kp(s, lib, "", limits).System);
        Assert.DoesNotContain("摘要在此", Prompts.Player(s.Seats, [], "p1", limits, RuleSystem.Custom).System);
    }

    [Fact]
    public async Task AiReadsRuleBooks()
    {
        var book = RulePack.Sample() with { Sheet = null };
        var (ask, seen) = Script("""{"dice":"两颗骰子","summary":"x"}""", """{"dice":"2d6","low":false,"target":8,"hp":12,"stats":{"体魄":1},"skills":{"搏斗":0},"resources":[{"name":"灯油","max":3,"rest":"long"}],"summary":"掷 2D6"}""");
        var sheet = await AiLibrary.ReadRules(ask, book);
        Assert.Equal(("2D6", 8, 12, 1, 0, new RpgResource("灯油", 3, 3, RestKind.Long)), (sheet.Dice, sheet.Target, sheet.Hp, sheet.Stats["体魄"], sheet.Skills["搏斗"], sheet.Resources[0]));
        Assert.Equal(2, seen.Count);
        (ask, seen) = Script("""{"name":"阿灯","hp":13,"stats":{"体魄":2}}""");
        var (c, notes) = await AiLibrary.CreateCard(ask, new() { System = RuleSystem.Custom, Rules = book with { Sheet = sheet } });
        Assert.Equal((13, 2, 0, "灯油"), (c.HpMax, c.Rpg!.Stats["体魄"], c.Rpg.Skills["搏斗"], c.Rpg.Resources[0].Name));
        Assert.Contains("单项最高 3", ((UserMessage)seen[0].Messages[0]).Content);
        Assert.Contains("灯火轻规则", notes[0]);
        await Assert.ThrowsAsync<CocException>(() => AiLibrary.ReadRules(ask, new() { Id = "x", Role = BookRole.Rules }));
    }

    [Fact]
    public Task RuleBooksTravel() => Pump.Run(async () =>
    {
        var dir = Path.Combine(AppContext.BaseDirectory, "rules-" + Guid.NewGuid().ToString("N"));
        try
        {
            using var store = new Store(Path.Combine(dir, "a.db"));
            var book = RulePack.Sample();
            store.Save(book);
            store.Save(new Game
            {
                Id = "g", Title = "灯下", System = RuleSystem.Custom, BookIds = [book.Id],
                Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p2", Name = "空位", Control = Control.Remote, Character = book.Sheet!.NewCard("丙") }],
            });
            Assert.Contains("灯下", Assert.Throws<CocException>(() => store.DeleteBook(book.Id)).Message);
            using var host = new HostTable(new(store, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets())), "g");
            Assert.Equal("2D6", host.DefaultCheck?.Dice);
            host.OpenRoom(0);
            using var g = new RoomGuest(new("127.0.0.1", host.RoomPort, host.RoomSave!.Code, "小李"), TimeSpan.FromMilliseconds(20));
            await Pump.Until(() => host.Joins.Count > 0, "加入请求");
            host.Joins[0].Reply(true);
            await Pump.Until(() => g.Status == GuestStatus.Lobby, "选座");
            g.Sit("p2", null);
            await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
            // 加入者得到检定骰，但拿不到书的内容
            Assert.Equal(new CheckExtra(Dice: "2D6"), g.DefaultCheck);
            Assert.DoesNotContain("灯油回满", Json.Write(g.Log) + Json.Write(g.Seats));
            await host.CloseRoom();

            using var copy = new Store(Path.Combine(dir, "b.db"));
            Backup.Import(copy, Backup.Export(store, "g"));
            Assert.Equal(Json.Write(book), Json.Write(copy.Book(copy.Game("g")!.BookIds.Single())));
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    });

    [Fact]
    public void RuleBooksImport()
    {
        byte[] Bytes(string s) => System.Text.Encoding.UTF8.GetBytes(s);
        var plain = Importer.Book("家规.md", Bytes("# 检定\n掷 1D12"), BookRole.Rules);
        Assert.Equal((BookRole.Rules, "家规", null), (plain.Role, plain.Title, plain.Sheet));
        // 规则包从别的入口导入也认得
        var sample = RulePack.Sample();
        var again = Importer.Book("a.json", Bytes(RulePack.Write(sample)), BookRole.Module);
        Assert.Equal((BookRole.Rules, sample.Title, RuleSystem.Custom, sample.Text), (again.Role, again.Title, again.System, again.Text));
        Assert.Equal(Json.Write(sample.Sheet), Json.Write(again.Sheet));
        // 使用说明里的例子必须真能导入
        var root = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(root, "README.md"))) root = Path.GetDirectoryName(root)!;
        var guide = File.ReadAllText(Path.Combine(root, "README.md")).Split("```json")[1].Split("```")[0];
        var example = Importer.Book("b.json", Bytes(guide), BookRole.Rules);
        Assert.Equal((RuleSystem.Custom, "2D6", 8, 12), (example.System, example.Sheet!.Dice, example.Sheet.Target, example.Sheet.Hp));
        Assert.Equal(new RpgResource("灯油", 3, 3, RestKind.Long), example.Sheet.Resources.Single());
        Assert.StartsWith("# 检定\n", example.Text);
        // 旧存档里没有 sheet 与 rules
        Assert.Null(Json.Read<Book>("""{"id":"m","role":"module","kind":"text","title":"旧","text":"a","entries":[],"createdAt":1}""").Sheet);
    }

    [Fact]
    public void ResourcesMayOmitNumbers() => Assert.Equal(new RpgResource("灯油", 0, 0), Json.Read<RpgResource>("""{"name":"灯油"}"""));

    // ---------- 提示词 ----------

    [Fact]
    public async Task PromptsFollowTheSystem()
    {
        var tool = new ChatResult("", [new("c", "request_check", new() { ["character"] = "甲", ["name"] = "察觉", ["dc"] = 10 })], StopReason.Tool);
        foreach (var (card, mark) in new[] { (Fighter(), "地下城主"), (Solo(), "赛博朋克"), (Free(), "通用规则") })
        {
            var t = Play(card, [15], card.System == RuleSystem.Dnd5e ? [tool, new("门开了。", [], StopReason.End), new("他拔剑。", [], StopReason.End)] : [new("门开了。", [], StopReason.End), new("他拔剑。", [], StopReason.End)]);
            await t.S.KpTurn();
            await t.S.PlayerTurn("p2");
            Assert.Contains(mark, t.Seen[0].System);
            Assert.Equal(Actions.ToolsFor(card.System).Length, t.Seen[0].Tools!.Count(x => x.Name != "lookup_module" && x.Name != "lookup_lore") + Actions.ToolsFor(card.System).Count(x => x.Name is "lookup_module" or "lookup_lore"));
            var all = string.Join('\n', t.Seen.Select(r => r.System + string.Concat(r.Messages.OfType<UserMessage>().Select(m => m.Content))));
            Assert.DoesNotContain("调查员", all);
            Assert.DoesNotContain("克苏鲁", all);
            Assert.DoesNotContain("理智", all);
        }
    }

    // ---------- AI 车卡、整理与导入 ----------

    private static (Ask Ask, List<ChatRequest> Seen) Script(params string[] replies)
    {
        var seen = new List<ChatRequest>();
        return (r =>
        {
            seen.Add(r);
            return Task.FromResult(new ChatResult(replies[seen.Count - 1], [], StopReason.End));
        }, seen);
    }

    [Fact]
    public async Task AiCreatesCards()
    {
        const string who = """{"name":"凯","age":30,"gender":"男","class":"战士","origin":"人类","backstory":"退役士兵","items":["旧勋章"]}""";
        var (ask, seen) = Script(who.Replace("战士", "忍者"), who,
            """{"stats":{"力量":18},"skills":{"运动":1},"weapons":["长剑"],"armor":"链甲"}""",
            """{"stats":{"STR":15,"DEX":14,"CON":13,"INT":8,"WIS":12,"CHA":10},"skills":{"运动":1,"察觉":1},"weapons":["长剑"],"armor":"链甲","shield":true,"features":"战斗风格：防御"}""");
        var (c, _) = await AiLibrary.CreateCard(ask, new() { System = RuleSystem.Dnd5e, Level = 3 });
        Assert.Equal((RuleSystem.Dnd5e, "战士", 3, 16, 15, 18, "旧勋章"), (c.System, c.Occupation, c.Rpg!.Level, c.Rpg.Stats["力量"], c.Rpg.Stats["敏捷"], c.Rpg.Armor, c.Items[^1]));
        Assert.Contains("战斗风格", c.Rpg.Features);
        Assert.Contains("各用一次", ((UserMessage)seen[3].Messages[^1]).Content);

        var bad = """{"stats":{"反应":8,"体格":8},"skills":{"手枪":6},"weapons":["重型手枪"],"armor":"凯夫拉"}""";
        (ask, _) = Script(who.Replace("战士", "独狼").Replace("人类", "东亚"), bad, bad, bad);
        var (d, notes) = await AiLibrary.CreateCard(ask, new() { System = RuleSystem.Cpred });
        Assert.Contains(notes, n => n.Contains("由程序按它的意图调整"));
        Assert.Equal((62, 86, 6), (d.Rpg!.Stats.Values.Sum(), RpgChargen.SkillCost(RuleSystem.Cpred, d.Rpg.Skills), d.Rpg.Skills["手枪"]));

        (ask, _) = Script("""{"name":"阿树","level":2,"hp":14,"stats":{"体魄":4},"skills":{"射击":2},"weapons":[{"name":"猎枪","skill":"射击","damage":"2D6"}],"resources":[{"name":"法力","max":5,"rest":"long"}]}""");
        var (e, _) = await AiLibrary.CreateCard(ask, new() { System = RuleSystem.Custom });
        Assert.Equal((14, 4, 2, new RpgResource("法力", 5, 5, RestKind.Long)), (e.HpMax, e.Rpg!.Stats["体魄"], e.Rpg.Skills["射击"], e.Rpg.Resources[0]));
        foreach (var x in new[] { c, d, e }) x.Validated();
    }

    [Fact]
    public async Task AiExtractsCards()
    {
        var (ask, _) = Script("""{"name":"莉娅","class":"游荡者","level":3,"hp":21,"armor":15,"stats":{"DEX":17},"skills":{"潜行":2,"巧手":1},"saves":["DEX","INT"],"weapons":[{"name":"刺剑","skill":"灵巧","damage":"1D8"}]}""");
        var x = await AiLibrary.ExtractRpgCard(ask, RuleSystem.Dnd5e, "原文", CardSource.Document);
        var c = x.Character.Validated();
        Assert.Equal((17, 10, 7, 5, 15), (c.Rpg!.Stats["敏捷"], c.Rpg.Stats["力量"], RpgRules.Resolve(c, "隐匿").Modifier, RpgRules.Resolve(c, "敏捷豁免").Modifier, c.Rpg.Armor));
        Assert.Equal(3, c.Rpg.Resources.Single(r => r.Name == RpgRules.HitDice).Max);
    }

    [Fact]
    public void ParsesText()
    {
        var x = RpgText.Parse(RuleSystem.Dnd5e, "姓名：莉娅\n种族：高等精灵 职业：游荡者3\n力量 8（-1） 敏捷 17（+3） 体质 14(+2) 智力 13 感知 12 魅力 10\n生命值 21/24 护甲等级 15\n敏捷豁免 +5 力量豁免 -1\n隐匿 +7 察觉 +3 运动 -1\n刺剑 1D8+3");
        var c = x.Character.Validated();
        Assert.Empty(x.Warnings);
        Assert.False(x.NeedsAi);
        Assert.Equal(("莉娅", "游荡者", "高等精灵", 3, 21, 24, 15), (c.Name, c.Occupation, c.Rpg!.Origin, c.Rpg.Level, c.Hp, c.HpMax!.Value, c.Rpg.Armor));
        Assert.Equal((2, 1, false), (c.Rpg.Skills["隐匿"], c.Rpg.Skills["察觉"], c.Rpg.Skills.ContainsKey("运动")));
        Assert.Equal(["敏捷"], c.Rpg.Saves);

        x = RpgText.Parse(RuleSystem.Cpred, "名字: Nix 职业: 网行者 INT 8 REF 6 DEX 6 TECH 7 COOL 5 WILL 6 LUCK 5 MOVE 6 BODY 5 EMP 6 HP 40/40 手枪 6 语言:日语 4 护甲 7");
        c = x.Character.Validated();
        Assert.Equal((40, 5, 7, 7, 60, 12), (c.HpMax, c.Luck, c.Rpg!.Armor, c.Rpg.HeadArmor, c.Rpg.Resources[0].Max, RpgRules.Resolve(c, "手枪").Modifier));
        Assert.Equal(4, c.Rpg.Skills["语言:日语"]);
        Assert.True(RpgText.Parse(RuleSystem.Cpred, "随便写写").NeedsAi);
    }

    [Fact]
    public void SamplesLoad()
    {
        foreach (var s in new[] { RuleSystem.Dnd5e, RuleSystem.Cpred })
        {
            var x = SampleSet.Load(s);
            Assert.Equal(2, x.Characters.Count);
            Assert.All(x.Characters, c => Assert.Equal(s, c.Validated().System));
            Assert.Equal(s, x.Module.System);
            Assert.True(x.Module.Text.Length > 1000);
        }
    }

    [Fact]
    public void SettlingKeepsResources()
    {
        var c = Fighter(5);
        var s = Status.Initial(c) with { Hp = 9, Items = ["绳子"], Rpg = new() { Resources = new() { [RpgRules.HitDice] = 2 } } };
        var next = Sheet.Settle(c, s).Character.Validated();
        Assert.Equal((9, "绳子", 2, 1), (next.Hp, next.Items.Single(), next.Rpg!.Resources[0].Cur, next.Rpg.Resources[1].Cur));
    }

    // ---------- 联机与备份 ----------

    [Fact]
    public Task LanAndBackup() => Pump.Run(async () =>
    {
        var dir = Path.Combine(AppContext.BaseDirectory, "rpg-" + Guid.NewGuid().ToString("N"));
        try
        {
            using var store = new Store(Path.Combine(dir, "a.db"));
            store.InstallSamples(RuleSystem.Cpred);
            store.InstallSamples(RuleSystem.Cpred);
            Assert.Equal(2, store.Characters().Count);
            var services = new Services(store, new MemorySecrets(), new(new MockLlm((_, _) => new("好。")), new MemorySecrets()));
            services.SetPrefs(new() { ManualRoll = true });
            var mine = Solo("乙") with { Backstory = "SECRET_STORY" };
            store.Save(new Game
            {
                Id = "g", Title = "夜班", System = RuleSystem.Cpred,
                Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Local }, new() { Id = "p1", Name = "我", Character = mine with { Rpg = mine.Rpg! with { Features = "SECRET_CHROME" } } }, new() { Id = "p2", Name = "空位", Control = Control.Remote }],
            });
            using var host = new HostTable(services, "g");
            host.OpenRoom(0);
            using var g = new RoomGuest(new("127.0.0.1", host.RoomPort, host.RoomSave!.Code, "小李"), TimeSpan.FromMilliseconds(20));
            var errors = new List<string>();
            g.Failed += errors.Add;
            await Pump.Until(() => host.Joins.Count > 0, "加入请求");
            host.Joins[0].Reply(true);
            await Pump.Until(() => g.Status == GuestStatus.Lobby, "选座");
            Assert.Equal(RuleSystem.Cpred, g.System);
            g.Sit("p2", Fighter());
            await Pump.Until(() => errors.Count == 1, "规则不符的提示");
            Assert.Contains("赛博朋克", errors[0]);
            g.Sit("p2", Solo("丙"));
            await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");
            Assert.DoesNotMatch("SECRET_STORY|SECRET_CHROME", Json.Write(g.Seats));
            g.Act(new CheckMsg("隐匿", new(Luck: 2)));
            await Pump.Until(() => g.Gates.Count > 0, "由加入者掷骰");
            g.Answer(g.Gates[0].Id, true);
            await Pump.Until(() => g.Log.OfType<TestEvent>().Any(), "检定同步");
            Assert.Equal(2, g.Log.OfType<TestEvent>().Single().LuckSpent);
            await Pump.Until(() => GameLog.Replay(g.Seats, [.. g.Log]).Status["p2"].Luck == 3, "幸运同步");
            await host.CloseRoom();

            using var copy = new Store(Path.Combine(dir, "b.db"));
            Backup.Import(copy, Backup.Export(store));
            Assert.Equal(RuleSystem.Cpred, copy.Game("g")!.System);
            Assert.Equal(Json.Write(store.Log("g")), Json.Write(copy.Log("g")));
            Assert.Equal(0, Backup.Import(copy, Backup.Export(store)).Added + Backup.Import(copy, Backup.Export(store)).Copied);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    });
}
