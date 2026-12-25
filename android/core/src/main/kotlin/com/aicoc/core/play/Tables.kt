package com.aicoc.core.play

import com.aicoc.core.*
import com.aicoc.core.data.Game
import com.aicoc.core.data.Store
import com.aicoc.core.engine.Draft
import com.aicoc.core.engine.Gates
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Role
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.ChatResult
import com.aicoc.core.llm.LlmClient
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.SecretStore
import com.aicoc.core.net.AdvanceMsg
import com.aicoc.core.net.CheckExtra
import com.aicoc.core.net.CheckMsg
import com.aicoc.core.net.GateInfo
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.PushMsg
import com.aicoc.core.net.RollMsg
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.SayMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient

@Serializable
enum class ThemeName {
    @SerialName("archive") Archive,
    @SerialName("mythos") Mythos,
    @SerialName("plain") Plain,
}

@Serializable
enum class ThemeMode {
    @SerialName("auto") Auto,
    @SerialName("light") Light,
    @SerialName("dark") Dark,
}

/**
 * @param manualRoll 真人检定时由玩家自己点骰子
 * @param autoMates AI 队友在玩家之后自动行动
 * @param models 键为 kp、player、summary
 * @param uiFont 界面字体，空值跟随主题。各平台写法不同，找不到时用默认字体
 * @param textFont 叙述、对白、线索与正文的字体，空值与界面相同
 * @param autoUpdate 启动时检查新版本，每天最多一次
 */
@Serializable
data class Prefs(
    val theme: ThemeName = ThemeName.Archive,
    val mode: ThemeMode = ThemeMode.Auto,
    val scale: Double = 1.0,
    val manualRoll: Boolean = true,
    val autoMates: Boolean = true,
    val models: Map<String, String> = emptyMap(),
    val uiFont: String = "",
    val textFont: String = "",
    val autoUpdate: Boolean = true,
)

/** 界面共用的服务：存储、密钥、模型与偏好。 */
class Services(val store: Store, val secrets: SecretStore, val http: OkHttpClient, val llm: LlmClient) {
    private val prefsNow = MutableStateFlow(store.setting<Prefs>("prefs") ?: Prefs())
    val prefs: StateFlow<Prefs> = prefsNow

    fun setPrefs(p: Prefs) {
        prefsNow.value = p
        store.setSetting("prefs", p)
    }

    suspend fun profileFor(role: Role, game: Game? = null): LlmProfile = withContext(Dispatchers.IO) {
        val models = prefs.value.models
        val id = game?.models?.get(role.key) ?: models[role.key] ?: game?.models?.get(Role.Kp.key) ?: models[Role.Kp.key]
        id?.let(store::profile) ?: store.profiles().firstOrNull() ?: throw CocException("还没有配置模型。请先到“设置”里添加一个 LLM 接口")
    }

    suspend fun chat(role: Role, r: ChatRequest, game: Game? = null, onText: (String) -> Unit = {}): ChatResult = llm.chat(profileFor(role, game), r, onText)
}

class View(val log: List<GameEvent>, val state: GameState)

/**
 * 输入框里还没发出的内容，按存档留在本机，下次打开时放回。不进备份，也不发给别人。
 *
 * @param seat 发言角色
 * @param to KP 发言给谁看：public、kp 或座位编号
 * @param room 加入别人的房间时，是哪一个房间
 */
@Serializable
data class Unsent(val text: String, val seat: String = "", val mode: Channel? = null, val to: String = "public", val npc: String = "", val secret: Boolean = false, val room: String? = null)

/** 跑团界面只认这个类型，不区分自己是房主还是加入者。 */
abstract class Table {
    private var cached: View? = null
    private val version = MutableStateFlow(0)
    private val messages = MutableSharedFlow<String>(extraBufferCapacity = 16)

    /** 每次有变化时递增，界面据此刷新 */
    val changes: StateFlow<Int> = version

    /** 需要提示用户的消息 */
    val notices: SharedFlow<String> = messages

    var draft: Draft? = null
        protected set
    abstract val gates: List<GateInfo>
    abstract val title: String
    abstract val system: RuleSystem

    /** 规则书给出的检定骰；没有时为空 */
    abstract val defaultCheck: CheckExtra?

    /** 本机控制的座位 */
    abstract val mine: List<String>
    abstract val busy: Boolean
    open val offline: Boolean get() = false
    val isKp: Boolean get() = Seat.KP in mine
    /** 结算时用来认出这一局：第一条事件的编号。改名、导入到别的设备都不变，加入者也看得到。 */
    val settleKey: String get() = view.log.firstOrNull()?.id.orEmpty()

    /** 输入框里还没发出的内容；没有时为空 */
    abstract var unsent: Unsent?

    /** 本机可见的日志与由它推出的状态 */
    val view: View get() = cached ?: makeView().also { cached = it }
    protected abstract fun makeView(): View

