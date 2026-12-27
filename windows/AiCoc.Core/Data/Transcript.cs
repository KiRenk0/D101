using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using AiCoc.Core.Engine;

namespace AiCoc.Core.Data;

public sealed record SearchHit(int Seq, string EventId, string Kind, string Preview);

/// <summary>对话条目的纯文本复制、搜索与整局记录导出（Markdown / 独立网页）。</summary>
public static partial class Transcript
{
    private static string Who(IReadOnlyList<Seat> seats, string id) => seats.FirstOrDefault(x => x.Id == id)?.DisplayName ?? id;
    private static string Quoted(string s) => $"“{s.Trim('“', '”', '"', '「', '」')}”";

    /// <summary>单条记录的可复制文字。</summary>
    public static string Plain(GameEvent ev, IReadOnlyList<Seat> seats) => Plain(ev, id => seats.FirstOrDefault(x => x.Id == id)?.DisplayName ?? id, seats.FirstOrDefault(x => x.Character is not null)?.Character!.System ?? default);

    public static string Plain(GameEvent ev, IReadOnlyDictionary<string, string> seatNames, RuleSystem sys) => Plain(ev, id => seatNames.TryGetValue(id, out var n) ? n : id, sys);

    private static string Plain(GameEvent ev, Func<string, string> who, RuleSystem sys) => ev switch
    {
        MessageEvent { Channel: Channel.Narration } e => e.Text,
        MessageEvent { Channel: Channel.Npc } e => $"{e.Speaker}：{Quoted(e.Text)}",
        MessageEvent { Channel: Channel.Say } e => $"{e.Speaker}：{Quoted(e.Text)}",
        MessageEvent { Channel: Channel.Ooc } e => $"{e.Speaker}（场外）：{e.Text}",
        MessageEvent e => $"{e.Speaker}：{e.Text}",
        RollEvent e => $"{e.Label}：{e.Result.Expr} = {e.Result.Total}",
        CheckEvent e => $"{e.Name} {(e.Pushed ? "孤注一掷 " : "")}{e.SkillName}：{Actions.Describe(e.Result)}{(e.LuckSpent is > 0 ? $"（花费 {e.LuckSpent} 点幸运）" : "")}",
        TestEvent e => $"{e.Name} {e.SkillName}{(string.IsNullOrEmpty(e.Reason) ? "" : $"（{e.Reason}）")}：{RpgRules.Describe(e.Result)}",
        SanEvent e => $"{who(e.SeatId)} 理智检定：掷出 {e.Result.Roll.Value} / {e.Result.Before}，损失 {e.Result.Loss} 点{(e.Reason.Length > 0 ? $"（{e.Reason}）" : "")}",
        StatusEvent e => $"{who(e.SeatId)}：{e.Note}",
        StashEvent e => e.Note.Length > 0 ? $"公共物品：{e.Note}" : "",
        MapEvent e => e.Note ?? "",
        ClockEvent e => e.Note,
        DrawEvent e => Desk.Text(e),
        SafetyEvent e => $"安全牌：{Desk.Name(e.Kind)}",
        VoteEvent e => Desk.Text(e),
        RulingEvent e => $"{who(e.SeatId)}的打算：{e.Goal}{(e.Check.Length > 0 ? $"\n检定：{e.Check}" : "")}{(e.Risk.Length > 0 ? $"\n可能的代价：{e.Risk}" : "")}",
        RulingNoteEvent e => e.Fail.Length > 0 ? $"失败的后果：{e.Fail}" : "",
        RulingAnswerEvent e => $"{who(e.SeatId)}{Rulings.Text(e, who)}",
        SplitEvent e => e.Note,
        ConsequenceEvent e => e.Removed ? "" : $"{(e.Item.Done ? "已兑现" : "后果")}：{Ledger.Line(e.Item)}",
        StandingEvent e => e.Note,
        TimeEvent e => e.Note,
        TravelEvent e => e.Note,
        DowntimeEvent e => e.Note,
        BaseEvent e => e.Note,
        PropEvent e => $"{e.Prop.Name}{(e.Removed ? "没有了" : e.Prop.State.Length > 0 ? $"：{e.Prop.State}" : "")}",
        BoostEvent e => e.Text(who, sys),
        MemoryEvent e => e.Removed ? "" : $"记住了：{e.Memory.Text}",
        HouseRuleEvent e => e.Removed ? $"不再使用的桌规：{e.Text}" : $"桌规：{e.Text}",
        ClueEvent e => $"线索 · {e.Title}\n{e.Text}",
        HandoutEvent e => e.Caption.Length > 0 ? $"手书 · {e.Title}\n{e.Caption}" : $"手书 · {e.Title}",
        SceneEvent e => $"{e.Title}{(e.Time is { Length: > 0 } ? $"（{e.Time}）" : "")}{(e.Description.Length > 0 ? $"\n{e.Description}" : "")}",
        CombatEvent e => !string.IsNullOrEmpty(e.Note) ? e.Note : e.Combat is { } c ? $"战斗第 {c.Round} 轮，轮到 {c.Order[c.Turn].Name}" : "战斗结束",
        _ => "",
    };

