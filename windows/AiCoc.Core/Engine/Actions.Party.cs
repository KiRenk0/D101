using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>分头行动：分组、切换镜头、会合。各规则通用。</summary>
public static partial class Actions
{
    private static readonly ToolDef SplitTool = Json.Read<ToolDef>(GameData.Text("tool-split.json"));

    private static async Task<string> SplitParty(ActionContext ctx, Args a, bool fromModel)
    {
        var action = a.Choice("action", "", "split", "focus", "join");
        var text = "";
        if (action == "join")
        {
            await ctx.Update(s =>
            {
                if (s.Split is null) throw new CocException("现在没有分头行动");
                if (s.Combat is not null) throw new CocException("请先结束这边的战斗，再会合");
                return [new SplitEvent([], "") { Note = "大家会合了" }];
            });
            // 分开期间各组的伤势等没有告诉对方，现在补上
            await ctx.Update(s => [.. Investigators(s).Select(x => Change(x, StatusPatch.Shown(s.Status[x.Id]), ""))]);
            return "已经会合，之后的内容所有人都能看到。请用 set_scene 说明会合的地点。各组经历过什么由玩家自己决定要不要说，不要替玩家讲出来";
        }
        await ctx.Update(s =>
        {
            string Who(string id) => s.Seats.Find(x => x.Id == id)?.DisplayName ?? id;
            var groups = s.Split?.Groups ?? [];
            if (action == "split")
            {
                if (s.Combat is not null) throw new CocException("请先结束战斗，再分头行动");
                groups = [.. a.Objects("groups").Select((g, i) => new PartyGroup($"g{i + 1}", g.Str("title").Trim(), [.. g.List("members").Select(m => FindSeat(s, m).Id).Distinct()]))];
                if (groups.Count is < 2 or > 4 || groups.Any(g => g.Seats.Count == 0)) throw new CocException("请分成 2–4 组，每组至少一人");
                if (groups.Any(g => g.Title.Length is 0 or > 30) || groups.Select(g => g.Title).Distinct().Count() < groups.Count) throw new CocException("每组要有不同的名字，最多 30 字");
                var all = groups.SelectMany(g => g.Seats).ToList();
                if (all.Distinct().Count() < all.Count) throw new CocException("同一名角色不能同时在两组");
                var left = Investigators(s).Where(x => !all.Contains(x.Id)).Select(x => x.DisplayName).ToList();
                if (left.Count > 0) throw new CocException($"还没有分组：{string.Join('、', left)}");
            }
            else if (s.Split is null) throw new CocException("现在没有分头行动，请先用 split 分组");
            else if (s.Combat is not null) throw new CocException("请先结束这边的战斗，再切换镜头");
            bool Human(PartyGroup g) => g.Seats.Any(id => s.Seats.Find(x => x.Id == id)?.Control != Control.Ai);
            PartyGroup focus;
            if (a.Str("to", "").Trim() is { Length: > 0 } to) focus = groups.Find(g => g.Id == to || g.Title == to) ?? groups.Find(g => g.Seats.Contains(FindSeat(s, to).Id)) ?? throw new CocException($"没有叫“{to}”的组");
            else if (action == "focus") throw new CocException("请写明镜头切到哪一组");
            else focus = groups.Find(Human) ?? groups[0];
            if (fromModel && !Human(focus) && groups.Any(Human)) throw new CocException($"“{focus.Title}”里没有真人玩家，不用单独切过去，会合时再交代");
            var made = new SplitEvent(groups, focus.Id);
            made = made with { Note = action == "split" ? $"分头行动：{Party.Describe(made, Who)}" : $"镜头切到{focus.Title}" };
            text = $"{made.Note}。镜头在{focus.Title}（{string.Join('、', focus.Seats.Select(Who))}），接下来写的只有这一组看得到";
            return action == "focus" && s.Split!.Focus == focus.Id ? [] : [made];
        });
        return text;
    }
}
