using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>D&amp;D、赛博朋克与通用规则的动作。</summary>
public static partial class Actions
{
    private static readonly Dictionary<RuleSystem, ToolDef[]> RpgTools = Json.Read<Dictionary<RuleSystem, ToolDef[]>>(GameData.Text("tools-rpg.json"));
    private static readonly ToolDef LookTool = Json.Read<ToolDef>(GameData.Text("tool-look.json"));
    private static readonly ToolDef RulesTool = Json.Read<ToolDef>(GameData.Text("tool-rules.json"));
    /// <param name="rules">本局选用了规则书，另给查阅工具</param>
    /// <param name="picture">当前地图有底图，另给看图工具</param>
    /// <param name="tables">桌上有随机表或牌堆，另给抽表工具</param>
    /// <param name="now">现在的局面：用不上的工具不给，省下篇幅。为空时给全部</param>
    public static ToolDef[] ToolsFor(RuleSystem s, bool rules = false, bool picture = false, bool tables = false, GameState? now = null)
    {
        var all = s == RuleSystem.Coc7 ? Tools : RpgTools[s];
        bool Useful(ToolDef t) => now is null || t.Name switch
        {
            "split_party" => Investigators(now).Skip(1).Any(),
            "set_light" or "noise" => now.Board is not null,
            "travel" => now.Places.Count > 1,
            "downtime" => now.Hours >= Journey.DayHours || now.Projects.Count > 0,
            "base" => now.Hours > 0 || now.Places.Count > 0 || now.Bases.Count > 0,
            _ => true,
        };
        return [.. ((ToolDef[])[.. all, RulingTool(s), SplitTool, MemoryTool, .. WorldTools, .. SceneTools, .. JourneyTools, .. rules ? [RulesTool] : Array.Empty<ToolDef>(), .. picture ? [LookTool] : Array.Empty<ToolDef>(), .. tables ? [DrawTool] : Array.Empty<ToolDef>()]).Where(Useful)];
    }

    /// <summary>通用规则没有指明掷法时按规则书。</summary>
    private static (string Dice, bool Low, int? Target) FreeRoll(ActionContext ctx, Args a)
    {
        var low = a.Choice("compare", ctx.Check?.Low == true ? "at_most" : "at_least", "at_least", "at_most") == "at_most";
        return (a.Str("dice", ctx.Check?.Dice ?? "1D20"), low, a.Has("target") ? a.Int("target", -999, 999) : low ? null : ctx.Check?.Target);
    }

    private static Task<string> RunRpg(ActionContext ctx, string name, Args a)
    {
        // 模型只能用这套规则自己的工具
        if (!RpgTools[ctx.System].Any(t => t.Name == name)) throw new CocException($"没有名为 {name} 的工具");
        return name switch
        {
            "request_check" => RpgCheck(ctx, a),
            "npc_check" => RpgNpcCheck(ctx, a),
            "opposed_check" => RpgOpposed(ctx, a),
            "attack" => RpgAttack(ctx, a),
            "npc_attack" => RpgNpcAttack(ctx, a),
            "apply_damage" => RpgDamage(ctx, a),
            "update_status" => RpgUpdate(ctx, a),
            "death_save" => RpgDeathSave(ctx, a),
            "rest" => RpgRest(ctx, a),
            _ => throw new CocException($"没有名为 {name} 的工具"),
        };
    }

    private static TestEvent NpcTest(string npc, string name, TestResult r, bool hidden = false, string? reason = null) =>
        new(NewId(), null, npc, name, r) { Reason = reason, Vis = hidden ? Visibility.Kp : Visibility.Public };

    private sealed record Roll
    {
        public int? Target { get; init; }
        public int Mode { get; init; }
        public int Modifier { get; init; }
        public int Luck { get; init; }
        public bool Attack { get; init; }
        public bool Hidden { get; init; }
        public string Reason { get; init; } = "";
        public string Dice { get; init; } = "1D20";
        public bool Low { get; init; }
    }

