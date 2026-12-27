package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.aicoc.core.Backpack
import com.aicoc.core.BagItem
import com.aicoc.core.GameState
import com.aicoc.core.HomeBase
import com.aicoc.core.Journey
import com.aicoc.core.RegionPlace
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.engine.Actions
import com.aicoc.core.net.BaseMsg
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** “行程”栏：时间、路线图、据点和休整。真人 KP 可以改，玩家只看和存取自己的物品。 */
class JourneyPanel(private val screen: PlayScreen) {
    private val t = screen.t
    private val host = screen.host
    private val app = screen.app
    private val kp get() = host?.takeIf { t.isKp }

    private suspend fun act(name: String, build: JsonObjectBuilder.() -> Unit): String =
        host!!.session.act(name, buildJsonObject(build))

    @Composable
    fun View() {
        val s = screen.view.state
        Pane {
            if (kp == null && s.hours == 0 && s.places.isEmpty() && s.bases.isEmpty() && s.projects.isEmpty()) {
                item("empty") { Empty("还没有需要赶路或等待的事。主持人推进时间、画出路线或你们有了落脚处之后，会显示在这里。") }
                return@Pane
            }
            item("time") { Time(s) }
            if (s.places.isNotEmpty() || kp != null) item("region") { Region(s) }
            if (s.bases.isNotEmpty() || kp != null) item("bases") { Bases(s) }
            val work = s.projects.filterNot { it.finished }
            if (kp != null || work.isNotEmpty()) item("projects") { Projects(s, work) }
        }
    }

    @Composable
    private fun Time(s: GameState) = Panel("时间") {
        Strong(Journey.clock(s.hours))
        if (kp != null) Buttons {
            for ((label, hours) in listOf("过 1 小时" to 1, "过 4 小时" to 4, "过 1 天" to 24)) {
                Btn(label) { app.say(act("pass_time") { put("hours", hours) }) }
            }
            Btn("过几天") { askDays() }
        }
    }

