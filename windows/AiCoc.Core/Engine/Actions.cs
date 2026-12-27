using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>真人玩家参与掷骰的时机。AI 座位不会触发。</summary>
public interface IGates
{
    Task ConfirmRoll(Seat seat, string what, CancellationToken ct);
    /// <summary>失败后是否花费幸运改为成功</summary>
    Task<bool> OfferLuck(Seat seat, CheckResult result, int cost, CancellationToken ct);
}

public sealed class ActionContext
{
    public RuleSystem System { get; init; }
    public required Func<GameState> State { get; init; }
    /// <summary>可见范围取事件自带的 Vis</summary>
    public required Func<IReadOnlyList<GameEvent>, Task> Emit { get; init; }
    /// <summary>按写入那一刻的状态生成事件，用于不能被别人的操作打断的修改</summary>
    public required Func<Func<GameState, IReadOnlyList<GameEvent>>, Task> Update { get; init; }
    public required Rng Rng { get; init; }
    public IGates? Gates { get; init; }
    public required Func<string, string> LookupModule { get; init; }
    public required Func<string, string> LookupLore { get; init; }
    public Func<string, string> LookupRules { get; init; } = _ => "";
    /// <summary>规则书给出的默认检定方式，只用于通用规则</summary>
    public RuleSheet? Check { get; init; }
    public Func<string, Task<string>>? LookMap { get; init; }
    /// <summary>放到桌上的随机表和牌堆</summary>
    public IReadOnlyList<RandomTable> Tables { get; init; } = [];
    public CancellationToken Ct { get; init; }
}

/// <summary>读取并校验动作参数。模型常把数字写成字符串，这里一并接受。</summary>
internal sealed class Args(JsonObject o)
{
    private static CocException Bad(string key, string why) => new($"参数不正确：{key} {why}");

    public JsonObject Raw => o;
    public bool Has(string key) => o[key] is not null;

    public string Str(string key, string? fallback = null)
    {
        if (o[key] is not { } v) return fallback ?? throw Bad(key, "不能为空");
        return v.GetValueKind() switch
        {
            JsonValueKind.String => v.GetValue<string>(),
            JsonValueKind.Number => v.ToJsonString(),
            _ => throw Bad(key, "应为文字"),
        };
    }

    public int Int(string key, int min, int max, int? fallback = null)
    {
        if (!Has(key)) return fallback ?? throw Bad(key, "不能为空");
        if (!double.TryParse(Str(key), NumberStyles.Float, CultureInfo.InvariantCulture, out var n) || n % 1 != 0) throw Bad(key, "应为整数");
        return n >= min && n <= max ? (int)n : throw Bad(key, $"须在 {min}–{max} 之间");
    }

    /// <summary>可以留空的数字；没有给出时保留原值，空文字表示清空</summary>
    public double? Number(string key, double? fallback)
    {
        if (!Has(key)) return fallback;
        var t = Str(key).Trim();
        if (t.Length == 0) return null;
        return double.TryParse(t, NumberStyles.Float, CultureInfo.InvariantCulture, out var n) && double.IsFinite(n) ? n : throw Bad(key, "应为数字");
    }

    public bool Bool(string key, bool fallback = false) => o[key]?.GetValueKind() switch
    {
        null => fallback,
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        _ => throw Bad(key, "应为 true 或 false"),
    };

    public string[] List(string key) => o[key] switch
    {
        null => [],
        JsonArray a => [.. a.Select(x => x?.GetValueKind() == JsonValueKind.String ? x.GetValue<string>() : throw Bad(key, "应为文字列表"))],
        _ => throw Bad(key, "应为列表"),
    };

    public string Choice(string key, string fallback, params string[] options)
    {
        var v = Str(key, fallback);
        return options.Contains(v) ? v : throw Bad(key, $"只能是 {string.Join('、', options)}");
    }

    public Difficulty Difficulty => Choice("difficulty", "regular", "regular", "hard", "extreme") switch
    {
        "hard" => Core.Difficulty.Hard, "extreme" => Core.Difficulty.Extreme, _ => Core.Difficulty.Regular,
    };
    public int Bonus => Int("bonus", -2, 2, 0);

    /// <summary>名称到整数的对象，如资源变化</summary>
    public Dictionary<string, int> Map(string key) => o[key] switch
    {
        null => [],
        JsonObject m => m.Select(x => x.Key).ToDictionary(k => k, k => new Args(m).Int(k, -9999, 9999)),
        _ => throw Bad(key, "应为对象"),
    };

    public IEnumerable<Args> Objects(string key) => o[key] switch
    {
        null => [],
        JsonArray a => a.Select(x => new Args(x as JsonObject ?? throw Bad(key, "格式不正确"))).ToList(),
        _ => throw Bad(key, "应为列表"),
    };
}

/// <summary>AI KP 与真人 KP 共用的动作。所有骰子和数值变化都在这里发生。</summary>
public static partial class Actions
{
    public static readonly ToolDef[] Tools = Json.Read<ToolDef[]>(GameData.Text("tools.json"));
    private static readonly HashSet<string> NoTick = [Skills.Credit, Skills.Mythos];

    public static IEnumerable<Seat> Investigators(GameState s) => s.Seats.Where(x => x.Id != Seat.KpId && x.Character is not null);

    /// <summary>镜头所在处的角色。没有分头行动时是全部。</summary>
    private static IEnumerable<Seat> Here(GameState s) => Investigators(s).Where(x => s.FocusGroup is not { } g || g.Seats.Contains(x.Id));

    public static Combatant? FindEnemy(GameState s, string name)
    {
        if (s.Combat is not { } c) return null;
        var n = name.Trim();
        var npcs = c.Order.Where(x => x.SeatId is null).ToList();
        if (npcs.Find(x => x.Id == n || x.Name == n) is { } exact) return exact;
        var near = n.Length > 0 ? npcs.Where(x => x.Name.Contains(n) || n.Contains(x.Name)).ToList() : [];
        return near.Count == 1 ? near[0] : null;
    }

    private static (Combat Combat, Combatant Updated, int Taken, string Injury, int ArmorBlocked, bool ArmorWorn) ApplyEnemyHurt(
        RuleSystem system, Combat combat, Combatant enemy, int amount, int? armorOverride,
        bool half = false, bool head = false, bool halfArmor = false, bool ignoreArmor = false, bool critical = false)
    {
        var raw = half ? amount / 2 : amount;
        var hp = enemy.Hp ?? 0;
        var hpMax = enemy.HpMax ?? hp;
        int taken = raw, blocked = 0;
        var armor = enemy.Armor;
        var headArmor = enemy.HeadArmor;
        var worn = false;

        if (system == RuleSystem.Cpred)
        {
            var curSp = ignoreArmor ? 0 : (armorOverride ?? (head ? (headArmor ?? armor ?? 0) : (armor ?? 0)));
            var effSp = halfArmor ? (curSp + 1) / 2 : curSp;
            var through = Math.Max(0, raw - effSp);
            blocked = Math.Min(effSp, raw);
            if (through > 0 && effSp > 0 && !ignoreArmor && armorOverride is null)
            {
                if (head && headArmor is > 0) { headArmor--; worn = true; }
                else if (!head && armor is > 0) { armor--; worn = true; }
            }
            if (head) through *= 2;
            taken = through + (critical ? 5 : 0);
        }
        else if (system is RuleSystem.Coc7 or RuleSystem.Custom)
        {
            var effArmor = ignoreArmor ? 0 : Math.Max(0, armorOverride ?? armor ?? 0);
            blocked = Math.Min(effArmor, raw);
            taken = Math.Max(0, raw - effArmor);
        }

        var nextHp = Math.Max(0, hp - taken);
        var injury = Rules.EnemyInjury(nextHp, hpMax);
        var updated = enemy with { Hp = nextHp, Armor = armor, HeadArmor = headArmor, Injury = injury };
        var order = combat.Order.Select(x => x.Id == enemy.Id ? updated : x).ToList();
        return (combat with { Order = order }, updated, taken, injury, blocked, worn);
    }

