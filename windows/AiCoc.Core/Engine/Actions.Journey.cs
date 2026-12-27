using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>时间、赶路、休整和据点，各规则通用。</summary>
public static partial class Actions
{
    private static readonly HashSet<string> JourneyActions = ["pass_time", "region", "travel", "downtime", "base"];
    private static readonly ToolDef[] JourneyTools = Json.Read<ToolDef[]>(GameData.Text("tool-journey.json"));

    private static Task<string> RunJourney(ActionContext ctx, string name, Args a) => name switch
    {
        "pass_time" => PassTime(ctx, a), "region" => Region(ctx, a), "travel" => Travel(ctx, a), "downtime" => Downtime(ctx, a), _ => Base(ctx, a),
    };

    /// <summary>时间往前走，连带推进按天计的进度钟；COC7 跨天时重置当天的理智损失。</summary>
    private static List<GameEvent> Elapse(ActionContext ctx, GameState s, int hours, out string text)
    {
        if (s.Hours + hours > Journey.MaxHours) throw new CocException("时间过得太久了");
        var to = s.Hours + hours;
        var days = Journey.Day(to) - Journey.Day(s.Hours);
        // 原因可能只有一组人知道，公开的记录里只写过了多久
        var events = new List<GameEvent> { new TimeEvent(to) { Note = $"过了 {Journey.Span(hours)}，现在是{Journey.Clock(to)}" } };
        text = ((TimeEvent)events[0]).Note;
        if (days > 0)
        {
            foreach (var c in s.Clocks.Where(c => c.Clock is { EachDay: > 0, Full: false }))
            {
                var next = c.Clock.Add((int)Math.Min(1000L, (long)c.Clock.EachDay * days));
                var note = $"“{next.Title}”推进到 {Fraction(next)}";
                events.Add(new ClockEvent(next) { Vis = c.Vis, Note = note });
                text += $"。{note}";
            }
            if (ctx.System == RuleSystem.Coc7) events.AddRange(Investigators(s).Select(x => Change(x, new() { DayStartSan = s.Status[x.Id].San, SanLostToday = 0 }, "")));
        }
        return events;
    }

    /// <summary>写完之后，看看有没有到期的事。</summary>
    private static string DueText(GameState s)
    {
        var due = s.Consequences.Where(e => Ledger.Due(s, e.Item)).Select(e => $"\n- {e.Item.Id[..Math.Min(8, e.Item.Id.Length)]} {Ledger.Line(e.Item)}").ToList();
        var late = s.Memories.Where(e => Memories.Late(e.Memory, s.Hours)).Select(e => $"\n- {e.Memory.Id[..Math.Min(8, e.Memory.Id.Length)]} {Memories.Line(e.Memory)}").ToList();
        return $"{(due.Count > 0 ? $"\n可以兑现的后果：{string.Concat(due)}" : "")}{(late.Count > 0 ? $"\n已经过了期限：{string.Concat(late)}" : "")}";
    }

    private static async Task<string> PassTime(ActionContext ctx, Args a)
    {
        var hours = a.Int("hours", 0, 24 * 365, 0) + a.Int("days", 0, 365, 0) * Journey.DayHours;
        if (hours == 0) throw new CocException("请写明过了几小时或几天");
        if (ctx.State().Combat is not null) throw new CocException("战斗中按轮计算，结束后再推进时间");
        var text = "";
        await ctx.Update(s => Elapse(ctx, s, hours, out text));
        return text + DueText(ctx.State());
    }

    private static RegionPlace FindPlace(GameState s, string name) => s.Places.Find(p => p.Item.Id == name)?.Item ?? s.Places.Find(p => p.Item.Name == name.Trim())?.Item
        ?? throw new CocException($"路线图上没有“{name}”。已有：{(s.Places.Count > 0 ? string.Join('、', s.Places.Select(p => p.Item.Name)) : "无")}");