    /// <summary>角色掷一次检定。value 在掷骰前现取，因为等待期间伤势可能变化。</summary>
    private static async Task<TestResult> RpgRoll(ActionContext ctx, Seat seat, Func<RpgValue> value, Roll o)
    {
        // 名称不对时先报错，免得玩家点了掷骰才发现
        var name = value().Name;
        if (o.Luck > StatusOf(ctx, seat).Luck) throw new CocException($"{seat.DisplayName}只剩 {StatusOf(ctx, seat).Luck} 点幸运");
        if (seat.Control != Control.Ai && !o.Hidden && ctx.Gates is { } g)
            await g.ConfirmRoll(seat, $"{name}{(o.Attack ? "攻击" : "检定")}{(o.Reason.Length > 0 ? $"：{o.Reason}" : "")}", ctx.Ct);
        var v = value();
        var parts = v.Parts;
        var boost = o.Hidden ? null : BoostOf(ctx, seat);
        if (boost is not null) o = ctx.System switch { RuleSystem.Dnd5e => o with { Mode = Math.Min(1, o.Mode + 1) }, RuleSystem.Cpred => o with { Modifier = o.Modifier + 1 }, _ => o };
        if (ctx.System != RuleSystem.Custom && o.Modifier != 0) parts += $" 调整{RpgRules.Signed(o.Modifier)}";
        if (o.Luck > 0) parts += $" 幸运+{o.Luck}";
        var sum = v.Modifier + o.Modifier + o.Luck;
        var r = ctx.System switch
        {
            RuleSystem.Dnd5e => RpgRules.D20(sum, parts.Trim(), o.Target, o.Mode, o.Attack, ctx.Rng),
            RuleSystem.Cpred => RpgRules.D10(sum, parts.Trim(), o.Target, ctx.Rng),
            _ => RpgRules.Free(o.Dice, v.Modifier, parts, o.Modifier, o.Target, o.Low, ctx.Rng),
        };
        var events = new List<GameEvent> { new TestEvent(NewId(), seat.Id, seat.DisplayName, name, r) { Reason = o.Reason, LuckSpent = o.Luck > 0 ? o.Luck : null, Vis = o.Hidden ? Visibility.Kp : Visibility.Public } };
        if (o.Luck > 0) events.Add(Change(seat, new() { Luck = Math.Max(0, StatusOf(ctx, seat).Luck - o.Luck) }, $"花费 {o.Luck} 点幸运"));
        if (boost is not null) events.Add(boost);
        await ctx.Emit(events);
        return r;
    }

    private static Func<RpgValue> Named(ActionContext ctx, Seat seat, string name) => () => RpgRules.Resolve(seat.Character!, name, StatusOf(ctx, seat));
    private static int Mode(Args a) => a.Int("advantage", -1, 1, 0);

    private static async Task<string> RpgCheck(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        var name = a.Str("name");
        var free = ctx.System == RuleSystem.Custom ? FreeRoll(ctx, a) : ("1D20", false, null);
        var o = new Roll
        {
            // 玩家自己点的检定没有目标值，只报总值
            Target = ctx.System switch
            {
                RuleSystem.Dnd5e => a.Has("dc") ? a.Int("dc", 1, 40) : null,
                RuleSystem.Cpred => a.Has("dv") ? a.Int("dv", 1, 60) : null,
                _ => free.Target,
            },
            Mode = Mode(a), Modifier = a.Int("modifier", -999, 999, 0), Luck = ctx.System == RuleSystem.Cpred ? a.Int("luck", 0, 10, 0) : 0,
            Hidden = a.Bool("hidden"), Reason = a.Str("reason", ""), Dice = free.Dice, Low = free.Low,
        };
        if (ctx.System == RuleSystem.Custom) Dice.Range(o.Dice);
        var r = await RpgRoll(ctx, seat, Named(ctx, seat, name), o);
        return $"{seat.DisplayName} {name}：{RpgRules.Describe(r)}";
    }