    private suspend fun askDays() {
        var days by mutableIntStateOf(7)
        FormScreen(app, "让时间过去", "按天计的进度钟、期限和后果会跟着推进。之后可以给每个人安排这几天做什么。", "推进", submit = {
            app.say(act("pass_time") { put("days", days) })
        }) {
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Text("几天", Modifier.weight(1f))
                NumBox("过去几天", days, Modifier.width(88.dp), 1..365) { days = it }
            }
        }.ask()
    }

    // ---------- 路线 ----------

    @Composable
    private fun Region(s: GameState) {
        fun name(id: String) = s.places.find { it.item.id == id }?.item?.name.orEmpty()
        Panel("路线图", right = if (kp != null) ({ Btn("添加地点", icon = Icons.Add) { editPlace(null) } }) else null) {
            if (s.places.isEmpty()) Muted("把故事会往来的地点和路程记在这里，赶路时自动算时间、掷遭遇。")
            for (p in s.places) Tile {
                val here = s.here == p.item.id
                val ways = s.routes.filter { it.item.from == p.item.id || it.item.to == p.item.id }.map { it.item }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Strong(p.item.name)
                    if (here) Muted("大家在这里")
                    if (p.item.hidden) Muted("玩家不知道")
                }
                if (p.item.note.isNotEmpty()) Story(p.item.note)
                if (ways.isNotEmpty()) Muted(ways.joinToString("\n") { r -> "→ ${name(if (r.from == p.item.id) r.to else r.from)}　${Journey.span(r.hours)}，${Journey.risk(r.risk)}${if (r.hidden) "（玩家不知道）" else ""}" })
                if (kp != null) Buttons {
                    if (!here && s.here != null) Btn("赶往这里", modifier = Modifier.semantics { contentDescription = "赶往${p.item.name}" }) {
                        val text = act("travel") { put("to", p.item.id) }
                        app.confirm("赶路", text, "知道了")
                    }
                    if (!here) Btn("已在这里", modifier = Modifier.semantics { contentDescription = "已在${p.item.name}" }) {
                        act("region") { put("action", "here"); put("name", p.item.id) }
                    }
                    if (s.places.size >= 2) Btn("加一条路", modifier = Modifier.semantics { contentDescription = "从${p.item.name}加一条路" }) { editRoute(p.item) }
                    Btn("修改", Look.Text, modifier = Modifier.semantics { contentDescription = "修改${p.item.name}" }) { editPlace(p.item) }
                    if (!here) IconBtn(Icons.Delete, "移除${p.item.name}") { screen.task { act("region") { put("action", "remove"); put("name", p.item.id) } } }
                }
            }
        }
    }

    private suspend fun editPlace(old: RegionPlace?) {
        var name by mutableStateOf(old?.name.orEmpty())
        var note by mutableStateOf(old?.note.orEmpty())
        var hidden by mutableStateOf(old?.hidden == true)
        FormScreen(app, if (old == null) "添加地点" else "修改${old.name}", "", "保存", submit = {
            act("region") {
                put("action", "place")
                put("id", old?.id.orEmpty())
                put("name", name)
                put("note", note)
                put("hidden", hidden)
            }
        }) {
            Field("名字", name, max = 40) { name = it }
            Field("说明（玩家可见）", note, max = 200, lines = 3) { note = it }
            CheckRow("玩家还不知道", hidden, Modifier.fillMaxWidth()) { hidden = it }
        }.ask()
    }

    private suspend fun editRoute(from: RegionPlace) {
        val s = screen.view.state
        val others = s.places.filter { it.item.id != from.id }.map { it.item }
        if (others.isEmpty()) return
        var to by mutableStateOf(others[0].id)
        fun old(id: String) = s.routes.find { it.item.touches(from.id) && it.item.touches(id) }?.item
        var hours by mutableIntStateOf(old(to)?.hours ?: 4)
        var risk by mutableStateOf((old(to)?.risk ?: 0).toString())
        var table by mutableStateOf(old(to)?.table.orEmpty())
        var hidden by mutableStateOf(old(to)?.hidden == true)
        FormScreen(app, "从${from.name}出发的路", "每段路掷 1D6，点数不超过风险就有遭遇。", "保存", submit = {
            act("region") {
                put("action", "route")
                put("name", from.id)
                put("to", to)
                put("hours", hours)
                put("risk", risk.toInt())
                put("table", table)
                put("hidden", hidden)
            }
        }) {
            Pick("通往", others.map { it.id to it.name }, to) { id ->
                to = id
                old(id)?.let { r ->
                    hours = r.hours
                    risk = r.risk.toString()
                    table = r.table.orEmpty()
                    hidden = r.hidden
                }
            }
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Text("要走几小时", Modifier.weight(1f))
                NumBox("路程小时", hours, Modifier.width(96.dp), 1..1440) { hours = it }
            }
            Pick("风险", (0..3).map { "$it" to Journey.risk(it) }, risk) { risk = it }
            val tables = screen.tables
            if (tables.isNotEmpty()) Pick("遭遇时抽哪张表", listOf("" to "内置的遭遇类型") + tables.map { it.title to it.title }, table) { table = it }
            CheckRow("玩家还不知道这条路", hidden, Modifier.fillMaxWidth()) { hidden = it }
        }.ask()
    }

    // ---------- 据点 ----------

    @Composable
    private fun Bases(s: GameState) {
        val me = s.seats.find { it.id != Seat.KP && it.character != null && it.id in t.mine }
        Panel("据点", right = if (kp != null && s.bases.size < 5) ({ Btn("新建", icon = Icons.Add, modifier = Modifier.semantics { contentDescription = "新建据点" }) { editBase(null) } }) else null) {
            if (s.bases.isEmpty()) Muted("有一处能回去的地方：存放物品，安置同伴，接待来客。")
            for (b in s.bases) Tile {
                val at = s.places.find { it.item.id == b.item.place }?.item?.name
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Strong(b.item.name)
                    if (!at.isNullOrEmpty()) Muted(at)
                }
                if (b.item.note.isNotEmpty()) Story(b.item.note)
                if (b.item.people.isNotEmpty()) Muted("住在这里：${b.item.people.joinToString("、")}")
                Muted(if (b.item.items.isNotEmpty()) "存放：${Backpack.describe(b.item.items)}" else "还没有存放东西")
                Buttons {
                    if (me != null && !t.isSpectator) Btn("存取物品", modifier = Modifier.semantics { contentDescription = "在${b.item.name}存取物品" }) { moveItems(b.item, me) }
                    if (kp != null) {
                        Btn("住客") { manageGuests(b.item) }
                        Btn("修改", Look.Text, modifier = Modifier.semantics { contentDescription = "修改${b.item.name}" }) { editBase(b.item) }
                        IconBtn(Icons.Delete, "放弃${b.item.name}") { screen.task { act("base") { put("action", "remove"); put("name", b.item.id) } } }
                    }
                }
            }
        }
    }

    private suspend fun editBase(old: HomeBase?) {
        val s = screen.view.state
        var name by mutableStateOf(old?.name.orEmpty())
        var note by mutableStateOf(old?.note.orEmpty())
        var place by mutableStateOf(old?.place ?: s.here.orEmpty())
        FormScreen(app, if (old == null) "新建据点" else "修改${old.name}", "", "保存", submit = {
            act("base") {
                put("action", "set")
                put("name", old?.id ?: name)
                put("note", note)
                put("place", place)
            }
        }) {
            if (old == null) Field("名字", name, placeholder = "例如：旅店阁楼", max = 40) { name = it }
            if (s.places.isNotEmpty()) Pick("在哪里", listOf("" to "不说明") + s.places.map { it.item.id to it.item.name }, place) { place = it }
            Field("说明", note, max = 300, lines = 3) { note = it }
        }.ask()
    }

    private suspend fun manageGuests(b: HomeBase) {
        var who by mutableStateOf("")
        lateinit var form: FormScreen
        form = FormScreen(app, "${b.name}的住客", "", "住下", submit = {
            act("base") {
                put("action", "guest")
                put("name", b.id)
                put("who", who)
            }
        }) {
            for (p in b.people) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Text(p, Modifier.weight(1f))
                Btn("离开", Look.Text, modifier = Modifier.semantics { contentDescription = "${p}离开" }) {
                    act("base") {
                        put("action", "leave")
                        put("name", b.id)
                        put("who", p)
                    }
                    app.close(form)
                }
            }
            Field("谁来住下", who, placeholder = "同伴或来客的名字", max = 40) { who = it }
        }
        form.ask()
    }

    private suspend fun moveItems(b: HomeBase, me: Seat) {
        val held = screen.view.state.status.getValue(me.id).held
        lateinit var form: FormScreen
        form = FormScreen(app, "${me.displayName}在${b.name}存取物品", "", "关闭", submit = {}) {
            Strong("身上的")
            if (held.isEmpty()) Muted("没有东西")
            for (x in held) ItemMoveRow(x, "放下") {
                t.baseItem(me.id, BaseMsg("store", b.id, x.id.ifEmpty { x.name }))
                app.close(form)
            }
            Strong("存在这里的")
            if (b.items.isEmpty()) Muted("没有东西")
            for (x in b.items) ItemMoveRow(x, "取走") {
                t.baseItem(me.id, BaseMsg("take", b.id, x.id.ifEmpty { x.name }))
                app.close(form)
            }
        }
        form.ask()
    }

    @Composable
    private fun ItemMoveRow(x: BagItem, label: String, onClick: suspend () -> Unit) =
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Text(Backpack.format(x), Modifier.weight(1f))
            Btn(label, modifier = Modifier.semantics { contentDescription = "$label${x.name}" }, onClick = onClick)
        }

    // ---------- 休整 ----------

    @Composable
    private fun Projects(s: GameState, work: List<com.aicoc.core.Project>) {
        val people = s.investigators
        Panel("休整") {
            if (kp != null) {
                Muted("先让时间过去，再安排每个人这几天做什么。同一段时间只能用一次。")
                for (p in people) {
                    val free = Actions.freeDays(s, p.id)
                    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Text(p.displayName, Modifier.weight(1f))
                        Muted("空闲 $free 天")
                        Btn("安排", modifier = Modifier.semantics { contentDescription = "安排${p.displayName}休整" }, enabled = free > 0) { arrange(p, free) }
                    }
                }
            }
            for (p in work) {
                val owner = people.find { it.character?.id == p.who }
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Text("${owner?.displayName.orEmpty()}：${p.name}　${p.done}/${p.need} 天", Modifier.weight(1f))
                    if (kp != null && owner != null) IconBtn(Icons.Delete, "不再继续${p.name}") {
                        screen.task {
                            act("downtime") {
                                put("character", owner.id)
                                put("action", "drop")
                                put("project", p.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private suspend fun arrange(who: Seat, free: Int) {
        val mine = screen.view.state.projects.filter { it.who == who.character?.id && !it.finished }
        var what by mutableStateOf("rest")
        var days by mutableIntStateOf(maxOf(1, free))
        var name by mutableStateOf("")
        var need by mutableIntStateOf(30)
        var skill by mutableStateOf("")
        FormScreen(app, "安排${who.displayName}", "", "确定", submit = {
            val text = act("downtime") {
                put("character", who.id)
                put("days", days)
                put("action", if (what == "rest") "rest" else "work")
                if (what == "new") {
                    put("project", name)
                    put("need", need)
                    if (skill.isNotBlank()) put("skill", skill)
                } else if (what != "rest") put("project", what)
            }
            app.say(text)
        }) {
            val choices = listOf("rest" to "休养") + mine.map { it.id to "继续${it.name}（${it.done}/${it.need} 天）" } + ("new" to "开始一件新的事")
            Pick("这几天", choices, what) { what = it }
            if (what == "new") {
                Field("做什么", name, placeholder = "例如：练习摄影、打听消息、修好怀表", max = 60) { name = it }
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Text("一共要几天", Modifier.weight(1f))
                    NumBox("一共要几天", need, Modifier.width(88.dp), 1..3650) { need = it }
                }
                if (t.system == RuleSystem.Coc7) Field("训练的技能（可以不填）", skill, hint = "完成后，结团时可以做一次成长检定", placeholder = "例如：技艺:摄影", max = 40) { skill = it }
            }
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Text("用几天", Modifier.weight(1f))
                NumBox("用几天", days, Modifier.width(88.dp), 1..maxOf(1, free)) { days = it }
            }
        }.ask()
    }
}
