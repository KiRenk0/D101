using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>先问清再掷骰的裁定，以及本桌的规矩。各规则通用。</summary>
public static partial class Actions
{
    public const int MaxHouseRules = 50;
    /// <summary>后两个只给界面用，不给模型看。</summary>
    private static readonly HashSet<string> RulingActions = ["offer_ruling", "answer_ruling", "house_rule"];
    private static readonly Dictionary<string, ToolDef> RulingTools = Json.Read<Dictionary<string, ToolDef>>(GameData.Text("tool-ruling.json"));
    private static ToolDef RulingTool(RuleSystem s) => RulingTools[s switch { RuleSystem.Dnd5e => "dnd5e", RuleSystem.Cpred => "cpred", RuleSystem.Custom => "custom", _ => "coc7" }];

    private static Task<string> RunRuling(ActionContext ctx, string name, Args a) => name switch
    {
        "offer_ruling" => OfferRuling(ctx, a), "answer_ruling" => AnswerRuling(ctx, a), _ => HouseRule(ctx, a),
    };

    private static string Limited(Args a, string key, int max, string? fallback = null)
    {
        var t = a.Str(key, fallback).Trim();
        return t.Length <= max ? t : throw new CocException($"参数不正确：{key} 最多 {max} 字");
    }

    /// <summary>给玩家看的检定说明。目标值不写，暗骰只说由主持人掷。</summary>
    private static string CheckText(ActionContext ctx, Seat seat, Args a)
    {
        var coc = ctx.System == RuleSystem.Coc7;
        var name = a.Str(coc ? "skill" : "name", "").Trim();
        if (name.Length == 0) return "";
        var st = StatusOf(ctx, seat);
        var marks = new List<string>();
        if (coc)
        {
            name = Sheet.Resolve(seat.Character!, name, st).Name;
            if (a.Difficulty != Difficulty.Regular) marks.Add(Rules.Name(a.Difficulty));
            if (a.Bonus != 0) marks.Add($"{(a.Bonus > 0 ? "奖励" : "惩罚")}骰{Math.Abs(a.Bonus)}");
        }
        else
        {
            name = RpgRules.Resolve(seat.Character!, name, st).Name;
            if (ctx.System == RuleSystem.Dnd5e)
            {
                a.Int("dc", 1, 40);
                if (Mode(a) != 0) marks.Add(Mode(a) > 0 ? "优势" : "劣势");
            }
            else if (ctx.System == RuleSystem.Cpred)
            {
                a.Int("dv", 1, 60);
                a.Int("luck", 0, 10, 0);
            }
            else Dice.Range(FreeRoll(ctx, a).Dice);
            a.Int("modifier", -999, 999, 0);
        }
        if (a.Bool("hidden")) return "由主持人暗中掷骰";
        return $"{name}{(marks.Count > 0 ? $"（{string.Join('，', marks)}）" : "")}";
    }

    private static async Task<string> OfferRuling(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str(ctx.System == RuleSystem.Coc7 ? "investigator" : "character"));
        if (seat.Control == Control.Ai) throw new CocException($"{seat.DisplayName}由 AI 扮演，不用征求同意，直接裁定");
        var goal = Limited(a, "goal", 200);
        if (goal.Length == 0) throw new CocException("请写明玩家想达到什么");
        var risk = Limited(a, "risk", 300, "");
        var fail = Limited(a, "fail", 500, "");
        // 名称、难度有误时现在就报错，不要等玩家答应了才发现
        var check = CheckText(ctx, seat, a);
        if (check.Length + risk.Length == 0) throw new CocException("既不用掷骰也没有代价时，直接叙述结果即可");
        JsonObject? roll = null;
        if (check.Length > 0)
        {
            roll = (JsonObject)a.Raw.DeepClone();
            foreach (var key in new[] { "investigator", "character", "goal", "risk", "fail", "reason" }) roll.Remove(key);
        }
        var id = NewId();
        await ctx.Emit([new RulingEvent(id, seat.Id, goal) { Check = check, Risk = risk }, new RulingNoteEvent(id) { Roll = roll, Fail = fail, Vis = Visibility.Kp }]);
        return $"已经向{seat.DisplayName}说明，等待决定";
    }

    private static async Task<string> AnswerRuling(ActionContext ctx, Args a)
    {
        var id = a.Str("ruling");
        var choice = Enum.TryParse<RulingChoice>(a.Str("choice"), true, out var c) ? c : throw new CocException("没有这个选择");
        RulingEvent ruling = null!;
        RulingNoteEvent? note = null;
        Seat seat = null!;
        Seat? helper = null;
        await ctx.Update(s =>
        {
            ruling = s.Rulings.Find(r => r.RulingId == id) ?? throw new CocException("这次裁定已经过去了");
            seat = FindSeat(s, ruling.SeatId);
            if (a.Str("seat") is var by && by != seat.Id && by != Seat.KpId) throw new CocException($"由{seat.DisplayName}的玩家决定");
            if (choice == RulingChoice.Help)
            {
                helper = FindSeat(s, a.Str("helper"));
                if (!s.Together(seat.Id, helper.Id)) throw new CocException("请找同组的角色帮忙");
                if (helper.Id == seat.Id) throw new CocException("请选择另一个人帮忙");
            }
            s.RulingNotes.TryGetValue(id, out note);
            return [new RulingAnswerEvent(id, seat.Id, choice) { Helper = helper?.Id }];
        });
        var me = seat.DisplayName;
        if (choice == RulingChoice.Drop) return $"{me}决定不这样做。";
        if (choice == RulingChoice.Help) return $"{me}想请{helper!.DisplayName}帮忙：{ruling.Goal}。合适就按规则给予加成，再用 offer_ruling 重新说明；不合适就说明原因。";
        var fail = note?.Fail is { Length: > 0 } f ? $"\n事先定好的失败后果（失败时才用，不要照念）：{f}" : "";
        if (note?.Roll is not { } roll) return $"{me}接受代价照做：{ruling.Goal}。不用掷骰，直接叙述结果。{(ruling.Risk.Length > 0 ? $"代价：{ruling.Risk}" : "")}{fail}";
        var args = (JsonObject)roll.DeepClone();
        args[ctx.System == RuleSystem.Coc7 ? "investigator" : "character"] = seat.Id;
        args["reason"] = ruling.Goal;
        return $"{me}决定照做，结果如下，请直接叙述，不要再要求同一次检定。\n{await RunRules(ctx, "request_check", new(args))}{fail}";
    }

    private static async Task<string> HouseRule(ActionContext ctx, Args a)
    {
        var remove = a.Bool("remove");
        var id = a.Str("id", "");
        var text = remove ? "" : Limited(a, "text", 300);
        if (!remove && text.Length == 0) throw new CocException("请先写下这条规矩");
        await ctx.Update(s =>
        {
            var old = id.Length == 0 ? null : s.HouseRules.Find(r => r.RuleId == id) ?? throw new CocException("这条规矩已经删掉了");
            if (remove) return [(old ?? throw new CocException("请指定要删掉哪一条")) with { Removed = true }];
            if (old?.Text == text) return [];
            if (s.HouseRules.Any(r => r.Text == text)) throw new CocException("已经有同样的规矩了");
            if (old is null && s.HouseRules.Count >= MaxHouseRules) throw new CocException($"最多记 {MaxHouseRules} 条，先删掉用不到的");
            return [new HouseRuleEvent(old?.RuleId ?? NewId(), text)];
        });
        return remove ? "已删掉" : $"已记下：{text}";
    }
}