    private static async Task<string> RpgNpcCheck(ActionContext ctx, Args a)
    {
        string npc = a.Str("npc"), name = a.Str("name");
        var hidden = a.Bool("hidden", true);
        TestResult r;
        if (ctx.System == RuleSystem.Dnd5e)
        {
            var m = a.Int("modifier", -20, 30);
            r = RpgRules.D20(m, "", a.Int("dc", 1, 40), Mode(a), false, ctx.Rng);
        }
        else if (ctx.System == RuleSystem.Cpred) r = RpgRules.D10(a.Int("base", 0, 40), "", a.Int("dv", 1, 60), ctx.Rng);
        else
        {
            var (dice, low, target) = FreeRoll(ctx, a);
            r = RpgRules.Free(dice, a.Int("value", -999, 999), "", 0, target, low, ctx.Rng);
        }
        await ctx.Emit([NpcTest(npc, name, r, hidden)]);
        return $"{npc} {name}：{RpgRules.Describe(r)}";
    }

    private static async Task<string> RpgOpposed(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        string name = a.Str("name"), npc = a.Str("npc"), npcName = a.Str("npc_name"), me = seat.DisplayName;
        var cp = ctx.System == RuleSystem.Cpred;
        var theirs = cp ? a.Int("npc_base", 0, 40) : a.Int("npc_modifier", -20, 30);
        var active = !cp || a.Choice("attacker", "character", "character", "npc") == "character";
        var mine = await RpgRoll(ctx, seat, Named(ctx, seat, name), new() { Mode = Mode(a), Luck = cp ? a.Int("luck", 0, 10, 0) : 0, Reason = $"与{npc}对抗" });
        var other = cp ? RpgRules.D10(theirs, "", null, ctx.Rng) : RpgRules.D20(theirs, "", null, 0, false, ctx.Rng);
        await ctx.Emit([NpcTest(npc, npcName, other)]);
        var verdict = mine.Total > other.Total ? $"{me}获胜" : mine.Total < other.Total ? $"{npc}获胜" : !cp ? "平手，维持原状" : $"平手，防守方{(active ? npc : me)}获胜";
        return $"{me} {name}：{RpgRules.Describe(mine)}\n{npc} {npcName}：{RpgRules.Describe(other)}\n判定：{verdict}";
    }

    private static Weapon FindWeapon(Seat seat, string name)
    {
        var all = seat.Character!.Weapons;
        var n = name.Trim();
        return all.Find(w => w.Name == n) ?? all.Find(w => n.Length > 0 && (w.Name.Contains(n) || n.Contains(w.Name)))
            ?? (seat.Character.System == RuleSystem.Dnd5e && n is "徒手" or "拳头" ? new() { Name = "徒手", Skill = "力量", Damage = "1" }
            : seat.Character.System == RuleSystem.Cpred && n is "徒手" or "拳头" or "斗殴" ? new() { Name = "徒手", Skill = "斗殴", Damage = Brawl(seat.Character) }
            : throw new CocException($"{seat.DisplayName}没有“{name}”。可用武器：{string.Join('、', all.Select(w => w.Name).Append("徒手"))}"));
    }

    /// <summary>赛博朋克徒手伤害随体格提高</summary>
    private static string Brawl(Character c) => c.Rpg!.Stats.GetValueOrDefault("体格") switch { <= 4 => "1D6", <= 6 => "2D6", <= 10 => "3D6", _ => "4D6" };
    private static bool Melee(Weapon w) => w.Skill.StartsWith("近战武器", StringComparison.Ordinal) || w.Skill.StartsWith("斗殴", StringComparison.Ordinal) || w.Skill.StartsWith("武术", StringComparison.Ordinal);

