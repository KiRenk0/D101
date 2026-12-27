package com.aicoc.app

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SecondaryScrollableTabRow
import androidx.compose.material3.SmallExtendedFloatingActionButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.keepScreenOn
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.aicoc.core.AssistantEvent
import com.aicoc.core.BoostEvent
import com.aicoc.core.Channel
import com.aicoc.core.CheckEvent
import com.aicoc.core.ClockEvent
import com.aicoc.core.ClueEvent
import com.aicoc.core.CocException
import com.aicoc.core.CombatEvent
import com.aicoc.core.ConsequenceEvent
import com.aicoc.core.Control
import com.aicoc.core.Desk
import com.aicoc.core.Difficulty
import com.aicoc.core.DrawEvent
import com.aicoc.core.GameEvent
import com.aicoc.core.GameState
import com.aicoc.core.HandoutEvent
import com.aicoc.core.Level
import com.aicoc.core.MapEvent
import com.aicoc.core.Memories
import com.aicoc.core.MemoryEvent
import com.aicoc.core.MessageEvent
import com.aicoc.core.Outcome
import com.aicoc.core.Party
import com.aicoc.core.PropEvent
import com.aicoc.core.RollEvent
import com.aicoc.core.RpgRules
import com.aicoc.core.RuleSystem
import com.aicoc.core.Rules
import com.aicoc.core.HouseRuleEvent
import com.aicoc.core.RulingAnswerEvent
import com.aicoc.core.RulingChoice
import com.aicoc.core.RulingEvent
import com.aicoc.core.RulingNoteEvent
import com.aicoc.core.Rulings
import com.aicoc.core.SafetyEvent
import com.aicoc.core.SafetyKind
import com.aicoc.core.SanEvent
import com.aicoc.core.SceneEvent
import com.aicoc.core.Seat
import com.aicoc.core.SeatEvent
import com.aicoc.core.SplitEvent
import com.aicoc.core.StandingEvent
import com.aicoc.core.StashEvent
import com.aicoc.core.StatusEvent
import com.aicoc.core.SummaryEvent
import com.aicoc.core.TestEvent
import com.aicoc.core.Visibility
import com.aicoc.core.VoteEvent
import com.aicoc.core.WallEvent
import com.aicoc.core.engine.Prompts
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.play.GuestTable
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Table
import kotlinx.coroutines.launch

/** 跑团界面。手机上用标签切换对话与资料，宽屏时并排显示。 */
class PlayScreen(app: AppModel, val t: Table) : Screen(app) {
    val host = t as? HostTable
    private var tick by mutableIntStateOf(0)
    private var logTick by mutableIntStateOf(0)

    val view by derivedStateOf { logTick.let { t.view } }
    val busy by derivedStateOf { tick.let { t.busy } }
    val draft by derivedStateOf { tick.let { t.draft } }
    val progress by derivedStateOf { tick.let { t.progress } }
    val lastError by derivedStateOf { tick.let { t.lastError } }
    val gates by derivedStateOf { tick.let { t.gates.filter { g -> g.seatId in t.mine } } }
    val pondering by derivedStateOf { tick.let { t.pondering } }
    val canPonder by derivedStateOf { tick.let { t.canPonder } }

    /** 加入者的次数用完了，已有的灵感还能看，但不能再换 */
    val noMoreIdeas by derivedStateOf { tick.let { (t as? GuestTable)?.guest?.ideas?.left == 0 } }
    val readySeats by derivedStateOf { tick.let { t.readySeats } }
    val stances by derivedStateOf { tick.let { t.stances } }
    val holder by derivedStateOf { tick.let { t.holder } }
    val readyTargets by derivedStateOf { tick.let { t.readyTargets } }
    val timer by derivedStateOf { tick.let { t.timer } }
    val ballots by derivedStateOf { tick.let { t.ballots } }
    val tables by derivedStateOf { tick.let { host?.library?.tables.orEmpty() } }

    /** 本机座位在这次投票里选了第几项 */
    fun castBy(voteId: String, seatId: String): Int? = tick.let { t.castBy(voteId, seatId) }
    val isSpectator by derivedStateOf { tick.let { t.isSpectator } }
    private var wasBusy = false

    /** 行动灵感只对当前局面有效，每次变化都要重新取 */
    fun ideas(seatId: String): List<String> = tick.let { t.ideasFor(seatId) }

    private var lastGateIds = emptySet<String>()
    private val offline by derivedStateOf { tick.let { t.offline } }
    private val denied by derivedStateOf { tick.let { (t as? GuestTable)?.guest?.takeIf { it.status == GuestStatus.Denied }?.reason } }

    private val opened = mutableStateListOf<String>()

    /** 几个人共用这台设备 */
    val shared by derivedStateOf { tick.let { t.shared } }

    /** 共用设备时现在是谁在看；空表示大家一起看 */
    private var reader by mutableStateOf("")

    /** 大家都知道的内容，共用设备时用它代替 view */
    val common by derivedStateOf { view.let { if (shared) t.publicView().state else it.state } }
    private var pushing by mutableStateOf<String?>(null)
    private var pushText by mutableStateOf("")
    private var count by mutableIntStateOf(200)
    private var stick by mutableStateOf(true)
    private var searching by mutableStateOf(false)
    private var searchQuery by mutableStateOf("")
    private var highlightedId by mutableStateOf<String?>(null)
    private var jumpToId by mutableStateOf<String?>(null)
    private var recapDays by mutableIntStateOf(0)
    private var recapDismissed by mutableStateOf(false)
    private val composer = Composer(this) { stick = true }
    private val sheet = SheetPanel(this)
    private val bagPanel = BagPanel(this)
    private val mapPanel = MapPanel(this)
    private val wallPanel = WallPanel(this)
    private val deskPanel = DeskPanel(this)
    private val journeyPanel = JourneyPanel(this)
    private val worldPanel = WorldPanel(this) { q ->
        searchQuery = q
        searching = true
        tab = "talk"
    }
    private val memoryPanel = MemoryPanel(this)
    private val notesPanel = NotesPanel(this)
    private val toolsPanel = host?.let { KpTools(this, it) }
    private val seatsPanel = host?.let { SeatsPanel(this, it) }
    private val modulePanel = host?.let { ModulePanel(this, it) }
    private val helperPanel = host?.let { HelperPanel(this, it) }
    private val voice = Reader(t, services)
    private val rolled = HashSet<String>()
    private val opening = t.view.state.lastSeq