    private static string VisLabel(GameEvent ev, IReadOnlyList<Seat> seats) =>
        ev.Vis.IsPublic || ev is MapEvent ? "" : ev.Vis.IsKp ? "仅 KP 可见" : $"仅 {string.Join('、', ev.Vis.Seats.Select(id => Who(seats, id)))} 可见";

    private static Dictionary<string, string> SeatMap(IReadOnlyList<Seat> seats)
    {
        var map = new Dictionary<string, string>(seats.Count);
        for (var i = 0; i < seats.Count; i++) map[seats[i].Id] = seats[i].DisplayName;
        return map;
    }

    private static HashSet<string> LuckCheckIds(IReadOnlyList<GameEvent> live)
    {
        var set = new HashSet<string>();
        for (var i = 0; i < live.Count; i++)
            if (live[i] is CheckEvent { LuckSpent: > 0 } c) set.Add(c.CheckId);
        return set;
    }

    private static List<GameEvent> Filter(IReadOnlyList<GameEvent> log, bool includePrivate)
    {
        var live = GameLog.Live(log);
        var lucked = LuckCheckIds(live);
        return [.. live.Where(e =>
        {
            if (e is SummaryEvent or AssistantEvent or SeatEvent or WallEvent or ClockEvent { Note: "" } or RulingNoteEvent { Fail: "" } or MemoryEvent or ConsequenceEvent or StandingEvent { Note: "" } or PlaceEvent or RouteEvent or TimeEvent { Note: "" } or TravelEvent { Note: "" } or DowntimeEvent { Note: "" } or BaseEvent { Note: "" }) return false;
            // 地图事件只给 KP，但“展开地图”这样的说明是公开的
            if (e is MapEvent { Note: null }) return false;
            if (!includePrivate && !e.Vis.IsPublic && e is not MapEvent) return false;
            if (e is StatusEvent s && s.Note.Length == 0) return false;
            if (e is CheckEvent c && !(c.LuckSpent is > 0) && lucked.Contains(c.CheckId)) return false;
            return true;
        })];
    }

    public static string ToMarkdown(string title, RuleSystem system, IReadOnlyList<Seat> seats, IReadOnlyList<GameEvent> log, bool includePrivate = false)
    {
        var sb = new StringBuilder();
        sb.AppendLine($"# {title}");
        sb.AppendLine();
        sb.AppendLine($"规则：{RpgSystem.Label(system)}　导出时间：{DateTimeOffset.Now:yyyy-MM-dd HH:mm}");
        if (includePrivate) sb.AppendLine("范围：含私密内容");
        sb.AppendLine();
        var seatNames = SeatMap(seats);
        foreach (var ev in Filter(log, includePrivate))
        {
            var vis = ev.Vis.IsPublic || ev is MapEvent ? "" : ev.Vis.IsKp ? "仅 KP 可见" : $"仅 {string.Join('、', ev.Vis.Seats.Select(id => seatNames.TryGetValue(id, out var n) ? n : id))} 可见";
            var tag = vis.Length > 0 ? $" *（{vis}）*" : "";
            switch (ev)
            {
                case SceneEvent e:
                    sb.AppendLine("---");
                    sb.AppendLine();
                    sb.AppendLine($"## {e.Title}{(e.Time is { Length: > 0 } ? $"（{e.Time}）" : "")}{tag}");
                    if (e.Description.Length > 0) sb.AppendLine().AppendLine(e.Description);
                    sb.AppendLine();
                    break;
                case MessageEvent { Channel: Channel.Narration } e:
                    sb.AppendLine($"{e.Text}{tag}").AppendLine();
                    break;
                case MessageEvent { Channel: Channel.Npc } e:
                    sb.AppendLine($"> **{e.Speaker}**：{Quoted(e.Text)}{tag}").AppendLine();
                    break;
                case MessageEvent { Channel: Channel.Say } e:
                    sb.AppendLine($"**{e.Speaker}**：{Quoted(e.Text)}{tag}").AppendLine();
                    break;
                case MessageEvent { Channel: Channel.Ooc } e:
                    sb.AppendLine($"*（场外）{e.Speaker}：{e.Text}*{tag}").AppendLine();
                    break;
                case MessageEvent e:
                    sb.AppendLine($"**{e.Speaker}**：{e.Text}{tag}").AppendLine();
                    break;
                case ClueEvent e:
                    sb.AppendLine($"> **线索：{e.Title}**{tag}").AppendLine($"> {e.Text.Replace("\n", "\n> ")}").AppendLine();
                    break;
                case HandoutEvent e:
                    sb.AppendLine($"> **手书：{e.Title}**{tag}");
                    if (e.Caption.Length > 0) sb.AppendLine($"> {e.Caption.Replace("\n", "\n> ")}");
                    sb.AppendLine();
                    break;
                default:
                    var line = Plain(ev, seatNames, system);
                    if (line.Length > 0) sb.AppendLine($"`{line}`{tag}").AppendLine();
                    break;
            }
        }
        return sb.ToString().TrimEnd() + "\n";
    }