    private static async Task<string> HurtEnemy(ActionContext ctx, Combatant enemy, int amount, int? armorOverride,
        bool half = false, bool head = false, bool halfArmor = false, bool ignoreArmor = false, bool critical = false)
    {
        if (ctx.State().Combat is not { } combat || enemy.Hp is null || enemy.HpMax is null) return "";
        var (nextCombat, updated, taken, injury, blocked, worn) = ApplyEnemyHurt(ctx.System, combat, enemy, amount, armorOverride, half, head, halfArmor, ignoreArmor, critical);
        await ctx.Emit([new CombatEvent(nextCombat, $"{enemy.Name}：{injury}")]);
        var armorNote = blocked > 0 ? $"护甲挡下 {blocked} 点，" : "";
        var wearNote = worn ? $"，护甲磨损为 {(head ? updated.HeadArmor : updated.Armor)}" : "";
        return $"{enemy.Name} {armorNote}失去 {taken} 点生命（剩余 {updated.Hp}/{updated.HpMax}，{injury}{wearNote}）";
    }

    private static Weapon FindCocWeapon(Seat seat, string name)
    {
        var all = seat.Character!.Weapons;
        var n = name.Trim();
        if (all.Find(w => w.Name == n) is { } exact) return exact;
        if (n.Length > 0 && all.Find(w => w.Name.Contains(n) || n.Contains(w.Name)) is { } near) return near;
        if (n is "徒手" or "拳头" or "斗殴") return new() { Name = "徒手", Skill = Skills.Brawl, Damage = "1D3+DB" };
        throw new CocException($"{seat.DisplayName}没有“{name}”。可用武器：{string.Join('、', all.Select(w => w.Name).Append("徒手"))}");
    }

    private static (List<string> Conditions, Dictionary<string, int>? Rounds, List<string> Added, List<string> Removed) MergeConditions(
        IReadOnlyList<string> cur, IReadOnlyDictionary<string, int>? curRounds,
        IReadOnlyList<string> addRaw, IReadOnlyList<string> delRaw, IReadOnlyDictionary<string, int> explicitRounds)
    {
        var list = new List<string>(cur);
        var rounds = curRounds is null ? new Dictionary<string, int>() : new Dictionary<string, int>(curRounds);
        var added = new List<string>();
        var removed = new List<string>();
        foreach (var d in delRaw)
        {
            var (name, _) = Rules.ParseCondition(d);
            if (list.RemoveAll(x => x == name || x == d) > 0) removed.Add(name);
            rounds.Remove(name);
            rounds.Remove(d);
        }
        foreach (var raw in addRaw)
        {
            var (name, parsed) = Rules.ParseCondition(raw);
            if (name.Length == 0) continue;
            if (!list.Contains(name)) list.Add(name);
            if (parsed is > 0) rounds[name] = parsed.Value;
            added.Add(Status.FormatCondition(name, parsed is > 0 ? new Dictionary<string, int> { [name] = parsed.Value } : null));
        }
        foreach (var (rawKey, rVal) in explicitRounds)
        {
            var (name, _) = Rules.ParseCondition(rawKey);
            if (name.Length == 0 || rVal <= 0) continue;
            if (!list.Contains(name)) list.Add(name);
            rounds[name] = rVal;
        }
        return (list, rounds.Count > 0 ? rounds : null, added, removed);
    }

    public static Seat FindSeat(GameState s, string name)
    {
        var n = name.Trim();
        var all = Investigators(s).ToList();
        if (all.Find(x => x.Id == n || x.DisplayName == n || x.Name == n) is { } exact) return exact;
        var near = n.Length > 0 ? all.Where(x => x.DisplayName.Contains(n) || n.Contains(x.DisplayName)).ToList() : [];
        if (near.Count == 1) return near[0];
        throw new CocException($"没有叫“{name}”的{RpgSystem.PcOf(all.Count > 0 ? all[0].Character!.System : default)}。在场的有：{(all.Count > 0 ? string.Join('、', all.Select(x => x.DisplayName)) : "无")}");
    }

    public static string Describe(CheckResult r)
    {
        var mod = r.Roll.Bonus == 0 ? "" : $"，{(r.Roll.Bonus > 0 ? "奖励" : "惩罚")}骰{Math.Abs(r.Roll.Bonus)}";
        return $"目标 {r.Target}（{Rules.Name(r.Difficulty)}{mod}），掷出 {r.Roll.Value}，{Rules.Name(r.Level)}，{(r.Success ? "通过" : "未通过")}";
    }

    private static StatusEvent Change(Seat seat, StatusPatch set, string note) => new(seat.Id, set, note);
    private static string NewId() => Guid.NewGuid().ToString();
    private static Status StatusOf(ActionContext c, Seat s) => c.State().Status[s.Id];

    private sealed record CheckOptions
    {
        public Difficulty Difficulty { get; init; }
        public int Bonus { get; init; }
        public bool Hidden { get; init; }
        public string? Reason { get; init; }
        public bool Pushed { get; init; }
        /// <summary>规则自动触发的检定，不能花幸运，也不能孤注一掷</summary>
        public bool Final { get; init; }
        public string? CheckId { get; init; }
    }

    private static async Task<(CheckResult Result, string Name, int LuckSpent)> DoCheck(ActionContext ctx, Seat seat, string skill, CheckOptions o)
    {
        var v = Sheet.Resolve(seat.Character!, skill, StatusOf(ctx, seat));
        var human = seat.Control != Control.Ai && !o.Hidden;
        if (human && ctx.Gates is { } g) await g.ConfirmRoll(seat, $"{v.Name}检定{(string.IsNullOrEmpty(o.Reason) ? "" : $"：{o.Reason}")}", ctx.Ct);
        // 等待期间数值可能已变化，掷骰前重新取
        v = Sheet.Resolve(seat.Character!, skill, StatusOf(ctx, seat));
        var boost = o.Pushed || o.Hidden ? null : BoostOf(ctx, seat);
        var result = Rules.Check(v.Value, o.Difficulty, Math.Min(2, o.Bonus + (boost is null ? 0 : 1)), ctx.Rng);
        var vis = o.Hidden ? Visibility.Kp : Visibility.Public;
        CheckEvent Event(int? spent) => new(o.CheckId ?? "", seat.Id, seat.DisplayName, v.Name, result)
        {
            Reason = o.Reason, Pushed = o.Pushed, Final = o.Final, LuckSpent = spent, Vis = vis,
        };
        o = o with { CheckId = o.CheckId ?? NewId() };
        await ctx.Emit(boost is null ? [Event(null)] : [Event(null), boost]);

        // 幸运与理智检定、孤注一掷不能花费幸运
        var spent = 0;
        if (human && !o.Pushed && !o.Final && v.Kind is not (ValueKind.Luck or ValueKind.San) && Rules.LuckCost(result) is { } cost
            && cost <= StatusOf(ctx, seat).Luck && ctx.Gates is { } gates && await gates.OfferLuck(seat, result, cost, ctx.Ct))
        {
            var luck = StatusOf(ctx, seat).Luck;
            spent = cost;
            result = result with
            {
                Success = true,
                Level = result.Difficulty switch { Difficulty.Extreme => Level.Extreme, Difficulty.Hard => Level.Hard, _ => Level.Regular },
            };
            await ctx.Emit([Event(cost), Change(seat, new() { Luck = Math.Max(0, luck - cost) }, $"花费 {cost} 点幸运")]);
        }
        var st = StatusOf(ctx, seat);
        // 用了奖励骰或幸运的成功不记成长
        if (result.Success && v.Kind == ValueKind.Skill && spent == 0 && result.Roll.Bonus <= 0 && !NoTick.Contains(v.Name) && !st.Ticked.Contains(v.Name))
            await ctx.Emit([Change(seat, new() { Ticked = [.. st.Ticked, v.Name] }, "") with { Vis = vis }]);
        return (result, v.Name, spent);
    }

