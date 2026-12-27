using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>长期后果和势力口碑，各规则通用。</summary>
public static partial class Actions
{
    private static readonly ToolDef[] WorldTools = Json.Read<ToolDef[]>(GameData.Text("tool-world.json"));

    /// <summary>模型用提示词里的短编号。</summary>
    private static bool SameId(string full, string id) => full == id || (id.Length >= 4 && full.StartsWith(id, StringComparison.Ordinal));

    private static async Task<string> DoConsequence(ActionContext ctx, Args a)
    {
        var action = a.Choice("action", "add", "add", "edit", "done", "cancel");
        var text = "";
        await ctx.Update(s =>
        {
            var old = action == "add" ? null : s.Consequences.Where(e => SameId(e.Item.Id, a.Str("id").Trim())).ToList() is [var one] ? one : throw new CocException("找不到这条后果");
            if (action == "cancel")
            {
                text = $"已取消：{old!.Item.Effect}";
                return [old with { Removed = true }];
            }
            if (action == "done")
            {
                text = $"已兑现：{old!.Item.Effect}";
                return [new ConsequenceEvent(old.Item with { Done = true }) { Vis = Visibility.Kp }];
            }
            if (old is null && s.Consequences.Count(e => !e.Item.Done) >= Ledger.MaxCount) throw new CocException("还没兑现的后果太多了，先兑现或取消几条");
            var was = old?.Item;
            var (cause, effect) = (Limited(a, "cause", 200, was?.Cause), Limited(a, "effect", 300, was?.Effect));
            if (cause.Length == 0 || effect.Length == 0) throw new CocException("请写明起因和之后会怎样");
            var when = a.Choice("when", was?.When switch { ConsequenceWhen.Scene => "scene", ConsequenceWhen.NextGame => "next_game", ConsequenceWhen.Day => "day", _ => "later" }, "later", "scene", "next_game", "day") switch
            {
                "scene" => ConsequenceWhen.Scene, "next_game" => ConsequenceWhen.NextGame, "day" => ConsequenceWhen.Day, _ => ConsequenceWhen.Later,
            };
            int? day = when != ConsequenceWhen.Day ? null : a.Has("after_days") || was?.Day is null ? Journey.Day(s.Hours) + a.Int("after_days", 1, 3650) : was.Day;
            var at = when == ConsequenceWhen.Scene ? Limited(a, "at", 60, was?.At ?? "") : "";
            if (when == ConsequenceWhen.Scene && at.Length == 0) throw new CocException("请写明到哪个地点时兑现");
            var made = new Consequence(was?.Id ?? NewId(), cause, effect) { Knows = Limited(a, "knows", 200, was?.Knows ?? ""), When = when, At = at.Length > 0 ? at : null, Day = day, Done = was?.Done ?? false, Game = was is null ? s.Story : was.Game };
            text = $"已记下：{Ledger.Line(made)}";
            return [new ConsequenceEvent(made) { Vis = Visibility.Kp }];
        });
        return text;
    }

    private static async Task<string> DoStanding(ActionContext ctx, Args a, bool fromModel)
    {
        var name = Limited(a, "who", 60);
        if (name.Length == 0) throw new CocException("请写明是谁的态度");
        var remove = a.Bool("remove");
        if (remove && fromModel) throw new CocException("口碑由真人删除，你只能改变态度");
        var text = "";
        await ctx.Update(s =>
        {
            var place = Limited(a, "place", 60, "");
            var old = s.Standings.Find(e => e.Item.Id == name) ?? s.Standings.Find(e => e.Item.Name == name && (place.Length == 0 || e.Item.Place == place));
            if (remove)
            {
                text = "已删掉";
                return [(old ?? throw new CocException("找不到这条口碑")) with { Removed = true, Note = "" }];
            }
            // 没听说过这件事的人，态度不会凭空改变
            var (heard, reason, change) = (Limited(a, "heard", 100), Limited(a, "reason", 200), a.Int("change", -2, 2));
            if (heard.Length == 0) throw new CocException("请写明对方是怎么知道这件事的；还不知道时先用 consequence 记下");
            if (reason.Length == 0) throw new CocException("请写明原因");
            if (old is null && s.Standings.Count >= Ledger.MaxCount) throw new CocException("口碑条目太多了，先删掉用不到的");
            var was = old?.Item ?? new Standing(NewId(), name, 0) { Place = place, Game = s.Story };
            var shown = was.Shown || a.Bool("shown");
            // 由隐藏转为公开时，不把此前的保密原因随公开事件发出去
            var prior = !was.Shown && shown ? [] : was.Reasons;
            var next = was with
            {
                Level = Math.Clamp(was.Level + change, -3, 3), Shown = shown, Place = place.Length > 0 ? place : was.Place,
                Reasons = [.. prior.Append($"{reason}（{heard}）").TakeLast(Ledger.KeepReasons)],
            };
            text = $"{next.Name}对你们的态度：{Ledger.Attitude(next.Level)}";
            return [new StandingEvent(next) { Note = shown ? text : "", Vis = shown ? Visibility.Public : Visibility.Kp }];
        });
        return text;
    }

    /// <summary>换场景时：推进没人管的事，并提醒可以兑现的后果。</summary>
    private static IEnumerable<ClockEvent> TickScene(GameState s) => s.Clocks.Where(c => c.Clock is { EachScene: > 0, Full: false }).Select(c =>
    {
        var next = c.Clock.Add(c.Clock.EachScene);
        return new ClockEvent(next) { Vis = c.Vis, Note = $"“{next.Title}”推进到 {Fraction(next)}" };
    });
}
