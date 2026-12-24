using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;

namespace AiCoc.Tests;

/// <summary>生成 shared/spec/rpg.json 所用的输入，两端都按它的结果核对。</summary>
internal static class RpgCases
{
    public static IEnumerable<(string Fn, object? In, int Seed)> All()
    {
        var seed = 0;
        var list = new List<(string, object?, int)>();
        void Add(string fn, object? input) => list.Add((fn, input, ++seed));
        const RuleSystem dnd = RuleSystem.Dnd5e, cp = RuleSystem.Cpred, free = RuleSystem.Custom;
        var cards = new List<Character>();
        foreach (var s in new[] { dnd, cp })
        {
            var def = RpgSystem.Of(s);
            for (var i = 0; i < def.Classes.Length; i++)
            {
                var (cls, origin, level) = (def.Classes[i].Name, def.Origins[i % def.Origins.Length].Name, s == dnd ? i * 3 % 20 + 1 : i % 10 + 1);
                Add("rpgSuggest", new { system = s, @class = cls, origin, level });
                var x = RpgChargen.Suggest(s, cls, origin, level) with { Name = $" 角色{i} " };
                Add("rpgBuild", x);
                cards.Add(RpgChargen.Build(x) with { Id = $"c{cards.Count}" });
                Add("rpgFit", x with { Stats = def.Stats.Select((k, n) => (k, (n * 5 + i) % 12)).ToDictionary(p => p.k, p => p.Item2), Skills = def.Skills.Keys.Skip(i).Take(12).Select((k, n) => (k, n % 9 + 1)).ToDictionary(p => p.k, p => p.Item2), Armor = "纸甲", Weapons = ["烧火棍"], Level = 40 });
                Add("rpgCheck", x with { Stats = def.Stats.ToDictionary(k => k, _ => 25), Skills = def.Skills.Keys.Take(i).ToDictionary(k => k, _ => 7), Weapons = ["烧火棍"], Armor = i % 2 == 0 ? "纸甲" : x.Armor, Level = 0 });
                Add("rpgCheck", x);
            }
            Add("rpgCheck", new RpgSpec { System = s, Class = "厨师" });
            Add("rpgCheck", new RpgSpec { System = s, Class = def.Classes[0].Name, Origin = "火星人" });
            Add("rpgFit", new RpgSpec { System = s, Class = def.Classes[1].Name });
            Add("rpgSuggest", new { system = s, @class = "厨师" });
        }
        Add("rpgFit", RpgChargen.Suggest(cp, "独狼") with { Skills = new() { ["语言:日语"] = 6, ["语言:英语"] = 4, ["科学:化学"] = 3, ["手枪"] = 6 } });

        var fighter = cards.First(c => c.Occupation == "战士");
        var wizard = cards.First(c => c.Occupation == "法师");
        var warlock = cards.First(c => c.Occupation == "邪术师");
        var solo = cards.First(c => c.Occupation == "独狼");
        var tech = cards.First(c => c.Occupation == "技师");
        var blank = RpgChargen.Blank(free, "自由") with { Id = "f" };
        blank = blank with { Rpg = blank.Rpg! with { Stats = new() { ["力量"] = 3, ["先攻"] = 2 }, Skills = new() { ["潜行"] = 60 }, Armor = 1, Resources = [new("法力", 4, 6), new("运气", 1, 3, RestKind.Short)] } };
        foreach (var c in new[] { fighter, wizard, warlock, cards[0], cards[7], cards[7] with { Occupation = "厨师" }, solo, wizard with { Rpg = wizard.Rpg! with { Level = 20 } } }) Add("rpgLevelUp", c);

        foreach (var x in new int[][] { [15, 14, 13, 12, 10, 8], [15, 15, 15, 8, 8, 8], [16, 8, 8, 8, 8, 8], [7, 8, 8, 8, 8, 8] }) Add("rpgPointCost", x);
        for (var i = 0; i < 4; i++) Add("rpgRollScores", null);
        foreach (var (s, names) in new[] { (dnd, new[] { " str ", "Dex 豁免", "潜行检定", "察 觉", "洞察" }), (cp, ["body", "潜行", "语言：日语", "步枪"]), (free, ["ｓｔｒ", "力量 检定"]) })
            foreach (var name in names) Add("rpgCanonical", new { system = s, name });

        foreach (var name in new[] { "力量", "dex", "先攻", "敏捷豁免", "感知豁免", "幸运豁免", "运动", "奥秘", "盗贼工具", "" }) Add("rpgResolve", new { character = fighter with { Rpg = fighter.Rpg! with { Skills = new(fighter.Rpg.Skills) { ["盗贼工具"] = 2 } } }, name, status = (Status?)null });
        var hurt = Status.Initial(solo) with { Hp = 5, MajorWound = true };
        foreach (var name in new[] { "反应", "手枪", "步枪", "语言:日语", "飞剑", "幸运" })
        {
            Add("rpgResolve", new { character = solo, name, status = (Status?)null });
            Add("rpgResolve", new { character = solo, name, status = name == "手枪" ? hurt with { Hp = 0, Life = LifeState.Dying } : hurt });
        }
        foreach (var name in new[] { "力量", "潜行", "没有的" }) Add("rpgResolve", new { character = blank, name, status = (Status?)null });
        foreach (var (skill, damage) in new[] { ("力量", "1D8"), ("灵巧+1", "1d6"), ("敏捷 + 2", "1D6+敏捷"), ("", "2D6-1"), ("感知", ""), ("飞剑", "1D4"), ("力量", "1D4+力量+1") }) Add("rpgWeapon", new { character = fighter, weapon = new Weapon { Name = "武器", Skill = skill, Damage = damage } });
        foreach (var (skill, damage) in new[] { ("手枪+1", "3D6"), ("", "2D6"), ("近战武器-2", "") }) Add("rpgWeapon", new { character = solo, weapon = new Weapon { Name = "武器", Skill = skill, Damage = damage } });
        foreach (var x in new[] { "1D8+3", "2d6+D4", "5", "10D10-1" }) Add("rpgDoubleDice", x);

        for (var i = 0; i < 24; i++)
        {
            Add("rpgD20", new { modifier = i % 9 - 2, target = i % 5 == 0 ? (int?)null : 8 + i, mode = i % 3 - 1, attack = i % 2 == 0 });
            Add("rpgD10", new { modifier = i, target = i % 5 == 0 ? (int?)null : i + 6 });
        }
        foreach (var dice in new[] { "1D100", "1D20", "3D6", "2D6+1" })
            foreach (var low in new[] { true, false }) Add("rpgFree", new { dice, value = low ? 45 : 3, modifier = low ? 0 : -2, target = low ? (int?)null : 12, low });
        // 边界点数：必中、必失、加骰、减骰
        foreach (var s in new[] { 1005, 1017, 1023, 1031, 1044, 1056 })
        {
            list.Add(("rpgD20", new { modifier = 5, target = 30, mode = 0, attack = true }, s));
            list.Add(("rpgD10", new { modifier = 12, target = 15 }, s));
        }

        foreach (var c in new[] { fighter, solo, blank })
        {
            var start = Status.Initial(c);
            var temp = start with { Rpg = start.Rpg! with { TempHp = 4 } };
            var down = start with { Hp = 0, Life = c.System == free ? LifeState.Unconscious : LifeState.Dying };
            var worse = down with { Rpg = down.Rpg! with { DeathFails = 2, DeathSuccesses = 2 } };
            var dead = down with { Life = LifeState.Dead };
            foreach (var s in new[] { start, temp, start with { Hp = 3 }, down, worse, dead })
            {
                foreach (var amount in new[] { 0, 2, 13, 30, 500 }) Add("rpgHurt", new { character = c, status = s, amount, options = new HurtOptions() });
                Add("rpgHurt", new { character = c, status = s, amount = 16, options = new HurtOptions { Head = true, Critical = true } });
                Add("rpgHurt", new { character = c, status = s, amount = 9, options = new HurtOptions { HalfArmor = true, Reduce = 2 } });
                Add("rpgHurt", new { character = c, status = s, amount = 9, options = new HurtOptions { IgnoreArmor = true, Critical = true } });
                foreach (var amount in new[] { 0, 5, 500 }) Add("rpgHeal", new { character = c, status = s, amount });
                for (var i = 0; i < 4; i++) Add("rpgDeathSave", new { character = c, status = s });
                foreach (var kind in new[] { "short", "long", "day", "session" }) Add("rpgRest", new { character = c, status = s with { Luck = 0, Rpg = s.Rpg! with { Resources = s.Rpg.Resources.ToDictionary(p => p.Key, p => Math.Min(p.Value, 1)), ArmorLost = 2 } }, kind, hitDice = 3 });
            }
        }
        foreach (var c in new[] { fighter, wizard, solo, tech, blank, blank with { Rpg = blank.Rpg! with { Stats = [] } } }) Add("rpgInitiative", new { character = c });

        foreach (var (s, text) in new[]
        {
            (dnd, "姓名：莉娅\n种族：高等精灵 职业：游荡者3\n力量 8（-1） 敏捷 17（+3） 体质 14(+2) 智力 13 感知 12 魅力 10\n生命值 21/24 护甲等级 15 年龄 120\n敏捷豁免 +5 力量豁免 -1\n隐匿 +7 察觉 +3 运动 -1\n刺剑 1D8+3"),
            (dnd, "STR 18 DEX 12 CON 16 INT 8 WIS 10 CHA 40\nHP 30 AC 16 LV 4\n一名战士，运动 +6"), (dnd, "一位沉默的旅人"), (dnd, "角色名=老王，职业=厨师，等级 2"),
            (cp, "名字: Nix 职业: 网行者 INT 8 REF 6 DEX 6 TECH 7 COOL 5 WILL 6 LUCK 5 MOVE 6 BODY 5 EMP 6 HP 40/40 手枪 6 语言:日语 4 护甲 7 人性 52"), (cp, "随便写写"), (cp, "独狼 职业等级 6 头部护甲 4 SP 11 手枪 14"),
            (free, "姓名：阿树 性别：男\n体魄 4 射击 2 HP 14 护甲 1"), (free, "无"),
        }) Add("rpgText", new { system = s, text });

        // ---------- 规则书 ----------
        var sheet = new RuleSheet { Dice = " 2d6 ", Target = 8, Hp = 12, Stats = new() { [" 体魄 "] = 2, ["心志"] = -1 }, Skills = new() { ["射击"] = 0 }, Resources = [new("法力", 1, 5, RestKind.Long), new("法力", 0, 9), new("运气", 0, 3)], Summary = "  简单\n规则 " };
        foreach (var x in new[]
        {
            sheet, new RuleSheet(), sheet with { Low = true, Dice = "1D100" }, sheet with { Dice = "2个骰子" }, sheet with { Target = null, Hp = 0 }, sheet with { Target = 5000 }, sheet with { Hp = 5000 },
            sheet with { Stats = new() { [" "] = 1 } }, sheet with { Skills = new() { ["射击"] = 2000 } }, sheet with { Resources = [new("", 1, 1)] }, sheet with { Resources = [new("法力", 0, 99999)] }, sheet with { Dice = new string('9', 41) },
        }) Add("ruleSheet", new { sheet = x, character = blank });
        foreach (var x in new[] { "体魄 2，敏捷：3、心志-1\n射击", "", " ， ,;", "2号技能 5；A:10" }) Add("ruleMap", x);
        foreach (var x in new[] { "法力 5 长休，运气 3\n体力：7短休；护盾", "法力长休", "" }) Add("ruleResources", x);
        object Pack(object? version = null, object? system = null, object? text = null, object? s = null, string format = "aicoc-rules", string title = "") => new { format, title, version, system, text, sheet = s };
        foreach (var x in new[]
        {
            Pack(1, "custom", "# 检定\r\n掷 2D6", sheet, title: " 我的规则 "), Pack(text: "只有正文"), Pack(s: sheet), Pack(), Pack(2, text: "a"), Pack("1", text: "a"), Pack(system: "gurps", text: "a"), Pack(system: 3, text: "a"), Pack(text: 5),
            Pack(s: new { dice = "2D6", stats = new[] { 1 } }), Pack(s: "文字"), Pack(s: new { stats = new { 力量 = "abc" } }), Pack(s: new { dice = "乱写" }), Pack(system: "dnd5e", s: new { summary = "补充法术", extra = true }),
        }) Add("rulePack", x);
        var pages = string.Join('\n', new[] { "检定", "战斗", "法术", "装备", "休息", "怪物" }.Select((h, i) => $"# {h}\n{string.Concat(Enumerable.Repeat($"{h}的第{i}条说明：掷骰判定成败，伤害与恢复另计。", 12 + i * 3))}"));
        foreach (var tokens in new[] { 100, 900, 2000, 90000 }) Add("ruleExcerpt", new { text = pages, topics = new[] { "检定 掷骰", "战斗 伤害", "不存在的词" }, tokens });
        var books = new[]
        {
            new Book { Id = "a", Role = BookRole.Rules, Title = "甲书", Text = pages, Sheet = new() { Summary = "x" } }, new Book { Id = "b", Role = BookRole.Rules, Kind = BookKind.Lorebook, Title = "乙书", Entries = [new() { Id = "1", Title = "怪物", Content = "怪物的弱点是光" }, new() { Id = "2", Title = "停用", Content = "怪物", Enabled = false }], Sheet = sheet },
            new Book { Id = "c", Role = BookRole.Story, Title = "故事", Text = "怪物住在山里" },
        };
        foreach (var query in new[] { "怪物 弱点", "战斗的伤害", "zzz" }) Add("ruleSearch", new { books, query });
        return list;
    }
}
