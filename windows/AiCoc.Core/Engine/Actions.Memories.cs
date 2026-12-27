using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>共同回忆。主持人可以记下和了结，修改和删除由真人来做。</summary>
public static partial class Actions
{
    private static readonly ToolDef MemoryTool = Json.Read<ToolDef>(GameData.Text("tool-remember.json"));

    private static async Task<string> Remember(ActionContext ctx, Args a, bool fromModel)
    {
        var action = a.Choice("action", "add", "add", "close", "reopen", "edit", "remove");
        if (fromModel && action is not ("add" or "close")) throw new CocException("回忆由真人核对和修改，你只能 add 或 close");
        var by = a.Str("seat", Seat.KpId);
        var text = "";
        await ctx.Update(s =>
        {
            string Text(string? old = null) => Limited(a, "text", Memories.MaxText, old) is { Length: > 0 } t ? t : throw new CocException("请写下要记住什么");
            MemoryKind Kind(MemoryKind? old = null) => a.Str("kind", old?.ToString()) is var k && Enum.TryParse<MemoryKind>(k, true, out var kind) ? kind : throw new CocException("没有这种回忆");
            List<Seat>? Present() => a.Has("present") ? [.. a.List("present").Select(x => FindSeat(s, x)).DistinctBy(x => x.Id)] : null;
            int? DueAt() => a.Has("due_days") ? s.Hours + a.Int("due_days", 1, 3650) * Journey.DayHours : null;
            static string? DueNote(string text, int? at) => text.Length > 0 ? text : at is { } h ? $"第 {Journey.Day(h)} 天" : null;
            void OneQuest(string except)
            {
                // 同时只推进一件，免得每个人都抢着说自己的事
                if (s.Memories.Find(e => e.Memory is { Kind: MemoryKind.Quest, Closed: false } && e.Memory.Id != except) is { } open) throw new CocException($"还有一件心事没有了结：{open.Memory.Text}。先把它演完再开始下一件");
            }
            if (action == "add")
            {
                var kind = Kind();
                if (kind == MemoryKind.Quest) OneQuest("");
                if (s.Memories.Count >= Memories.MaxCount) throw new CocException($"最多记 {Memories.MaxCount} 条，先删掉不重要的");
                var who = Present() ?? [.. Here(s)];
                if (who.Count == 0) throw new CocException("至少要有一个人在场");
                if (by != Seat.KpId && who.All(x => x.Id != by)) throw new CocException("只能记下自己在场的事");
                var said = Text();
                if (s.Memories.Any(e => e.Memory.Text == said && e.Vis.CanSee(by))) throw new CocException("已经记过了");
                var made = new Memory(NewId(), kind, said)
                {
                    Who = [.. who.Select(x => x.Character!.Id)], Names = [.. who.Select(x => x.DisplayName)],
                    Game = s.Story, Due = DueNote(Limited(a, "due", 40, ""), DueAt()), DueAt = DueAt(), EventId = s.Events.LastOrDefault(e => e is MessageEvent && e.Vis.CanSee(who[0].Id))?.Id,
                };
                text = $"已记下：{Memories.Line(made)}";
                return [Memories.Stamp(s, made)];
            }
            // 模型用提示词里的短编号
            var id = a.Str("id").Trim();
            var found = s.Memories.Where(e => e.Vis.CanSee(by) && (e.Memory.Id == id || (id.Length >= 4 && e.Memory.Id.StartsWith(id, StringComparison.Ordinal)))).ToList();
            var old = found.Count == 1 ? found[0] : throw new CocException("找不到这条回忆");
            var m = old.Memory;
            if (action == "remove")
            {
                text = "已删掉";
                return [old with { Removed = true }];
            }
            if (action is "close" or "reopen")
            {
                if (action == "reopen" && m.Kind == MemoryKind.Quest) OneQuest(m.Id);
                text = action == "close" ? $"已了结：{m.Text}" : $"重新开始：{m.Text}";
                return m.Closed == (action == "close") ? [] : [new MemoryEvent(m with { Closed = action == "close" }) { Vis = old.Vis }];
            }
            var next = m with { Kind = Kind(m.Kind), Text = Text(m.Text), Due = DueNote(Limited(a, "due", 40, a.Has("due_days") ? "" : m.Due ?? "") is var due && a.Has("due_days") && due == DueNote("", m.DueAt) ? "" : due, DueAt()), DueAt = DueAt() ?? m.DueAt };
            // 清空期限时，时间也一并清掉
            if (next.Due is null) next = next with { DueAt = null };
            if (next.Kind == MemoryKind.Quest && !next.Closed) OneQuest(m.Id);
            if (Present() is { } people)
            {
                if (people.Count == 0 || (by != Seat.KpId && people.All(x => x.Id != by))) throw new CocException("只能记下自己在场的事");
                // 不在这一局的人照旧保留
                var here = Investigators(s).Select(x => x.Character!.Id).ToHashSet();
                next = next with
                {
                    Who = [.. m.Who.Where(x => !here.Contains(x)), .. people.Select(x => x.Character!.Id)],
                    Names = [.. m.Names.Where((_, i) => i < m.Who.Count && !here.Contains(m.Who[i])), .. people.Select(x => x.DisplayName)],
                };
            }
            text = $"已改为：{Memories.Line(next)}";
            var changed = Memories.Stamp(s, next);
            // 有人不再算在场：先让那边消失
            return changed.Vis.Seats.Count < old.Vis.Seats.Count || old.Vis.Seats.Any(x => !changed.Vis.Seats.Contains(x)) ? [old with { Removed = true }, changed] : [changed];
        });
        return text;
    }
}
