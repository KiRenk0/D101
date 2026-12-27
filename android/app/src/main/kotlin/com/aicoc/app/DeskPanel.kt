package com.aicoc.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.aicoc.core.ClockEvent
import com.aicoc.core.CocException
import com.aicoc.core.Desk
import com.aicoc.core.GameClock
import com.aicoc.core.HouseRuleEvent
import com.aicoc.core.MapToken
import com.aicoc.core.Pace
import com.aicoc.core.PaceLength
import com.aicoc.core.PaceMates
import com.aicoc.core.PaceStop
import com.aicoc.core.PropBlock
import com.aicoc.core.PropEvent
import com.aicoc.core.RandomTable
import com.aicoc.core.SafetyKind
import com.aicoc.core.Seat
import com.aicoc.core.Visibility
import com.aicoc.core.newId
import com.aicoc.core.play.Countdown
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.add
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** 跑团页的“桌面”：投票、倒计时、进度钟、随机表与牌堆。 */
class DeskPanel(private val screen: PlayScreen) {
    private val t = screen.t
    private val host = screen.host
    private val app = screen.app
    private var timerTitle by mutableStateOf("")
    private var minutes by mutableIntStateOf(5)

    private suspend fun act(name: String, build: JsonObjectBuilder.() -> Unit) {
        host!!.session.act(name, buildJsonObject(build))
    }

    @Composable
    fun View() {
        val s = screen.view.state
        val timer = screen.timer
        // 共用屏幕时只列大家都知道的
        val props = screen.common.propsHere
        LaunchedEffect(Unit) { Ambient.load(screen.services) }
        Pane {
            if (host != null && s.investigators.size >= 2) item("split") { Split(host) }
            if (s.vote != null || host != null) item("vote") { Vote() }
            if (timer != null || host != null) item("timer") { Timer(timer) }
            if (s.clocks.isNotEmpty() || host != null) item("clocks") { Clocks(s.clocks) }
            if (props.isNotEmpty() || (host != null && t.isKp)) item("props") { Props(props) }
            if (s.houseRules.isNotEmpty() || host != null) item("rules") { HouseRules(s.houseRules) }
            if (host != null) item("tables") { Tables(host) }
            item("sounds") { Sounds() }
        }
    }

