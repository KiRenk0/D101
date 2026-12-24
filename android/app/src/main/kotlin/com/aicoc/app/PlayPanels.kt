package com.aicoc.app

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.aicoc.core.AssistantEvent
import com.aicoc.core.Attr
import com.aicoc.core.Channel
import com.aicoc.core.Control
import com.aicoc.core.MessageEvent
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.Rules
import com.aicoc.core.Seat
import com.aicoc.core.Sheet
import com.aicoc.core.Skills
import com.aicoc.core.Visibility
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Prompts
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.delay

// ---------- 输入区 ----------

class Composer(private val page: PlayScreen, private val onSend: () -> Unit) {
    private val t = page.t
    private val host = page.host
    private var seat by mutableStateOf("")
    private var mode by mutableStateOf(Channel.Action)
    private var to by mutableStateOf("public")
    private var npc by mutableStateOf("")
    private var text by mutableStateOf("")
    private var expr by mutableStateOf("1D6")
    private var secret by mutableStateOf(false)
    private var dice by mutableStateOf(false)

    @Composable
    fun View() {
        val s = page.view.state
        val mine = s.seats.filter { it.id in t.mine }
        val me = mine.find { it.id == seat } ?: mine.firstOrNull()
        if (me == null) return Muted("你不在座位上，只能旁观。", Modifier.padding(16.dp))
        val kp = me.id == Seat.KP
        val modes = if (kp) listOf(Channel.Narration to "叙述", Channel.Npc to "NPC", Channel.Ooc to "场外") else listOf(Channel.Action to "行动", Channel.Say to "说话", Channel.Ooc to "场外")
        val now = modes.find { it.first == mode }?.first ?: modes[0].first
        val busy = page.busy

        Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Flow(s.seat(Seat.KP)?.control == Control.Ai, s.events.filterIsInstance<MessageEvent>().lastOrNull()?.by, kp, busy)
                if (mine.size > 1) ChipPick("发言角色", mine.map { it.id to it.displayName }, me.id) { seat = it }
                for ((m, label) in modes) FilterChip(m == now, { mode = m }, { Text(label) })
                if (kp && now != Channel.Ooc) ChipPick("谁能看到", listOf("public" to "所有人", "kp" to "仅自己备注") + s.investigators.map { it.id to "只给 ${it.displayName}" }, to) { to = it }
                if (!kp && now != Channel.Ooc) FilterChip(secret, { secret = !secret }, { Text("只让 KP 知道") })
                FilterChip(dice, { dice = !dice }, { Text("骰子") }, leadingIcon = { Icon(Icons.Dice, null, Modifier.size(18.dp)) })
            }
            if (dice) Dice()
            if (kp && now == Channel.Npc) Field("NPC 名字", npc, Modifier.padding(horizontal = 12.dp), max = 40) { npc = it }
            Row(Modifier.padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.Bottom) {
                OutlinedTextField(
                    text, { text = it.take(20000) }, Modifier.weight(1f).semantics { contentDescription = "输入内容" }, textStyle = LocalTextStyle.current.story(), maxLines = 6, shape = MaterialTheme.shapes.extraLarge,
                    placeholder = { Text(if (kp) "叙述场景或扮演 NPC" else if (busy) "可以先写好，这一轮结束再发" else "${me.displayName}要做什么？", maxLines = 1) },
                )
                FilledIconButton({ page.task { send(me, now) } }, IconButtonDefaults.shapes(), Modifier.size(56.dp), text.isNotBlank() && (!busy || kp)) { Icon(Icons.Send, "发送") }
            }
        }
    }

    /** 推进故事的按钮放在最前面，不用滑动就能点到。 */
    @Composable
    private fun Flow(aiKp: Boolean, lastBy: String?, kp: Boolean, busy: Boolean) {
        if (busy) {
            if (host != null) PlainBtn("停止", Look.Danger, icon = Icons.Stop) { host.stop() }
            return
        }
        if (aiKp && lastBy != null) Btn("KP 继续", icon = Icons.Play) {
            onSend()
            t.advance()
        }
        if (host != null && aiKp && lastBy == Seat.KP) Btn("重新生成", Look.Text, Icons.Refresh) {
            onSend()
            host.regenerate()
        }
        if (host != null && kp && host.mates.isNotEmpty()) Btn("AI 全体行动", icon = Icons.Play) {
            onSend()
            host.advance()
        }
    }

    @Composable
    private fun Dice() = Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        Field("表达式", expr, Modifier.widthIn(max = 120.dp), max = 100, keyboard = KeyboardType.Ascii) { expr = it }
        Btn("掷", Look.Primary) { roll(expr) }
        for (x in listOf("1D100", "1D20", "1D10", "1D8", "1D6", "1D4", "1D3")) Btn(x, Look.Outline) { roll(x) }
    }

    private suspend fun roll(x: String) {
        onSend()
        t.roll(x)
    }

    private suspend fun send(me: Seat, mode: Channel) {
        val s = text.trim()
        text = ""
        onSend()
        val ok = page.app.guard {
            if (me.id != Seat.KP || host == null) t.say(me.id, mode, s, secret && mode != Channel.Ooc)
            else {
                val vis = when (to) {
                    "public" -> Visibility.Public
                    "kp" -> Visibility.Kp
                    else -> Visibility.Seats(listOf(to))
                }
                when (mode) {
                    Channel.Npc -> host.session.npc(npc, s, vis)
                    Channel.Ooc -> host.session.say(Seat.KP, Channel.Ooc, s)
                    else -> host.session.narrate(s, vis)
                }
            }
        }
        // 没发出去就把文字还给用户；已经入库的不要重复
        if (!ok && text.isEmpty() && t.view.log.takeLast(12).none { it is MessageEvent && it.text == s }) text = s
    }
}