    private static async Task<string> RpgAttack(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        var w = FindWeapon(seat, a.Str("weapon"));
        string target = a.Str("target"), me = seat.DisplayName;
        var enemy = FindEnemy(ctx.State(), target);
        var c = seat.Character!;
        RpgValue Hit() => RpgRules.WeaponHit(c, w, StatusOf(ctx, seat));
        var damage = RpgRules.WeaponDamage(c, w);
        Dice.Range(damage);
        if (ctx.System == RuleSystem.Dnd5e)
        {
            var ac = a.Has("target_ac") ? a.Int("target_ac", 1, 40) : enemy?.Armor ?? throw new CocException($"请提供目标护甲等级 target_ac，或在开战时登记{target}的 ac");
            var hit = await RpgRoll(ctx, seat, Hit, new() { Target = ac, Mode = Mode(a), Modifier = a.Int("modifier", -20, 20, 0), Attack = true, Reason = $"攻击{target}" });
            if (!hit.Success) return $"{me}用{w.Name}攻击{target}：{RpgRules.Describe(hit)}，没有命中";
            var crit = hit.Outcome == Outcome.Critical;
            var d = Dice.Roll(crit ? RpgRules.DoubleDice(damage) : damage, ctx.Rng);
            var dmg = Math.Max(0, d.Total);
            await ctx.Emit([new RollEvent($"{w.Name}伤害{(crit ? "（重击）" : "")}", d)]);
            if (enemy is { Hp: not null })
            {
                var hurtLine = await HurtEnemy(ctx, enemy, dmg, null);
                if (hurtLine.Length > 0) return $"{me}用{w.Name}攻击{target}：{RpgRules.Describe(hit)}，造成 {dmg} 点伤害。{hurtLine}";
            }
            return $"{me}用{w.Name}攻击{target}：{RpgRules.Describe(hit)}，造成 {dmg} 点伤害，请从{target}的生命中扣除";
        }
        var head = a.Bool("head");
        var modifier = a.Int("modifier", -20, 20, 0) - (head ? 8 : 0);
        var luck = a.Int("luck", 0, 10, 0);
        int? defense = a.Has("defense_base") ? a.Int("defense_base", 0, 40) : null;
        if (defense is null && !a.Has("dv")) throw new CocException("远程攻击需要 dv，近战攻击需要 defense_base");
        int? dv = defense is null ? a.Int("dv", 1, 60) : null;
        int? sp = a.Has("target_sp") ? a.Int("target_sp", 0, 30) : (head ? (enemy?.HeadArmor ?? enemy?.Armor) : enemy?.Armor);
        var lines = new List<string>();
        if (defense is { } b)
        {
            var dodge = RpgRules.D10(b, "", null, ctx.Rng);
            await ctx.Emit([NpcTest(target, "闪避", dodge)]);
            dv = dodge.Total;
            lines.Add($"{target} 闪避：{RpgRules.Describe(dodge)}");
        }
        var r = await RpgRoll(ctx, seat, Hit, new() { Target = dv, Modifier = modifier, Luck = luck, Attack = true, Reason = $"攻击{target}{(head ? "的头部" : "")}" });
        lines.Add($"{me}用{w.Name}攻击{target}：{RpgRules.Describe(r)}");
        if (!r.Success) return string.Join('\n', lines.Append("没有命中"));
        var roll = Dice.Roll(damage, ctx.Rng);
        await ctx.Emit([new RollEvent($"{w.Name}伤害", roll)]);
        var injury = RpgRules.IsCriticalInjury(roll);
        if (enemy is { Hp: not null })
        {
            var hurtLine = await HurtEnemy(ctx, enemy, roll.Total, a.Has("target_sp") ? sp : null, head: head, halfArmor: Melee(w), critical: injury);
            lines.Add($"伤害 {roll.Total}。{hurtLine}");
        }
        else if (sp is { } armor)
        {
            var real = Melee(w) ? (armor + 1) / 2 : armor;
            var through = Math.Max(0, roll.Total - real) * (head ? 2 : 1);
            lines.Add($"伤害 {roll.Total}，护甲挡下 {Math.Min(real, roll.Total)}，{target}实际失去 {through + (injury ? 5 : 0)} 点生命{(through > 0 && armor > 0 ? $"，护甲值降为 {armor - 1}" : "")}");
        }
        else lines.Add($"伤害 {roll.Total}，请减去{target}的护甲值{(Melee(w) ? "的一半" : "")}后扣除生命{(head ? "，穿透部分翻倍" : "")}{(injury ? "，再加 5 点" : "")}；有伤害穿透时护甲值减 1");
        if (injury) lines.Add("造成重创，请描述具体伤情");
        return string.Join('\n', lines);
    }

