namespace AiCoc.Core.Data;

/// <summary>某局游戏里玩家或 KP 手动维护的人物与地点备注（按存档存本地设置）。</summary>
public sealed record WorldNotes
{
    public Dictionary<string, string> Npcs { get; init; } = [];
    public Dictionary<string, string> Places { get; init; } = [];
}

/// <param name="Kind">"npc" 或 "place"</param>
public sealed record WorldItem(string Name, string Kind, int FirstSeq, int LastSeq, int Count, string Summary, string Note, bool Custom);

/// <summary>只从当前视角可见的 GameState 提取已登场人物与去过的地点，绝不剧透。</summary>
public static class WorldDirectory
{
    public static List<WorldItem> Build(GameState visibleState, WorldNotes? notes = null)
    {
        var npcsNotes = notes?.Npcs ?? [];
        var placeNotes = notes?.Places ?? [];
        var pcNames = visibleState.Seats.Where(s => s.Id != Seat.KpId).Select(s => s.DisplayName.Trim()).Where(n => n.Length > 0).ToHashSet();

        var places = new Dictionary<string, (int First, int Last, int Count, string Summary)>();
        var npcs = new Dictionary<string, (int First, int Last, int Count, string Summary)>();

        void Touch(Dictionary<string, (int First, int Last, int Count, string Summary)> map, string rawName, int seq, string summary = "")
        {
            var name = rawName.Trim();
            if (name.Length == 0) return;
            if (map.TryGetValue(name, out var cur))
                map[name] = (Math.Min(cur.First, seq), Math.Max(cur.Last, seq), cur.Count + 1, summary.Length > 0 ? summary : cur.Summary);
            else
                map[name] = (seq, seq, 1, summary);
        }

        foreach (var ev in visibleState.Events)
        {
            switch (ev)
            {
                case SceneEvent e:
                {
                    var sum = string.Join(" · ", new[] { e.Time ?? "", e.Description }.Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()));
                    if (sum.Length > 80) sum = sum[..80] + "…";
                    Touch(places, e.Title, e.Seq, sum);
                    break;
                }
                case MessageEvent { Channel: Channel.Npc } e when !pcNames.Contains(e.Speaker.Trim()):
                    Touch(npcs, e.Speaker, e.Seq, "曾在对话中出现");
                    break;
                case CheckEvent { SeatId: null } e when !pcNames.Contains(e.Name.Trim()):
                    Touch(npcs, e.Name, e.Seq, $"{e.SkillName}检定");
                    break;
                case TestEvent { SeatId: null } e when !pcNames.Contains(e.Name.Trim()):
                    Touch(npcs, e.Name, e.Seq, $"{e.SkillName}检定");
                    break;
                case CombatEvent { Combat: { } c } e:
                    foreach (var x in c.Order.Where(o => o.SeatId is null && !pcNames.Contains(o.Name.Trim())))
                    {
                        var inj = !string.IsNullOrEmpty(x.Injury) ? x.Injury : x.Hp is { } h && x.HpMax is { } m && m > 0 ? Rules.EnemyInjury(h, m) : "参与战斗";
                        Touch(npcs, x.Name, e.Seq, inj);
                    }
                    break;
            }
        }

        var result = new List<WorldItem>();
        foreach (var (name, info) in npcs.OrderByDescending(x => x.Value.Last))
            result.Add(new(name, "npc", info.First, info.Last, info.Count, info.Summary, npcsNotes.GetValueOrDefault(name, ""), false));
        foreach (var (name, note) in npcsNotes.OrderBy(x => x.Key))
            if (!npcs.ContainsKey(name.Trim()) && name.Trim().Length > 0)
                result.Add(new(name.Trim(), "npc", 0, 0, 0, "手动记录", note, true));

        foreach (var (name, info) in places.OrderByDescending(x => x.Value.Last))
            result.Add(new(name, "place", info.First, info.Last, info.Count, info.Summary, placeNotes.GetValueOrDefault(name, ""), false));
        foreach (var (name, note) in placeNotes.OrderBy(x => x.Key))
            if (!places.ContainsKey(name.Trim()) && name.Trim().Length > 0)
                result.Add(new(name.Trim(), "place", 0, 0, 0, "手动记录", note, true));

        return result;
    }
}