// ---------- 角色 ----------

/** 侧栏页的滚动主体。 */
@Composable
internal fun Pane(content: LazyListScope.() -> Unit) = LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 12.dp, 16.dp, 32.dp), verticalArrangement = Arrangement.spacedBy(10.dp), content = content)

class SheetPanel(private val page: PlayScreen) {
    var seat by mutableStateOf("")
    private var query by mutableStateOf("")
    private val rpg = RpgSheetView(page)

    private fun roll(s: Seat, skill: String) = page.task {
        if (page.app.confirm("为${s.displayName}进行${skill}检定？", "通常由 KP 要求检定，主动检定的结果 KP 也会看到。", "发起检定")) page.t.check(s.id, skill)
    }

    private class Stat(val label: String, val value: Int, val foot: String, val roll: Boolean)

    @Composable
    fun View() {
        val state = page.view.state
        val all = state.seats.filter { it.character != null && (page.t.isKp || it.id in page.t.mine) }
        val s = all.find { it.id == seat } ?: all.firstOrNull() ?: return Muted("没有可以查看的角色卡。", Modifier.padding(16.dp))
        val c = s.character!!
        val st = state.status.getValue(s.id)
        val d = c.derived
        val q = query.trim()
        val skills = if (c.rpg != null) emptyList() else (c.skills.keys + st.skills.keys + if (q.isEmpty()) emptyList() else Skills.all).filter { q in it }.map { it to Sheet.resolve(c, it, st).value }.sortedByDescending { it.second }
        Pane {
            if (all.size > 1) item("who") { Pick("角色", all.map { it.id to it.displayName }, s.id) { seat = it } }
            item("head") {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Avatar(c, 56.dp)
                    Column {
                        Text(c.name, style = MaterialTheme.typography.titleLargeEmphasized)
                        Muted(if (c.rpg != null) subtitle(c) else listOf(c.occupation, "${c.age} 岁").filter { it.isNotEmpty() }.joinToString(" · "))
                    }
                }
            }
            val host = page.host
            if (host != null && page.t.isKp && s.control == Control.Ai) item("mate") { Btn("让${s.displayName}行动", icon = Icons.Play, busy = "思考中…", enabled = !page.busy) { host.mateTurn(s.id) } }
            if (c.rpg != null) {
                rpg.top(this, s, c, st)
                item("search") { Field("查找技能", query, max = 40) { query = it } }
                rpg.bottom(this, s, c, st, q)
                return@Pane
            }
            item("stats") {
                val cells = listOf(Stat("生命", st.hp, "/ ${d.hpMax}", false), Stat("理智", st.san, "/ ${c.sanMax}", false), Stat("魔法", st.mp, "/ ${d.mpMax}", false), Stat("幸运", st.luck, "检定", true)) +
                    Attr.entries.map { Stat(Rules.name(it), c.attrs[it], halfFifth(c.attrs[it]), true) }
                Grid(cells, 72.dp) { x -> StatBox(x.label, x.foot, if (x.roll) ({ roll(s, x.label) }) else null) { BigNum("${x.value}") } }
            }
            item("derived") {
                val flags = Prompts.flags(st)
                Muted("移动 ${d.mov}　体格 ${d.build}　伤害加值 ${d.db}${if (flags.isEmpty()) "" else "\n${flags.joinToString("、")}"}")
            }
            item("search") { Field("查找技能", query, max = 40) { query = it } }
            items(skills, { "s-${it.first}" }) { (name, value) ->
                androidx.compose.material3.Surface({ roll(s, name) }, shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceContainerLow) {
                    Row(Modifier.fillMaxWidth().padding(14.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                        Text(if (name in st.ticked) "$name ✓" else name, Modifier.weight(1f))
                        Text("$value", fontWeight = FontWeight.SemiBold)
                        Muted(halfFifth(value))
                    }
                }
            }
            if (q.isEmpty()) {
                item("note") { Muted("点技能可以检定。未列出的技能按初始值计算，搜索可以找到全部技能。✓ 表示本局成功用过，结团时可以成长。") }
                if (c.weapons.isNotEmpty()) item("weapons") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Strong("武器")
                        for (w in c.weapons) {
                            Text(w.name)
                            Muted(listOf(w.skill, w.damage, w.range).filter { it.isNotEmpty() }.joinToString(" · "))
                        }
                    }
                }
                item("items") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Strong("物品")
                        Text(st.items.joinToString("、").ifEmpty { "无" })
                    }
                }
                if (c.backstory.isNotEmpty()) item("story") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Strong("背景")
                        Story(c.backstory, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        }
    }
}