    /// <summary>孤注一掷：重掷一次已失败的检定。</summary>
    public static async Task<string> Push(ActionContext ctx, string checkId)
    {
        var past = ctx.State().Events.OfType<CheckEvent>().Where(e => e.CheckId == checkId).ToList();
        if (past.LastOrDefault() is not { SeatId: { } seatId } last) throw new CocException("找不到这次检定");
        if (past.Any(e => e.Pushed)) throw new CocException("同一次检定只能孤注一掷一次");
        if (last.Final) throw new CocException("这类检定不能孤注一掷");
        if (!Rules.CanPush(last.Result)) throw new CocException("只有失败且不是大失败的检定才能孤注一掷");
        var seat = FindSeat(ctx.State(), seatId);
        var r = await DoCheck(ctx, seat, last.SkillName, new()
        {
            Difficulty = last.Result.Difficulty, Bonus = last.Result.Roll.Bonus, Reason = last.Reason, Pushed = true, CheckId = checkId, Hidden = last.Vis.IsKp,
        });
        return $"{seat.DisplayName}孤注一掷 {r.Name}：{Describe(r.Result)}";
    }

    /// <summary>执行一个动作，返回给 AI 看的结果。参数或规则不允许时抛出 CocException。</summary>
    public static Task<string> Run(ActionContext ctx, string name, JsonObject args, bool fromModel = false)
    {
        var a = new Args(args);
        if (fromModel && name is "answer_ruling" or "house_rule") throw new CocException("只有真人可以决定裁定和桌规");
        // 模型漏登记时先退回请求，避免掷完伤害却没有地方扣血。真人 KP 仍可单独掷骰。
        if (fromModel && ctx.System == RuleSystem.Coc7)
        {
            if (name == "combat" && (a.Str("action") is "start" or "add") && a.Objects("npcs").Any(n => !n.Has("hp")))
                throw new CocException("请给每个敌人填写 hp 后重新登记");
            if (name == "attack" && !a.Bool("reload"))
            {
                var s = ctx.State();
                var target = a.Str("target");
                var enemy = FindEnemy(s, target);
                if (enemy is null) throw new CocException($"尚未掷骰。请先用 combat {(s.Combat is null ? "start" : "add")} 登记{target}的 dex、hp 和 armor，再按顺序用 attack");
                if (enemy.Hp is null) throw new CocException($"{target}没有登记生命，尚未掷骰，请先核对敌人数值");
            }
        }
        if (MapActions.Contains(name))
        {
            // 地图和迷雾由全队共用，分头行动时改动会让另一组看到
            if (ctx.State().Split is not null && name is not ("map_area" or "look_map")) throw new CocException("分头行动时不能改动共用的地图，请用文字描述位置，会合后再用");
            return RunMap(ctx, name, a);
        }
        if (DeskActions.Contains(name)) return RunDesk(ctx, name, a);
        if (RulingActions.Contains(name)) return RunRuling(ctx, name, a);
        if (JourneyActions.Contains(name)) return RunJourney(ctx, name, a);
        if (SceneActions.Contains(name)) return RunScene(ctx, name, a);
        if (name == "consequence") return DoConsequence(ctx, a);
        if (name == "standing") return DoStanding(ctx, a, fromModel);
        if (name == "remember") return Remember(ctx, a, fromModel);
        if (name == "split_party") return SplitParty(ctx, a, fromModel);
        if (name is "attack" or "npc_attack") return WithHint(ctx, name, a);
        return RunRules(ctx, name, a);
    }

    /// <summary>攻击照规则结算，再附上地图上的距离。攻击前的位置为准。</summary>
    private static async Task<string> WithHint(ActionContext ctx, string name, Args a)
    {
        var hint = "";
        try
        {
            var who = a.Str(ctx.System == RuleSystem.Coc7 ? "investigator" : "character");
            hint = MapHint(ctx.State(), FindSeat(ctx.State(), who).DisplayName, name == "attack" ? a.Str("target") : a.Str("npc"));
        }
        catch (CocException)
        {
            // 参数不对时由动作本身报错
        }
        return await RunRules(ctx, name, a) + hint;
    }

    private static Task<string> RunRules(ActionContext ctx, string name, Args a)
    {
        if (ctx.System != RuleSystem.Coc7 && name is not ("roll_dice" or "give_clue" or "set_scene" or "whisper" or "combat" or "move_item" or "lookup_module" or "lookup_lore" or "lookup_rules")) return RunRpg(ctx, name, a);
        return name switch
        {
            "request_check" => RequestCheck(ctx, a),
            "npc_check" => NpcCheck(ctx, a),
            "opposed_check" => OpposedCheck(ctx, a),
            "attack" => CocAttack(ctx, a),
            "roll_dice" => RollDice(ctx, a),
            "san_check" => SanCheck(ctx, a),
            "apply_damage" => ApplyDamage(ctx, a),
            "update_status" => UpdateStatus(ctx, a),
            "new_day" => NewDay(ctx),
            "give_clue" => GiveClue(ctx, a),
            "set_scene" => SetScene(ctx, a),
            "whisper" => Whisper(ctx, a),
            "combat" => DoCombat(ctx, a),
            "move_item" => MoveItem(ctx, a),
            "lookup_module" => Task.FromResult(ctx.LookupModule(a.Str("query")) is { Length: > 0 } m ? m : "模组里没有找到相关内容"),
            "lookup_lore" => Task.FromResult(ctx.LookupLore(a.Str("query")) is { Length: > 0 } l ? l : "资料里没有找到相关内容"),
            "lookup_rules" => Task.FromResult(ctx.LookupRules(a.Str("query")) is { Length: > 0 } u ? u : "规则书里没有找到相关内容"),
            _ => throw new CocException($"没有名为 {name} 的工具"),
        };
    }

