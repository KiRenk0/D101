package com.aicoc.app

import android.text.format.DateFormat
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.Control
import com.aicoc.core.Dice
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.data.Backup
import com.aicoc.core.data.Game
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookRole
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.RoomLink
import com.aicoc.core.newId
import com.aicoc.core.play.GuestTable
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class HomeScreen(app: AppModel) : Screen(app) {
    override val title = "跑团"
    override val root = Root.Play
    private val games by stored { it.games() }
    private val hasModel by stored { it.profiles().isNotEmpty() }
    private val hasCard by stored { it.characters().isNotEmpty() }

    @Composable
    override fun Content(pad: PaddingValues) {
        val games = games ?: return
        val update by app.updater.state.collectAsState()
        Body(pad, 12.dp) {
            item("new") {
                Buttons {
                    PlainBtn("新开一局", Look.Primary, icon = Icons.Add) { app.open(NewGameScreen(app)) }
                    PlainBtn("加入房间", icon = Icons.Group) { app.open(JoinScreen(app)) }
                }
            }
            app.updater.notice(update)?.let { r -> item("update") { UpdateBanner(r) } }
            if (hasModel == false) item("setup") {
                Note {
                    Text("还没有配置 LLM 接口，AI 暂时不能参与。")
                    PlainBtn("去设置") { app.go(Root.Settings) }
                }
            }
            if (games.isEmpty() && hasCard != null) item("empty") {
                if (hasCard == true) Empty("还没有存档。角色卡已经有了，可以新开一局。")
                else Empty("还没有存档。准备好角色卡，就可以新开一局。") {
                    PlainBtn("载入示例模组和角色") { app.open(SamplesScreen(app)) }
                }
            }
            items(games, { it.id }) { Item(it) }
        }
    }

    @Composable
    private fun Item(g: Game) = ListCard({ task { app.open(PlayScreen(app, HostTable.open(services, g.id))) } }) {
        val kp = if (g.seats.find { it.id == Seat.KP }?.control == Control.Ai) "AI 主持" else "我主持"
        val who = g.seats.filter { it.character != null }.joinToString("、") { it.displayName }.ifEmpty { "等待玩家" }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
                Text(g.title, style = MaterialTheme.typography.titleMediumEmphasized)
                Muted("${RpgSystem.shortLabel(g.system)} · $kp · $who")
                Muted(DateFormat.format("M月d日 HH:mm", g.updatedAt).toString())
            }
            MoreMenu(
                "管理${g.title}",
                listOf(
                    "改名" to { app.open(RenameScreen(app, g)) },
                    "导出这一局" to {
                        val data = io { Backup.export(store, g.id) }
                        if (app.saveFile("${g.title}.zip", data)) app.say("存档已导出")
                    },
                    "删除存档" to {
                        if (app.confirm("删除存档“${g.title}”？", "这一局的全部记录会被删除，无法恢复。", "删除", true)) io { store.deleteGame(g.id) }
                    },
                ),
            )
        }
    }
}

private class RenameScreen(app: AppModel, private val g: Game) : Screen(app) {
    override val title = "修改存档名称"
    private var text by mutableStateOf(g.title)

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item { Field("名称", text, max = 60) { text = it } }
        item {
            Btn("保存", Look.Primary, Icons.Save, enabled = text.isNotBlank()) {
                io { store.save(g.copy(title = text.trim()), g.updatedAt) }
                app.close(this@RenameScreen)
            }
        }
    }
}

class NewGameScreen(app: AppModel) : Screen(app) {
    private class Slot(val n: Int, ai: Boolean) {
        var ai by mutableStateOf(ai)
        var name by mutableStateOf(if (ai) "" else "我")
        var card by mutableStateOf("")
    }

    override val title = "新开一局"
    private val allCards by stored { it.characters() }
    private val allBooks by stored { s -> s.books().map { it.copy(text = "", entries = emptyList()) } }
    private val profiles by stored { it.profiles() }
    private var system by mutableStateOf(app.lastSystem)
    private var aiKp by mutableStateOf(true)
    private val slots = mutableStateListOf(Slot(1, false))
    private var name by mutableStateOf("")
    private var module by mutableStateOf("")
    private var house by mutableStateOf("")
    private var model by mutableStateOf("")
    private val chosenBooks = mutableStateListOf<String>()

