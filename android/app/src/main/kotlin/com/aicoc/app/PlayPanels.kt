package com.aicoc.app

import android.util.Log
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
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
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.aicoc.core.AssistantEvent
import com.aicoc.core.Attr
import com.aicoc.core.Channel
import com.aicoc.core.CocException
import com.aicoc.core.Control
import com.aicoc.core.Ledger
import com.aicoc.core.MessageEvent
import com.aicoc.core.RuleSystem
import com.aicoc.core.Rules
import com.aicoc.core.Seat
import com.aicoc.core.Sheet
import com.aicoc.core.Skills
import com.aicoc.core.Visibility
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Prompts
import com.aicoc.core.net.Stance
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Unsent
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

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

    /** 只说给这些座位听 */
    private var whisper by mutableStateOf(emptyList<String>())

    /** 离场的人和正在发言的角色自己不算 */
    private fun heardBy(me: Seat): List<Seat> = page.view.state.investigators.filter { it.id != me.id && it.id in whisper }

    // ---------- 没发出的内容 ----------

    private var saved: Unsent? = null

    init {
        saved = t.unsent?.copy(room = null)
        saved?.let(::put)
        // 停下来一秒后再存，不必每个字都写数据库
        page.scope.launch {
            snapshotFlow { now() }.collectLatest {
                delay(1000)
                save()
            }
        }
    }

    private fun now(): Unsent? = if (text.isBlank()) null else Unsent(text, seat, mode, to, npc, secret, whisper = whisper.ifEmpty { null })

    private fun put(u: Unsent) {
        seat = u.seat
        mode = u.mode ?: Channel.Action
        to = u.to
        npc = u.npc
        secret = u.secret
        whisper = u.whisper.orEmpty()
        text = u.text
    }

    fun save() {
        val now = now()
        if (now == saved) return
        try {
            t.unsent = now
            saved = now
        } catch (e: RuntimeException) {
            Log.e("AiCoc", "没能保存还没发出的内容", e)
        }
    }

    /** 撤回自己的发言后，把原文和发言方式放回来。已经写了别的内容时接在后面，不丢掉；其中有一段是私密的，就都按私密处理。 */
    fun takeBack(e: MessageEvent) {
        val rest = text.trim()
        val kp = e.by == Seat.KP
        val open = e.vis == Visibility.Public
        val back = when (val v = e.vis) {
            Visibility.Public -> if (rest.isEmpty()) "public" else to
            is Visibility.Seats -> v.seats.singleOrNull() ?: "kp"
            else -> "kp"
        }
        val seats = (e.vis as? Visibility.Seats)?.seats.orEmpty()
        // 分头行动时说给自己这组听的，不算私密，也不是纸条
        val ours = page.view.state.groupOf(e.by)?.seats?.let { it.size == seats.size && seats.containsAll(it) } == true
        val others = if (kp || ours) emptyList() else seats - e.by
        put(
            Unsent(
                if (rest.isEmpty()) e.text else "${e.text}\n$rest", e.by, e.channel, if (kp) back else to, if (e.channel == Channel.Npc) e.speaker else npc,
                if (kp) secret else (!open && !ours && seats.size == 1) || (rest.isNotEmpty() && secret), whisper = others.ifEmpty { null },
            ),
        )
    }

    @Composable
    fun View() {
        val s = page.view.state
        val mine = s.seats.filter { it.id in t.mine }
        val me = mine.find { it.id == seat } ?: mine.firstOrNull()
        if (me == null) {
            Row(Modifier.fillMaxWidth().padding(8.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) {
                SafetyButton(page)
                Muted(if (page.isSpectator) "旁观中（仅看公开内容，不能操作）" else "你不在座位上，只能旁观。")
            }
            return
        }
        val kp = me.id == Seat.KP
        val modes = if (kp) listOf(Channel.Narration to "叙述", Channel.Npc to "NPC", Channel.Ooc to "场外") else listOf(Channel.Action to "行动", Channel.Say to "说话", Channel.Ooc to "场外")
        val now = modes.find { it.first == mode }?.first ?: modes[0].first
        val busy = page.busy
        val aiKp = s.seat(Seat.KP)?.control == Control.Ai
        val lastBy = s.events.filterIsInstance<MessageEvent>().lastOrNull()?.by

        Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), Arrangement.spacedBy(6.dp)) {
            val charNow = me.character
            val pins = charNow?.let { t.pinnedSkills(it.id) }.orEmpty()
            if (charNow != null && pins.isNotEmpty()) {
                val stNow = s.status.getValue(me.id)
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                    Muted("常用：")
                    for (sk in pins) {
                        val label = try {
                            if (charNow.rpg == null) "$sk ${Sheet.resolve(charNow, sk, stNow).value}"
                            else {
                                val rv = com.aicoc.core.RpgRules.resolve(charNow, sk, stNow)
                                if (charNow.system == RuleSystem.Dnd5e) "$sk ${com.aicoc.core.RpgRules.signed(rv.modifier)}" else "$sk ${rv.modifier}"
                            }
                        } catch (_: com.aicoc.core.CocException) { sk }
                        Btn(label, Look.Outline, enabled = !busy) { t.check(me.id, sk, t.defaultCheck) }
                    }
                }
            }
            if (aiKp && !busy && !kp && (lastBy != null || s.combat != null) && page.readyTargets.size >= 2) Stances(me)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Flow(aiKp, lastBy, me, kp, busy)
                if (mine.size > 1) ChipPick("发言角色", mine.map { it.id to it.displayName }, me.id) { seat = it }
                for ((m, label) in modes) FilterChip(m == now, { mode = m }, { Text(label) })
                if (kp && now != Channel.Ooc) ChipPick("谁能看到", listOf("public" to "所有人", "kp" to "仅自己备注") + s.investigators.map { it.id to "只给 ${it.displayName}" }, to) { to = it }
                if (!kp && now != Channel.Ooc) {
                    FilterChip(secret, {
                        secret = !secret
                        if (secret) whisper = emptyList()
                    }, { Text("只让 KP 知道") })
                    val others = s.investigators.filter { it.id != me.id }
                    val heard = heardBy(me)
                    val missing = whisper.any { id -> others.none { it.id == id } }
                    if (others.isNotEmpty() || missing) FilterChip(heard.isNotEmpty() || missing, { pickWhisper(others) }, {
                        Text(when {
                            missing -> "请重选收信人"
                            heard.isEmpty() -> "递纸条"
                            else -> "悄悄告诉 ${heard.joinToString("、") { it.displayName }} ✓"
                        })
                    })
                }
                FilterChip(dice, { dice = !dice }, { Text("骰子") }, leadingIcon = { Icon(Icons.Dice, null, Modifier.size(18.dp)) })
            }
            if (dice) Dice()
            if (!kp) Ideas(me)
            if (kp && now == Channel.Npc) Field("NPC 名字", npc, Modifier.padding(horizontal = 12.dp), max = 40) { npc = it }
            // 喊了“等等”的人不用等这一轮结束
            val holding = page.holder == me.id
            Row(Modifier.padding(start = 4.dp, end = 12.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                SafetyButton(page)
                OutlinedTextField(
                    text, { text = it.take(20000) }, Modifier.weight(1f).semantics { contentDescription = "输入内容" }, textStyle = LocalTextStyle.current.story(), maxLines = 6, shape = MaterialTheme.shapes.extraLarge,
                    placeholder = { Text(if (kp) "叙述场景或扮演 NPC" else if (busy && !holding) "可以先写好，这一轮结束再发" else "${me.displayName}要做什么？", maxLines = 1) },
                )
                FilledIconButton({ page.task { send(me, now) } }, IconButtonDefaults.shapes(), Modifier.size(56.dp), text.isNotBlank() && (!busy || kp || holding)) { Icon(Icons.Send, "发送") }
            }
        }
    }

    /** 选择纸条给谁。 */
    private fun pickWhisper(others: List<Seat>) = page.task {
        val picked = mutableStateListOf<String>().apply { addAll(whisper) }
        val ok = page.app.confirm("递纸条", "之后发出的话只有选中的人和 KP 能看到，直到你取消选择。", "确定") {
            Column { for (x in others) CheckRow(x.displayName, x.id in picked, Modifier.fillMaxWidth()) { if (it) picked += x.id else picked -= x.id } }
        }
        if (!ok) return@task
        whisper = others.map { it.id }.filter { it in picked }
        secret = false
    }

    /** 多名真人时各人的表态。单独一行，免得把推进故事的按钮挤到屏幕外。 */
    @Composable
    private fun Stances(me: Seat) = Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        val now = page.stances[me.id]
        for ((x, label, done) in listOf(Triple(Stance.Done, "我说完了", "已说完 ✓"), Triple(Stance.Pass, "这轮让过", "已让过 ✓"), Triple(Stance.More, "还要补充", "等我补充 ✓")))
            FilterChip(now == x, { page.task { t.setStance(me.id, if (now == x) null else x) } }, { Text(if (now == x) done else label) })
        InviteButton(page, me.id)
    }

    /** 推进故事的按钮放在最前面，不用滑动就能点到。 */
    @Composable
    private fun Flow(aiKp: Boolean, lastBy: String?, me: Seat, kp: Boolean, busy: Boolean) {
        if (!kp && page.holder == null && busy == aiKp) Btn(if (aiKp) "等等" else "我要插话", icon = Icons.Hand) { t.hold(me.id, true) }
        Btn("说话输入", Look.Text, Icons.Mic) { dictate() }
        if (page.services.prefs.value.read) Btn("别读了", Look.Text, Icons.VolumeOff) { Voice.stop() }
        if (busy) {
            if (host != null) PlainBtn("停止", Look.Danger, icon = Icons.Stop) { host.stop() }
            return
        }
        if (aiKp && (lastBy != null || page.view.state.combat != null)) {
            val targets = page.readyTargets
            if (!kp && targets.size >= 2) {
                val more = page.view.state.seats.filter { it.id != me.id && page.stances[it.id] == Stance.More }.joinToString("、") { it.displayName }
                Muted("${targets.count { it in page.readySeats }}/${targets.size}${if (more.isEmpty()) "" else "，${more}还要补充"}")
                if (host != null) Btn("KP 继续（跳过等待）", icon = Icons.Play) {
                    onSend()
                    t.advance()
                }
            } else Btn("KP 继续", icon = Icons.Play) {
                onSend()
                t.advance()
            }
        }
        if (page.canPonder && !kp && me.character != null && lastBy != null && !page.pondering && page.ideas(me.id).isEmpty())
            Btn("行动灵感", Look.Text, Icons.Sparkle) { t.ponder(me.id) }
        if (host != null && aiKp && host.canRewrite) Btn("换个说法", Look.Text, Icons.Edit) {
            onSend()
            host.rewrite()
        }
        if (host != null && aiKp && lastBy == Seat.KP) Btn("整轮重来", Look.Text, Icons.Refresh) {
            if (host.turnHasMechanics && !page.app.confirm("整轮重来？", "这一轮的检定、掷骰和状态变化都会作废并重新生成。如果只想改文字，请用“换个说法”。", "整轮重来", true)) return@Btn
            onSend()
            host.regenerate()
        }
        if (host != null && kp && host.mates.isNotEmpty()) {
            val s = page.view.state
            if (s.combat != null) {
                val activeAi = host.currentCombatAiMate(s)
                if (activeAi != null) Btn("AI 行动（${activeAi.displayName}）", icon = Icons.Play) {
                    onSend()
                    host.advance()
                }
            } else Btn("AI 全体行动", icon = Icons.Play) {
                onSend()
                host.advance()
            }
        }
    }

    /** AI 按角色知道的事给的几个方向。点一下放进输入框，不直接发送。 */
    @Composable
    private fun Ideas(me: Seat) {
        val ideas = page.ideas(me.id)
        if (!page.pondering && ideas.isEmpty()) return
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            if (page.pondering) {
                Muted("正在想几个方向，你可以照常输入…")
                Btn("不用想了", Look.Text) { t.stopPondering() }
                return@Row
            }
            for (x in ideas) Surface({ take(x) }, Modifier.width(210.dp), shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.secondaryContainer) {
                Text(x, Modifier.padding(12.dp, 10.dp), style = MaterialTheme.typography.bodyMedium)
            }
            if (!page.busy && !page.noMoreIdeas) Btn("换一批", Look.Text, Icons.Refresh) { t.ponder(me.id) }
            PlainBtn("收起", Look.Text) { t.clearIdeas() }
        }
    }

    /** 已经写了内容时接在后面，不丢掉。 */
    private fun take(idea: String) {
        val rest = text.trimEnd()
        mode = Channel.Action
        text = if (rest.isEmpty()) idea else "$rest\n$idea"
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

    private suspend fun dictate() {
        val told = "voiceNotice"
        if (page.store.setting<Boolean>(told) != true) {
            if (!page.app.confirm("使用系统语音输入", "会打开系统自带的语音识别。声音由系统识别服务处理；D101 只收到转好的文字，先放进输入框由你修改后再发，不保存录音。", "知道了，开始")) return
            page.store.setSetting(told, true)
        }
        Voice.stop()
        val spoken = page.app.dictate()?.trim().orEmpty()
        if (spoken.isNotEmpty()) {
            val rest = text.trimEnd()
            text = if (rest.isEmpty()) spoken else "$rest\n$spoken"
        }
    }

    private suspend fun send(me: Seat, mode: Channel) {
        if (me.id != Seat.KP && whisper.isNotEmpty()) {
            val sNow = page.view.state
            if (mode == Channel.Ooc || whisper.any { id -> id == me.id || sNow.seats.none { it.id == id && it.character != null } }) {
                throw CocException("纸条不能作为场外发言公开。请切回说话或行动，重新选择收信人或取消递纸条。")
            }
        }
        Voice.stop()
        val s = text.trim()
        val heard = if (mode == Channel.Ooc) emptyList() else heardBy(me).map { it.id }
        text = ""
        onSend()
        val ok = page.app.guard {
            if (me.id != Seat.KP || host == null) t.say(me.id, mode, s, secret && mode != Channel.Ooc, heard.ifEmpty { null })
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
        val all = state.seats.filter { it.character != null && (page.host != null || page.t.isKp || it.id in page.t.mine) }
            .sortedBy { if (it.id in page.t.mine) 0 else 1 }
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
            if (host != null) item("correct") {
                Buttons {
                    val canAct = s.control == Control.Ai && (page.t.isKp || (state.combat == null && state.events.isNotEmpty() && host.mates.any { it.id == s.id }))
                    if (canAct) Btn("让${s.displayName}行动", icon = Icons.Play, busy = "思考中…", enabled = !page.busy) { host.mateTurn(s.id) }
                    PlainBtn("修正数值", icon = Icons.Edit, enabled = !page.busy) { page.app.open(CorrectStatusScreen(page.app, host, s.id)) }
                }
            }
            if (c.rpg != null) {
                rpg.top(this, s, c, st)
                item("search") { Field("查找技能", query, max = 40) { query = it } }
                rpg.bottom(this, s, c, st, q) { page.openBag(s.id) }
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
            val pins = page.t.pinnedSkills(c.id)
            items(skills, { "s-${it.first}" }) { (name, value) ->
                val pinned = name in pins
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                    androidx.compose.material3.Surface({ roll(s, name) }, Modifier.weight(1f), shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceContainerLow) {
                        Row(Modifier.fillMaxWidth().padding(14.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                            Text(if (name in st.ticked) "$name ✓" else name, Modifier.weight(1f))
                            Text("$value", fontWeight = FontWeight.SemiBold)
                            Muted(halfFifth(value))
                        }
                    }
                    androidx.compose.material3.IconButton({ page.t.togglePin(c.id, name) }) {
                        Icon(Icons.Pin, if (pinned) "取消固定 $name" else "固定 $name", tint = if (pinned) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (q.isEmpty()) {
                item("note") { Muted("点技能可以检定，点图钉可固定到输入框上方。未列出的技能按初始值计算，搜索可以找到全部技能。✓ 表示本局成功用过，结团时可以成长。") }
                if (c.weapons.isNotEmpty()) item("weapons") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Strong("武器")
                        for (w in c.weapons) {
                            Text(w.name)
                            val maxAmmo = Rules.parseWeaponInt(w.ammo)
                            val ammoNote = if (maxAmmo > 0) "弹药 ${st.ammo?.get(w.name) ?: maxAmmo}/$maxAmmo" else ""
                            Muted(listOf(w.skill, w.damage, w.range, ammoNote).filter { it.isNotEmpty() }.joinToString(" · "))
                        }
                    }
                }
                item("items") { BagLine(c, st) { page.openBag(s.id) } }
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
    val handouts = page.view.state.handoutList
    val shared = page.shared
    Pane {
        page.host?.let { h ->
            item("send-handout") {
                Btn("发手书", Look.Primary, Icons.Image, enabled = !page.busy) { page.app.open(SendHandoutScreen(page.app, h)) }
            }
        }
        if (handouts.isNotEmpty()) {
            item("h-head") { Strong("手书") }
            items(handouts, { "h-${it.id}" }) { h ->
                Note {
                    if (shared && h.vis != Visibility.Public) Muted("有一份私人手书，请在对话中由本人查看。")
                    else {
                        Text(h.title, style = MaterialTheme.typography.titleMediumEmphasized)
                        val bmp = remember(h.image) { decodeAvatar(h.image)?.asImageBitmap() }
                        if (bmp != null) {
                            androidx.compose.foundation.Image(
                                bmp, h.title,
                                Modifier.fillMaxWidth().heightIn(max = 180.dp).clickable { page.app.open(HandoutViewScreen(page.app, h)) },
                                contentScale = androidx.compose.ui.layout.ContentScale.Fit,
                            )
                        }
                        if (h.caption.isNotEmpty()) Story(h.caption, style = MaterialTheme.typography.bodyMedium)
                    }
                    if (page.t.isKp && h.vis != Visibility.Public) Muted("并非所有人可见")
                }
            }
        }
        if (clues.isNotEmpty() && handouts.isNotEmpty()) item("c-head") { Strong("线索") }
        if (clues.isEmpty() && handouts.isEmpty()) item { Muted("还没有发现线索或收到手书。") }
        items(clues, { it.id }) { c ->
            Note {
                if (shared && c.vis != Visibility.Public) Muted("有一条私人线索，请在对话中由本人查看。")
                else {
                    Text(c.title, style = MaterialTheme.typography.titleMediumEmphasized)
                    Story(c.text)
                }
                if (page.t.isKp && c.vis != Visibility.Public) Muted("并非所有人可见")
            }
        }
    }
}

// ---------- 人物与地点 ----------

class WorldPanel(private val page: PlayScreen, private val onFind: (String) -> Unit) {
    @Composable
    fun View() {
        // 共用屏幕时只列大家都知道的
        val itemsList = com.aicoc.core.data.WorldDirectory.build(page.common, page.t.worldNotes)
        val npcs = itemsList.filter { it.kind == "npc" }
        val places = itemsList.filter { it.kind == "place" }
        Pane {
            item("top") {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Muted("自动从可见记录整理", Modifier.weight(1f))
                    PlainBtn("添加记录", icon = Icons.Add) { edit(null, "npc") }
                }
            }
            if (itemsList.isEmpty()) item("empty") { Muted("还没有登场的人物或地点。") }
            if (npcs.isNotEmpty()) {
                item("npc-h") { Strong("人物（${npcs.size}）") }
                items(npcs, { "n-${it.name}" }) { WorldRow(it) }
            }
            if (places.isNotEmpty()) {
                item("place-h") { Strong("地点（${places.size}）") }
                items(places, { "p-${it.name}" }) { WorldRow(it) }
            }
        }
    }

    @Composable
    private fun WorldRow(it: com.aicoc.core.data.WorldItem) = Panel(it.name) {
        Muted(if (it.custom) "手动记录" else "${it.summary} · 出现 ${it.count} 次")
        if (it.note.isNotEmpty()) Story(it.note, style = MaterialTheme.typography.bodyMedium)
        Buttons {
            PlainBtn("备注", icon = Icons.Edit) { edit(it.name, it.kind, it.note) }
            if (!it.custom) PlainBtn("查找", icon = Icons.Search) { onFind(it.name) }
            if (it.custom) PlainBtn("删除", Look.Danger) {
                val cur = page.t.worldNotes
                page.t.worldNotes = if (it.kind == "npc") cur.copy(npcs = cur.npcs - it.name) else cur.copy(places = cur.places - it.name)
            }
        }
    }

    private fun edit(initialName: String?, kind: String, initialNote: String = "") = page.task {
        var name = initialName.orEmpty()
        var note = initialNote
        var curKind = kind
        val ok = page.app.confirm(if (initialName == null) "添加人物或地点" else "备注：$initialName", "", "保存") {
            if (initialName == null) {
                Segments(listOf("npc" to "人物", "place" to "地点"), curKind) { curKind = it }
                Field("名称", name, max = 60) { name = it }
            }
            Field("备注", note, placeholder = "仅保存在本机", max = 1000, lines = 3) { note = it }
        }
        if (!ok) return@task
        val trimmed = name.trim()
        if (trimmed.isEmpty()) throw CocException("请填写名称")
        val cur = page.t.worldNotes
        val valNote = note.trim()
        page.t.worldNotes = if (curKind == "npc") {
            cur.copy(npcs = if (valNote.isEmpty() && initialName != null) cur.npcs - trimmed else cur.npcs + (trimmed to valNote))
        } else {
            cur.copy(places = if (valNote.isEmpty() && initialName != null) cur.places - trimmed else cur.places + (trimmed to valNote))
        }
    }
}

// ---------- 私人笔记 ----------

class NotesPanel(private val page: PlayScreen) {
    private var text by mutableStateOf(page.t.notes)
    private var saved by mutableStateOf(page.t.notes)
    private var status by mutableStateOf(if (page.t.notes.isNotEmpty()) "已自动保存" else "仅自己可见，不会发给模型或其他玩家")

    fun flush() {
        if (text == saved) return
        page.t.notes = text
        saved = text
        status = "已自动保存"
    }

    @Composable
    fun View() {
        LaunchedEffect(text) {
            if (text == saved) return@LaunchedEffect
            status = "正在保存…"
            delay(800)
            flush()
        }
        Column(Modifier.fillMaxSize().padding(16.dp, 12.dp), Arrangement.spacedBy(8.dp)) {
            Field("私人笔记", text, placeholder = "随手记下怀疑、人名、推理或待办…", max = 30000, lines = 14, story = true) { text = it }
            Muted(status)
        }
    }
}

// ---------- 模组 ----------

class ModulePanel(private val page: PlayScreen, private val host: HostTable) {
    private var showing by mutableStateOf("")
    private var query by mutableStateOf("")
    private var found by mutableStateOf<List<String>?>(null)

    @Composable
    fun View() {
        // 依赖 view 触发，本局设置换模组或规则书后立即刷新
        val lib = page.view.let { host.library }
        val module = lib.module
        val rules = lib.rules.map { it.book }
        val activeShowing = if (rules.any { it.id == showing }) showing else ""
        val whole = remember(lib, activeShowing) {
            val b = rules.find { it.id == activeShowing }
            if (b == null) paragraphs(module?.text.orEmpty())
            else paragraphs("${b.sheet?.toText().orEmpty()}\n${Library.ruleChunks(b).joinToString("\n") { if (it.heading.isEmpty()) it.text else "# ${it.heading}\n${it.text}" }}")
        }
        LaunchedEffect(query, lib) {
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
            if (hits == null && rules.isNotEmpty()) item("showing") { Pick("显示", listOf("" to "模组") + rules.map { it.id to "规则书《${it.title}》" }, activeShowing) { showing = it } }
            if (hits == null && activeShowing.isEmpty()) module?.index?.groups?.forEach { (label, items) ->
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

// ---------- 座位 ----------

/** 座位管理：换卡、添加、离场、在 AI 与真人之间切换。 */
class SeatsPanel(private val page: PlayScreen, private val host: HostTable) {
    @Composable
    fun View() {
        val s = page.view.state
        val kp = s.seat(Seat.KP)
        val players = s.seats.filter { it.id != Seat.KP }
        val busy = page.busy
        Pane {
            item("kp") {
                Panel("主持人（KP）") {
                    Segments(listOf("Ai" to "AI 主持", "Local" to "真人主持"), if (kp?.control == Control.Ai) "Ai" else "Local") { v ->
                        page.task { host.setKpControl(Control.valueOf(v)) }
                    }
                    Muted("切换后下一轮生效。")
                }
            }
            item("head") {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Strong("角色座位（${players.size}/8）", Modifier.weight(1f))
                    PlainBtn("添加座位", icon = Icons.Add, enabled = !busy && players.size < 8) { page.app.open(AddSeatScreen(page.app, host)) }
                }
            }
            items(players, { it.id }) { seat ->
                val c = seat.character
                val flags = if (c != null) Prompts.flags(s.status.getValue(seat.id)) else emptyList()
                val ctrlLabel = when (seat.control) {
                    Control.Ai -> "AI"
                    Control.Remote -> "局域网玩家"
                    Control.Local -> "本机玩家"
                }
                Panel {
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (c != null) Avatar(c, 40.dp)
                        Column(Modifier.weight(1f)) {
                            Text(seat.displayName, style = MaterialTheme.typography.titleMediumEmphasized)
                            Muted(if (c == null) "$ctrlLabel · 等待自带角色卡" else "$ctrlLabel · ${seat.name}")
                            if (flags.isNotEmpty()) Text(flags.joinToString(" · "), color = LocalCoc.current.danger, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                    if (seat.control != Control.Remote) Segments(listOf("Local" to "本机玩家", "Ai" to "AI"), seat.control.name) { v ->
                        val next = Control.valueOf(v)
                        if (next != seat.control) page.task { host.updateSeat(seat.id, next, seat.name, seat.character) }
                    }
                    Buttons {
                        PlainBtn(if (c == null) "选卡" else "换卡", enabled = !busy) { page.app.open(EditSeatCardScreen(page.app, host, seat)) }
                        PlainBtn("改称呼", enabled = !busy) {
                            page.task {
                                var label = seat.name
                                if (page.app.confirm("修改称呼", "", "保存") { Field("玩家称呼", label, max = 40) { label = it } }) {
                                    host.updateSeat(seat.id, seat.control, label, seat.character)
                                }
                            }
                        }
                        PlainBtn("离场", Look.Danger, enabled = !busy) {
                            page.task {
                                if (page.app.confirm("让“${seat.displayName}”离场？", "这个座位会从当前行动队列移除，已经发生的历史记录保留。", "离场", true)) {
                                    host.removeSeat(seat.id)
                                }
                            }
                        }
                    }
                }
            }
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
    private val cards by stored { s -> s.characters().associateBy { it.id } }
    private val campaigns by stored { it.campaigns() }

    @Composable
    override fun Content(pad: PaddingValues) {
        val s = play.view.state
        Body(pad, 12.dp) {
            item("hint") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(if (coc) "对这一局成功用过的技能做成长检定，并把生命、理智、幸运、物品写回角色卡。" else "把生命、资源和物品写回角色卡。${if (play.t.system == RuleSystem.Dnd5e) "需要升级时，请到角色卡里点“升一级”。" else ""}")
                    Muted("只合并这一局的变化，开局后在角色卡里改过的内容会保留。存档也会保留，可以继续玩；再次结算时只算新增的变化。")
                }
            }
            items(s.investigators.filter { it.id in play.t.mine || (play.host != null && it.control == Control.Ai) }, { it.id }) { x ->
                val st = s.status.getValue(x.id)
                val card = x.character!!
                Panel(x.displayName) {
                    // 从角色卡上的记录显示，关掉再打开也不会忘记结算过
                    val latest = cards ?: return@Panel Loading()
                    val key = play.t.settleKey
                    val now = remember(st, latest, key) { Sheet.settled(card, st, latest[card.id], key) }
                    if (!coc) Muted((listOf("生命 ${st.hp}") + st.rpg?.resources.orEmpty().map { "${it.key} ${it.value}" }).joinToString("　"))
                    else Muted("生命 ${st.hp}　理智 ${st.san}　幸运 ${st.luck}${if (now.pending.isEmpty()) "" else "\n可成长：${now.pending.joinToString("、")}"}")
                    if (key.isEmpty()) return@Panel Muted("这一局还没有开始。")
                    if (now.settled) Text(
                        (listOf("已写回角色卡${if (coc && now.lines.isEmpty() && now.pending.isEmpty()) "，没有需要成长的技能" else ""}。") +
                            now.lines.map { "${it.skill}：掷 ${it.roll}，${if (it.after > it.before) "${it.before} → ${it.after}" else "没有提升"}" } +
                            listOfNotNull("之后又有新的变化，可以再次结算。".takeIf { now.changed })).joinToString("\n"),
                    )
                    if (now.changed) Btn("结算", Look.Primary) { io { store.save(Sheet.settle(card, st, latest = store.character(card.id), game = key).character) } }
                }
            }
            play.host?.let { host -> item("campaign") { CampaignExtractCard(host) } }
        }
    }

    @Composable
    private fun CampaignExtractCard(host: HostTable) {
        val camps = campaigns
        val avail = camps.orEmpty().filter { it.system == host.system }
        var targetId by remember { mutableStateOf(host.game.campaignId.orEmpty()) }
        var newName by remember { mutableStateOf("${host.title}战役") }
        var facts by remember { mutableStateOf("") }
        var rels by remember { mutableStateOf("") }
        var clues by remember { mutableStateOf("") }
        var ending by remember { mutableStateOf("") }
        var loaded by remember { mutableStateOf(false) }
        if (!loaded && camps != null) {
            loaded = true
            avail.find { it.id == targetId }?.let { c ->
                facts = c.facts.joinToString("\n")
                rels = c.relations.joinToString("\n")
                clues = c.openClues.joinToString("\n")
            }
        }
        fun lines(raw: String) = raw.replace("\r\n", "\n").split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        Panel("战役延续（已知事实）") {
            Muted("把本局结果沉淀到战役里，供下一局开局带入。生成后请核对并删改再保存。")
            Pick("保存到", listOf("" to "新建战役") + avail.map { it.id to it.title }, targetId) { id ->
                targetId = id
                avail.find { it.id == id }?.let { c ->
                    facts = c.facts.joinToString("\n")
                    rels = c.relations.joinToString("\n")
                    clues = c.openClues.joinToString("\n")
                }
            }
            if (targetId.isEmpty()) Field("新战役名称", newName, max = 60) { newName = it }
            Btn("AI 提取已知事实", icon = Icons.Sparkle, busy = "提取中…") {
                val draft = host.extractCampaignFacts(avail.find { it.id == targetId })
                facts = draft.facts.joinToString("\n")
                rels = draft.relations.joinToString("\n")
                clues = draft.openClues.joinToString("\n")
            }
            Field("已知事实", facts, max = 8000, lines = 3) { facts = it }
            Field("人物关系", rels, max = 4000, lines = 2) { rels = it }
            Field("遗留线索", clues, max = 4000, lines = 2) { clues = it }
            Field("结局回访", ending, hint = "回头看几次重要的选择带来了什么。请核对后再保存，下一局的主持人和同伴都会知道", placeholder = "可以自己写，也可以让 AI 起草", max = 6000, lines = 4, story = true) { ending = it }
            Btn("AI 写结局回访", icon = Icons.Sparkle, busy = "正在回顾…") { ending = host.writeEnding() }
            val kept = play.view.let { host.session.state.memories.size }
            if (kept > 0) Muted("目标、传闻和共同回忆 $kept 条会一并保存，可以先在“记事”栏核对。上面几项所有同伴都知道；这些只有当时在场的人知道。")
            Muted("还没兑现的后果和各方态度也会带到下一局，可以在“幕后”里查看。")
            Btn("保存到战役", Look.Primary, Icons.Save) {
                val now = System.currentTimeMillis()
                val charIds = host.view.state.seats.mapNotNull { it.character?.id }
                val existing = avail.find { it.id == targetId }
                var next = if (existing != null) {
                    existing.copy(
                        facts = lines(facts), relations = lines(rels), openClues = lines(clues),
                        characterIds = (existing.characterIds + charIds).distinct(), updatedAt = now,
                    )
                } else {
                    val name = newName.trim()
                    if (name.isEmpty()) throw CocException("请填写新战役名称")
                    com.aicoc.core.data.Campaign(
                        id = com.aicoc.core.newId(), title = name.take(60), system = host.system,
                        facts = lines(facts), relations = lines(rels), openClues = lines(clues),
                        characterIds = charIds.distinct(), createdAt = now, updatedAt = now,
                    )
                }
                next = Ledger.save(next, host.session.state)
                if (ending.isNotBlank()) {
                    // 同一局再次保存时替换，不重复添加
                    val story = host.session.state.story ?: host.game.id
                    val saved = com.aicoc.core.data.CampaignEnding(story, host.title, ending.trim())
                    next = next.copy(endings = next.endings.orEmpty().filter { it.game != story } + saved)
                }
                val made = next
                io { store.save(made, now) }
                host.updateGame(host.game.copy(campaignId = next.id))
                targetId = next.id
                app.say("已保存到战役《${next.title}》")
            }
        }
    }
}