    [GeneratedRegex(@"(\*\*[^*\n]+\*\*|\*[^*\n]+\*)")] private static partial Regex Emphasis();

    private static string RichHtml(string text)
    {
        var sb = new StringBuilder();
        foreach (var part in Emphasis().Split(text))
        {
            if (part.Length > 4 && part.StartsWith("**", StringComparison.Ordinal))
                sb.Append("<strong>").Append(WebUtility.HtmlEncode(part[2..^2])).Append("</strong>");
            else if (part.Length > 2 && part[0] == '*' && part[^1] == '*')
                sb.Append("<em>").Append(WebUtility.HtmlEncode(part[1..^1])).Append("</em>");
            else
                sb.Append(WebUtility.HtmlEncode(part));
        }
        return sb.ToString().Replace("\r\n", "\n").Replace("\n", "<br>");
    }

    public static string ToHtml(string title, RuleSystem system, IReadOnlyList<Seat> seats, IReadOnlyList<GameEvent> log, bool includePrivate = false)
    {
        var escTitle = WebUtility.HtmlEncode(title);
        var escSystem = WebUtility.HtmlEncode(RpgSystem.Label(system));
        var nowText = DateTimeOffset.Now.ToString("yyyy-MM-dd HH:mm");
        var privText = includePrivate ? "　含私密内容" : "";
        var sb = new StringBuilder();
        sb.Append("""
            <!doctype html>
            <html lang="zh-CN">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>__TITLE__</title>
            <style>
            :root{color-scheme:light dark;--bg:#f6f3ec;--panel:#fffdf8;--ink:#23201b;--muted:#6e675d;--line:#ddd5c7;--mark:#9e6b35;--good:#2e6f4f;--bad:#a63232;--mine:#efe5d4}
            @media(prefers-color-scheme:dark){:root{--bg:#181613;--panel:#221f1b;--ink:#ece6da;--muted:#a49b8d;--line:#3a342c;--mark:#d49d60;--good:#67b48b;--bad:#e07070;--mine:#2f281f}}
            *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.75 system-ui,-apple-system,"Microsoft YaHei",sans-serif}
            main{max-width:780px;margin:0 auto;padding:32px 20px 64px}
            header{margin-bottom:24px;border-bottom:1px solid var(--line);padding-bottom:14px}h1{margin:0 0 6px;font-size:26px}.meta{color:var(--muted);font-size:13px}
            .item{margin:12px 0;padding:12px 16px;background:var(--panel);border:1px solid var(--line);border-radius:8px}
            .scene{text-align:center;margin:26px 0 16px;padding:14px;border-top:1px solid var(--line);border-bottom:1px solid var(--line);background:var(--panel)}
            .scene h2{margin:0;font-size:19px}.note{border-left:4px solid var(--mark);border-radius:4px}.ooc{background:transparent;border:none;color:var(--muted);font-size:14px;padding:2px 4px}
            .small{color:var(--muted);font-size:14px;padding:6px 12px}.who{color:var(--muted);font-size:13px;margin-bottom:2px}.vis{color:var(--mark);font-size:12px;margin-top:4px}
            .card{display:flex;justify-content:space-between;align-items:center;gap:12px}.badge{padding:2px 10px;border:2px solid var(--good);color:var(--good);border-radius:4px;font-weight:700;white-space:nowrap}
            .badge.bad{border-color:var(--bad);color:var(--bad)}.mine{background:var(--mine)}
            </style>
            </head>
            <body>
            <main>
            <header><h1>__TITLE__</h1><div class="meta">规则：__SYSTEM__　导出时间：__TIME____PRIV__</div></header>

            """.Replace("__TITLE__", escTitle).Replace("__SYSTEM__", escSystem).Replace("__TIME__", nowText).Replace("__PRIV__", privText));
        var seatNames = SeatMap(seats);
        foreach (var ev in Filter(log, includePrivate))
        {
            var vis = ev.Vis.IsPublic || ev is MapEvent ? "" : ev.Vis.IsKp ? "仅 KP 可见" : $"仅 {string.Join('、', ev.Vis.Seats.Select(id => seatNames.TryGetValue(id, out var n) ? n : id))} 可见";
            var visHtml = vis.Length > 0 ? $"<div class=\"vis\">{WebUtility.HtmlEncode(vis)}</div>" : "";
            switch (ev)
            {
                case SceneEvent e:
                    sb.Append("<section class=\"scene\"><h2>").Append(WebUtility.HtmlEncode(e.Title)).Append("</h2>");
                    if (e.Time is { Length: > 0 }) sb.Append("<div class=\"meta\">").Append(WebUtility.HtmlEncode(e.Time)).Append("</div>");
                    if (e.Description.Length > 0) sb.Append("<div>").Append(RichHtml(e.Description)).Append("</div>");
                    sb.Append(visHtml).AppendLine("</section>");
                    break;
                case MessageEvent { Channel: Channel.Narration } e:
                    sb.Append("<div class=\"item\">").Append(RichHtml(e.Text)).Append(visHtml).AppendLine("</div>");
                    break;
                case MessageEvent { Channel: Channel.Npc } e:
                    sb.Append("<div class=\"item note\"><div class=\"who\">").Append(WebUtility.HtmlEncode(e.Speaker)).Append("</div>").Append(RichHtml(Quoted(e.Text))).Append(visHtml).AppendLine("</div>");
                    break;
                case MessageEvent { Channel: Channel.Ooc } e:
                    sb.Append("<div class=\"ooc\">").Append(WebUtility.HtmlEncode($"{e.Speaker}（场外）：{e.Text}")).Append(visHtml).AppendLine("</div>");
                    break;
                case MessageEvent e:
                    sb.Append("<div class=\"item mine\"><div class=\"who\">").Append(WebUtility.HtmlEncode(e.Speaker)).Append("</div>").Append(RichHtml(e.Channel == Channel.Say ? Quoted(e.Text) : e.Text)).Append(visHtml).AppendLine("</div>");
                    break;
                case ClueEvent e:
                    sb.Append("<div class=\"item note\"><strong>发现线索　").Append(WebUtility.HtmlEncode(e.Title)).Append("</strong><div>").Append(RichHtml(e.Text)).Append("</div>").Append(visHtml).AppendLine("</div>");
                    break;
                case HandoutEvent e:
                    sb.Append("<div class=\"item note\"><strong>手书　").Append(WebUtility.HtmlEncode(e.Title)).Append("</strong>");
                    if (e.Caption.Length > 0) sb.Append("<div>").Append(RichHtml(e.Caption)).Append("</div>");
                    if (e.Image.StartsWith("data:image/", StringComparison.OrdinalIgnoreCase))
                        sb.Append("<img src=\"").Append(WebUtility.HtmlEncode(e.Image)).Append("\" alt=\"").Append(WebUtility.HtmlEncode(e.Title)).Append("\" style=\"max-width:100%;border-radius:6px;margin-top:8px\">");
                    sb.Append(visHtml).AppendLine("</div>");
                    break;
                case CheckEvent e:
                    sb.Append("<div class=\"item card\"><div><strong>").Append(WebUtility.HtmlEncode($"{e.Name}　{(e.Pushed ? "孤注一掷 " : "")}{e.SkillName}")).Append("</strong>");
                    if (!string.IsNullOrEmpty(e.Reason)) sb.Append("<div class=\"meta\">").Append(WebUtility.HtmlEncode(e.Reason)).Append("</div>");
                    sb.Append("<div class=\"meta\">").Append(WebUtility.HtmlEncode($"{e.Result.Roll.Value} / {e.Result.Target}{(e.LuckSpent is > 0 ? $"　幸运 −{e.LuckSpent}" : "")}")).Append("</div>").Append(visHtml)
                        .Append("</div><span class=\"badge").Append(e.Result.Success ? "" : " bad").Append("\">").Append(WebUtility.HtmlEncode(Rules.Name(e.Result.Level))).AppendLine("</span></div>");
                    break;
                case TestEvent e:
                    sb.Append("<div class=\"item card\"><div><strong>").Append(WebUtility.HtmlEncode($"{e.Name}　{e.SkillName}")).Append("</strong>");
                    if (!string.IsNullOrEmpty(e.Reason)) sb.Append("<div class=\"meta\">").Append(WebUtility.HtmlEncode(e.Reason)).Append("</div>");
                    sb.Append("<div class=\"meta\">").Append(WebUtility.HtmlEncode(RpgRules.Describe(e.Result))).Append("</div>").Append(visHtml)
                        .Append("</div><span class=\"badge").Append(e.Result.Success || e.Result.Outcome == Outcome.None ? "" : " bad").Append("\">")
                        .Append(WebUtility.HtmlEncode(e.Result.Outcome == Outcome.None ? e.Result.Total.ToString() : RpgRules.Name(e.Result.Outcome))).AppendLine("</span></div>");
                    break;
                default:
                    var line = Plain(ev, seatNames, system);
                    if (line.Length > 0) sb.Append("<div class=\"item small\">").Append(WebUtility.HtmlEncode(line)).Append(visHtml).AppendLine("</div>");
                    break;
            }
        }
        sb.AppendLine("</main></body></html>");
        return sb.ToString();
    }