    @Composable
    private fun Sounds() {
        val context = LocalContext.current
        val files by Ambient.files.collectAsState()
        val playing by Ambient.playing.collectAsState()
        Panel("环境声", right = {
            Btn("添加", icon = Icons.Add, modifier = Modifier.semantics { contentDescription = "添加环境声" }) {
                val picked = app.pickFiles(true, "audio/*")
                for (f in picked) io { Ambient.importFile(context, screen.services, f.name, f.data) }
            }
        }) {
            if (files.isEmpty()) Muted("可以放自己的雨声、酒馆声，循环播放。只在这台设备上响，不会发给别人。")
            for (f in files) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Text(f.name, Modifier.weight(1f), color = if (playing == f.path) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface)
                if (playing == f.path) Btn("停下", modifier = Modifier.semantics { contentDescription = "停下${f.name}" }) { Ambient.stop() }
                else Btn("播放", modifier = Modifier.semantics { contentDescription = "播放${f.name}" }) {
                    Ambient.play(screen.services, f) { app.say(it) }
                }
                IconBtn(Icons.Delete, "移除${f.name}") { screen.task { io { Ambient.remove(screen.services, f) } } }
            }
        }
    }

    // ---------- 分头行动 ----------

    @Composable
    private fun Split(h: HostTable) {
        val s = screen.view.state
        val split = s.split ?: return Panel("分头行动", right = { Btn("分组") { group(h) } }) { Muted("队伍分开后，各组只看得到自己这边的事。AI 主持也会自己分组和切换。") }
        Panel("分头行动", right = { Btn("会合") { act("split_party") { put("action", "join") } } }) {
            for (g in split.groups) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Strong(g.title)
                    Muted(g.seats.joinToString("、") { s.seat(it)?.displayName ?: it })
                }
                if (g.id == split.focus) Muted("镜头在这里")
                else Btn("切到这组", modifier = Modifier.semantics { contentDescription = "切到${g.title}" }) { act("split_party") { put("action", "focus"); put("to", g.id) } }
            }
            Btn("重新分组", Look.Text) { group(h) }
        }
    }

    /** 分组：给每名角色选一组。 */
    private suspend fun group(h: HostTable) {
        val people = h.session.state.investigators
        val old = h.session.state.split
        val titles = mutableStateListOf<String>().apply {
            addAll(old?.groups?.map { it.title } ?: listOf("第一组", "第二组"))
            while (size < 4) add("")
        }
        val of = mutableStateMapOf<String, Int>()
        people.forEachIndexed { i, x -> of[x.id] = old?.groups?.indexOfFirst { x.id in it.seats }?.takeIf { it >= 0 } ?: if (i == 0) 0 else 1 }
        FormScreen(app, "分头行动", "之后各组只看得到自己这边的内容。组名所有人都能看到，不要剧透。分头时不能改动共用的地图。", "分组", submit = {
            act("split_party") {
                put("action", "split")
                putJsonArray("groups") {
                    for (i in 0 until 4) if (i in of.values) addJsonObject {
                        put("title", titles[i])
                        putJsonArray("members") { for (x in people) if (of[x.id] == i) add(x.id) }
                    }
                }
            }
        }) {
            for (i in 0 until 4) Field("第 ${i + 1} 组的名字", titles[i], placeholder = if (i > 1) "用不到就留空" else null, max = 30) { titles[i] = it }
            for (x in people) Pick("${x.displayName}在哪组", (0 until 4).map { "$it" to "第 ${it + 1} 组" }, "${of[x.id] ?: 0}") { of[x.id] = it.toInt() }
        }.ask()
    }

    // ---------- 倒计时 ----------

    @Composable
    private fun Timer(c: Countdown?) = Panel("倒计时", right = if (c != null && host != null) ({ PlainBtn("停止") { host.stopTimer() } }) else null) {
        if (c != null) return@Panel Countdown(c)
        Muted("现实时间，所有人都会看到。")
        Field("倒计时名称", timerTitle, placeholder = "可以不填", max = 40) { timerTitle = it }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            NumBox("分钟数", minutes, Modifier.width(80.dp), 1..600) { minutes = it }
            Text("分钟", Modifier.weight(1f))
            Btn("开始计时", Look.Primary) { host!!.startTimer(timerTitle, minutes * 60) }
        }
    }

    // ---------- 进度钟 ----------

    @Composable
    private fun Clocks(all: List<ClockEvent>) = Panel("进度钟", right = if (host != null) ({ Btn("新建进度钟", icon = Icons.Add) { edit(null) } }) else null) {
        if (all.isEmpty()) Muted("用几格进度表示正在逼近的事，例如“仪式完成”“追兵赶到”。AI 主持也会自己用。")
        for (e in all) {
            val c = e.clock
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                ClockFace(c, Modifier.size(48.dp))
                Column(Modifier.weight(1f)) {
                    Strong(c.title)
                    Muted("${c.filled}/${c.size}${if (c.full) "，已满" else ""}${if (c.eachRound > 0) "　每轮 +${c.eachRound}" else ""}${if (c.eachScene > 0) "　每换场景 +${c.eachScene}" else ""}${if (e.vis == Visibility.Kp) "　仅 KP" else ""}")
                }
                if (host != null) {
                    fun move(by: Int) = screen.task { act("clock") { put("action", "advance"); put("title", c.id); put("by", by) } }
                    IconBtn(Icons.Minus, "${c.title}退一格") { move(-1) }
                    IconBtn(Icons.Add, "${c.title}进一格") { move(1) }
                    IconBtn(Icons.Edit, "修改${c.title}") { screen.task { edit(e) } }
                }
            }
        }
    }

    private suspend fun edit(e: ClockEvent?) {
        val old = e?.clock
        var title by mutableStateOf("")
        var size by mutableIntStateOf(old?.size ?: 6)
        var each by mutableIntStateOf(old?.eachRound ?: 0)
        var scene by mutableIntStateOf(old?.eachScene ?: 0)
        var hidden by mutableStateOf(if (e == null) t.isKp else e.vis == Visibility.Kp)
        lateinit var form: FormScreen
        form = FormScreen(app, old?.title ?: "新建进度钟", "", if (old == null) "新建" else "保存", submit = {
            act("clock") {
                put("action", if (old == null) "start" else "edit")
                put("title", old?.id ?: title)
                put("size", size)
                put("each_round", each)
                put("each_scene", scene)
                put("hidden", hidden && (t.isKp || old != null))
            }
        }) {
            if (old == null) Field("进度钟名称", title, hint = "公开的钟，名称玩家也能看到", max = 60) { title = it }
            Number("格数（2–24）", size, 2..24) { size = it }
            Number("战斗每轮自动推进", each, 0..24) { each = it }
            Number("每换一次场景自动推进", scene, 0..24) { scene = it }
            if (t.isKp) CheckRow("只有 KP 能看到", hidden) { hidden = it }
            if (old != null) Btn("移除这个钟", Look.Danger, Icons.Delete) {
                act("clock") { put("action", "remove"); put("title", old.id) }
                app.close(form)
            }
        }
        form.ask()
    }

    @Composable
    private fun Number(label: String, value: Int, range: IntRange, onChange: (Int) -> Unit) = Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        NumBox(label, value, Modifier.width(80.dp), range, onChange)
    }

    // ---------- 眼前的物件 ----------

    @Composable
    private fun Props(all: List<PropEvent>) {
        val kp = host?.takeIf { t.isKp }
        Panel("眼前的物件", right = if (kp != null) ({ Btn("添加", icon = Icons.Add, modifier = Modifier.semantics { contentDescription = "添加物件" }) { askProp(app, kp, null, onMap = false) } }) else null) {
            if (all.isEmpty()) Muted("不用地图时，把能动手的东西记在这里，例如拉下的电闸、翻倒的推车。")
            for (e in all) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                val p = e.prop
                Text("${p.name}${if (p.state.isEmpty()) "" else "：${p.state}"}${if (e.vis == Visibility.Kp) "（玩家还没发现）" else ""}", Modifier.weight(1f))
                if (kp != null) {
                    IconBtn(Icons.Edit, "修改${p.name}") { screen.task { askProp(app, kp, null, onMap = false, old = e) } }
                    IconBtn(Icons.Delete, "移除${p.name}") { screen.task { act("prop") { put("name", p.id); put("remove", true) } } }
                }
            }
        }
    }

    // ---------- 桌规 ----------

    @Composable
    private fun HouseRules(all: List<HouseRuleEvent>) = Panel("桌规", right = if (host != null) ({ Btn("添加", icon = Icons.Add, modifier = Modifier.semantics { contentDescription = "添加桌规" }) { askHouseRule(app, host, null) } }) else null) {
        if (all.isEmpty()) Muted("临时裁定过的事可以记在这里，以后照同样的办法处理。")
        for (r in all) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Text(r.text, Modifier.weight(1f))
            if (host != null) {
                IconBtn(Icons.Edit, "修改桌规：${r.text}") { screen.task { askHouseRule(app, host, r) } }
                IconBtn(Icons.Delete, "删掉桌规：${r.text}") { screen.task { act("house_rule") { put("id", r.ruleId); put("remove", true) } } }
            }
        }
    }

    // ---------- 随机表与牌堆 ----------

    @Composable
    private fun Tables(h: HostTable) = Panel("随机表与牌堆", right = { Btn("放到桌上", icon = Icons.Add) { choose(h) } }) {
        val all = screen.tables
        val events = screen.view.state.events
        if (all.isEmpty()) Muted("从资料库里挑几张放到桌上。结果由程序掷出，AI 主持也能抽，但不能指定结果。")
        for (x in all) {
            // 牌堆的余量按完整记录算，与玩家视角无关
            val left = if (x.deck) remember(events, x) { x.left(Desk.drawn(h.session.state.events, x.id)).size } else 0
            suspend fun draw(hidden: Boolean) = act("draw_table") { put("table", x.id); put("hidden", hidden) }
            Column {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Strong(x.title, Modifier.weight(1f, false))
                    Muted(if (x.deck) "剩 $left / ${x.cards} 张" else x.dice)
                }
                Buttons {
                    Btn(if (x.deck) "抽牌" else "抽表", Look.Primary, Icons.Dice, Modifier.semantics { contentDescription = "抽${x.title}" }) { draw(false) }
                    if (t.isKp) Btn("暗抽", modifier = Modifier.semantics { contentDescription = "暗抽${x.title}" }) { draw(true) }
                    if (x.deck && left < x.cards) Btn("洗牌", modifier = Modifier.semantics { contentDescription = "洗牌${x.title}" }) { act("draw_table") { put("table", x.id); put("count", 0); put("shuffle", true) } }
                }
            }
        }
    }

    private suspend fun choose(h: HostTable) {
        var all by mutableStateOf(io { screen.store.tables() })
        val picked = mutableStateListOf<String>().apply { addAll(h.game.tableIds.orEmpty()) }
        FormScreen(app, "放到桌上", "放上去的随机表和牌堆，AI 主持也能抽。内容可以在“资料库 → 随机表”里编辑。", "确定", submit = {
            h.updateGame(h.game.copy(tableIds = all.map { it.id }.filter { it in picked }))
        }) {
            if (all.isEmpty()) Btn("载入示例", icon = Icons.Book) { all = io { screen.store.run { installTables(); tables() } } }
            for (x in all) CheckRow("${x.title}（${if (x.deck) "牌堆，${x.cards} 张" else x.dice}）", x.id in picked, Modifier.fillMaxWidth()) { if (it) picked += x.id else picked -= x.id }
        }.ask()
    }

    // ---------- 投票 ----------

    @Composable
    private fun Vote() {
        val s = screen.view.state
        val v = s.vote ?: return Panel("投票", right = { Btn("发起投票", icon = Icons.Add) { newVote() } }) { Muted("真人玩家各投一票，人到齐后公布票数，并告诉主持人。") }
        Panel("投票") {
            val b = screen.ballots
            val voters = s.seats.filter { it.id != Seat.KP && it.id in t.mine && it.character != null }
            Text(v.title, style = MaterialTheme.typography.titleMedium)
            for (x in voters) Column {
                if (voters.size > 1) Muted(x.displayName)
                val mine = screen.castBy(v.voteId, x.id)
                Buttons {
                    v.options.forEachIndexed { i, o ->
                        Btn(o, if (mine == i) Look.Primary else Look.Tonal, modifier = Modifier.semantics { contentDescription = "${if (voters.size > 1) x.displayName else ""}投$o${if (mine == i) "，已选" else ""}" }) { t.cast(x.id, v.voteId, i) }
                    }
                }
            }
            if (voters.isEmpty()) Text(v.options.joinToString("、"))
            Muted(if (b == null) "等待投票" else "已投 ${b.count}/${b.total} 人。结束前只显示人数，可以改投。")
            if (host != null) Buttons {
                Btn("现在公布") { host.endVote() }
                Btn("作废", Look.Text) { host.endVote(true) }
            }
        }
    }

    private suspend fun newVote() {
        var title by mutableStateOf("")
        var options by mutableStateOf("")
        FormScreen(app, "发起投票", "", "开始", submit = { host!!.startVote(title, options.split('\n')) }) {
            Field("投票内容", title, placeholder = "例如：现在就下地窖，还是等天亮？", max = 80) { title = it }
            Field("投票选项", options, hint = "每行一个，2–8 个", placeholder = "现在下去\n等天亮", max = 400, lines = 3) { options = it }
        }.ask()
    }
}