    private static async Task<string> RequestCheck(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        var r = await DoCheck(ctx, seat, a.Str("skill"), new() { Difficulty = a.Difficulty, Bonus = a.Bonus, Hidden = a.Bool("hidden"), Reason = a.Str("reason", "") });
        return $"{seat.DisplayName} {r.Name}：{Describe(r.Result)}{(r.LuckSpent > 0 ? $"（花费 {r.LuckSpent} 点幸运改为成功）" : "")}";
    }

    private static CheckEvent NpcEvent(string npc, string skill, CheckResult r, bool hidden) =>
        new(NewId(), null, npc, skill, r) { Vis = hidden ? Visibility.Kp : Visibility.Public };

    private static async Task<string> NpcCheck(ActionContext ctx, Args a)
    {
        string npc = a.Str("npc"), skill = a.Str("skill");
        int value = a.Int("value", 1, 999), bonus = a.Bonus;
        var (difficulty, hidden) = (a.Difficulty, a.Bool("hidden", true));
        var r = Rules.Check(value, difficulty, bonus, ctx.Rng);
        await ctx.Emit([NpcEvent(npc, skill, r, hidden)]);
        return $"{npc} {skill}：{Describe(r)}";
    }

    private static async Task<string> OpposedCheck(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        string npc = a.Str("npc"), npcSkill = a.Str("npc_skill");
        var npcValue = a.Int("npc_value", 1, 999);
        var melee = a.Choice("kind", "opposed", "opposed", "melee") == "melee";
        var attacking = a.Choice("attacker", "npc", "investigator", "npc") == "investigator";
        var dodge = a.Choice("defense", "dodge", "dodge", "fightback") == "dodge";
        var mine = await DoCheck(ctx, seat, a.Str("skill"), new() { Bonus = a.Bonus, Final = true, Reason = $"与{npc}对抗" });
        var theirs = Rules.Check(npcValue, rng: ctx.Rng);
        await ctx.Emit([NpcEvent(npc, npcSkill, theirs, false)]);
        var me = seat.DisplayName;
        string verdict;
        if (!melee)
            verdict = Rules.Opposed(mine.Result.Skill, mine.Result.Level, npcValue, theirs.Level) switch { "a" => $"{me}获胜", "b" => $"{npc}获胜", _ => "平局，双方僵持" };
        else
        {
            var (atk, def) = attacking ? (me, npc) : (npc, me);
            var winner = attacking ? Rules.ResolveMelee(mine.Result.Level, theirs.Level, dodge) : Rules.ResolveMelee(theirs.Level, mine.Result.Level, dodge);
            verdict = winner switch
            {
                "none" => "双方都没有命中",
                "attacker" => $"{atk}命中，应掷伤害",
                _ => dodge ? $"{def}成功闪避" : $"{def}反击命中，应掷伤害",
            };
        }
        return $"{me} {mine.Name}：{Describe(mine.Result)}\n{npc} {npcSkill}：{Describe(theirs)}\n判定：{verdict}";
    }

    private static async Task<string> RollDice(ActionContext ctx, Args a)
    {
        var (label, hidden) = (a.Str("label", "掷骰"), a.Bool("hidden"));
        var r = Dice.Roll(a.Str("expr"), ctx.Rng);
        await ctx.Emit([new RollEvent(label, r) { Vis = hidden ? Visibility.Kp : Visibility.Public }]);
        return $"{label}：{r.Expr} = {r.Total}";
    }