// ---------- 线索 ----------

@Composable
fun CluesPanel(page: PlayScreen) {
    val clues = page.view.state.clueList
    val shared = !page.t.isKp && page.t.mine.size > 1
    Pane {
        if (clues.isEmpty()) item { Muted("还没有发现线索。") }
        items(clues, { it.id }) { c ->
            Note {
                Text(c.title, style = MaterialTheme.typography.titleMediumEmphasized)
                if (shared && c.vis != Visibility.Public) Muted("这是私人线索，请在对话中由本人查看。") else Story(c.text)
                if (page.t.isKp && c.vis != Visibility.Public) Muted("并非所有人可见")
            }
        }
    }
}

// ---------- 模组 ----------

class ModulePanel(private val page: PlayScreen, private val host: HostTable) {
    private val module = host.library.module
    private val rules = host.library.rules.map { it.book }
    private var showing by mutableStateOf("")
    private val whole by derivedStateOf {
        val b = rules.find { it.id == showing } ?: return@derivedStateOf paragraphs(module?.text.orEmpty())
        paragraphs("${b.sheet?.toText().orEmpty()}\n${Library.ruleChunks(b).joinToString("\n") { if (it.heading.isEmpty()) it.text else "# ${it.heading}\n${it.text}" }}")
    }
    private var query by mutableStateOf("")
    private var found by mutableStateOf<List<String>?>(null)

    @Composable
    fun View() {
        LaunchedEffect(query) {
            val q = query.trim()
            if (q.isEmpty()) {
                found = null
                return@LaunchedEffect
            }
            delay(250)
            found = io { listOf(host.library.searchModule(q, 6), host.library.searchRules(q, 4), host.library.searchLore(q, 3)).flatMap(::paragraphs) }
        }
        Pane {
            item("search") { Field(if (rules.isEmpty()) "在模组和资料里查找" else "在模组、规则书和资料里查找", query, max = 200) { query = it } }
            val hits = found
            if (hits == null && rules.isNotEmpty()) item("showing") { Pick("显示", listOf("" to "模组") + rules.map { it.id to "规则书《${it.title}》" }, showing) { showing = it } }
            if (hits == null && showing.isEmpty()) module?.index?.groups?.forEach { (label, items) ->
                item("g-$label") {
                    Fold("$label（${items.size}）") {
                        for (i in items) Column {
                            PlainBtn(i.name) { query = i.name }
                            Muted(i.note)
                        }
                    }
                }
            }
            val shown = hits ?: whole
            if (shown.isEmpty()) item("none") { Muted(if (hits != null) "没有找到" else "这一局没有模组。") }
            items(shown) { SelectionContainer { Story(it, style = MaterialTheme.typography.bodyMedium) } }
        }
    }
}

// ---------- 助理 ----------

/** 只有真人 KP 能看到的 AI 助理。 */
class HelperPanel(private val page: PlayScreen, private val host: HostTable) {
    private var q by mutableStateOf("")
    private val talk by derivedStateOf { page.view.state.events.filterIsInstance<AssistantEvent>().asReversed() }