    /// <summary>对角色造成伤害并写入状态。</summary>
    private static async Task<string> RpgHurt(ActionContext ctx, Seat seat, DiceResult d, HurtOptions o, string reason, int? amount = null)
    {
        var x = RpgRules.Hurt(seat.Character!, StatusOf(ctx, seat), amount ?? d.Total, o);
        var change = Change(seat, x.Set, reason.Length > 0 ? $"{reason}；{x.Note}" : x.Note);
        await ctx.Emit(d.Groups.Count > 0 ? [new RollEvent($"对{seat.DisplayName}的伤害", d), change] : [change]);
        return x.Note;
    }

    private static async Task<string> RpgNpcAttack(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        string npc = a.Str("npc"), how = a.Str("attack", "攻击"), damage = a.Str("damage"), me = seat.DisplayName;
        Dice.Range(damage);
        if (StatusOf(ctx, seat).Life == LifeState.Dead) throw new CocException($"{me}已经死亡");
        if (ctx.System == RuleSystem.Dnd5e)
        {
            // 有人掩护时按半身掩护算
            var cover = BoostOf(ctx, seat, cover: true);
            var hit = RpgRules.D20(a.Int("to_hit", -10, 30), "", seat.Character!.Rpg!.Armor + (cover is null ? 0 : 2), Mode(a), true, ctx.Rng);
            await ctx.Emit(cover is null ? [NpcTest(npc, how, hit, reason: $"攻击{me}")] : [NpcTest(npc, how, hit, reason: $"攻击{me}"), cover]);
            if (!hit.Success) return $"{npc} {how}：{RpgRules.Describe(hit)}，没有命中{me}";
            var crit = hit.Outcome == Outcome.Critical;
            return $"{npc} {how}：{RpgRules.Describe(hit)}。{me}{await RpgHurt(ctx, seat, Dice.Roll(crit ? RpgRules.DoubleDice(damage) : damage, ctx.Rng), new() { Critical = crit }, $"{npc}的{how}")}";
        }
        var skill = a.Int("base", 0, 40);
        bool head = a.Bool("head"), melee = a.Bool("melee");
        var lines = new List<string>();
        int dv;
        if (a.Has("dv")) dv = a.Int("dv", 1, 60);
        else
        {
            var dodge = await RpgRoll(ctx, seat, Named(ctx, seat, "闪避"), new() { Reason = $"躲开{npc}的{how}" });
            dv = dodge.Total;
            lines.Add($"{me} 闪避：{RpgRules.Describe(dodge)}");
        }
        var r = RpgRules.D10(skill - (head ? 8 : 0), "", dv, ctx.Rng);
        await ctx.Emit([NpcTest(npc, how, r, reason: $"攻击{me}{(head ? "的头部" : "")}")]);
        lines.Add($"{npc} {how}：{RpgRules.Describe(r)}");
        if (!r.Success) return string.Join('\n', lines.Append($"没有命中{me}"));
        var roll = Dice.Roll(damage, ctx.Rng);
        var injury = RpgRules.IsCriticalInjury(roll);
        lines.Add(me + await RpgHurt(ctx, seat, roll, new() { Head = head, HalfArmor = melee, Critical = injury }, $"{npc}的{how}"));
        if (injury) lines.Add("请描述具体伤情，并用 update_status 记为状态");
        return string.Join('\n', lines);
    }