    private static async Task<string> CocAttack(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        var w = FindCocWeapon(seat, a.Str("weapon"));
        var c = seat.Character!;
        var me = seat.DisplayName;
        var st = StatusOf(ctx, seat);
        var maxAmmo = Rules.ParseWeaponInt(w.Ammo);

        if (a.Bool("reload"))
        {
            if (maxAmmo <= 0) throw new CocException($"{w.Name}不需要装填弹药");
            var ammo = new Dictionary<string, int>(st.Ammo ?? []) { [w.Name] = maxAmmo };
            await ctx.Emit([Change(seat, new() { Ammo = ammo }, $"{w.Name}装填弹药至 {maxAmmo}/{maxAmmo}")]);
            return $"{me}为{w.Name}装填弹药至 {maxAmmo}/{maxAmmo}";
        }

        var target = a.Str("target");
        var enemy = FindEnemy(ctx.State(), target);
        int? armorOverride = a.Has("armor") ? a.Int("armor", 0, 999) : null;
        var impale = a.Has("impale") ? a.Bool("impale") : Rules.IsImpaling(w);
        var isFirearm = (w.Skill.StartsWith("射击:", StringComparison.Ordinal) && !w.Skill.Contains('弓')) || maxAmmo > 0;
        var mode = a.Has("mode") ? a.Choice("mode", "single", "single", "multi", "auto", "melee") : (isFirearm ? "single" : "melee");
        var skillName = w.Skill.Length > 0 ? w.Skill : (isFirearm ? "射击:手枪" : Skills.Brawl);
        var db = c.Derived.Db;
        var damageExpr = w.Damage.Length > 0 ? w.Damage : "1D3+DB";

        // 校验表达式合法性
        Dice.Range(Rules.ReplaceDb(damageExpr, db));

        async Task<string> ResolveDamage(int normalHits, int impaleHits)
        {
            var totalHits = normalHits + impaleHits;
            var totalDmg = 0;
            var details = new List<string>();
            for (var i = 0; i < normalHits; i++)
            {
                var d = Rules.CocDamage(damageExpr, db, false, impale, ctx.Rng);
                totalDmg += d.Total;
                details.Add($"普通 {d.Total}");
            }
            for (var i = 0; i < impaleHits; i++)
            {
                var d = Rules.CocDamage(damageExpr, db, true, impale, ctx.Rng);
                totalDmg += d.Total;
                details.Add(d.Impaled ? $"贯穿 {d.Total}（满伤 {d.MaxPart}+掷 {d.Roll?.Total}）" : $"极难满伤 {d.Total}");
            }
            var label = $"{w.Name}伤害{(totalHits > 1 ? $"（命中 {totalHits} 发）" : impaleHits > 0 ? (impale ? "（贯穿）" : "（满伤）") : "")}";
            await ctx.Emit([new RollEvent(label, new(Rules.ReplaceDb(damageExpr, db), totalDmg, []))]);
            var msg = $"造成 {totalDmg} 点伤害{(details.Count > 1 || impaleHits > 0 ? $"（{string.Join("，", details)}）" : "")}";
            if (enemy is { Hp: not null })
            {
                var hurtLine = await HurtEnemy(ctx, enemy, totalDmg, armorOverride);
                if (hurtLine.Length > 0) return $"{msg}。{hurtLine}";
            }
            return $"{msg}，请结合{target}的护甲处理";
        }

        if (mode != "melee")
        {
            var defaultShots = mode == "auto" ? 3 : mode == "multi" ? 2 : 1;
            var shots = a.Int("shots", 1, 100, defaultShots);
            if (maxAmmo > 0)
            {
                var curAmmo = st.Ammo?.GetValueOrDefault(w.Name, maxAmmo) ?? maxAmmo;
                if (curAmmo < shots) throw new CocException($"{w.Name}弹药不足（剩余 {curAmmo}/{maxAmmo}），请先装填或减少发数");
            }
            var v = Sheet.Resolve(c, skillName, st);
            if (seat.Control != Control.Ai && ctx.Gates is { } g)
                await g.ConfirmRoll(seat, $"{w.Name}射击（{target}）", ctx.Ct);
            st = StatusOf(ctx, seat);
            v = Sheet.Resolve(c, skillName, st);
            var mal = Rules.ParseWeaponInt(w.Malfunction, 100);
            var res = Rules.CocFirearm(v.Value, a.Difficulty, a.Bonus, mal, mode, shots, ctx.Rng);
            var lines = new List<string>();
            for (var i = 0; i < res.Volleys.Count; i++)
            {
                var vol = res.Volleys[i];
                if (vol.Impossible)
                {
                    lines.Add($"第 {i + 1} 轮点射（{vol.Bullets} 发）：难度过高无法命中");
                    continue;
                }
                var checkId = NewId();
                var reason = mode == "single" ? $"射击{target}" : $"射击{target}（第 {i + 1} 轮，{vol.Bullets} 发）";
                await ctx.Emit([new CheckEvent(checkId, seat.Id, me, v.Name, vol.Check) { Final = mode != "single", Reason = reason }]);
                lines.Add($"{(mode == "single" ? $"{me} {v.Name}" : $"第 {i + 1} 轮点射（{vol.Bullets} 发）")}：{Describe(vol.Check)}{(vol.Malfunctioned ? "【故障卡壳！】" : "")}");
            }
            if (mode == "single" && res.Volleys.Count == 1 && !res.Malfunctioned && !res.Volleys[0].Check.Success
                && seat.Control != Control.Ai && Rules.LuckCost(res.Volleys[0].Check) is { } cost && cost <= st.Luck && ctx.Gates is { } gates
                && await gates.OfferLuck(seat, res.Volleys[0].Check, cost, ctx.Ct))
            {
                var luck = StatusOf(ctx, seat).Luck;
                var upgraded = res.Volleys[0].Check with
                {
                    Success = true,
                    Level = res.Volleys[0].Check.Difficulty switch { Difficulty.Extreme => Level.Extreme, Difficulty.Hard => Level.Hard, _ => Level.Regular },
                };
                await ctx.Emit([new CheckEvent(NewId(), seat.Id, me, v.Name, upgraded) { LuckSpent = cost, Reason = $"射击{target}" }, Change(seat, new() { Luck = Math.Max(0, luck - cost) }, $"花费 {cost} 点幸运")]);
                res = new([new(upgraded, 1, upgraded.Level is Level.Extreme or Level.Critical ? 0 : 1, upgraded.Level is Level.Extreme or Level.Critical ? 1 : 0, false, false)],
                    upgraded.Level is Level.Extreme or Level.Critical ? 0 : 1,
                    upgraded.Level is Level.Extreme or Level.Critical ? 1 : 0, 1, false);
                lines[^1] = $"{me} {v.Name}：{Describe(upgraded)}（花费 {cost} 点幸运改为成功）";
            }
            if (maxAmmo > 0)
            {
                var curAmmo = StatusOf(ctx, seat).Ammo?.GetValueOrDefault(w.Name, maxAmmo) ?? maxAmmo;
                var leftAmmo = Math.Max(0, curAmmo - res.AmmoUsed);
                var nextAmmo = new Dictionary<string, int>(StatusOf(ctx, seat).Ammo ?? []) { [w.Name] = leftAmmo };
                await ctx.Emit([Change(seat, new() { Ammo = nextAmmo }, $"{w.Name}弹药 {curAmmo} → {leftAmmo}")]);
                lines.Add($"弹药 {curAmmo} → {leftAmmo}/{maxAmmo}");
            }
            if (res.Malfunctioned) lines.Add($"{w.Name}发生故障卡壳，剩余子弹未能射出");
            if (res.NormalHits + res.ImpaleHits > 0) lines.Add(await ResolveDamage(res.NormalHits, res.ImpaleHits));
            else lines.Add("没有命中");
            return string.Join('\n', lines);
        }

        // 近战攻击
        var defense = a.Choice("defense", "none", "none", "dodge", "fightback");
        var hasDef = defense != "none" && a.Has("npc_value");
        if (!hasDef)
        {
            var r = await DoCheck(ctx, seat, skillName, new() { Difficulty = a.Difficulty, Bonus = a.Bonus, Reason = $"攻击{target}" });
            if (!r.Result.Success) return $"{me}用{w.Name}攻击{target}：{Describe(r.Result)}，没有命中";
            var ext = r.Result.Level is Level.Extreme or Level.Critical;
            return $"{me}用{w.Name}攻击{target}：{Describe(r.Result)}。\n{await ResolveDamage(ext ? 0 : 1, ext ? 1 : 0)}";
        }
        var npcSkill = a.Str("npc_skill", defense == "dodge" ? "闪避" : "格斗");
        var npcValue = a.Int("npc_value", 1, 999);
        var dodge = defense == "dodge";
        var mine = await DoCheck(ctx, seat, skillName, new() { Bonus = a.Bonus, Final = true, Reason = $"用{w.Name}攻击{target}" });
        var theirs = Rules.Check(npcValue, rng: ctx.Rng);
        await ctx.Emit([NpcEvent(target, npcSkill, theirs, false)]);
        var winner = Rules.ResolveMelee(mine.Result.Level, theirs.Level, dodge);
        var head = $"{me} {mine.Name}：{Describe(mine.Result)}\n{target} {npcSkill}：{Describe(theirs)}";
        if (winner == "attacker")
        {
            var ext = mine.Result.Level is Level.Extreme or Level.Critical;
            return $"{head}\n判定：{me}命中。\n{await ResolveDamage(ext ? 0 : 1, ext ? 1 : 0)}";
        }
        return $"{head}\n判定：{(winner == "none" ? "双方都没有命中" : dodge ? $"{target}成功闪避" : $"{target}反击命中，应对{me}调用 apply_damage")}";
    }