    private static async Task<string> Region(ActionContext ctx, Args a)
    {
        var action = a.Choice("action", "place", "place", "route", "remove", "here");
        var text = "";
        await ctx.Update(s =>
        {
            Visibility See(bool hidden) => hidden ? Visibility.Kp : Visibility.Public;
            if (action == "place")
            {
                var name = Limited(a, "name", 40);
                if (name.Length == 0) throw new CocException("请写明地点的名字");
                var old = s.Places.Find(p => p.Item.Id == a.Str("id", "") || p.Item.Name == name)?.Item;
                if (old is null && s.Places.Count >= Ledger.MaxCount) throw new CocException("地点太多了，先移除用不到的");
                var made = (old ?? new(NewId(), name) { Game = s.Story }) with { Name = name, Note = Limited(a, "note", 200, old?.Note ?? ""), Hidden = a.Bool("hidden", old?.Hidden ?? false) };
                text = $"已记下地点：{made.Name}";
                List<GameEvent> events = [new PlaceEvent(made) { Vis = See(made.Hidden) }];
                // 由公开改为隐藏：先让玩家那边的消失，通往这里的路也一样
                if (made.Hidden && old is { Hidden: false })
                {
                    if (s.Here == old.Id) throw new CocException("大家正在这里，不能藏起来");
                    events.Insert(0, new PlaceEvent(old) { Removed = true });
                    foreach (var r in s.Routes.Where(r => !r.Item.Hidden && (r.Item.From == old.Id || r.Item.To == old.Id)))
                        events.AddRange([r with { Removed = true }, new RouteEvent(r.Item with { Hidden = true }) { Vis = Visibility.Kp }]);
                }
                // 第一个地点就是大家现在所在的地方
                if (s.Here is null && !made.Hidden && s.Split is null) events.Add(new TravelEvent(made.Id));
                return events;
            }
            if (action == "here")
            {
                var at = FindPlace(s, a.Str("name"));
                text = $"大家在{at.Name}";
                return s.Here == at.Id ? [] : [.. Found(s, at.Id, null), new TravelEvent(at.Id) { Note = text }];
            }
            if (action == "remove")
            {
                if (a.Has("to"))
                {
                    var (x, y) = (FindPlace(s, a.Str("name")), FindPlace(s, a.Str("to")));
                    var route = s.Routes.Find(r => (r.Item.From, r.Item.To) == (x.Id, y.Id) || (r.Item.From, r.Item.To) == (y.Id, x.Id)) ?? throw new CocException("这两地之间没有路");
                    text = $"已移除{x.Name}到{y.Name}的路";
                    return [route with { Removed = true }];
                }
                var gone = s.Places.Find(p => p.Item.Id == FindPlace(s, a.Str("name")).Id)!;
                if (s.Here == gone.Item.Id) throw new CocException("大家正在这里，不能移除");
                text = $"已移除{gone.Item.Name}";
                return [.. s.Routes.Where(r => r.Item.From == gone.Item.Id || r.Item.To == gone.Item.Id).Select(r => r with { Removed = true }), gone with { Removed = true }];
            }
            var (from, to) = (FindPlace(s, a.Str("name")), FindPlace(s, a.Str("to")));
            if (from.Id == to.Id) throw new CocException("起点和终点不能是同一处");
            var was = s.Routes.Find(r => (r.Item.From, r.Item.To) == (from.Id, to.Id) || (r.Item.From, r.Item.To) == (to.Id, from.Id));
            var table = Limited(a, "table", 60, was?.Item.Table ?? "");
            if (table.Length > 0 && ctx.Tables.All(t => t.Title != table && t.Id != table)) throw new CocException($"桌上没有叫“{table}”的随机表");
            var way = (was?.Item ?? new(NewId(), from.Id, to.Id, 1, 0) { Game = s.Story }) with
            {
                Hours = a.Int("hours", 1, 24 * 60, was?.Item.Hours), Risk = a.Int("risk", 0, 3, was?.Item.Risk ?? 0), Table = table.Length > 0 ? table : null,
                // 通往玩家不知道的地方，这条路也不能露出来
                Hidden = from.Hidden || to.Hidden || a.Bool("hidden", was?.Item.Hidden ?? false),
            };
            text = $"{from.Name}到{to.Name}：{Journey.Span(way.Hours)}，{Journey.Risk(way.Risk)}";
            return was is { Item.Hidden: false } && way.Hidden ? [was with { Removed = true }, new RouteEvent(way) { Vis = Visibility.Kp }] : [new RouteEvent(way) { Vis = See(way.Hidden) }];
        });
        return text;
    }

    /// <summary>走到了原先不知道的地方，自然就知道了，走过的路也一样。</summary>
    private static IEnumerable<GameEvent> Found(GameState s, string placeId, RegionRoute? route)
    {
        if (s.Places.Find(p => p.Item.Id == placeId) is { Item.Hidden: true } place) yield return new PlaceEvent(place.Item with { Hidden = false });
        if (route is { Hidden: true }) yield return new RouteEvent(route with { Hidden = false });
    }