    private static async Task<string> RpgDamage(ActionContext ctx, Args a)
    {
        var who = a.Str("character");
        var (half, head, ignore, armor, reason) = (a.Bool("half"), a.Bool("head"), a.Bool("ignore_armor"), a.Int("armor", 0, 999, 0), a.Str("reason", ""));
        Seat? seat = null;
        try { seat = FindSeat(ctx.State(), who); }
        catch (CocException)
        {
            if (FindEnemy(ctx.State(), who) is { Hp: not null } enemy)
            {
                var dr = Dice.Roll(a.Str("damage"), ctx.Rng);
                if (dr.Groups.Count > 0) await ctx.Emit([new RollEvent($"对{enemy.Name}的伤害", dr)]);
                var crit = ctx.System == RuleSystem.Cpred && RpgRules.IsCriticalInjury(dr);
                return await HurtEnemy(ctx, enemy, dr.Total, ctx.System == RuleSystem.Custom && a.Has("armor") ? armor : null, half: half, head: head, ignoreArmor: ignore, critical: crit);
            }
            throw;
        }
        var d = Dice.Roll(a.Str("damage"), ctx.Rng);
        return seat.DisplayName + await RpgHurt(ctx, seat, d, new() { Head = head, IgnoreArmor = ignore, Reduce = ctx.System == RuleSystem.Custom ? armor : 0, Critical = ctx.System == RuleSystem.Cpred && RpgRules.IsCriticalInjury(d) },
            reason, half ? d.Total / 2 : null);
    }

    private static async Task<string> RpgUpdate(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        var c = seat.Character!;
        int hp = a.Int("hp", -999, 999, 0), temp = a.Int("temp_hp", 0, 999, 0), luck = a.Int("luck", -10, 10, 0);
        var wanted = a.Map("resources");
        string[] addC = a.List("add_conditions"), delC = a.List("remove_conditions"), addI = a.List("add_items"), delI = a.List("remove_items");
        var condRounds = a.Map("condition_rounds");
        var (repair, reason) = (a.Bool("repair_armor"), a.Str("reason", ""));
        var notes = new List<string>();
        var st = StatusOf(ctx, seat);
        ChangeItems(st, new(), addI, delI);
        var res = new Dictionary<string, int>(st.Rpg?.Resources ?? []);
        foreach (var (raw, by) in wanted)
        {
            var name = res.ContainsKey(raw) ? raw : res.Keys.FirstOrDefault(k => k.Contains(raw) || raw.Contains(k)) ?? throw new CocException($"{seat.DisplayName}没有“{raw}”。现有资源：{(res.Count > 0 ? string.Join('、', res.Keys) : "无")}");
            var max = c.Rpg!.Resources.Find(x => x.Name == name)?.Max ?? 9999;
            if (res[name] + by < 0) throw new CocException($"{name}不足，只剩 {res[name]}");
            var to = Math.Min(max, res[name] + by);
            notes.Add($"{name} {res[name]} → {to}");
            res[name] = to;
        }
        if (hp < 0)
        {
            // 直接失去生命，不经过护甲
            notes.Insert(0, await RpgHurt(ctx, seat, new($"{-hp}", -hp, []), new() { IgnoreArmor = true }, reason));
            st = StatusOf(ctx, seat);
        }
        var set = new StatusPatch();
        var state = st.Rpg ?? new();
        if (hp > 0)
        {
            var h = RpgRules.Heal(c, st, hp);
            set = h.Set;
            state = h.Set.Rpg ?? state;
            notes.Add(h.Note);
        }
        if (wanted.Count > 0) state = state with { Resources = res };
        if (temp > state.TempHp)
        {
            state = state with { TempHp = temp };
            notes.Add($"临时生命 {temp}");
        }
        if (repair)
        {
            state = state with { ArmorLost = 0, HeadArmorLost = 0 };
            notes.Add("护甲修复如新");
        }
        if (state != st.Rpg) set = set with { Rpg = state };
        if (luck != 0 && ctx.System == RuleSystem.Cpred)
        {
            var to = Math.Clamp(st.Luck + luck, 0, c.Rpg!.Stats.GetValueOrDefault("幸运"));
            notes.Add($"幸运 {st.Luck} → {to}");
            set = set with { Luck = to };
        }
        if (addC.Length + delC.Length + condRounds.Count > 0)
        {
            var (nextC, nextR, added, removed) = MergeConditions(st.Conditions, st.ConditionRounds, addC, delC, condRounds);
            set = set with { Conditions = nextC, ConditionRounds = nextR ?? (st.ConditionRounds is null ? null : []) };
            if (added.Count > 0) notes.Add($"状态：{string.Join('、', added)}");
            if (removed.Count > 0) notes.Add($"解除：{string.Join('、', removed)}");
        }
        await ctx.Update(s =>
        {
            var (full, itemNotes) = ChangeItems(s.Status[seat.Id], set, addI, delI);
            notes.AddRange(itemNotes);
            return full == new StatusPatch() ? [] : [Change(seat, full, string.Join('；', notes.Skip(hp < 0 ? 1 : 0).Prepend(hp < 0 ? "" : reason).Where(x => x.Length > 0)))];
        });
        return $"{seat.DisplayName}：{(notes.Count > 0 ? string.Join('；', notes) : "没有变化")}";
    }