    private static async Task<string> SanCheck(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        string me = seat.DisplayName, reason = a.Str("reason", ""), loss = a.Str("loss");
        // 先检查格式，免得玩家点了掷骰才报错
        Rules.ParseSanLoss(loss);
        if (StatusOf(ctx, seat).San <= 0) throw new CocException($"{me}的理智已经归零");
        if (seat.Control != Control.Ai && ctx.Gates is { } g) await g.ConfirmRoll(seat, $"理智检定{(reason.Length > 0 ? $"：{reason}" : "")}", ctx.Ct);
        var st = StatusOf(ctx, seat);
        var r = Rules.SanCheck(st.San, st.DayStartSan, st.SanLostToday, loss, 0, ctx.Rng);
        await ctx.Emit([
            new SanEvent(seat.Id, reason, loss, r),
            Change(seat, new()
            {
                San = r.After, SanLostToday = st.SanLostToday + r.Loss,
                Sanity = r.Permanent ? Sanity.Permanent : r.Indefinite && st.Sanity != Sanity.Permanent ? Sanity.Indefinite : null,
            }, r.Loss == 0 ? "" : $"理智 {r.Before} → {r.After}"),
        ]);
        var notes = new List<string> { $"{me} 理智检定：掷出 {r.Roll.Value}，{(r.Fumble ? "大失败" : r.Success ? "成功" : "失败")}，损失 {r.Loss} 点，理智 {r.Before} → {r.After}" };
        if (r.Permanent) notes.Add($"{me}理智归零，陷入永久疯狂，不再受玩家控制");
        else
        {
            var bout = false;
            if (r.NeedsIntCheck)
            {
                var check = await DoCheck(ctx, seat, "智力", new() { Reason = "是否理解了眼前的恐怖", Final = true });
                if (check.Result.Success)
                {
                    bout = true;
                    var mad = Rules.RollMadness(ctx.Rng);
                    var cur = StatusOf(ctx, seat);
                    var condName = $"疯狂发作：{mad.Symptom}";
                    var nextConds = cur.Conditions.Contains(condName) ? cur.Conditions : [.. cur.Conditions, condName];
                    var nextRounds = new Dictionary<string, int>(cur.ConditionRounds ?? []) { [condName] = mad.Rounds };
                    await ctx.Emit([Change(seat, new()
                    {
                        Sanity = !r.Indefinite && cur.Sanity == Sanity.Ok ? Sanity.Temporary : null,
                        Conditions = nextConds,
                        ConditionRounds = nextRounds,
                    }, $"陷入疯狂发作：{mad.Symptom}（{mad.Rounds} 轮）")]);
                    notes.Add($"智力检定成功，{me}陷入疯狂发作：{mad.Symptom}（{mad.Description}），持续 {mad.Rounds} 轮");
                }
                else notes.Add("智力检定失败，压抑了记忆，没有陷入临时疯狂");
            }
            if (r.Indefinite)
            {
                notes.Add($"当日损失已达五分之一，{me}陷入不定期疯狂");
                if (!bout)
                {
                    var mad = Rules.RollMadness(ctx.Rng);
                    var cur = StatusOf(ctx, seat);
                    var condName = $"疯狂发作：{mad.Symptom}";
                    var nextConds = cur.Conditions.Contains(condName) ? cur.Conditions : [.. cur.Conditions, condName];
                    var nextRounds = new Dictionary<string, int>(cur.ConditionRounds ?? []) { [condName] = mad.Rounds };
                    await ctx.Emit([Change(seat, new() { Conditions = nextConds, ConditionRounds = nextRounds }, $"疯狂发作：{mad.Symptom}（{mad.Rounds} 轮）")]);
                    notes.Add($"发作症状：{mad.Symptom}（{mad.Description}），持续 {mad.Rounds} 轮");
                }
            }
        }
        return string.Join('。', notes);
    }

    private static async Task<string> ApplyDamage(ActionContext ctx, Args a)
    {
        var who = a.Str("investigator");
        var armor = a.Int("armor", 0, 999, 0);
        var hasArmor = a.Has("armor");
        Seat? seat = null;
        try { seat = FindSeat(ctx.State(), who); }
        catch (CocException)
        {
            if (FindEnemy(ctx.State(), who) is { Hp: not null } enemy)
            {
                var r = Dice.Roll(a.Str("damage"), ctx.Rng);
                if (r.Groups.Count > 0) await ctx.Emit([new RollEvent($"对{enemy.Name}的伤害", r)]);
                return await HurtEnemy(ctx, enemy, r.Total, hasArmor ? armor : null);
            }
            throw;
        }
        var roll = Dice.Roll(a.Str("damage"), ctx.Rng);
        return await Hurt(ctx, seat, roll.Total, armor, a.Str("reason", ""), roll.Groups.Count > 0 ? new RollEvent($"对{seat.DisplayName}的伤害", roll) : null);
    }

    private static async Task<string> Hurt(ActionContext ctx, Seat seat, int amount, int armor, string reason, RollEvent? roll)
    {
        var me = seat.DisplayName;
        var st = StatusOf(ctx, seat);
        if (st.Life == LifeState.Dead) throw new CocException($"{me}已经死亡");
        var r = Rules.ApplyDamage(st.Hp, seat.Character!.Derived.HpMax, st.MajorWound, amount, armor);
        var notes = new List<string> { $"受到 {r.Damage} 点伤害，生命 {st.Hp} → {r.Hp}" };
        if (r.NewMajorWound) notes.Add("受到重伤");
        if (r.Life != LifeState.Ok) notes.Add(r.Life switch { LifeState.Unconscious => "陷入昏迷", LifeState.Dying => "濒死，需尽快急救", _ => "当场死亡" });
        var change = Change(seat, new() { Hp = r.Hp, MajorWound = r.MajorWound, Life = r.Life }, string.Join('；', notes.Prepend(reason).Where(x => x.Length > 0)));
        await ctx.Emit(roll is null ? [change] : [roll, change]);
        if (r.NeedsConCheck)
        {
            var con = await DoCheck(ctx, seat, "体质", new() { Reason = "重伤后保持清醒", Final = true });
            if (!con.Result.Success) await ctx.Emit([Change(seat, new() { Life = LifeState.Unconscious }, "因重伤昏迷")]);
            notes.Add(con.Result.Success ? "体质检定成功，仍保持清醒" : "体质检定失败，昏迷");
        }
        return me + string.Join('，', notes);
    }

    private static async Task<string> UpdateStatus(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        var me = seat.DisplayName;
        int Delta(string key) => a.Int(key, -999, 999, 0);
        int hp = Delta("hp"), mp = Delta("mp"), sanDelta = Delta("san"), luck = Delta("luck"), mythos = a.Int("mythos", 0, 99, 0);
        string[] addC = a.List("add_conditions"), delC = a.List("remove_conditions"), addI = a.List("add_items"), delI = a.List("remove_items");
        var condRounds = a.Map("condition_rounds");
        var reloadName = a.Str("reload_weapon", "");
        bool heal = a.Bool("heal_major_wound"), recover = a.Bool("recover_sanity");
        var reason = a.Str("reason", "");

        // 物品名不对时先报错，免得伤害已经写入
        ChangeItems(StatusOf(ctx, seat), new(), addI, delI);
        var notes = new List<string>();
        if (hp < 0) notes.Add((await Hurt(ctx, seat, -hp, 0, reason, null))[me.Length..]);
        var d = seat.Character!.Derived;
        var st = StatusOf(ctx, seat);
        var set = new StatusPatch();
        int Shift(string label, int from, int by, int max)
        {
            var to = Math.Clamp(from + by, 0, Math.Max(max, 0));
            notes.Add($"{label} {from} → {to}");
            return to;
        }
        var known = st.Skills.TryGetValue(Skills.Mythos, out var m) ? m : seat.Character.Skills.GetValueOrDefault(Skills.Mythos);
        if (mythos > 0)
        {
            known = Shift(Skills.Mythos, known, mythos, 99);
            set = set with { Skills = new(st.Skills) { [Skills.Mythos] = known } };
        }
        if (hp > 0)
        {
            if (st.Life == LifeState.Dead) throw new CocException($"{me}已经死亡");
            set = set with { Hp = Shift("生命", st.Hp, hp, d.HpMax), Life = LifeState.Ok };
        }
        if (mp != 0) set = set with { Mp = Shift("魔法", st.Mp, mp, d.MpMax) };
        if (luck != 0) set = set with { Luck = Shift("幸运", st.Luck, luck, 99) };
        // 神话知识增长会压低理智上限
        var san = Math.Clamp(st.San + sanDelta, 0, 99 - known);
        if (san != st.San)
        {
            notes.Add($"理智 {st.San} → {san}");
            set = set with { San = san, SanLostToday = san < st.San ? st.SanLostToday + st.San - san : null, Sanity = san == 0 ? Sanity.Permanent : null };
        }
        if (heal)
        {
            set = set with { MajorWound = false };
            if (st.MajorWound) notes.Add("重伤痊愈");
        }
        if (recover && st.Sanity != Sanity.Permanent && san > 0)
        {
            set = set with { Sanity = Sanity.Ok };
            var madConds = st.Conditions.Where(x => x.StartsWith("疯狂发作", StringComparison.Ordinal)).ToArray();
            if (madConds.Length > 0) delC = [.. delC, .. madConds];
            if (st.Sanity != Sanity.Ok || madConds.Length > 0) notes.Add("恢复神智");
        }
        if (addC.Length + delC.Length + condRounds.Count > 0)
        {
            var (nextC, nextR, added, removed) = MergeConditions(st.Conditions, st.ConditionRounds, addC, delC, condRounds);
            set = set with { Conditions = nextC, ConditionRounds = nextR ?? (st.ConditionRounds is null ? null : []) };
            if (added.Count > 0) notes.Add($"状态：{string.Join('、', added)}");
            if (removed.Count > 0) notes.Add($"解除：{string.Join('、', removed)}");
        }
        if (reloadName.Length > 0)
        {
            var w = FindCocWeapon(seat, reloadName);
            var maxAmmo = Rules.ParseWeaponInt(w.Ammo);
            if (maxAmmo <= 0) throw new CocException($"{w.Name}不需要装填弹药");
            set = set with { Ammo = new(st.Ammo ?? []) { [w.Name] = maxAmmo } };
            notes.Add($"{w.Name}装填至 {maxAmmo}/{maxAmmo}");
        }
        await ctx.Update(s =>
        {
            var (full, itemNotes) = ChangeItems(s.Status[seat.Id], set, addI, delI);
            notes.AddRange(itemNotes);
            return full == new StatusPatch() ? [] : [Change(seat, full, string.Join('；', notes.Prepend(reason).Where(x => x.Length > 0)))];
        });
        return $"{me}：{(notes.Count > 0 ? string.Join('；', notes) : "没有变化")}";
    }