    private class SideTab(val id: String, val label: String, val body: @Composable () -> Unit)

    private val isKp by derivedStateOf { tick.let { t.isKp } }

    private val side by derivedStateOf {
        buildList {
            if (isKp && toolsPanel != null) add(SideTab("tools", "主持") { toolsPanel.View() })
            add(SideTab("sheet", "角色") { sheet.View() })
            add(SideTab("map", "地图") { mapPanel.View() })
            add(SideTab("bag", "背包") { bagPanel.View() })
            add(SideTab("desk", "桌面") { deskPanel.View() })
            add(SideTab("journey", "行程") { journeyPanel.View() })
            add(SideTab("clues", "线索") { CluesPanel(this@PlayScreen) })
            add(SideTab("wall", "线索墙") { wallPanel.View() })
            add(SideTab("world", "人物地点") { worldPanel.View() })
            add(SideTab("memory", "记事") { memoryPanel.View() })
            add(SideTab("notes", "笔记") { notesPanel.View() })
            if (seatsPanel != null) add(SideTab("seats", "座位") { seatsPanel.View() })
            if (isKp && modulePanel != null && helperPanel != null) {
                add(SideTab("module", "模组") { modulePanel.View() })
                add(SideTab("helper", "助理") { helperPanel.View() })
            }
        }
    }
    private var tab by mutableStateOf("talk")

    /** 回到对话里的某一条。 */
    fun jumpTo(eventId: String) {
        val at = rows.indexOfFirst { it.event.id == eventId }
        if (at < 0) return
        if (at >= count) count = at + 50
        stick = false
        highlightedId = eventId
        jumpToId = eventId
        tab = "talk"
    }

    /** 从角色页打开某个座位的背包。 */
    fun openBag(seatId: String) {
        bagPanel.seat = seatId
        tab = "bag"
    }

    init {
        host?.let { h ->
            scope.launch {
                val prev = io { h.touchOpened() }
                recapDays = HostTable.daysSince(prev, System.currentTimeMillis())
            }
        }
        scope.launch {
            t.logChanges.collect { logTick++ }
        }
        scope.launch {
            Voice.init(app.getApplication(), services)
            t.changes.collect {
                tick++
                voice.update(t)
            }
        }
        scope.launch { t.notices.collect { app.say(it) } }
        // 需要玩家掷骰时，自动回到对话
        scope.launch {
            snapshotFlow { gates.map { it.id }.toSet() }.collect { now ->
                if (now.isNotEmpty()) tab = "talk"
                if (now.any { it !in lastGateIds } && !app.inForeground) app.notifyTurn(title, "需要你掷骰确认")
                lastGateIds = now
            }
        }
        scope.launch {
            snapshotFlow { busy }.collect { now ->
                if (now) app.requestNotifyPermission?.invoke()
                if (wasBusy && !now && !app.inForeground) {
                    app.notifyTurn(title, if (lastError != null) "生成出错，点开查看或重试" else "生成完成，轮到你了")
                }
                wasBusy = now
            }
        }
        scope.launch {
            snapshotFlow {
                val roomOpen = tick.let { host?.room != null }
                val seated = tick.let { host?.room?.seatedCount ?: 0 }
                val port = tick.let { host?.roomPort ?: 0 }
                Triple(busy || roomOpen, busy, Triple(progress?.phase, progress?.step, seated to port))
            }.collect { (active, isBusy, info) ->
                val (phase, step, roomMeta) = info
                val detail = when {
                    isBusy -> buildString {
                        if ((step ?: 0) > 1) append("第 $step 步 · ")
                        append(phase ?: "正在构思…")
                    }
                    active -> "房间已开启 · ${roomMeta.first} 人在线（端口 ${roomMeta.second}）"
                    else -> ""
                }
                app.setGenerating(active, title, detail)
            }
        }
    }

    override val title get() = common.scene?.title ?: t.title
    override val subtitle get() = common.scene?.let { s -> listOfNotNull(s.time, t.title).filter { it.isNotEmpty() }.joinToString(" · ") } ?: "尚未开场"
    override val messageGap: Dp get() = 52.dp
    override suspend fun canLeave(): Boolean = host?.room == null || app.confirm("离开并关闭房间？", "其他玩家会断开连接，进度已经保存。", "离开")
    override fun closed() {
        app.setGenerating(false)
        Voice.stop()
        Ambient.stop()
        composer.save()
        notesPanel.flush()
        t.close()
    }

