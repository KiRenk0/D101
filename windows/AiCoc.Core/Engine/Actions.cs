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
    public required Rng Rng { get; init; }
    public IGates? Gates { get; init; }
    public required Func<string, string> LookupModule { get; init; }
    public required Func<string, string> LookupLore { get; init; }
    public Func<string, string> LookupRules { get; init; } = _ => "";
    /// <summary>规则书给出的默认检定方式，只用于通用规则</summary>
    public RuleSheet? Check { get; init; }
    public CancellationToken Ct { get; init; }
}

/// <summary>读取并校验动作参数。模型常把数字写成字符串，这里一并接受。</summary>
internal sealed class Args(JsonObject o)
{
    private static CocException Bad(string key, string why) => new($"参数不正确：{key} {why}");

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
        var result = Rules.Check(v.Value, o.Difficulty, o.Bonus, ctx.Rng);
        var vis = o.Hidden ? Visibility.Kp : Visibility.Public;
        CheckEvent Event(int? spent) => new(o.CheckId ?? "", seat.Id, seat.DisplayName, v.Name, result)
        {
            Reason = o.Reason, Pushed = o.Pushed, Final = o.Final, LuckSpent = spent, Vis = vis,
        };
        o = o with { CheckId = o.CheckId ?? NewId() };
        await ctx.Emit([Event(null)]);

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
    public static Task<string> Run(ActionContext ctx, string name, JsonObject args)
    {
        var a = new Args(args);
        if (ctx.System != RuleSystem.Coc7 && name is not ("roll_dice" or "give_clue" or "set_scene" or "whisper" or "combat" or "lookup_module" or "lookup_lore" or "lookup_rules")) return RunRpg(ctx, name, a);
        return name switch
        {
            "request_check" => RequestCheck(ctx, a),
            "npc_check" => NpcCheck(ctx, a),
            "opposed_check" => OpposedCheck(ctx, a),
            "roll_dice" => RollDice(ctx, a),
            "san_check" => SanCheck(ctx, a),
            "apply_damage" => ApplyDamage(ctx, a),
            "update_status" => UpdateStatus(ctx, a),
            "new_day" => NewDay(ctx),
            "give_clue" => GiveClue(ctx, a),
            "set_scene" => SetScene(ctx, a),
            "whisper" => Whisper(ctx, a),
            "combat" => DoCombat(ctx, a),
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
            if (r.NeedsIntCheck)
            {
                var check = await DoCheck(ctx, seat, "智力", new() { Reason = "是否理解了眼前的恐怖", Final = true });
                if (check.Result.Success)
                {
                    var rounds = Dice.Roll("1D10", ctx.Rng).Total;
                    if (!r.Indefinite && StatusOf(ctx, seat).Sanity == Sanity.Ok) await ctx.Emit([Change(seat, new() { Sanity = Sanity.Temporary }, "陷入临时疯狂")]);
                    notes.Add($"智力检定成功，{me}陷入疯狂发作，持续 {rounds} 轮，请描述其症状");
                }
                else notes.Add("智力检定失败，压抑了记忆，没有陷入临时疯狂");
            }
            if (r.Indefinite) notes.Add($"当日损失已达五分之一，{me}陷入不定期疯狂");
        }
        return string.Join('。', notes);
    }

    private static async Task<string> ApplyDamage(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("investigator"));
        var armor = a.Int("armor", 0, 999, 0);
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
        bool heal = a.Bool("heal_major_wound"), recover = a.Bool("recover_sanity");
        var reason = a.Str("reason", "");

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
            if (st.Sanity != Sanity.Ok) notes.Add("恢复神智");
        }
        if (addC.Length + delC.Length > 0) set = set with { Conditions = [.. st.Conditions.Except(delC).Union(addC)] };
        if (addI.Length + delI.Length > 0) set = set with { Items = [.. st.Items.Where(x => !delI.Contains(x)), .. addI] };
        foreach (var (label, xs) in new[] { ("获得", addI), ("失去", delI), ("状态", addC), ("解除", delC) })
            if (xs.Length > 0) notes.Add($"{label}：{string.Join('、', xs)}");
        if (set != new StatusPatch()) await ctx.Emit([Change(seat, set, string.Join('；', notes.Prepend(reason).Where(x => x.Length > 0)))]);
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
        await ctx.Emit([new SceneEvent(title, a.Str("description", ""), time.Length > 0 ? time : null)]);
        return $"场景已切换为“{title}”";
    }

    private static async Task<string> Whisper(ActionContext ctx, Args a)
    {
        var to = a.List("to");
        if (to.Length == 0) throw new CocException("参数不正确：to 不能为空");
        await ctx.Emit([new MessageEvent(Channel.Narration, "KP", a.Str("text")) { Vis = Only(ctx, to) }]);
        return "已私下告知";
    }

    private static async Task<string> DoCombat(ActionContext ctx, Args a)
    {
        var s = ctx.State();
        switch (a.Choice("action", "", "start", "next", "end"))
        {
            case "end":
                if (s.Combat is not null) await ctx.Emit([new CombatEvent((Combat?)null)]);
                return "战斗结束";
            case "start":
                if (ctx.System != RuleSystem.Coc7)
                {
                    var rolled = RpgInitiative(ctx, a);
                    if (rolled.Count == 0) throw new CocException("没有可以参战的角色");
                    await ctx.Emit([new CombatEvent(new Combat(1, 0, rolled))]);
                    return $"第 1 轮，先攻顺序：{string.Join(" → ", rolled.Select(x => $"{x.Name}({x.Dex})"))}。现在轮到 {rolled[0].Name}";
                }
                var npcs = a.Objects("npcs").Select((n, i) => new Combatant($"npc{i}", n.Str("name"), n.Int("dex", 0, 999)));
                var order = Investigators(s).Where(x => s.Status[x.Id].Life == LifeState.Ok)
                    .Select(x => new Combatant(x.Id, x.DisplayName, x.Character!.Attrs.DEX, x.Id)).Concat(npcs).OrderByDescending(x => x.Dex).ToList();
                if (order.Count == 0) throw new CocException("没有可以参战的角色");
                await ctx.Emit([new CombatEvent(new Combat(1, 0, order))]);
                return $"第 1 轮，行动顺序：{string.Join(" → ", order.Select(x => $"{x.Name}({x.Dex})"))}。现在轮到 {order[0].Name}";
        }
        if (s.Combat is not { } c) throw new CocException("当前没有战斗，请先 start");
        var (round, turn) = (c.Round, c.Turn);
        // 跳过已倒下的调查员；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
        for (var i = 0; i < c.Order.Count; i++)
        {
            if (++turn >= c.Order.Count)
            {
                turn = 0;
                round++;
            }
            if (c.Order[turn].SeatId is not { } id || (s.Status.TryGetValue(id, out var st) && (st.Life == LifeState.Ok || (ctx.System != RuleSystem.Coc7 && st.Life == LifeState.Dying)))) break;
        }
        await ctx.Emit([new CombatEvent(new Combat(round, turn, c.Order))]);
        var dying = ctx.System != RuleSystem.Coc7 && c.Order[turn].SeatId is { } now && s.Status.TryGetValue(now, out var ns) && ns.Life == LifeState.Dying;
        return $"第 {round} 轮，轮到 {c.Order[turn].Name}{(dying ? "（濒死，请用 death_save）" : "")}";
    }
}