    protected fun bump(logChanged: Boolean = true) {
        if (logChanged) cached = null
        version.value++
    }

    protected fun notify(text: String) {
        messages.tryEmit(text)
    }

    abstract suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean)
    abstract suspend fun check(seatId: String, skill: String, extra: CheckExtra? = null)
    abstract suspend fun roll(expr: String)
    abstract suspend fun push(checkId: String, how: String)
    abstract suspend fun advance()
    abstract fun answer(gateId: String, ok: Boolean)
    abstract fun close()
}

/** 本机主持（AI 或真人 KP）的一局。手机目前不能开房，局域网座位按离线处理。 */
class HostTable private constructor(private val s: Services, val game: Game, val library: Library, log: List<GameEvent>) : Table(), Gates {
    private val waiting = mutableListOf<Pair<GateInfo, CompletableDeferred<Boolean>>>()
    private val limits = mutableMapOf<Role, Limits>()
    private var working = false

    val session = Session(
        SessionOptions(
            seats = game.seats, log = log, library = library, house = game.house, gates = this,
            append = { items, by -> withContext(Dispatchers.IO) { s.store.append(game.id, items, by) } },
            chat = { role, r, onText -> s.chat(role, r, game, onText) },
            limits = { limits[it] ?: Limits(32000, 4000) },
            onChanged = { bump() },
            onDraft = {
                draft = it
                bump(logChanged = false)
            },
            system = game.system,
        ),
    )

    companion object {
        suspend fun open(s: Services, gameId: String): HostTable = withContext(Dispatchers.IO) {
            val game = s.store.game(gameId) ?: throw CocException("找不到这个存档")
            HostTable(s, game, Library(game.moduleId?.let(s.store::book), game.bookIds.mapNotNull(s.store::book)), s.store.log(gameId))
        }
    }

    override val title: String get() = game.title
    override val system: RuleSystem get() = game.system
    override val defaultCheck: CheckExtra? get() = if (system == RuleSystem.Custom) library.check?.let { CheckExtra(dice = it.dice, low = it.low) } else null
    override val busy: Boolean get() = working || session.busy
    override val gates: List<GateInfo> get() = waiting.map { it.first }
    override val mine: List<String> get() = session.state.seats.filter { it.control == Control.Local }.map { it.id }

    override var unsent: Unsent?
        get() = s.store.setting<Unsent>("unsent:${game.id}")
        set(v) = if (v == null) s.store.removeSetting("unsent:${game.id}") else s.store.setSetting("unsent:${game.id}", v)

    override fun makeView(): View {
        val log = session.log
        val mine = mine
        if (Seat.KP in mine) return View(log, session.state)
        // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层
        val seen = mine.ifEmpty { listOf("-") }.flatMapTo(HashSet()) { id -> GameLog.visible(log, id).map { it.seq } }
        val visible = log.filter { it.seq in seen }
        return View(visible, GameLog.replay(game.seats, visible))
    }

    // ---------- 掷骰等待 ----------

    private suspend fun gate(seat: Seat, kind: GateKind, text: String, cost: Int? = null): Boolean {
        if (seat.control != Control.Local || !s.prefs.value.manualRoll) return kind == GateKind.Roll
        val entry = GateInfo(newId(), seat.id, kind, text, cost) to CompletableDeferred<Boolean>()
        waiting += entry
        bump(logChanged = false)
        try {
            return entry.second.await()
        } finally {
            waiting -= entry
            bump(logChanged = false)
        }
    }

    override suspend fun confirmRoll(seat: Seat, what: String) {
        gate(seat, GateKind.Roll, what)
    }

    override suspend fun offerLuck(seat: Seat, result: CheckResult, cost: Int): Boolean = gate(seat, GateKind.Luck, "掷出 ${result.roll.value}，差 $cost 点", cost)

    override fun answer(gateId: String, ok: Boolean) {
        waiting.find { it.first.id == gateId }?.second?.complete(ok)
    }

    // ---------- 操作 ----------

    private val aiKp: Boolean get() = session.state.seat(Seat.KP)?.control == Control.Ai

    /** 只有一名真人玩家时，发言后自动推进；多人则由大家说完再点“KP 继续”。 */
    private val autoRun: Boolean get() = aiKp && !busy && session.state.investigators.count { it.control != Control.Ai } == 1

    /** 占用整桌直到完成，期间其他人不能推进。 */
    private suspend fun work(run: suspend () -> Unit) {
        if (busy) throw CocException("上一轮还在进行中")
        working = true
        bump(logChanged = false)
        try {
            for (role in Role.entries) limits[role] = s.profileFor(role, game).let { Limits(it.contextTokens, minOf(it.maxTokens, it.contextTokens / 3)) }
            run()
        } finally {
            working = false
            bump(logChanged = false)
        }
    }