    @Composable
    override fun Actions(row: RowScope) {
        host?.let { h ->
            val r = tick.let { h.room }
            IconBtn(Icons.Group, if (r != null) "房间 ${r.seatedCount} 人" else "开房") { app.open(RoomScreen(app, h, scope)) }
        }
        IconBtn(Icons.Search, "搜索") {
            searching = !searching
            if (searching) tab = "talk"
        }
        IconBtn(Icons.Flag, "结团") { app.open(EndScreen(app, this)) }
        MoreMenu(
            "更多",
            buildList {
                host?.let { h ->
                    add("局域网房间" to { app.open(RoomScreen(app, h, scope)) })
                    add("上次讲到" to { app.open(RecapScreen(app, h)) })
                    add("用量统计" to { app.open(UsageScreen(app, h)) })
                    add("本局设置" to { app.open(GameSettingsScreen(app, h)) })
                    add("前情摘要" to {
                        if (!t.isKp && !app.confirm("可能包含剧透", "前情摘要包含 KP 视角的信息，可能剧透模组内幕和隐藏线索。确定要查看吗？", "仍要查看")) return@to
                        app.open(SummaryScreen(app, h))
                    })
                    add("幕后" to {
                        if (!t.isKp && !app.confirm("可能包含剧透", "这里是主持人记下的后果和各方态度，可能剧透之后的发展。确定要查看吗？", "仍要查看")) return@to
                        app.open(BackstageScreen(app, h))
                    })
                }
                add("公共桌面" to { app.open(PublicScreen(app, t)) })
                add("导出记录" to { exportLog() })
            },
        )
    }

    private suspend fun exportLog() {
        var fmt = "md"
        var includePrivate = false
        val ok = app.confirm("导出记录", "默认不包含私密内容。网页文件可直接在浏览器里打开和打印。", "导出") {
            Segments(listOf("md" to "Markdown（.md）", "html" to "网页（.html）"), fmt) { fmt = it }
            CheckRow("包含私密内容", includePrivate, Modifier.fillMaxWidth()) { includePrivate = it }
        }
        if (!ok) return
        val v = view
        val ext = if (fmt == "html") "html" else "md"
        val text = if (fmt == "html") {
            com.aicoc.core.data.Transcript.toHtml(t.title, t.system, v.state.seats, v.log, includePrivate)
        } else {
            com.aicoc.core.data.Transcript.toMarkdown(t.title, t.system, v.state.seats, v.log, includePrivate)
        }
        if (app.saveFile("${t.title}.$ext", text.toByteArray(Charsets.UTF_8))) app.say("记录已导出")
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val wide = windowWidth() >= 840
        // 等待模型时不熄屏，否则系统可能断网
        Column(Modifier.fillMaxSize().padding(pad).then(if (busy) Modifier.keepScreenOn() else Modifier)) {
            Banner()
            if (wide) Row {
                Column(Modifier.weight(1f)) { Talk() }
                VerticalDivider()
                Column(Modifier.width(380.dp)) {
                    val active = if (tab == "talk" || side.none { it.id == tab }) side[0].id else tab
                    if (active != tab) tab = active
                    Tabs(side.map { it.id to it.label })
                    side.find { it.id == active }?.body?.invoke()
                }
            } else {
                val active = if (tab != "talk" && side.none { it.id == tab }) "talk" else tab
                if (active != tab) tab = active
                Tabs(listOf("talk" to "对话") + side.map { it.id to it.label })
                if (active == "talk") Talk() else side.find { it.id == active }?.body?.invoke()
            }
        }
    }

    @Composable
    private fun Tabs(tabs: List<Option>) = SecondaryScrollableTabRow(maxOf(0, tabs.indexOfFirst { it.first == tab }), edgePadding = 8.dp, containerColor = Color.Transparent, minTabWidth = 64.dp) {
        for ((id, label) in tabs) Tab(id == tab, { tab = id }, text = { Text(label) })
    }