    private static async Task<string> NewDay(ActionContext ctx)
    {
        var s = ctx.State();
        await ctx.Emit([.. Investigators(s).Select(x => Change(x, new() { DayStartSan = s.Status[x.Id].San, SanLostToday = 0 }, "新的一天"))]);
        return "已进入新的一天";
    }

    private static Visibility Only(ActionContext ctx, string[] names) => Visibility.For(names.Select(n => FindSeat(ctx.State(), n).Id).ToArray());

    private static async Task<string> GiveClue(ActionContext ctx, Args a)
    {
        string title = a.Str("title"), text = a.Str("text");
        var to = a.List("to");
        var old = ctx.State().Clues.Find(c => c.Title == title);
        await ctx.Emit([new ClueEvent(old?.ClueId ?? NewId(), title, text) { Vis = to.Length > 0 ? Only(ctx, to) : Visibility.Public }]);
        return $"线索“{title}”已记录";
    }

    private static async Task<string> SetScene(ActionContext ctx, Args a)
    {
        var (title, time) = (a.Str("title"), a.Str("time", ""));
        var first = ctx.State().SceneNow is null;
        await ctx.Emit([new SceneEvent(title, a.Str("description", ""), time.Length > 0 ? time : null)]);
        // 开场不算换场景
        var ticks = first ? [] : TickScene(ctx.State()).ToList();
        if (ticks.Count > 0) await ctx.Emit(ticks);
        var due = ctx.State().Consequences.Where(e => Ledger.Due(ctx.State(), e.Item)).Select(e => $"\n- {e.Item.Id[..Math.Min(8, e.Item.Id.Length)]} {Ledger.Line(e.Item)}").ToList();
        return $"场景已切换为“{title}”{string.Concat(ticks.Select(t => $"。{t.Note}"))}{(due.Count > 0 ? $"\n可以兑现的后果：{string.Concat(due)}" : "")}";
    }

    private static async Task<string> Whisper(ActionContext ctx, Args a)
    {
        var to = a.List("to");
        if (to.Length == 0) throw new CocException("参数不正确：to 不能为空");
        await ctx.Emit([new MessageEvent(Channel.Narration, "KP", a.Str("text")) { Vis = Only(ctx, to) }]);
        return "已私下告知";
    }

    private static Combatant MakeNpc(RuleSystem system, string id, Args n, int dex)
    {
        var hp = n.Has("hp") ? n.Int("hp", 1, 9999) : (int?)null;
        int? armor = system switch
        {
            RuleSystem.Dnd5e => n.Has("ac") ? n.Int("ac", 1, 40) : null,
            RuleSystem.Cpred => n.Has("sp") ? n.Int("sp", 0, 30) : null,
            _ => n.Has("armor") ? n.Int("armor", 0, 999) : null,
        };
        int? headArmor = system == RuleSystem.Cpred
            ? (n.Has("head_sp") ? n.Int("head_sp", 0, 30) : armor)
            : null;
        return new(id, n.Str("name"), dex, null, hp, hp, armor, headArmor, hp is not null ? Rules.EnemyInjury(hp.Value, hp.Value) : null);
    }