    private static async Task<string> Travel(ActionContext ctx, Args a)
    {
        var s = ctx.State();
        if (s.Combat is not null) throw new CocException("请先结束战斗再赶路");
        if (s.Split is not null) throw new CocException("分头行动时请用文字交代各自去哪，会合后再一起赶路");
        var to = FindPlace(s, a.Str("to"));
        if (s.Here is not { } from) throw new CocException("还没有说明大家现在在哪，请先用 region here");
        if (from == to.Id) throw new CocException($"大家已经在{to.Name}了");
        var way = Journey.Way([.. s.Routes.Select(r => r.Item)], from, to.Id) ?? throw new CocException($"没有通往{to.Name}的路，请先用 region route 补上");
        var lines = new List<string>();
        foreach (var (route, next) in way)
        {
            var name = s.Places.Find(p => p.Item.Id == next)!.Item.Name;
            var roll = Dice.Roll("1D6", ctx.Rng);
            var met = roll.Total <= route.Risk;
            var text = "";
            await ctx.Update(now =>
            {
                var events = Elapse(ctx, now, route.Hours, out text);
                // 走到一半遇上事情时，先停在路上
                if (!met) events.AddRange([.. Found(now, next, route), new TravelEvent(next) { Note = $"到了{name}" }]);
                return events;
            });
            lines.Add(text);
            if (!met)
            {
                lines.Add($"到了{name}");
                continue;
            }
            string what;
            if (route.Table is { } table && ctx.Tables.Any(t => t.Title == table || t.Id == table)) what = await DrawTable(ctx, new(new JsonObject { ["table"] = table, ["hidden"] = true }));
            else what = Journey.Encounters[Dice.Roll("1D8", ctx.Rng).Total - 1];
            lines.Add($"快到{name}的路上有遭遇（风险 {route.Risk}，掷出 {roll.Total}）：{what}。请先演完这一段，再用 region here 写明到了{name}；后面还有路要走时重新 travel");
            break;
        }
        return string.Join('\n', lines) + DueText(ctx.State());
    }

    /// <summary>还有几天空闲时间可以用。</summary>
    public static int FreeDays(GameState s, string seatId) => Math.Max(0, (s.Hours - s.Spent.GetValueOrDefault(seatId)) / Journey.DayHours);

    private static async Task<string> Downtime(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        if (ctx.State().Combat is not null) throw new CocException("请先结束战斗再安排休整");
        var action = a.Choice("action", "rest", "rest", "work", "drop");
        var days = action == "drop" ? 0 : a.Int("days", 1, 365);
        var (text, me) = ("", seat.DisplayName);
        await ctx.Update(s =>
        {
            var c = seat.Character!;
            var name = action == "rest" ? "" : Limited(a, "project", 60);
            var old = name.Length == 0 ? null : s.Projects.Find(p => p.Who == c.Id && (p.Id == name || p.Name == name));
            if (action == "drop")
            {
                text = $"{me}不再继续{(old ?? throw new CocException("没有这件事")).Name}";
                return [new DowntimeEvent(seat.Id, s.Spent.GetValueOrDefault(seat.Id)) { Item = old with { Need = 0 }, Note = text }];
            }
            var free = FreeDays(s, seat.Id);
            // 同一段时间只能用一次，重复结算也不会多拿
            if (days > free) throw new CocException($"{me}只有 {free} 天空闲。先用 pass_time 让时间过去，再安排这几天做什么");
            var until = s.Spent.GetValueOrDefault(seat.Id) + days * Journey.DayHours;
            if (action == "rest")
            {
                var st = s.Status[seat.Id];
                var (set, note) = ctx.System == RuleSystem.Coc7 ? Journey.Heal(c, st, days, ctx.Rng) : Recuperate(ctx, c, st, days);
                text = $"{me}：{note}";
                return [new DowntimeEvent(seat.Id, until), Change(seat, set, note)];
            }
            if (name.Length == 0) throw new CocException("请写明在做什么");
            if (old is null && s.Projects.Count >= Ledger.MaxCount) throw new CocException("进行中的事太多了");
            var skill = Limited(a, "skill", 40, old?.Skill ?? "");
            if (skill.Length > 0)
            {
                if (ctx.System != RuleSystem.Coc7) throw new CocException("只有 COC7 会给技能加成长标记，其他规则练成后请手动处理");
                skill = Sheet.Resolve(c, skill, s.Status[seat.Id]) is { Kind: ValueKind.Skill } r ? r.Name : throw new CocException("只能训练技能");
                if (NoTick.Contains(skill)) throw new CocException($"{skill}不能靠训练提高");
            }
            var made = (old ?? new(NewId(), c.Id, name, a.Int("need", 1, 3650), 0) { Game = s.Story }) with { Skill = skill.Length > 0 ? skill : null };
            if (made.Finished) throw new CocException($"{made.Name}已经完成了");
            made = made with { Done = Math.Min(made.Need, made.Done + days) };
            text = $"{me}：{made.Name} {made.Done}/{made.Need} 天{(made.Finished ? "，完成了" : "")}";
            var events = new List<GameEvent> { new DowntimeEvent(seat.Id, until) { Item = made, Note = text } };
            if (made is { Finished: true, Skill: { } done } && s.Status[seat.Id] is var now && !now.Ticked.Contains(done))
            {
                events.Add(Change(seat, new() { Ticked = [.. now.Ticked, done] }, $"{done}可以做成长检定"));
                text += $"，结团时{done}可以做成长检定";
            }
            return events;
        });
        return text;
    }

