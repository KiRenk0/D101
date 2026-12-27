package com.aicoc.core.data

import com.aicoc.core.*
import com.aicoc.core.engine.Actions
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class SearchHit(val seq: Int, val eventId: String, val kind: String, val preview: String)

/** 对话条目的纯文本复制、搜索与整局记录导出（Markdown / 独立网页）。 */
object Transcript {
    private val emphasis = Regex("""(\*\*[^*\n]+\*\*|\*[^*\n]+\*)""")
    private fun who(seats: List<Seat>, id: String): String = seats.find { it.id == id }?.displayName ?: id
    private fun quoted(s: String): String = "“${s.trim('“', '”', '"', '「', '」')}”"
    private fun nowText(): String = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA).format(Date())

    /** 单条记录的可复制文字。 */
    fun plain(ev: GameEvent, seats: List<Seat>): String = when (ev) {
        is MessageEvent -> when (ev.channel) {
            Channel.Narration -> ev.text
            Channel.Npc, Channel.Say -> "${ev.speaker}：${quoted(ev.text)}"
            Channel.Ooc -> "${ev.speaker}（场外）：${ev.text}"
            Channel.Action -> "${ev.speaker}：${ev.text}"
        }
        is RollEvent -> "${ev.label}：${ev.result.expr} = ${ev.result.total}"
        is CheckEvent -> "${ev.name} ${if (ev.pushed) "孤注一掷 " else ""}${ev.skillName}：${Actions.describe(ev.result)}${if ((ev.luckSpent ?: 0) > 0) "（花费 ${ev.luckSpent} 点幸运）" else ""}"
        is TestEvent -> "${ev.name} ${ev.skillName}${if (ev.reason.isNullOrEmpty()) "" else "（${ev.reason}）"}：${RpgRules.describe(ev.result)}"
        is SanEvent -> "${who(seats, ev.seatId)} 理智检定：掷出 ${ev.result.roll.value} / ${ev.result.before}，损失 ${ev.result.loss} 点${if (ev.reason.isEmpty()) "" else "（${ev.reason}）"}"
        is StatusEvent -> "${who(seats, ev.seatId)}：${ev.note}"
        is StashEvent -> if (ev.note.isEmpty()) "" else "公共物品：${ev.note}"
        is MapEvent -> ev.note.orEmpty()
        is ClockEvent -> ev.note
        is DrawEvent -> Desk.text(ev)
        is SafetyEvent -> "安全牌：${Desk.name(ev.kind)}"
        is VoteEvent -> Desk.text(ev)
        is RulingEvent -> "${who(seats, ev.seatId)}的打算：${ev.goal}${if (ev.check.isEmpty()) "" else "\n检定：${ev.check}"}${if (ev.risk.isEmpty()) "" else "\n可能的代价：${ev.risk}"}"
        is RulingNoteEvent -> if (ev.fail.isEmpty()) "" else "失败的后果：${ev.fail}"
        is RulingAnswerEvent -> "${who(seats, ev.seatId)}${Rulings.text(ev) { who(seats, it) }}"
        is SplitEvent -> ev.note
        is ConsequenceEvent -> if (ev.removed) "" else "${if (ev.item.done) "已兑现" else "后果"}：${Ledger.line(ev.item)}"
        is PlaceEvent, is RouteEvent -> ""
        is TimeEvent -> ev.note
        is TravelEvent -> ev.note
        is DowntimeEvent -> ev.note
        is BaseEvent -> ev.note
        is StandingEvent -> ev.note
        is PropEvent -> "${ev.prop.name}${if (ev.removed) "没有了" else if (ev.prop.state.isEmpty()) "" else "：${ev.prop.state}"}"
        is BoostEvent -> ev.text(seats.firstNotNullOfOrNull { it.character }?.system ?: RuleSystem.Coc7) { who(seats, it) }
        is MemoryEvent -> if (ev.removed) "" else "记住了：${ev.memory.text}"
        is HouseRuleEvent -> if (ev.removed) "不再使用的桌规：${ev.text}" else "桌规：${ev.text}"
        is ClueEvent -> "线索 · ${ev.title}\n${ev.text}"
        is HandoutEvent -> if (ev.caption.isNotEmpty()) "手书 · ${ev.title}\n${ev.caption}" else "手书 · ${ev.title}"
        is SceneEvent -> "${ev.title}${if (ev.time.isNullOrEmpty()) "" else "（${ev.time}）"}${if (ev.description.isEmpty()) "" else "\n${ev.description}"}"
        is CombatEvent -> if (!ev.note.isNullOrEmpty()) ev.note else ev.combat?.let { "战斗第 ${it.round} 轮，轮到 ${it.order[it.turn].name}" } ?: "战斗结束"
        else -> ""
    }

    private fun visLabel(ev: GameEvent, seats: List<Seat>): String = when (val v = if (ev is MapEvent) Visibility.Public else ev.vis) {
        Visibility.Public -> ""
        Visibility.Kp -> "仅 KP 可见"
        is Visibility.Seats -> "仅 ${v.seats.joinToString("、") { who(seats, it) }} 可见"
    }

    private fun luckCheckIds(live: List<GameEvent>): Set<String> {
        val set = HashSet<String>()
        for (i in live.indices) {
            val ev = live[i]
            if (ev is CheckEvent && (ev.luckSpent ?: 0) > 0) set += ev.checkId
        }
        return set
    }

    private fun filter(log: List<GameEvent>, includePrivate: Boolean): List<GameEvent> {
        val live = GameLog.live(log)
        val lucked = luckCheckIds(live)
        return live.filter { e ->
            when {
                e is SummaryEvent || e is AssistantEvent || e is SeatEvent || e is WallEvent || (e is ClockEvent && e.note.isEmpty()) || (e is RulingNoteEvent && e.fail.isEmpty()) || e is MemoryEvent || e is ConsequenceEvent || (e is StandingEvent && e.note.isEmpty()) -> false
                e is PlaceEvent || e is RouteEvent || (e is TimeEvent && e.note.isEmpty()) || (e is TravelEvent && e.note.isEmpty()) || (e is DowntimeEvent && e.note.isEmpty()) || (e is BaseEvent && e.note.isEmpty()) -> false
                // 地图事件只给 KP，但“展开地图”这样的说明是公开的
                e is MapEvent -> e.note != null
                !includePrivate && e.vis != Visibility.Public -> false
                e is StatusEvent && e.note.isEmpty() -> false
                e is CheckEvent && (e.luckSpent ?: 0) <= 0 && e.checkId in lucked -> false
                else -> true
            }
        }
    }

    fun toMarkdown(title: String, system: RuleSystem, seats: List<Seat>, log: List<GameEvent>, includePrivate: Boolean = false): String {
        val sb = StringBuilder()
        sb.appendLine("# $title").appendLine()
        sb.appendLine("规则：${RpgSystem.label(system)}　导出时间：${nowText()}")
        if (includePrivate) sb.appendLine("范围：含私密内容")
        sb.appendLine()
        for (ev in filter(log, includePrivate)) {
            val vis = visLabel(ev, seats)
            val tag = if (vis.isEmpty()) "" else " *（$vis）*"
            when (ev) {
                is SceneEvent -> {
                    sb.appendLine("---").appendLine()
                    sb.appendLine("## ${ev.title}${if (ev.time.isNullOrEmpty()) "" else "（${ev.time}）"}$tag")
                    if (ev.description.isNotEmpty()) sb.appendLine().appendLine(ev.description)
                    sb.appendLine()
                }
                is MessageEvent -> when (ev.channel) {
                    Channel.Narration -> sb.appendLine("${ev.text}$tag").appendLine()
                    Channel.Npc -> sb.appendLine("> **${ev.speaker}**：${quoted(ev.text)}$tag").appendLine()
                    Channel.Say -> sb.appendLine("**${ev.speaker}**：${quoted(ev.text)}$tag").appendLine()
                    Channel.Ooc -> sb.appendLine("*（场外）${ev.speaker}：${ev.text}*$tag").appendLine()
                    Channel.Action -> sb.appendLine("**${ev.speaker}**：${ev.text}$tag").appendLine()
                }
                is ClueEvent -> sb.appendLine("> **线索：${ev.title}**$tag").appendLine("> ${ev.text.replace("\n", "\n> ")}").appendLine()
                is HandoutEvent -> {
                    sb.appendLine("> **手书：${ev.title}**$tag")
                    if (ev.caption.isNotEmpty()) sb.appendLine("> ${ev.caption.replace("\n", "\n> ")}")
                    sb.appendLine()
                }
                else -> plain(ev, seats).takeIf { it.isNotEmpty() }?.let { sb.appendLine("`$it`$tag").appendLine() }
            }
        }
        return sb.toString().trimEnd() + "\n"
    }

    private fun esc(s: String): String = buildString(s.length) {
        for (c in s) when (c) {
            '&' -> append("&amp;")
            '<' -> append("&lt;")
            '>' -> append("&gt;")
            '"' -> append("&quot;")
            '\'' -> append("&#39;")
            else -> append(c)
        }
    }

    private fun richHtml(text: String): String {
        val sb = StringBuilder()
        var pos = 0
        for (m in emphasis.findAll(text)) {
            if (m.range.first > pos) sb.append(esc(text.substring(pos, m.range.first)))
            val part = m.value
            if (part.length > 4 && part.startsWith("**")) sb.append("<strong>").append(esc(part.substring(2, part.length - 2))).append("</strong>")
            else sb.append("<em>").append(esc(part.substring(1, part.length - 1))).append("</em>")
            pos = m.range.last + 1
        }
        if (pos < text.length) sb.append(esc(text.substring(pos)))
        return sb.toString().replace("\r\n", "\n").replace("\n", "<br>")
    }

    fun toHtml(title: String, system: RuleSystem, seats: List<Seat>, log: List<GameEvent>, includePrivate: Boolean = false): String {
        val escTitle = esc(title)
        val sb = StringBuilder()
        sb.append(
            """
            <!doctype html>
            <html lang="zh-CN">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>$escTitle</title>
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
            <header><h1>$escTitle</h1><div class="meta">规则：${esc(RpgSystem.label(system))}　导出时间：${nowText()}${if (includePrivate) "　含私密内容" else ""}</div></header>
            """.trimIndent(),
        ).appendLine()
        for (ev in filter(log, includePrivate)) {
            val vis = visLabel(ev, seats)
            val visHtml = if (vis.isEmpty()) "" else "<div class=\"vis\">${esc(vis)}</div>"
            when (ev) {
                is SceneEvent -> {
                    sb.append("<section class=\"scene\"><h2>").append(esc(ev.title)).append("</h2>")
                    if (!ev.time.isNullOrEmpty()) sb.append("<div class=\"meta\">").append(esc(ev.time)).append("</div>")
                    if (ev.description.isNotEmpty()) sb.append("<div>").append(richHtml(ev.description)).append("</div>")
                    sb.append(visHtml).appendLine("</section>")
                }
                is MessageEvent -> when (ev.channel) {
                    Channel.Narration -> sb.append("<div class=\"item\">").append(richHtml(ev.text)).append(visHtml).appendLine("</div>")
                    Channel.Npc -> sb.append("<div class=\"item note\"><div class=\"who\">").append(esc(ev.speaker)).append("</div>").append(richHtml(quoted(ev.text))).append(visHtml).appendLine("</div>")
                    Channel.Ooc -> sb.append("<div class=\"ooc\">").append(esc("${ev.speaker}（场外）：${ev.text}")).append(visHtml).appendLine("</div>")
                    else -> sb.append("<div class=\"item mine\"><div class=\"who\">").append(esc(ev.speaker)).append("</div>").append(richHtml(if (ev.channel == Channel.Say) quoted(ev.text) else ev.text)).append(visHtml).appendLine("</div>")
                }
                is ClueEvent -> sb.append("<div class=\"item note\"><strong>发现线索　").append(esc(ev.title)).append("</strong><div>").append(richHtml(ev.text)).append("</div>").append(visHtml).appendLine("</div>")
                is HandoutEvent -> {
                    sb.append("<div class=\"item note\"><strong>手书　").append(esc(ev.title)).append("</strong>")
                    if (ev.caption.isNotEmpty()) sb.append("<div>").append(richHtml(ev.caption)).append("</div>")
                    if (ev.image.startsWith("data:image/", ignoreCase = true)) {
                        sb.append("<img src=\"").append(esc(ev.image)).append("\" alt=\"").append(esc(ev.title)).append("\" style=\"max-width:100%;border-radius:6px;margin-top:8px\">")
                    }
                    sb.append(visHtml).appendLine("</div>")
                }
                is CheckEvent -> {
                    sb.append("<div class=\"item card\"><div><strong>").append(esc("${ev.name}　${if (ev.pushed) "孤注一掷 " else ""}${ev.skillName}")).append("</strong>")
                    if (!ev.reason.isNullOrEmpty()) sb.append("<div class=\"meta\">").append(esc(ev.reason)).append("</div>")
                    sb.append("<div class=\"meta\">").append(esc("${ev.result.roll.value} / ${ev.result.target}${if ((ev.luckSpent ?: 0) > 0) "　幸运 −${ev.luckSpent}" else ""}")).append("</div>").append(visHtml)
                        .append("</div><span class=\"badge").append(if (ev.result.success) "" else " bad").append("\">").append(esc(Rules.name(ev.result.level))).appendLine("</span></div>")
                }
                is TestEvent -> {
                    sb.append("<div class=\"item card\"><div><strong>").append(esc("${ev.name}　${ev.skillName}")).append("</strong>")
                    if (!ev.reason.isNullOrEmpty()) sb.append("<div class=\"meta\">").append(esc(ev.reason)).append("</div>")
                    sb.append("<div class=\"meta\">").append(esc(RpgRules.describe(ev.result))).append("</div>").append(visHtml)
                        .append("</div><span class=\"badge").append(if (ev.result.success || ev.result.outcome == Outcome.None) "" else " bad").append("\">")
                        .append(esc(if (ev.result.outcome == Outcome.None) ev.result.total.toString() else RpgRules.name(ev.result.outcome))).appendLine("</span></div>")
                }
                else -> plain(ev, seats).takeIf { it.isNotEmpty() }?.let { sb.append("<div class=\"item small\">").append(esc(it)).append(visHtml).appendLine("</div>") }
            }
        }
        sb.appendLine("</main></body></html>")
        return sb.toString()
    }

    /** 在可见记录中搜索对话、线索、检定、场景与手书，按时间倒序返回。 */
    fun search(events: List<GameEvent>, seats: List<Seat>, query: String, hidePrivate: Boolean = false, opened: Set<String>? = null): List<SearchHit> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val live = GameLog.live(events)
        val checks = live.filterIsInstance<CheckEvent>().groupBy { it.checkId }
        val hits = mutableListOf<SearchHit>()
        for (i in live.indices.reversed()) {
            val ev = live[i]
            if (ev is SummaryEvent || ev is AssistantEvent || ev is SeatEvent) continue
            if (ev is StatusEvent && ev.note.isEmpty()) continue
            if (ev is CheckEvent && (ev.luckSpent ?: 0) <= 0 && checks.getValue(ev.checkId).any { (it.luckSpent ?: 0) > 0 }) continue
            if (hidePrivate && ev.vis != Visibility.Public && ev.vis != Visibility.Kp && (opened == null || ev.id !in opened)) continue
            val text = plain(ev, seats)
            if (text.isEmpty()) continue
            val idx = text.indexOf(q, ignoreCase = true)
            if (idx < 0) continue
            val kind = when (ev) {
                is StashEvent -> "物品"
                is MapEvent -> "地图"
                is ClockEvent -> "进度钟"
                is DrawEvent -> "抽取"
                is VoteEvent -> "投票"
                is ClueEvent -> "线索"
                is HandoutEvent -> "手书"
                is SceneEvent -> "场景"
                is CheckEvent, is TestEvent, is RollEvent, is SanEvent -> "检定"
                is CombatEvent -> "战斗"
                is StatusEvent -> "状态"
                is MessageEvent -> when (ev.channel) {
                    Channel.Npc -> "NPC"
                    Channel.Ooc -> "场外"
                    else -> "对话"
                }
                else -> "对话"
            }
            val flat = text.replace("\r\n", " ").replace('\n', ' ').trim()
            val start = maxOf(0, idx - 24)
            val end = minOf(flat.length, start + 90)
            val preview = (if (start > 0) "…" else "") + flat.substring(start, end) + (if (end < flat.length) "…" else "")
            hits += SearchHit(ev.seq, ev.id, kind, preview)
        }
        return hits
    }
}
