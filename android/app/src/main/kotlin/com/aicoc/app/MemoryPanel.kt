package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.aicoc.core.CocException
import com.aicoc.core.GameState
import com.aicoc.core.Ledger
import com.aicoc.core.Memories
import com.aicoc.core.Memory
import com.aicoc.core.MemoryEvent
import com.aicoc.core.MemoryKind
import com.aicoc.core.Seat
import com.aicoc.core.net.MemoryMsg
import com.aicoc.core.play.Table

/** 共同回忆：只列看得到的，可以核对、修改和删除。 */
class MemoryPanel(private val page: PlayScreen) {
    private val t = page.t
    private val app = page.app

    /** 以谁的身份核对：KP，或在场的本机玩家 */
    private fun seatFor(e: MemoryEvent): String? = if (t.isKp) Seat.KP else t.mine.firstOrNull { e.vis.canSee(it) }

    @Composable
    fun View() {
        val s = page.view.state
        val me = if (t.isKp) Seat.KP else t.mine.firstOrNull { s.seat(it)?.character != null }
        // 共用屏幕时，只有一部分人知道的不直接显示
        val (hidden, shown) = s.memories.partition { e -> page.shared && !t.mine.all { e.vis.canSee(it) } }
        val (journal, past) = shown.sortedBy { it.memory.closed }.partition { Memories.journal(it.memory.kind) }
        val standings = s.standings.map { it.item }.filter { it.shown }
        Pane {
            item("top") {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Muted("已经知道的目标、传闻，以及承诺、恩怨和大家都记得的笑话。只有在场的人知道，AI 同伴会据此说话。结团时可以存进战役。", Modifier.weight(1f))
                    if (me != null) Btn("记一条", icon = Icons.Add) { edit(me, null) }
                }
            }
            if (journal.isNotEmpty()) item("journal") { Strong("目标与传闻") }
            items(journal, { it.memory.id }) { Entry(it, s) }
            if (past.isNotEmpty()) item("past") { Strong("共同回忆") }
            items(past, { it.memory.id }) { Entry(it, s) }
            if (s.memories.isEmpty()) item("empty") { Muted("还没有值得记住的事。") }
            if (standings.isNotEmpty()) item("standings") {
                Panel("看得出的态度") { for (x in standings) Text(Ledger.line(x), style = MaterialTheme.typography.bodyMedium) }
            }
            if (hidden.isNotEmpty()) item("hidden") { Muted("另有 ${hidden.size} 条只有部分人知道，共用屏幕时不显示。") }
        }
    }

    @Composable
    private fun Entry(e: MemoryEvent, s: GameState) = Panel {
        val m = e.memory
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(Memories.name(m.kind), color = if (m.closed) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
            if (m.closed) Muted("已了结")
        }
        Story(m.text)
        m.due?.takeIf { it.isNotEmpty() }?.let { Text("期限：$it", color = if (m.closed) MaterialTheme.colorScheme.onSurfaceVariant else LocalCoc.current.mark, style = MaterialTheme.typography.bodyMedium) }
        Muted("在场：${m.names.joinToString("、")}")
        val who = seatFor(e) ?: return@Panel
        Buttons {
            val from = m.eventId
            if (from != null && s.events.any { it.id == from }) PlainBtn("看原文", Look.Text) { page.jumpTo(from) }
            Btn(if (m.closed) "还没完" else "了结") { t.memory(who, MemoryMsg(if (m.closed) "reopen" else "close", m.id)) }
            Btn("修改", Look.Text) { edit(who, m) }
            IconBtn(Icons.Delete, "删掉回忆：${m.text}") {
                page.task { if (app.confirm("删掉这条回忆？", "之后谁都不会再提起它，存进战役的也会一并去掉。", "删掉", true)) t.memory(who, MemoryMsg("remove", m.id)) }
            }
        }
    }

    private suspend fun edit(who: String, old: Memory?) {
        val s = page.view.state
        val people = s.investigators
        var kind by mutableStateOf(old?.kind ?: MemoryKind.Promise)
        var text by mutableStateOf(old?.text.orEmpty())
        var due by mutableStateOf(old?.due.orEmpty())
        val from = if (who == Seat.KP) people.firstOrNull()?.id.orEmpty() else who
        val present = mutableStateListOf<String>().apply { addAll(people.filter { if (old == null) s.together(from, it.id) else it.character!!.id in old.who }.map { it.id }) }
        FormScreen(app, if (old == null) "记一条回忆" else "修改回忆", "", "保存", submit = {
            t.memory(who, MemoryMsg(if (old == null) "add" else "edit", old?.id, kind, text.trim(), people.map { it.id }.filter { it in present }, due.trim()))
        }) {
            Pick("回忆类型", MemoryKind.entries.map { it.name to Memories.name(it) }, kind.name) { kind = MemoryKind.valueOf(it) }
            Field("回忆内容", text, placeholder = "例如：答应沈医生替他保密", max = Memories.MAX_TEXT, lines = 3) { text = it }
            Field("期限", due, placeholder = "可以不填。用故事里的时间写，例如：周五天亮前", max = 40) { due = it }
            Strong("当时谁在场")
            for (x in people) CheckRow(x.displayName, x.id in present, Modifier.fillMaxWidth()) { if (it) present += x.id else present -= x.id }
        }.ask()
    }
}

/** 找 AI 同伴聊天。 */
suspend fun askTalk(page: PlayScreen, t: Table, me: Seat, mate: Seat) {
    var text by mutableStateOf("")
    FormScreen(page.app, "和${mate.displayName}聊聊", "趁现在没事说说话。对方会按自己的性格回答，不会推进剧情。身边的人都听得到；想私下说，请用“递纸条”。", "说出口", submit = {
        if (text.isBlank()) throw CocException("先写下想说的话")
        // 这一页先关上，回答在对话里慢慢出来
        page.task { t.talk(me.id, mate.id, text.trim()) }
    }) {
        Field("想说的话", text, placeholder = "${me.displayName}想说什么？", max = 2000, lines = 4) { text = it }
    }.ask()
}