    /** AI KP 推进：先让 AI 队友行动，再由 KP 回应。 */
    private suspend fun run(ooc: Boolean = false) = work {
        val messages = session.state.events.filterIsInstance<MessageEvent>()
        val lastKp = messages.lastOrNull { it.by == Seat.KP }?.seq ?: 0
        val spoke = messages.filter { it.seq > lastKp }.map { it.by }.toSet()
        if (!ooc && lastKp > 0 && spoke.isNotEmpty() && s.prefs.value.autoMates) for (m in mates) if (m.id !in spoke) session.playerTurn(m.id)
        if (session.kpTurn(if (ooc) "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" else null)) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
    }

    /** 目前能行动的 AI 调查员 */
    val mates: List<Seat>
        get() = session.state.let { st -> st.investigators.filter { it.control == Control.Ai && st.status.getValue(it.id).let { x -> x.life == LifeState.Ok && x.sanity != Sanity.Permanent } } }

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean) {
        session.say(seatId, channel, text, secret)
        if (autoRun) run(channel == Channel.Ooc)
    }

    override suspend fun advance() = if (aiKp) run() else work { for (m in mates) session.playerTurn(m.id) }
    suspend fun mateTurn(seatId: String) = work { session.playerTurn(seatId) }
    suspend fun ask(question: String) = work { session.ask(question) }
    fun stop() = session.stop()

    /** 丢弃 KP 最近一轮，重新生成。 */
    suspend fun regenerate() {
        if (busy) throw CocException("上一轮还在进行中")
        val events = session.state.events
        val last = events.lastOrNull { it.by != Seat.KP }?.seq ?: 0
        events.firstOrNull { it.seq > last && it !is SeatEvent }?.let { session.retractFrom(it.seq) }
        work { session.kpTurn() }
    }

    override suspend fun check(seatId: String, skill: String, extra: CheckExtra?) {
        val coc = system == RuleSystem.Coc7
        session.act("request_check", buildJsonObject {
            put(if (coc) "investigator" else "character", seatId)
            put(if (coc) "skill" else "name", skill)
            put("reason", "主动检定")
            if (coc || extra == null) return@buildJsonObject
            if (extra.advantage != 0) put("advantage", extra.advantage)
            if (extra.luck > 0) put("luck", extra.luck)
            if (!extra.dice.isNullOrEmpty()) {
                put("dice", extra.dice)
                put("compare", if (extra.low) "at_most" else "at_least")
            }
        })
    }

    override suspend fun roll(expr: String) {
        session.act("roll_dice", buildJsonObject {
            put("expr", expr)
            put("label", "自由掷骰")
        })
    }

    override suspend fun push(checkId: String, how: String) {
        session.push(checkId, how)
        if (autoRun) run()
    }

    override fun close() = stop()
}

/** 加入别人的房间。 */
class GuestTable(private val s: Services, info: JoinInfo, scope: CoroutineScope, retryMs: Long = 1000) : Table() {
    val guest: RoomGuest = RoomGuest(info, s.http, scope, retryMs, ::notify, { s.store.setSetting("lastRoom", info.copy(token = it)) }) { refresh() }

    // 回调只在协程里触发，那时 guest 已经赋值
    private fun refresh() {
        draft = guest.draft
        // 流式文字变化很频繁，日志没变时不重新推算状态
        val changed = seen?.first !== guest.log || seen?.second !== guest.seats
        seen = guest.log to guest.seats
        bump(changed)
    }

    private var seen: Pair<List<GameEvent>, List<Seat>>? = null

    override val title: String get() = guest.title
    override val system: RuleSystem get() = guest.system
    override val defaultCheck: CheckExtra? get() = guest.check
    override val mine: List<String> get() = listOf(guest.seatId)
    override val busy: Boolean get() = guest.busy
    override val offline: Boolean get() = guest.status == GuestStatus.Offline
    override val gates: List<GateInfo> get() = guest.gates
    private val room = "${info.host}:${info.port}/${info.code}"

    /** 只留最近一个房间的 */
    override var unsent: Unsent?
        get() = s.store.setting<Unsent>("unsent:guest")?.takeIf { it.room == room }
        set(v) = if (v == null) s.store.removeSetting("unsent:guest") else s.store.setSetting("unsent:guest", v.copy(room = room))

    override fun makeView() = View(guest.log, GameLog.replay(guest.seats, guest.log))

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean) = guest.act(SayMsg(channel, text, secret))
    override suspend fun check(seatId: String, skill: String, extra: CheckExtra?) = guest.act(CheckMsg(skill, extra))
    override suspend fun roll(expr: String) = guest.act(RollMsg(expr))
    override suspend fun push(checkId: String, how: String) = guest.act(PushMsg(checkId, how))
    override suspend fun advance() = guest.act(AdvanceMsg)
    override fun answer(gateId: String, ok: Boolean) = guest.answer(gateId, ok)
    override fun close() = guest.close()
}