    @Composable
    fun View() = Column(Modifier.fillMaxSize()) {
        val draft = page.draft?.takeIf { it.private }
        LazyColumn(
            Modifier.weight(1f).fillMaxWidth(), reverseLayout = true, contentPadding = PaddingValues(16.dp, 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.Bottom),
        ) {
            if (draft != null) item("draft") { Tile { Rich(draft.text, MaterialTheme.typography.bodyMedium) } }
            items(talk, { it.id }) { e -> Tile(color = if (e.role == "user") MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surfaceContainerHigh) { Rich(e.text, MaterialTheme.typography.bodyMedium) } }
            item("hint") { Muted("只有你能看到。可以查模组、问规则，或让它帮你想 NPC 台词。") }
        }
        Column(Modifier.padding(12.dp, 0.dp, 12.dp, 12.dp), Arrangement.spacedBy(8.dp)) {
            Field("向助理提问", q, placeholder = "例如：玩家要撬锁进镇公所，会遇到谁？", max = 2000, lines = 2) { q = it }
            Btn("提问", Look.Primary, Icons.Sparkle, Modifier.fillMaxWidth(), "查阅中…", q.isNotBlank() && !page.busy) {
                val s = q
                q = ""
                host.ask(s)
            }
        }
    }
}

// ---------- 结团 ----------

class EndScreen(app: AppModel, private val play: PlayScreen) : Screen(app) {
    private val coc = play.t.system == RuleSystem.Coc7
    override val title = if (coc) "结团与幕后成长" else "结团"
    private val results = mutableStateMapOf<String, String>()

    @Composable
    override fun Content(pad: PaddingValues) {
        val s = play.view.state
        Body(pad, 12.dp) {
            item("hint") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(if (coc) "对这一局成功用过的技能做成长检定，并把生命、理智、幸运、物品写回角色卡。" else "把生命、资源和物品写回角色卡。${if (play.t.system == RuleSystem.Dnd5e) "需要升级时，请到角色卡里点“升一级”。" else ""}")
                    Muted("每名${RpgSystem.pc(play.t.system)}结算一次即可；重复结算会用这一局的状态重新覆盖。存档会保留，可以继续玩。")
                }
            }
            items(s.investigators.filter { it.id in play.t.mine || (play.host != null && it.control == Control.Ai) }, { it.id }) { x ->
                val st = s.status.getValue(x.id)
                Panel(x.displayName) {
                    if (!coc) Muted((listOf("生命 ${st.hp}") + st.rpg?.resources.orEmpty().map { "${it.key} ${it.value}" }).joinToString("　"))
                    else Muted("生命 ${st.hp}　理智 ${st.san}　幸运 ${st.luck}${if (st.ticked.isEmpty()) "" else "\n可成长：${st.ticked.joinToString("、")}"}")
                    val done = results[x.id]
                    if (done != null) Text(done) else Btn("结算", Look.Primary) {
                        val r = Sheet.settle(x.character!!, st)
                        io { store.save(r.character) }
                        results[x.id] = if (!coc) "已写回角色卡。" else if (r.lines.isEmpty()) "已写回角色卡，没有需要成长的技能。"
                        else (listOf("已写回角色卡。") + r.lines.map { "${it.skill}：掷 ${it.roll}，${if (it.after > it.before) "${it.before} → ${it.after}" else "没有提升"}" }).joinToString("\n")
                    }
                }
            }
        }
    }
}