    /// <summary>在可见记录中搜索对话、线索、检定、场景与手书，按时间倒序返回。</summary>
    public static List<SearchHit> Search(IReadOnlyList<GameEvent> events, IReadOnlyList<Seat> seats, string query, bool hidePrivate = false, IReadOnlySet<string>? opened = null)
    {
        var q = query.Trim();
        if (q.Length == 0) return [];
        var live = GameLog.Live(events);
        var lucked = LuckCheckIds(live);
        var seatNames = SeatMap(seats);
        var sys = seats.FirstOrDefault(x => x.Character is not null)?.Character!.System ?? default;
        var hits = new List<SearchHit>();
        for (var i = live.Count - 1; i >= 0; i--)
        {
            var ev = live[i];
            if (ev is SummaryEvent or AssistantEvent or SeatEvent) continue;
            if (ev is StatusEvent { Note.Length: 0 }) continue;
            if (ev is CheckEvent c && !(c.LuckSpent is > 0) && lucked.Contains(c.CheckId)) continue;
            if (hidePrivate && !ev.Vis.IsPublic && !ev.Vis.IsKp && (opened is null || !opened.Contains(ev.Id))) continue;
            var text = Plain(ev, seatNames, sys);
            if (text.Length == 0) continue;
            var idx = text.IndexOf(q, StringComparison.OrdinalIgnoreCase);
            if (idx < 0) continue;
            var kind = ev switch
            {
                ClueEvent => "线索",
                HandoutEvent => "手书",
                SceneEvent => "场景",
                CheckEvent or TestEvent or RollEvent or SanEvent => "检定",
                CombatEvent => "战斗",
                StatusEvent => "状态",
                StashEvent => "物品",
                MapEvent => "地图",
                ClockEvent => "进度钟",
                DrawEvent => "抽取",
                VoteEvent => "投票",
                MessageEvent { Channel: Channel.Npc } => "NPC",
                MessageEvent { Channel: Channel.Ooc } => "场外",
                _ => "对话",
            };
            var flat = text.Replace("\r\n", " ").Replace('\n', ' ').Trim();
            var start = Math.Max(0, idx - 24);
            var len = Math.Min(90, flat.Length - start);
            var preview = (start > 0 ? "…" : "") + flat.Substring(start, len) + (start + len < flat.Length ? "…" : "");
            hits.Add(new(ev.Seq, ev.Id, kind, preview));
        }
        return hits;
    }
}