/** 剩余时间，自己每半秒刷新。 */
@Composable
fun Countdown(c: Countdown, small: Boolean = false) {
    var left by remember(c) { mutableIntStateOf(c.left) }
    LaunchedEffect(c) {
        while (left > 0) {
            delay(500)
            left = c.left
        }
    }
    val color = if (left > 10) MaterialTheme.colorScheme.onSurface else LocalCoc.current.danger
    val text = if (left > 0) "${left / 60}:%02d".format(left % 60) else "时间到"
    Muted(c.title)
    Text(text, color = color, style = if (small) MaterialTheme.typography.titleMedium else MaterialTheme.typography.displaySmall)
}

/** 画成扇形的进度钟。 */
@Composable
internal fun ClockFace(c: GameClock, modifier: Modifier) {
    val scheme = MaterialTheme.colorScheme
    val danger = LocalCoc.current.danger
    Canvas(modifier.semantics { contentDescription = "${c.title} ${c.filled}/${c.size}" }) {
        val pen = 1.5.dp.toPx()
        val r = size.minDimension / 2 - pen
        val box = Size(r * 2, r * 2)
        val corner = center - Offset(r, r)
        drawCircle(scheme.surfaceContainerHighest, r)
        drawArc(if (c.full) danger else scheme.primary, -90f, 360f * c.filled / c.size, true, corner, box)
        for (i in 0 until c.size) {
            val a = 2 * PI * i / c.size
            drawLine(scheme.surfaceContainerLow, center, center + Offset((r * sin(a)).toFloat(), (-r * cos(a)).toFloat()), pen)
        }
        drawCircle(scheme.outline, r, style = Stroke(pen))
    }
}