    private static (StatusPatch Set, string Note) Recuperate(ActionContext ctx, Character c, Status st, int days)
    {
        if (ctx.System != RuleSystem.Cpred)
        {
            var full = RpgRules.Rest(c, st, "long", 0, ctx.Rng);
            return (full.Set, full.Note);
        }
        var now = st;
        for (var i = 0; i < days; i++) now = RpgRules.Rest(c, now, "day", 0, ctx.Rng).Set.Apply(now);
        return now.Hp == st.Hp ? (new(), RpgRules.Rest(c, st, "day", 0, ctx.Rng).Note) : (StatusPatch.Shown(now) with { Rpg = now.Rpg }, $"休养 {days} 天，生命 {st.Hp} → {now.Hp}");
    }

    private static async Task<string> Base(ActionContext ctx, Args a)
    {
        var action = a.Choice("action", "set", "set", "remove", "store", "take", "guest", "leave");
        var text = "";
        await ctx.Update(s =>
        {
            var name = Limited(a, "name", 40, s.Bases.Count == 1 ? s.Bases[0].Item.Name : null);
            var old = s.Bases.Find(b => b.Item.Id == name || b.Item.Name == name)?.Item;
            if (action == "set")
            {
                if (name.Length == 0) throw new CocException("请给据点起个名字");
                if (old is null && s.Bases.Count >= 5) throw new CocException("最多 5 处据点");
                // 明确留空是“不说明在哪”，没有提到则保持原样
                var where = a.Str("place", "").Trim() is { Length: > 0 } p ? FindPlace(s, p).Id : a.Has("place") ? "" : old?.Place ?? s.Here ?? "";
                var made = (old ?? new(NewId(), name) { Game = s.Story }) with { Place = where, Note = Limited(a, "note", 300, old?.Note ?? "") };
                text = $"据点{(old is null ? "" : "已更新")}：{made.Name}";
                return [new BaseEvent(made) { Note = text }];
            }
            if (old is null) throw new CocException($"没有叫“{name}”的据点");
            if (action == "remove")
            {
                if (old.Items.Count > 0) throw new CocException("里面还放着东西，请先取走");
                text = $"不再使用据点：{old.Name}";
                return [new BaseEvent(old) { Removed = true, Note = text }];
            }
            if (action is "guest" or "leave")
            {
                var who = Limited(a, "who", 40);
                if (who.Length == 0) throw new CocException("请写明是谁");
                if (old.People.Contains(who) == (action == "guest")) throw new CocException(action == "guest" ? $"{who}已经在这里了" : $"{who}不在这里");
                if (action == "guest" && old.People.Count >= 30) throw new CocException("住不下了");
                text = action == "guest" ? $"{who}住进了{old.Name}" : $"{who}离开了{old.Name}";
                return [new BaseEvent(old with { People = action == "guest" ? [.. old.People, who] : [.. old.People.Where(x => x != who)] }) { Note = text }];
            }
            // 人得在那里，才能存取东西
            var seat = FindSeat(s, a.Str("character"));
            if (s.Split is not null) throw new CocException("分头行动时不能动据点里的东西，会合后再整理");
            if (old.Place.Length > 0 && s.Here != old.Place) throw new CocException($"大家不在{old.Name}，到了那里才能存取东西");
            var st = s.Status[seat.Id];
            int? count = a.Has("count") ? a.Int("count", 1, Backpack.MaxCount) : null;
            var item = a.Str("item");
            var (from, into) = action == "store" ? (st.Held, old.Items) : (old.Items, st.Held);
            var (rest, taken) = Backpack.Take(from, Backpack.Find(from, item).Id, count);
            var next = Backpack.Put(into, taken);
            var (mine, theirs) = action == "store" ? (rest, next) : (next, rest);
            text = $"{seat.DisplayName}{(action == "store" ? "把" : "从")}{(action == "store" ? $"{Names(taken)}放进了{old.Name}" : $"{old.Name}取走了{Names(taken)}")}";
            return [Change(seat, new StatusPatch().Carrying(st, mine), ""), new BaseEvent(old with { Items = theirs }) { Note = text }];
        });
        return text;
    }
}