    private static async Task<string> DoCombat(ActionContext ctx, Args a)
    {
        var s = ctx.State();
        switch (a.Choice("action", "", "start", "next", "end", "add", "update"))
        {
            case "end":
                var how = a.Choice("outcome", "", "", "won", "fled", "talked", "evaded", "captured") switch
                {
                    "won" => "打赢了", "fled" => "成功撤离", "talked" => "谈成了", "evaded" => "躲过去了", "captured" => "制服了对方", _ => "",
                };
                var over = how.Length > 0 ? $"战斗结束：{how}" : null;
                if (s.Combat is not null) await ctx.Emit([new CombatEvent((Combat?)null, over)]);
                return over ?? "战斗结束";
            case "start":
                if (ctx.System != RuleSystem.Coc7)
                {
                    var rolled = RpgInitiative(ctx, a);
                    if (rolled.Count == 0) throw new CocException("没有可以参战的角色");
                    var fight = new Combat(1, 0, rolled);
                    var spots = PlaceFighters(s, fight);
                    await ctx.Emit(spots is null ? [new CombatEvent(fight)] : [new CombatEvent(fight), spots.Value.Event]);
                    return $"第 1 轮，先攻顺序：{string.Join(" → ", rolled.Select(x => $"{x.Name}({x.Dex})"))}。现在轮到 {rolled[0].Name}{spots?.Text}";
                }
                var npcs = a.Objects("npcs").Select((n, i) => MakeNpc(ctx.System, $"npc{i}", n, n.Int("dex", 0, 999)));
                var order = Here(s).Where(x => s.Status[x.Id].Life == LifeState.Ok)
                    .Select(x => new Combatant(x.Id, x.DisplayName, x.Character!.Attrs.DEX, x.Id)).Concat(npcs).OrderByDescending(x => x.Dex).ToList();
                if (order.Count == 0) throw new CocException("没有可以参战的角色");
                var battle = new Combat(1, 0, order);
                var places = PlaceFighters(s, battle);
                await ctx.Emit(places is null ? [new CombatEvent(battle)] : [new CombatEvent(battle), places.Value.Event]);
                return $"第 1 轮，行动顺序：{string.Join(" → ", order.Select(x => $"{x.Name}({x.Dex})"))}。现在轮到 {order[0].Name}{places?.Text}";
            case "add":
            {
                if (s.Combat is not { } cur) throw new CocException("当前没有战斗，请先 start");
                var currentId = cur.Order[cur.Turn].Id;
                var existing = cur.Order.Count(x => x.SeatId is null);
                var added = a.Objects("npcs").Select((n, i) =>
                {
                    var init = ctx.System == RuleSystem.Coc7
                        ? n.Int("dex", 0, 999)
                        : ctx.Rng(ctx.System == RuleSystem.Cpred ? 10 : 20) + n.Int("initiative", -99, 99, 0);
                    return MakeNpc(ctx.System, $"npc{existing + i}_{Guid.NewGuid().ToString("N")[..4]}", n, init);
                }).ToList();
                if (added.Count == 0) throw new CocException("请提供要加入战斗的敌人");
                var nextOrder = cur.Order.Concat(added).OrderByDescending(x => x.Dex).ToList();
                var nextTurn = Math.Max(0, nextOrder.FindIndex(x => x.Id == currentId));
                var note = $"敌人加入战斗：{string.Join('、', added.Select(x => x.Name))}";
                var bigger = new Combat(cur.Round, nextTurn, nextOrder);
                var where = PlaceFighters(s, bigger);
                await ctx.Emit(where is null ? [new CombatEvent(bigger, note)] : [new CombatEvent(bigger, note), where.Value.Event]);
                return $"{note}。当前仍轮到 {nextOrder[nextTurn].Name}{where?.Text}";
            }
            case "update":
            {
                if (s.Combat is not { } cur) throw new CocException("当前没有战斗，请先 start");
                var enemy = FindEnemy(s, a.Str("target")) ?? throw new CocException($"战斗中没有叫“{a.Str("target")}”的敌人");
                var hp = enemy.Hp;
                var hpMax = enemy.HpMax;
                var armor = enemy.Armor;
                var headArmor = enemy.HeadArmor;
                var notes = new List<string>();
                if (a.Has("hp"))
                {
                    var delta = a.Int("hp", -999, 999);
                    if (hp is not null && hpMax is not null)
                    {
                        hp = Math.Clamp(hp.Value + delta, 0, hpMax.Value);
                        notes.Add($"{Rules.EnemyInjury(hp.Value, hpMax.Value)}");
                    }
                }
                if (ctx.System == RuleSystem.Dnd5e && a.Has("ac")) armor = a.Int("ac", 1, 40);
                else if (ctx.System == RuleSystem.Cpred)
                {
                    if (a.Has("sp")) armor = a.Int("sp", 0, 30);
                    if (a.Has("head_sp")) headArmor = a.Int("head_sp", 0, 30);
                }
                else if (a.Has("armor")) armor = a.Int("armor", 0, 999);

                var conds = enemy.Conditions;
                var condRounds = enemy.ConditionRounds;
                var addC = a.List("add_conditions");
                var delC = a.List("remove_conditions");
                var expR = a.Map("condition_rounds");
                if (addC.Length + delC.Length + expR.Count > 0)
                {
                    var (nextC, nextR, added, removed) = MergeConditions(conds ?? [], condRounds, addC, delC, expR);
                    conds = nextC.Count > 0 ? nextC : null;
                    condRounds = nextR;
                    if (added.Count > 0) notes.Add($"状态：{string.Join('、', added)}");
                    if (removed.Count > 0) notes.Add($"解除：{string.Join('、', removed)}");
                }
                var injury = hp is not null && hpMax is not null ? Rules.EnemyInjury(hp.Value, hpMax.Value) : enemy.Injury;
                var updated = enemy with { Hp = hp, Armor = armor, HeadArmor = headArmor, Injury = injury, Conditions = conds, ConditionRounds = condRounds };
                var nextOrder = cur.Order.Select(x => x.Id == enemy.Id ? updated : x).ToList();
                var note = notes.Count > 0 ? $"{enemy.Name}：{string.Join('；', notes)}" : $"{enemy.Name}状态已更新";
                await ctx.Emit([new CombatEvent(cur with { Order = nextOrder }, note)]);
                var kpInfo = hp is not null && hpMax is not null ? $"（生命 {hp}/{hpMax}）" : "";
                return $"{note}{kpInfo}";
            }
        }
        if (s.Combat is not { } c) throw new CocException("当前没有战斗，请先 start");
        var (round, turn) = (c.Round, c.Turn);
        // 跳过已倒下的调查员与敌人；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
        for (var i = 0; i < c.Order.Count; i++)
        {
            if (++turn >= c.Order.Count)
            {
                turn = 0;
                round++;
            }
            var who = c.Order[turn];
            if (who.SeatId is null)
            {
                if (who.Hp is not <= 0) break;
                continue;
            }
            if (s.Status.TryGetValue(who.SeatId, out var st) && (st.Life == LifeState.Ok || (ctx.System != RuleSystem.Coc7 && st.Life == LifeState.Dying))) break;
        }
        var orderNow = c.Order;
        var expiredNotes = new List<string>();
        var eventsToEmit = new List<GameEvent>();
        if (round > c.Round)
        {
            // 跨轮：倒数所有角色和敌人的限时状态
            foreach (var seat in Here(s))
            {
                var st = s.Status[seat.Id];
                if (st.ConditionRounds is not { Count: > 0 }) continue;
                var ticked = Rules.TickConditions(st.Conditions, st.ConditionRounds);
                var expNote = ticked.Expired.Count > 0 ? $"状态到期已解除：{string.Join('、', ticked.Expired)}" : "";
                if (ticked.Expired.Count > 0) expiredNotes.Add($"{seat.DisplayName}的「{string.Join('、', ticked.Expired)}」已到期");
                eventsToEmit.Add(Change(seat, new() { Conditions = ticked.Conditions, ConditionRounds = ticked.Rounds ?? [] }, expNote));
            }
            orderNow = [.. orderNow.Select(x =>
            {
                if (x.SeatId is not null || x.ConditionRounds is not { Count: > 0 }) return x;
                var ticked = Rules.TickConditions(x.Conditions ?? [], x.ConditionRounds);
                if (ticked.Expired.Count > 0) expiredNotes.Add($"{x.Name}的「{string.Join('、', ticked.Expired)}」已到期");
                return x with { Conditions = ticked.Conditions.Count > 0 ? ticked.Conditions : null, ConditionRounds = ticked.Rounds };
            })];
            foreach (var clock in TickClocks(s))
            {
                eventsToEmit.Add(clock);
                expiredNotes.Add(clock.Note);
            }
        }
        eventsToEmit.Insert(0, new CombatEvent(new Combat(round, turn, orderNow)));
        await ctx.Emit(eventsToEmit);
        var dying = ctx.System != RuleSystem.Coc7 && orderNow[turn].SeatId is { } now && s.Status.TryGetValue(now, out var ns) && ns.Life == LifeState.Dying;
        var tail = expiredNotes.Count > 0 ? $"。提醒：{string.Join('；', expiredNotes)}" : "";
        return $"第 {round} 轮，轮到 {orderNow[turn].Name}{(dying ? "（濒死，请用 death_save）" : "")}{tail}";
    }
}