/** 安全牌。始终可以按，生成中也一样；不问原因，也不显示是谁按的。 */
@Composable
fun SafetyButton(page: PlayScreen) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconBtn(Icons.Shield, "安全牌") {
            // 不等选好哪一种，先安静下来
            Voice.stop()
            Ambient.stop()
            open = true
        }
        DropdownMenu(open, { open = false }) {
            Muted("内容让你不舒服时随时可以按，不需要说明理由。\n记录里不会写是谁按的。", Modifier.width(300.dp).padding(16.dp, 4.dp))
            for ((kind, hint) in listOf(
                SafetyKind.Pause to "先停下来，等大家准备好再继续", SafetyKind.Soften to "一两句话带过这一段，不写细节", SafetyKind.Skip to "直接跳到之后的场景",
            )) if (kind != SafetyKind.Pause || !page.view.state.paused) DropdownMenuItem({
                Column {
                    Strong(Desk.name(kind))
                    Muted(hint)
                }
            }, {
                open = false
                page.task { page.t.safety(kind) }
            })
        }
    }
}

/** 新增或修改一条桌规。 */
suspend fun askHouseRule(app: AppModel, host: HostTable, old: HouseRuleEvent?, text: String = "") {
    var now by mutableStateOf(old?.text ?: text)
    FormScreen(app, if (old == null) "记成桌规" else "修改桌规", "以后遇到同类情况都照这条处理，AI 主持也会遵守。所有人都能看到，不要写进秘密。", "保存", submit = {
        host.session.act("house_rule", buildJsonObject {
            put("id", old?.ruleId.orEmpty())
            put("text", now)
        })
    }) {
        Field("桌规内容", now, placeholder = "例如：推车里只能藏一个人", max = 300, lines = 3) { now = it }
    }.ask()
}