    private fun identity(ai: Boolean) {
        aiKp = ai
        if (ai && slots.all { it.ai }) slots[0].apply {
            this.ai = false
            name = "我"
        }
        if (!ai) for (s in slots) {
            s.ai = true
            s.name = ""
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val cards = (allCards ?: return).filter { it.system == system }
        val books = (allBooks ?: return).filter { it.system == null || it.system == system }
        val pc = RpgSystem.pc(system)
        val profiles = profiles.orEmpty()
        Body(pad) {
            item("system") {
                Panel("规则") {
                    SystemPick(app, system) {
                        system = it
                        for (s in slots) s.card = ""
                        module = ""
                        chosenBooks.clear()
                    }
                    if (system == RuleSystem.Custom) Muted("通用规则可以玩任何掷骰方式。选用一本规则书，或在下面“给 AI 的额外要求”里写明：检定用什么骰子、怎样算成功、受伤和恢复怎么处理。")
                    val rules = books.filter { it.role == BookRole.Rules }
                    Choose("规则书", rules)
                    if (rules.isEmpty()) Muted("可以在“资料库 → 规则书”导入自己的规则书，再到这里选用。")
                    else if (system != RuleSystem.Custom) Muted("规则书在这里作为补充，例如新的法术或房规。内置规则的掷骰计算不变；想完全按自己的书玩，请选“通用规则”。")
                }
            }
            item("who") { Panel("你的身份") { Segments(listOf("ai" to "我当$pc", "me" to "我当 KP"), if (aiKp) "ai" else "me") { identity(it == "ai") } } }
            item("seats") {
                Panel(pc, right = { PlainBtn("添加", icon = Icons.Add, enabled = slots.size < 8) { slots += Slot(slots.maxOf { it.n } + 1, true) } }) {
                    if (cards.isEmpty()) Note {
                        Text("还没有${RpgSystem.shortLabel(system)}的角色卡。")
                        PlainBtn("去准备") { app.go(Root.Characters) }
                    }
                    for (s in slots) SlotRow(s, cards)
                    Muted("多名本机玩家可以轮流使用这台手机。局域网开房由 Windows 端负责，手机可以加入。")
                }
            }
            item("story") {
                Panel("故事") {
                    Pick("模组", listOf("" to if (aiKp) "无，由 AI 即兴创作" else "无") + books.filter { it.role == BookRole.Module }.map { it.id to it.title }, module) { module = it }
                    Field("存档名称", name, placeholder = "留空则用模组名", max = 60) { name = it }
                    if (profiles.size > 1) Pick("本局模型", listOf("" to "按设置") + profiles.map { it.id to it.name }, model) { model = it }
                    Choose("故事书", books.filter { it.role == BookRole.Story })
                    Field("给 AI 的额外要求", house, placeholder = if (system == RuleSystem.Custom) "例如：检定掷 2D6 加属性，10 以上完全成功，7–9 有代价地成功，6 以下失败。" else "例如：节奏慢一点；多描写气味；不要出现枪战。", max = 4000, lines = 3) { house = it }
                }
            }
            item("go") { Btn("开始", Look.Primary, Icons.Play, Modifier.fillMaxWidth()) { start(cards, books) } }
        }
    }

    @Composable
    private fun Choose(title: String, of: List<Book>) {
        if (of.isNotEmpty()) Column {
            Strong(title)
            for (b in of) CheckRow(b.title, b.id in chosenBooks, Modifier.fillMaxWidth()) { if (it) chosenBooks += b.id else chosenBooks -= b.id }
        }
    }

    @Composable
    private fun SlotRow(s: Slot, cards: List<Character>) = Tile {
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Segments(listOf("me" to "本机玩家", "ai" to "AI"), if (s.ai) "ai" else "me", Modifier.weight(1f)) { s.ai = it == "ai" }
            if (slots.size > 1) IconBtn(Icons.Delete, "移除这个座位") { slots -= s }
        }
        Pick("角色卡", listOf("" to "请选择") + cards.map { it.id to if (it.occupation.isEmpty()) it.name else "${it.name}（${it.occupation}）" }, s.card) { s.card = it }
        if (!s.ai) Field("玩家称呼", s.name, max = 40) { s.name = it }
    }

    private suspend fun start(cards: List<Character>, books: List<Book>) {
        val chosen = slots.map { s -> s to (cards.find { it.id == s.card } ?: throw CocException("请给每名${RpgSystem.pc(system)}选择角色卡")) }
        if (chosen.distinctBy { it.second.name }.size != chosen.size) throw CocException("${RpgSystem.pc(system)}不能重名，请先改名或换一张卡")
        val now = System.currentTimeMillis()
        val game = Game(
            newId(), name.trim().ifEmpty { books.find { it.id == module }?.title ?: "未命名的故事" },
            listOf(Seat(Seat.KP, "KP", if (aiKp) Control.Ai else Control.Local)) +
                chosen.map { (s, c) -> Seat("p${s.n}", if (s.ai) "AI" else s.name.trim().ifEmpty { "玩家" }, if (s.ai) Control.Ai else Control.Local, c) },
            module.ifEmpty { null }, chosenBooks.toList(), if (model.isEmpty()) emptyMap() else mapOf("kp" to model), house, now, now, system = system,
        )
        io { store.save(game) }
        app.replace(PlayScreen(app, HostTable.open(services, game.id)))
    }
}

class JoinScreen(app: AppModel, link: RoomLink? = null) : Screen(app) {
    private companion object {
        const val PORT = 38917
        val address = Regex("(?:ws://)?([A-Za-z0-9_.-]+)(?::([0-9]{1,5}))?/?")
    }