    @Composable
    private fun Banner() {
        val h = host
        if (view.state.paused) Note(Modifier.padding(12.dp, 4.dp)) {
            Text("有人按了“暂停”。先歇一会儿，准备好了再继续，不用问是谁或为什么。")
            if (!isSpectator) Btn("继续", Look.Primary) { t.safety(SafetyKind.Resume) }
        }
        holder?.let { id ->
            val mine = id in t.mine
            Note(Modifier.padding(12.dp, 4.dp)) {
                Text(
                    when {
                        !mine -> "${view.state.seat(id)?.displayName.orEmpty()}喊了“等等”，先听听要说什么。"
                        view.state.seat(Seat.KP)?.control != Control.Ai -> "已经向 KP 示意，等你说完再继续。"
                        busy -> "主持人正在停下，已经开始的掷骰会先做完。你可以先说。"
                        else -> "主持人停下来了，请说。发出后会从这里接着讲。"
                    },
                )
                if (mine || t.isKp) Btn(if (mine) "没事，继续" else "知道了") { t.hold(if (mine) id else Seat.KP, false) }
            }
        }
        view.state.split?.let { split ->
            val here = view.state.focusGroup
            val mine = t.isKp || t.mine.any { here?.seats?.contains(it) == true }
            Note(Modifier.padding(12.dp, 4.dp)) {
                Text("分头行动　${Party.describe(split) { view.state.seat(it)?.displayName ?: it }}", style = MaterialTheme.typography.bodyMedium)
                Muted(if (mine) "镜头在${here?.title.orEmpty()}。这里发生的事另一边看不到。" else "${here?.title.orEmpty()}那边正在进行。你可以先写下打算，轮到你们时主持人会回应。")
            }
        }
        if (shared) Row(Modifier.fillMaxWidth().padding(16.dp, 0.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Muted("现在谁在看屏幕")
            ChipPick("现在谁在看屏幕", listOf("" to "大家一起看") + t.mine.map { it to (view.state.seat(it)?.displayName ?: it) }, reader) {
                reader = it
                opened.clear()
                searchQuery = ""
                searching = false
            }
        }
        // 倒计时在哪一页都看得见
        timer?.let { c -> if (tab != "desk") Row(Modifier.fillMaxWidth().padding(16.dp, 4.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Countdown(c, small = true) } }
        if (isSpectator) {
            Note(Modifier.padding(12.dp, 4.dp)) { Text("旁观中（仅看公开内容，不能操作）") }
        }
        if (h != null) {
            val joins = tick.let { h.joins.toList() }
            for (j in joins) {
                Note(Modifier.padding(12.dp, 4.dp)) {
                    Text("${j.name}（${j.address}）请求加入这一局。")
                    Buttons {
                        PlainBtn("同意", Look.Primary) { j.reply(true) }
                        PlainBtn("拒绝", Look.Text) { j.reply(false) }
                    }
                }
            }
        }
        if (h != null && !recapDismissed && recapDays >= 2 && view.log.isNotEmpty()) {
            Note(Modifier.padding(12.dp, 4.dp)) {
                Text("距离上次游玩已过 $recapDays 天，要看看“上次讲到”吗？")
                Buttons {
                    PlainBtn("查看回顾", Look.Primary) { app.open(RecapScreen(app, h)) }
                    PlainBtn("关闭", Look.Text) { recapDismissed = true }
                }
            }
        }
        val text = denied?.let { "已离开房间：$it" } ?: if (offline) "与房主断开了连接，正在重连…" else return
        Note(Modifier.padding(12.dp, 4.dp), LocalCoc.current.danger) { Text(text) }
    }

    @Composable
    private fun ColumnScope.Talk() {
        if (searching) {
            val hits = if (searchQuery.isBlank()) emptyList() else com.aicoc.core.data.Transcript.search(view.state.events, view.state.seats, searchQuery, shared, opened.toSet())
            Column(Modifier.fillMaxWidth().padding(12.dp, 6.dp), Arrangement.spacedBy(6.dp)) {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) {
                        Field("搜索记录", searchQuery, placeholder = "对话、线索、场景、手书…", max = 100) { searchQuery = it }
                    }
                    PlainBtn("关闭", Look.Text) { searching = false }
                }
                if (searchQuery.isNotBlank()) {
                    Muted("命中 ${hits.size} 条")
                    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 180.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(hits.take(30), { "hit-${it.eventId}" }) { hit ->
                            Tile(Modifier.clickable { jumpTo(hit.eventId) }) {
                                Muted("${hit.kind} · #${hit.seq}")
                                Text(hit.preview, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
            }
            HorizontalDivider()
        }
        // 打字时让出空间给对话
        val typing = WindowInsets.ime.getBottom(LocalDensity.current) > 0
        if (!typing) Party(view.state)
        HorizontalDivider()
        Log(Modifier.weight(1f))
        HorizontalDivider()
        composer.View()
    }

    // ---------- 队伍 ----------

    @Composable
    private fun Party(s: GameState) {
        if (s.investigators.isEmpty()) return
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(12.dp, 8.dp), Arrangement.spacedBy(8.dp)) {
            for (seat in s.investigators) {
                val c = seat.character!!
                val st = s.status.getValue(seat.id)
                val mine = t.isKp || seat.id in t.mine
                val me = talker(s, seat)
                Surface({
                    if (mine) {
                        sheet.seat = seat.id
                        tab = "sheet"
                    }
                }, Modifier.width(if (me == null) 196.dp else 260.dp), shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainerLow) {
                    Row(Modifier.padding(8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Avatar(c, 40.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(c.name, Modifier.weight(1f, false), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelLarge)
                                Muted(if (seat.control == Control.Ai) "AI" else seat.name)
                            }
                            Bar("生命", st.hp, c.derived.hpMax, LocalCoc.current.danger)
                            val r = c.rpg
                            when {
                                r == null -> Bar("理智", st.san, 99, MaterialTheme.colorScheme.primary)
                                // 联机时看不到队友的属性，也就没有幸运上限
                                c.system == RuleSystem.Cpred -> r.stats["幸运"]?.let { Bar("幸运", st.luck, it, MaterialTheme.colorScheme.primary) }
                                c.system == RuleSystem.Dnd5e -> Muted("护甲等级 ${r.armor}${st.rpg?.tempHp?.takeIf { it > 0 }?.let { "　临时生命 $it" }.orEmpty()}")
                            }
                            val flags = Prompts.flags(st)
                            if (flags.isNotEmpty()) Text(flags.joinToString(" · "), color = LocalCoc.current.danger, style = MaterialTheme.typography.labelSmall)
                        }
                        if (me != null) Btn("聊聊", Look.Text, modifier = Modifier.semantics { contentDescription = "找${seat.displayName}聊聊" }, enabled = !busy) { askTalk(this@PlayScreen, t, me, seat) }
                    }
                }
            }
        }
        s.combat?.let { f ->
            val sys = s.investigators.firstOrNull()?.character?.system ?: t.system
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(16.dp, 0.dp, 16.dp, 8.dp), Arrangement.spacedBy(12.dp)) {
                Strong("战斗 第 ${f.round} 轮")
                f.order.forEachIndexed { i, x ->
                    val detail = if (x.seatId == null) {
                        val parts = buildList {
                            val hp = x.hp
                            val hpMax = x.hpMax
                            val conds = x.conditions
                            if (t.isKp && hp != null && hpMax != null) add("生命 $hp/$hpMax")
                            if (t.isKp && x.armor != null) {
                                add(when (sys) {
                                    RuleSystem.Dnd5e -> "AC ${x.armor}"
                                    RuleSystem.Cpred -> if (x.headArmor != null && x.headArmor != x.armor) "SP ${x.armor}/头${x.headArmor}" else "SP ${x.armor}"
                                    else -> "护甲 ${x.armor}"
                                })
                            }
                            val inj = if (hp != null && hpMax != null && hpMax > 0) Rules.enemyInjury(hp, hpMax) else x.injury
                            if (!inj.isNullOrEmpty() && (t.isKp || inj != "未受伤")) add(inj)
                            if (!conds.isNullOrEmpty()) add(conds.joinToString("、") { com.aicoc.core.Status.formatCondition(it, x.conditionRounds) })
                        }
                        if (parts.isEmpty()) "" else "（${parts.joinToString("·")}）"
                    } else ""
                    Text("${if (i == f.turn) "▶ " else ""}${x.name}$detail", color = if (i == f.turn) LocalCoc.current.mark else MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
    }

    /** 本机谁可以找这名 AI 同伴聊天；现在不行时为空 */
    private fun talker(s: GameState, mate: Seat): Seat? = if (mate.control != Control.Ai || s.combat != null || s.events.isEmpty()) null
    else s.investigators.find { it.id in t.mine && s.together(it.id, mate.id) }

    @Composable
    private fun Bar(label: String, value: Int, max: Int, color: Color) {
        val part = if (max > 0) (value.toFloat() / max).coerceIn(0f, 1f) else 0f
        Text(
            "$label $value/$max",
            Modifier.fillMaxWidth().height(17.dp).clip(MaterialTheme.shapes.extraSmall).background(MaterialTheme.colorScheme.surfaceContainerHighest)
                .drawBehind { drawRect(color.copy(alpha = 0.35f), size = Size(size.width * part, size.height)) }.padding(horizontal = 6.dp),
            style = MaterialTheme.typography.labelSmall,
        )
    }

    // ---------- 对话 ----------

    private class Line(val event: GameEvent, val canPush: Boolean)

    private val rows by derivedStateOf {
        val events = view.state.events
        val lucked = HashSet<String>()
        val lastCheckId = HashMap<String, String>()
        val ids = HashSet<String>(events.size * 2)
        for (i in events.indices) {
            val ev = events[i]
            ids += ev.id
            if (ev is CheckEvent) {
                if ((ev.luckSpent ?: 0) > 0) lucked += ev.checkId
                lastCheckId[ev.checkId] = ev.id
            }
        }
        events.filter { e ->
            when (e) {
                is SummaryEvent, is AssistantEvent, is SeatEvent -> false
                is StatusEvent -> e.note.isNotEmpty()
                is StashEvent -> e.note.isNotEmpty()
                is MapEvent -> e.note != null
                is ClockEvent -> e.note.isNotEmpty()
                is WallEvent -> false
                is RulingNoteEvent -> e.fail.isNotEmpty()
                // 旧事重新带进来时不逐条显示
                is MemoryEvent -> !e.removed && e.memory.eventId in ids
                is ConsequenceEvent -> false
                is StandingEvent -> e.note.isNotEmpty()
                // 花费幸运后会再记一次，只显示后一次
                is CheckEvent -> (e.luckSpent ?: 0) > 0 || e.checkId !in lucked
                else -> true
            }
        }.map { e ->
            Line(
                e,
                e is CheckEvent && !busy && e.seatId != null && e.seatId != Seat.KP && e.seatId in t.mine && !e.final && !e.pushed && e.vis != Visibility.Kp && e.skillName != "幸运" &&
                    lastCheckId[e.checkId] == e.id && Rules.canPush(e.result),
            )
        }.asReversed()
    }

    /** 倒序排列：内容增长时天然贴着底部，不必每个字都滚动。 */
    @Composable
    private fun Log(modifier: Modifier) = Box(modifier.fillMaxWidth(), Alignment.TopCenter) {
        val list = rememberLazyListState()
        // 程序自己滚动时不算用户在翻看
        var following by remember { mutableStateOf(false) }
        LaunchedEffect(list) {
            snapshotFlow { (list.isScrollInProgress && !following) to (list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset < 120) }.collect { (moving, bottom) -> if (moving) stick = bottom }
        }
        val newest = rows.firstOrNull()?.event?.id
        LaunchedEffect(newest, gates.size, draft == null, busy, stick) {
            if (!stick) return@LaunchedEffect
            following = true
            try {
                list.scrollToItem(0)
            } finally {
                following = false
            }
        }
        val draft = draft?.takeIf { !it.private }
        val err = if (!busy) lastError else null
        LaunchedEffect(jumpToId, rows.size, count) {
            val target = jumpToId ?: return@LaunchedEffect
            val rowIdx = rows.indexOfFirst { it.event.id == target }
            if (rowIdx >= 0) {
                var offset = 0
                if (busy && draft == null && gates.isEmpty()) offset++
                if (err != null && host != null) offset++
                offset += gates.size
                if (draft != null) offset++
                following = true
                try {
                    list.scrollToItem(offset + rowIdx)
                } finally {
                    following = false
                }
            }
            jumpToId = null
        }
        var elapsed by remember { mutableIntStateOf(0) }
        val prog = progress
        LaunchedEffect(busy, prog?.startedAt) {
            if (!busy) {
                elapsed = 0
                return@LaunchedEffect
            }
            val start = prog?.startedAt?.takeIf { it > 0 } ?: System.currentTimeMillis()
            while (true) {
                elapsed = maxOf(0, ((System.currentTimeMillis() - start) / 1000).toInt())
                kotlinx.coroutines.delay(1000)
            }
        }
        LazyColumn(
            Modifier.widthIn(max = 760.dp).fillMaxSize(), list, PaddingValues(14.dp, 12.dp), reverseLayout = true,
            verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.Bottom),
        ) {
            if (busy && draft == null && gates.isEmpty()) item("wait") {
                val time = "${elapsed / 60}:%02d".format(elapsed % 60)
                val step = if ((prog?.step ?: 0) > 1) "第 ${prog!!.step} 步 · " else ""
                Loading("$step${prog?.phase ?: "正在构思"} · $time")
            }
            if (err != null && host != null) item("error") {
                Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.errorContainer, border = BorderStroke(2.dp, LocalCoc.current.danger)) {
                    Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(8.dp)) {
                        Text(if (err.model.isNullOrEmpty()) "生成失败" else "生成失败（${err.model}）", color = LocalCoc.current.danger, style = MaterialTheme.typography.titleMedium)
                        Text(err.message, style = MaterialTheme.typography.bodyMedium)
                        Buttons {
                            Btn("重试", Look.Primary, Icons.Refresh) { host.retry() }
                            PlainBtn("换模型", icon = Icons.Settings) { app.open(GameSettingsScreen(app, host)) }
                            PlainBtn("忽略", Look.Text) { host.dismissError() }
                        }
                    }
                }
            }
            items(gates, { it.id }) { g ->
                val name = view.state.seat(g.seatId)?.displayName.orEmpty()
                Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.primaryContainer, border = BorderStroke(2.dp, MaterialTheme.colorScheme.primary)) {
                    Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(8.dp)) {
                        Text("$name　${g.text}", style = MaterialTheme.typography.titleMedium)
                        Buttons {
                            if (g.kind == GateKind.Roll) PlainBtn("掷骰", Look.Primary, icon = Icons.Dice) { t.answer(g.id, true) }
                            else {
                                PlainBtn("花费 ${g.cost} 点幸运，改为成功", Look.Primary) { t.answer(g.id, true) }
                                PlainBtn("接受失败", Look.Outline) { t.answer(g.id, false) }
                            }
                        }
                    }
                }
            }
            if (draft != null) item("draft") {
                val speaker = if (draft.seatId == Seat.KP) null else view.state.seat(draft.seatId)?.displayName
                Tile(color = if (speaker == null) MaterialTheme.colorScheme.surfaceContainerLow else MaterialTheme.colorScheme.surfaceContainerHigh) {
                    if (speaker != null) Muted(speaker)
                    Rich(draft.text)
                }
            }
            items(rows.take(count), { it.event.id }) { Entry(it) }
            if (rows.size > count) item("more") { PlainBtn("显示更早的记录", Look.Text) { count += 200 } }
            if (rows.isEmpty() && draft == null && !busy && err == null) item("empty") {
                when {
                    t.isKp -> Empty("由你开场。可以在下方直接叙述，或用“主持”页设置场景。")
                    host == null -> Empty("等待开场。")
                    else -> Empty("一切就绪。") { Btn("开始故事", Look.Primary, Icons.Play) { t.advance() } }
                }
            }
        }
        if (!stick) SmallExtendedFloatingActionButton({ stick = true }, Modifier.align(Alignment.BottomCenter).padding(12.dp)) { Text("回到最新") }
    }

    private fun quoted(s: String) = "“${s.trim('“', '”', '"', '「', '」')}”"

    @Composable
    private fun Entry(row: Line) {
        val ev = row.event
        val s = view.state
        fun who(id: String) = s.seat(id)?.displayName ?: id
        val seats = (ev.vis as? Visibility.Seats)?.seats
        val only = seats.orEmpty().joinToString("、", transform = ::who)
        // 共用屏幕时，私密内容要由本人点开。每个本机角色都看得到的不用遮
        val hidden = shared && seats != null && !t.mine.all { ev.vis.canSee(it) } && !(reader.isNotEmpty() && ev.vis.canSee(reader))
        if (hidden && ev.id !in opened) {
            Note {
                Text("有一条只给 $only 的内容")
                PlainBtn("我是本人，查看") { opened += ev.id }
            }
            return
        }
        var menu by remember { mutableStateOf(false) }
        val copyText = com.aicoc.core.data.Transcript.plain(ev, s.seats)
        val isHit = highlightedId == ev.id
        Surface(
            Modifier.fillMaxWidth().combinedClickable(onLongClickLabel = "操作", onLongClick = { menu = true }) {},
            color = Color.Transparent,
            shape = MaterialTheme.shapes.medium,
            border = if (isHit) BorderStroke(2.dp, LocalCoc.current.mark) else null,
        ) {
            Column(Modifier.padding(if (isHit) 4.dp else 0.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                val animateRoll = remember(ev.id) {
                    ev.seq > opening && ev.vis == Visibility.Public &&
                        (ev is RollEvent || (ev is CheckEvent && ev.luckSpent == null) || ev is TestEvent) &&
                        rolled.add(ev.id)
                }
                val maxDie = if (ev is CheckEvent) 100 else if (ev is RollEvent) maxOf(6, ev.result.total) else 20
                DiceRollAnim(animateRoll, services.prefs.value.calm, maxDie) {
                    EventBody(row, s, ::who)
                }
                if (ev.vis != Visibility.Public && ev !is MapEvent) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(if (seats == null) "仅 KP 可见" else "仅 $only 可见", color = LocalCoc.current.mark, style = MaterialTheme.typography.labelMedium)
                    if (hidden) PlainBtn("收起", Look.Text) { opened -= ev.id }
                }
            }
            DropdownMenu(menu, { menu = false }) {
                if (copyText.isNotEmpty()) DropdownMenuItem({ Text("复制文字") }, {
                    menu = false
                    app.copyText(copyText)
                    app.say("已复制")
                })
                // 只有自己这边知道的见闻，可以决定告诉大家
                val tellers = if (t.isSpectator || !(ev is ClueEvent || ev is HandoutEvent || (ev is MessageEvent && ev.channel != Channel.Ooc))) emptyList() else t.mine.filter { it != Seat.KP && it in seats.orEmpty() }
                if (tellers.isNotEmpty()) DropdownMenuItem({ Text("告诉大家") }, {
                    menu = false
                    task {
                        val text = if (s.split == null) "其他人会看到这条内容，说出去就收不回来了。" else "身边的人会看到这条内容，说出去就收不回来了。"
                        if (app.confirm("告诉大家？", text, "告诉大家")) t.share(tellers.find { it == reader } ?: tellers[0], ev.id)
                    }
                })
                if (host != null) DropdownMenuItem({ Text("从这里分支") }, {
                    menu = false
                    task {
                        var bName = "${host.title}（分支）".take(60)
                        if (!app.confirm("从这里分支存档", "将复制截止到第 ${ev.seq} 条记录的内容为新存档，原存档完全保留。", "创建分支") {
                                Field("新存档名称", bName, max = 60) { bName = it }
                            }
                        ) return@task
                        val created = io { host.branch(ev.seq, bName) }
                        if (app.confirm("已创建分支“${created.title}”", "是否立即切换到新分支继续游玩？", "立即打开")) {
                            val next = HostTable.open(services, created.id)
                            app.replace(PlayScreen(app, next))
                        }
                    }
                })
                if (host != null) DropdownMenuItem({ Text("撤回到这里之前") }, {
                    menu = false
                    val own = (ev as? MessageEvent)?.takeIf { it.by in t.mine }
                    task {
                        if (!app.confirm("撤回到这里之前？", "这一条以及之后的所有内容都会作废，包括掷骰和伤害。${if (own == null) "" else "你的原文会放回输入框，可以改了再发。"}", "撤回", true)) return@task
                        host.session.retractFrom(ev.seq)
                        if (own != null) composer.takeBack(own)
                    }
                })
            }
        }
    }

    @Composable
    private fun EventBody(row: Line, s: GameState, who: (String) -> String) {
        val c = MaterialTheme.colorScheme
        when (val e = row.event) {
            is MessageEvent -> when (e.channel) {
                Channel.Narration -> Tile(color = c.surfaceContainerLow) { Rich(e.text) }
                Channel.Npc -> Note {
                    Muted(e.speaker)
                    Rich(quoted(e.text))
                }
                Channel.Ooc -> Text("${e.speaker}（场外）：${e.text}", color = c.onSurfaceVariant, style = MaterialTheme.typography.bodySmall.story())
                else -> Tile(color = if (e.by in t.mine) lerp(c.surfaceContainerLow, c.primary, 0.16f) else c.surfaceContainerHigh) {
                    Muted(e.speaker)
                    Rich(if (e.channel == Channel.Say) quoted(e.text) else e.text)
                }
            }
            is RollEvent -> Small("${e.label}：${e.result.expr} = ${e.result.total}${if (e.result.groups.any { it.rolls.size > 1 }) "　[${e.result.groups.flatMap { it.rolls }.joinToString(", ")}]" else ""}")
            is CheckEvent -> CheckCard(e, row.canPush)
            is TestEvent -> {
                val r = e.result
                val plain = r.outcome == Outcome.None
                ResultCard(if (plain) "${r.total}" else RpgRules.name(r.outcome), r.success || plain, r.outcome == Outcome.Critical || r.outcome == Outcome.Fumble) {
                    Strong("${e.name}　${e.skillName}")
                    e.reason?.takeIf { it.isNotEmpty() }?.let { Muted(it) }
                    Text(listOf(RpgRules.formula(r), RpgRules.goal(r)).filter { it.isNotEmpty() }.joinToString("　"), fontWeight = FontWeight.Medium)
                    if (r.parts.isNotEmpty()) Muted(r.parts)
                }
            }
            is SanEvent -> {
                val r = e.result
                ResultCard(if (r.permanent) "永久疯狂" else if (r.fumble) "大失败" else if (r.success) "稳住" else "动摇", r.success, r.fumble || r.permanent) {
                    Strong("${who(e.seatId)}　理智检定")
                    if (e.reason.isNotEmpty()) Muted(e.reason)
                    Text("${r.roll.value} / ${r.before}　损失 ${r.loss}")
                }
            }
            is StatusEvent -> Small("${who(e.seatId)}：${e.note}")
            is StashEvent -> Small("公共物品：${e.note}")
            is MapEvent -> Small(e.note.orEmpty())
            is ClockEvent -> Small(e.note)
            is DrawEvent -> if (e.text.isEmpty()) Small(Desk.text(e)) else Column(Modifier.padding(4.dp, 2.dp)) {
                Muted("${e.title}　${e.roll?.let { "${it.expr} = ${it.total}" } ?: "剩 ${e.left} 张${if (e.shuffled) "，刚重新洗过" else ""}"}")
                Strong(e.text)
            }
            is SafetyEvent -> Small(when (e.kind) {
                SafetyKind.Pause -> "安全牌：暂停"
                SafetyKind.Resume -> "继续游戏"
                SafetyKind.Skip -> "安全牌：跳过这一段"
                SafetyKind.Soften -> "安全牌：淡化这一段"
            })
            is VoteEvent -> Small(Desk.text(e))
            is RulingEvent -> RulingCard(e, s)
            is RulingNoteEvent -> Small("失败的后果：${e.fail}")
            is RulingAnswerEvent -> Small("${who(e.seatId)}${Rulings.text(e, who)}")
            is SplitEvent -> Small(e.note)
            is StandingEvent -> Small(e.note)
            is PropEvent, is BoostEvent, is com.aicoc.core.TimeEvent, is com.aicoc.core.TravelEvent, is com.aicoc.core.DowntimeEvent, is com.aicoc.core.BaseEvent -> Small(com.aicoc.core.data.Transcript.plain(e, s.seats))
            is MemoryEvent -> Small("记住了　${Memories.line(e.memory)}")
            is HouseRuleEvent -> Small("${if (e.removed) "不再使用的桌规" else "桌规"}：${e.text}")
            is ClueEvent -> Note {
                Strong("发现线索　${e.title}")
                Story(e.text)
            }
            is HandoutEvent -> Note {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Strong("手书　${e.title}", Modifier.weight(1f))
                    PlainBtn("查看大图", Look.Text, icon = Icons.Image) { app.open(HandoutViewScreen(app, e)) }
                }
                val bmp = remember(e.image) { decodeAvatar(e.image)?.asImageBitmap() }
                if (bmp != null) {
                    Image(
                        bmp, e.title,
                        Modifier.fillMaxWidth().heightIn(max = 220.dp).clickable { app.open(HandoutViewScreen(app, e)) },
                        contentScale = ContentScale.Fit,
                    )
                }
                if (e.caption.isNotEmpty()) Story(e.caption, style = MaterialTheme.typography.bodyMedium)
            }
            is SceneEvent -> Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
                HorizontalDivider()
                Text(e.title, Modifier.padding(top = 6.dp), textAlign = TextAlign.Center, style = MaterialTheme.typography.titleLargeEmphasized)
                e.time?.takeIf { it.isNotEmpty() }?.let { Muted(it) }
                if (e.description.isNotEmpty()) Story(e.description, align = TextAlign.Center)
                HorizontalDivider(Modifier.padding(top = 6.dp))
            }
            is CombatEvent -> {
                val note = e.note
                Small(if (!note.isNullOrEmpty()) note else e.combat?.let { "战斗第 ${it.round} 轮，轮到 ${it.order[it.turn].name}" } ?: "战斗结束")
            }
            else -> Unit
        }
    }

    @Composable
    private fun Small(text: String) = Text(text, Modifier.fillMaxWidth().padding(4.dp, 2.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)

    /** 主持人对一个打算的说明。轮到本人决定时才有按钮。 */
    @Composable
    private fun RulingCard(e: RulingEvent, s: GameState) {
        val name = s.seat(e.seatId)?.displayName.orEmpty()
        val open = e in s.rulings
        val mine = open && e.seatId in t.mine
        val c = MaterialTheme.colorScheme
        Surface(shape = MaterialTheme.shapes.large, color = if (mine) c.primaryContainer else c.surfaceContainerLow, border = BorderStroke(if (mine) 2.dp else 1.dp, if (open) c.primary else c.outlineVariant)) {
            Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(6.dp)) {
                Text("${name}的打算　${e.goal}", style = MaterialTheme.typography.titleMedium)
                if (e.check.isEmpty()) Muted("不用掷骰") else Text("检定：${e.check}")
                if (e.risk.isNotEmpty()) Text("可能的代价：${e.risk}")
                if (mine) {
                    val others = s.investigators.filter { it.id != e.seatId && s.together(e.seatId, it.id) }
                    Buttons {
                        Btn("照做", Look.Primary, enabled = !busy) { t.answerRuling(e.seatId, e.rulingId, RulingChoice.Do) }
                        if (others.isNotEmpty()) HelperButton(others, !busy) { task { t.answerRuling(e.seatId, e.rulingId, RulingChoice.Help, it) } }
                        Btn("不做了", Look.Text, enabled = !busy) { t.answerRuling(e.seatId, e.rulingId, RulingChoice.Drop) }
                    }
                    Muted("也可以在下面写别的行动，直接改主意。")
                } else if (open) Muted("等待${name}决定")
                if (host != null && !open) Btn("记成桌规", Look.Text) {
                    askHouseRule(app, host, null, "${e.goal}：${e.check.ifEmpty { "不用掷骰" }}${if (e.risk.isEmpty()) "" else "，代价是${e.risk}"}")
                }
            }
        }
    }

    /** @param solid 大成功与大失败用实底，一眼能看出来 */
    @Composable
    private fun ResultCard(verdict: String, good: Boolean, solid: Boolean, below: @Composable () -> Unit = {}, body: @Composable () -> Unit) {
        val x = LocalCoc.current
        val color = if (good) x.good else x.danger
        Tile(color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { body() }
                Surface(Modifier.rotate(if (x.tilt) -5f else 0f), if (x.tilt) MaterialTheme.shapes.extraSmall else MaterialTheme.shapes.medium, if (solid) color else Color.Transparent, border = BorderStroke(2.dp, color)) {
                    Text(verdict, Modifier.widthIn(max = 120.dp).padding(10.dp, 4.dp), if (solid) MaterialTheme.colorScheme.surfaceContainerLow else color, style = MaterialTheme.typography.titleMediumEmphasized, textAlign = TextAlign.Center)
                }
            }
            below()
        }
    }

    @Composable
    private fun CheckCard(e: CheckEvent, canPush: Boolean) {
        val r = e.result
        val miss = !r.success && r.level != Level.Fail && r.level != Level.Fumble
        ResultCard(if (miss) "${Rules.name(r.level)}，未达难度" else Rules.name(r.level), r.success, r.level == Level.Critical || r.level == Level.Fumble, below = {
            if (canPush && pushing != e.id) PlainBtn("孤注一掷", Look.Outline) {
                pushing = e.id
                pushText = ""
            } else if (canPush) {
                Field("如何孤注一掷", pushText, placeholder = "你打算怎样豁出去？失败的后果会更严重", max = 500, lines = 2) { pushText = it }
                Buttons {
                    Btn("重掷", Look.Danger) {
                        if (pushText.isBlank()) throw CocException("请先写明你打算怎样豁出去")
                        pushing = null
                        t.push(e.checkId, pushText)
                    }
                    PlainBtn("算了", Look.Text) { pushing = null }
                }
            }
        }) {
            Strong("${e.name}　${if (e.pushed) "孤注一掷 " else ""}${e.skillName}")
            e.reason?.takeIf { it.isNotEmpty() }?.let { Muted(it) }
            Text(buildString {
                append("${r.roll.value} / ${r.target}")
                if (r.difficulty != Difficulty.Regular) append("（${Rules.name(r.difficulty)}）")
                if (r.roll.bonus != 0) append("　${if (r.roll.bonus > 0) "奖励" else "惩罚"}骰 ${r.roll.tens.joinToString("·") { "${it * 10}" }}")
                if ((e.luckSpent ?: 0) > 0) append("　幸运 −${e.luckSpent}")
            }, fontWeight = FontWeight.Medium)
        }
    }
}