/**
 * 放置或修改一件能动手的东西。
 * @param token 地图上已有的
 * @param old 记在场景里的；两者都为空时新建
 */
suspend fun askProp(app: AppModel, host: HostTable, token: MapToken?, onMap: Boolean = true, old: PropEvent? = null) {
    val had = token?.name ?: old?.prop?.name
    var name by mutableStateOf("")
    var state by mutableStateOf(token?.prop?.state ?: old?.prop?.state.orEmpty())
    var at by mutableStateOf(token?.at?.toString().orEmpty())
    var block by mutableStateOf(when (token?.prop?.block) {
        PropBlock.Move -> "move"
        PropBlock.Sight -> "sight"
        else -> "none"
    })
    var light by mutableIntStateOf(token?.light ?: 0)
    var hidden by mutableStateOf(token?.hidden ?: (old?.vis == Visibility.Kp))
    FormScreen(app, had ?: "放置物件", "", "保存", submit = {
        host.session.act("prop", buildJsonObject {
            put("name", token?.id ?: old?.prop?.id ?: name)
            put("state", state)
            put("hidden", hidden)
            if (onMap) {
                put("at", at)
                put("blocks", block)
                put("light", light)
            }
        })
    }) {
        if (had == null) Field("物件名", name, placeholder = "例如：推车、配电箱、油灯", max = 60) { name = it }
        Field("物件状态", state, hint = "玩家可见", placeholder = "例如：翻倒、拉下、点着", max = 40) { state = it }
        if (onMap) {
            Field("物件格子", at, placeholder = "例如 C5", max = 4) { at = it }
            Pick("挡不挡", listOf("none" to "不挡", "move" to "挡路", "sight" to "挡路也挡视线"), block) { block = it }
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Text("照亮几格", Modifier.weight(1f))
                NumBox("照亮几格", light, Modifier.width(80.dp), 0..60) { light = it }
            }
        }
        CheckRow("玩家还没发现", hidden) { hidden = it }
    }.ask()
}

/** 选一个人帮忙。 */
@Composable
fun HelperButton(others: List<Seat>, enabled: Boolean, onPick: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        PlainBtn("找人帮忙", enabled = enabled) { open = true }
        DropdownMenu(open, { open = false }) {
            Column(Modifier.width(300.dp).padding(16.dp, 4.dp)) {
                Strong("请谁帮忙？")
                Muted("主持人会按规则决定能不能帮上忙，再重新说明。")
            }
            for (s in others) DropdownMenuItem({ Text(s.displayName) }, {
                open = false
                onPick(s.id)
            })
        }
    }
}