    private static async Task<string> RpgDeathSave(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        if (StatusOf(ctx, seat).Life != LifeState.Dying) throw new CocException($"{seat.DisplayName}现在不需要死亡豁免");
        if (seat.Control != Control.Ai && ctx.Gates is { } g) await g.ConfirmRoll(seat, "死亡豁免", ctx.Ct);
        var (r, x) = RpgRules.DeathSave(seat.Character!, StatusOf(ctx, seat), ctx.Rng);
        await ctx.Emit([new TestEvent(NewId(), seat.Id, seat.DisplayName, "死亡豁免", r), Change(seat, x.Set, x.Note)]);
        return $"{seat.DisplayName} 死亡豁免：{RpgRules.Describe(r)}。{x.Note}";
    }

    private static async Task<string> RpgRest(ActionContext ctx, Args a)
    {
        var kind = ctx.System switch
        {
            RuleSystem.Dnd5e => a.Choice("kind", "", "short", "long"), RuleSystem.Cpred => a.Choice("kind", "", "day", "session"), _ => "long",
        };
        var dice = a.Int("hit_dice", 0, 20, 0);
        var s = ctx.State();
        var all = Investigators(s).Select(x => (Seat: x, Change: RpgRules.Rest(x.Character!, s.Status[x.Id], kind, dice, ctx.Rng))).ToList();
        await ctx.Emit([.. all.Select(x => Change(x.Seat, x.Change.Set, x.Change.Note))]);
        return string.Join('\n', all.Select(x => $"{x.Seat.DisplayName}：{x.Change.Note}"));
    }

    /// <summary>掷先攻。NPC 只给加值，由系统掷骰。</summary>
    private static List<Combatant> RpgInitiative(ActionContext ctx, Args a)
    {
        var s = ctx.State();
        var npcs = a.Objects("npcs").ToList();
        var order = Here(s).Where(x => s.Status[x.Id].Life == LifeState.Ok)
            .Select(x => new Combatant(x.Id, x.DisplayName, RpgRules.Initiative(x.Character!, s.Status[x.Id], ctx.Rng).Total, x.Id)).ToList();
        for (var i = 0; i < npcs.Count; i++)
        {
            var n = npcs[i];
            var bonus = n.Int("initiative", -99, 99, 0);
            order.Add(MakeNpc(ctx.System, $"npc{i}", n, ctx.Rng(ctx.System == RuleSystem.Cpred ? 10 : 20) + bonus));
        }
        return [.. order.OrderByDescending(x => x.Dex)];
    }
}