    private var table by mutableStateOf<GuestTable?>(null)
    private var tick by mutableIntStateOf(0)
    private val allCards by stored { it.characters() }
    private var last: JoinInfo? = null
    private var addr by mutableStateOf("")
    private var code by mutableStateOf("")
    private var name by mutableStateOf("")
    private var card by mutableStateOf("")

    // 连接的状态在普通对象里，必须经过 tick 读取，界面才会刷新
    private val status by derivedStateOf { tick.let { table?.guest?.status } }
    private val system by derivedStateOf { tick.let { table?.system } ?: RuleSystem.Coc7 }
    private val seats by derivedStateOf { tick.let { table?.guest?.open.orEmpty() } }

    override val title get() = tick.let { table?.title.orEmpty() }.ifEmpty { "加入房间" }

    init {
        fill(link)
        task {
            last = io { store.setting<JoinInfo>("lastRoom") }
            last?.let {
                if (name.isEmpty()) name = it.name
                if (addr.isEmpty()) {
                    addr = "${it.host}:${it.port}"
                    code = it.code
                }
            }
        }
    }

    private fun fill(link: RoomLink?) {
        if (link == null) return
        addr = "${link.host}:${link.port}"
        code = link.code
    }

    override fun closed() = disconnect()

    private fun disconnect() {
        table?.close()
        table = null
    }

    private fun join() {
        val m = address.matchEntire(Dice.address(addr))
        val port = m?.groupValues?.get(2)?.ifEmpty { null }?.toInt() ?: PORT
        if (m == null || port !in 1..65535) throw CocException("房间地址的格式类似 192.168.1.5:$PORT")
        if (name.isBlank() || code.isBlank()) throw CocException("请填写称呼和房间码")
        var info = JoinInfo(m.groupValues[1], port, Dice.address(code), name.trim())
        // 同一个房间沿用上次的身份，直接回到原座位
        last?.let { if (it.token != null && it.host == info.host && it.port == info.port && it.code == info.code) info = info.copy(token = it.token) }
        // 连接的寿命跟随跑团页，而不是本页
        val t = GuestTable(services, info, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate))
        table = t
        scope.launch { t.notices.collect { if (table === t) app.say(it) } }
        scope.launch {
            t.changes.collect {
                if (table !== t) return@collect
                tick++
                if (t.guest.status == GuestStatus.Playing) {
                    table = null
                    app.replace(PlayScreen(app, t))
                }
            }
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        Body(pad) {
            when (val now = status) {
                null -> item("form") { Form() }
                GuestStatus.Denied -> item("s") { Empty(table?.guest?.reason.orEmpty()) { PlainBtn("返回") { disconnect() } } }
                GuestStatus.Lobby -> item("lobby") { Lobby() }
                else -> item("s") {
                    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
                        Loading()
                        Empty(
                            when (now) {
                                GuestStatus.Waiting -> "已连接，等待房主同意…"
                                GuestStatus.Offline -> "连不上房主，正在重试。请确认地址正确、在同一网络，且房主电脑的防火墙允许本软件。"
                                else -> "正在连接…"
                            },
                        ) { PlainBtn("取消") { disconnect() } }
                    }
                }
            }
        }
    }

    @Composable
    private fun Form() = Panel {
        Btn("扫描房主的二维码", icon = Icons.Qr) {
            app.scan()?.let { fill(RoomLink.parse(it) ?: throw CocException("这不是房间二维码")) }
        }
        Field("房间地址", addr, hint = "房主屏幕上显示的地址", placeholder = "192.168.1.5:$PORT", keyboard = KeyboardType.Uri) { addr = it }
        Field("房间码", code, max = 20, keyboard = KeyboardType.Number) { code = it }
        Field("你的称呼", name, max = 40) { name = it }
        Muted("需要与房主在同一个 WiFi 或 Tailscale 网络里。")
        Btn("加入", Look.Primary, modifier = Modifier.fillMaxWidth()) { join() }
    }

    @Composable
    private fun Lobby() = Panel("选择座位") {
        val open = seats
        val cards = allCards.orEmpty().filter { it.system == system }
        Muted("这一局用的规则：${RpgSystem.label(system)}")
        if (open.isEmpty()) Muted("没有空座位了，请让房主添加或释放一个。")
        if (open.any { it.character == null }) {
            if (cards.isEmpty()) Muted("你还没有${RpgSystem.shortLabel(system)}的角色卡，请先到“角色卡”页准备一张。")
            else Pick("自带的角色卡", listOf("" to "请选择") + cards.map { it.id to it.name }, card) { card = it }
        }
        for (s in open) Tile {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(s.character?.name ?: s.name)
                    Muted(s.character?.occupation ?: "自带角色卡")
                }
                Btn("坐这里", Look.Primary) {
                    table?.guest?.sit(s.id, if (s.character == null) cards.find { it.id == card } ?: throw CocException("请先选择自带的角色卡") else null)
                }
            }
        }
        PlainBtn("离开") { disconnect() }
    }
}