/** 请主持人问问某人。只告诉主持人，不显示是谁提的。 */
@Composable
fun InviteButton(page: PlayScreen, me: String) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(false, { open = true }, { Text("请人发言") })
        DropdownMenu(open, { open = false }) {
            Column(Modifier.width(300.dp).padding(16.dp, 4.dp)) {
                Strong("请主持人问问谁？")
                Muted("主持人会在下一轮找机会让这个人参与进来，不会催促，也不显示是谁提的。")
            }
            for (s in page.view.state.seats) if (s.id != me && s.id in page.readyTargets) DropdownMenuItem({ Text(s.displayName) }, {
                open = false
                page.task {
                    page.t.invite(s.id)
                    page.app.say("已经告诉主持人")
                }
            })
        }
    }
}

/** 开桌约定里的节奏，新开一局和本局设置共用。 */
@Composable
fun Pacing(pace: Pace, onChange: (Pace) -> Unit) {
    Pick("每次叙述", listOf("Short" to "短一些", "Normal" to "适中", "Long" to "细一些"), pace.length.name) { onChange(pace.copy(length = PaceLength.valueOf(it))) }
    Pick("AI 队友说话", listOf("Quiet" to "被叫到才开口", "Normal" to "偶尔插一句", "Lively" to "话多一些"), pace.mates.name) { onChange(pace.copy(mates = PaceMates.valueOf(it))) }
    Pick("主持人停顿", listOf("Often" to "多停下来问", "Normal" to "适中", "Rare" to "过场连着讲"), pace.stop.name) { onChange(pace.copy(stop = PaceStop.valueOf(it))) }
}

/** 两栏安全边界，新开一局和本局设置共用。 */
@Composable
fun Limits(lines: String, onLines: (String) -> Unit, veils: String, onVeils: (String) -> Unit) {
    Field("不出现的内容", lines, placeholder = "例如：虐待动物、自残", max = 1000, lines = 2, onChange = onLines)
    Field("淡化处理的内容", veils, placeholder = "例如：血腥细节", max = 1000, lines = 2, onChange = onVeils)
}

/** 编辑一张随机表或牌堆。 */
class RandomTableScreen(app: AppModel, private val old: RandomTable?, name: String = "", content: String = "") : Screen(app) {
    override val title = old?.title ?: "新建随机表"
    private val was = old?.toText().orEmpty()
    private var name by mutableStateOf(old?.title ?: name)
    private var deck by mutableStateOf(old?.deck == true)
    private var text by mutableStateOf(old?.toText() ?: content)
    private val dirty get() = if (old == null) text.isNotBlank() else name != old.title || deck != old.deck || text != was

    override suspend fun canLeave() = !dirty || app.confirm("放弃未保存的修改？", ok = "放弃", danger = true)

    @Composable
    override fun Actions(row: RowScope) {
        if (old != null) IconBtn(Icons.Delete, "删除") {
            task {
                if (!app.confirm("删除“${old.title}”？", "已经抽出的结果还留在记录里。", "删除", true)) return@task
                io { store.deleteTable(old.id) }
                app.close(this)
            }
        }
        Btn("保存", Look.Primary, Icons.Save) {
            val title = name.trim()
            if (title.isEmpty()) throw CocException("请填写名称（1–60 字）")
            val made = RandomTable.parse(text, deck, old?.id ?: newId(), title).copy(createdAt = old?.createdAt ?: System.currentTimeMillis())
            io { store.save(made) }
            app.say("已保存")
            app.close(this@RandomTableScreen)
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 12.dp) {
        item("head") {
            Panel {
                Field("随机表名称", name, hint = "玩家和 AI 主持都能看到", max = 60) { name = it }
                Segments(listOf("0" to "随机表", "1" to "牌堆"), if (deck) "1" else "0") { deck = it == "1" }
                Muted(if (deck) "抽出的牌不放回，抽完自动重洗。" else "每次都重新掷骰，结果可以重复。")
            }
        }
        item("text") {
            Panel("内容") {
                Muted(if (deck) "每行一张牌。同一种有几张时，在行尾写“×3”。" else "每行一条，会自动编号并决定用什么骰子。要指定范围就写“1-3：雨”；不是单个骰子时，第一行写“骰子：2D6”。行尾写“×3”表示占三份。")
                Field("随机表内容", text, placeholder = if (deck) "红桃A\n小王×2" else "1-3：雨\n4-5：阴\n6：晴", max = 600_000, lines = 10) { text = it }
            }
        }
    }
}
