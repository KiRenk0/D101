package com.aicoc.core.play

import com.aicoc.core.*
import com.aicoc.core.data.Campaign
import com.aicoc.core.data.CampaignDraft
import com.aicoc.core.data.Game
import com.aicoc.core.data.Store
import com.aicoc.core.data.WorldDirectory
import com.aicoc.core.data.WorldNotes
import com.aicoc.core.engine.Draft
import com.aicoc.core.engine.Gates
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.engine.Role
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.engine.TurnProgress
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.ChatResult
import com.aicoc.core.llm.LlmClient
import com.aicoc.core.llm.LlmErrorKind
import com.aicoc.core.llm.LlmException
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.SecretStore
import com.aicoc.core.llm.TokenUsage
import com.aicoc.core.net.AdvanceMsg
import com.aicoc.core.net.BallotMsg
import com.aicoc.core.net.BallotsMsg
import com.aicoc.core.net.BeaconInfo
import com.aicoc.core.net.CheckExtra
import com.aicoc.core.net.CheckMsg
import com.aicoc.core.net.Discovery
import com.aicoc.core.net.GateInfo
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.ItemMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.PointMsg
import com.aicoc.core.net.PushMsg
import com.aicoc.core.net.RollMsg
import com.aicoc.core.net.RoomBeacon
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.RoomHost
import com.aicoc.core.net.RoomHostOptions
import com.aicoc.core.net.RoomSave
import com.aicoc.core.net.RoomServer
import com.aicoc.core.net.SafetyMsg
import com.aicoc.core.net.SayMsg
import com.aicoc.core.net.TimerMsg
import com.aicoc.core.net.TokenMsg
import com.aicoc.core.net.WallMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.security.SecureRandom
import kotlinx.coroutines.delay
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
 * @param models 键为 kp、player、summary、vision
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

    /** 把地图画成带坐标的图片，由界面提供 */
    var drawPicture: (suspend (MapState) -> String?)? = null

    fun setPrefs(p: Prefs) {
        prefsNow.value = p
        store.setSetting("prefs", p)
    }

    suspend fun profileFor(role: Role, game: Game? = null): LlmProfile = withContext(Dispatchers.IO) {
        val models = prefs.value.models
        val id = game?.models?.get(role.key) ?: models[role.key] ?: game?.models?.get(Role.Kp.key) ?: models[Role.Kp.key]
        id?.let(store::profile) ?: store.profiles().firstOrNull() ?: throw CocException("还没有配置模型。请先到“设置”里添加一个 LLM 接口")
    }

    suspend fun fallbackProfile(primary: LlmProfile, game: Game? = null): LlmProfile? = withContext(Dispatchers.IO) {
        val id = game?.models?.get("fallback") ?: prefs.value.models["fallback"]
        if (id.isNullOrEmpty() || id == primary.id) null else store.profile(id)
    }

    suspend fun chat(role: Role, r: ChatRequest, game: Game? = null, onText: (String) -> Unit = {}): ChatResult =
        chatTracked(role, r, game, onText, {}, { _, _, _ -> }, { _, _ -> })

    /** 支持思考回调、备用接口自动切换与用量回调的请求。 */
    suspend fun chatTracked(
        role: Role,
        r: ChatRequest,
        game: Game?,
        onText: (String) -> Unit,
        onThinking: () -> Unit,
        onFallback: (LlmProfile, LlmProfile, LlmException) -> Unit,
        onUsed: (LlmProfile, TokenUsage?) -> Unit,
    ): ChatResult {
        val primary = profileFor(role, game)
        val fallback = fallbackProfile(primary, game)
        var emitted = false
        try {
            val res = llm.chat(primary, r, onThinking = onThinking) {
                emitted = true
                onText(it)
            }
            onUsed(primary, res.usage)
            return res
        } catch (e: LlmException) {
            val retryable = e.kind == LlmErrorKind.Rate || e.kind == LlmErrorKind.Server || e.kind == LlmErrorKind.Network
            if (emitted || fallback == null || !retryable) throw e
            onFallback(primary, fallback, e)
            val res = llm.chat(fallback, r, onThinking = onThinking, onText = onText)
            onUsed(fallback, res.usage)
            return res
        }
    }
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

data class TurnError(val message: String, val model: String? = null)

@Serializable
data class RecapCache(val lastSeq: Int, val text: String, val createdAt: Long)

/** @param endsAt 按本机时间计（毫秒）。开机计时在手机休眠时会停，不能用 */
data class Countdown(val title: String, val total: Int, val endsAt: Long) {
    val left: Int get() = maxOf(0L, (endsAt - System.currentTimeMillis() + 999) / 1000).toInt()
}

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
    open val progress: TurnProgress? get() = null
    open val lastError: TurnError? get() = null
    abstract val gates: List<GateInfo>
    abstract val title: String
    abstract val system: RuleSystem

    /** 规则书给出的检定骰；没有时为空 */
    abstract val defaultCheck: CheckExtra?

    /** 本机控制的座位 */
    abstract val mine: List<String>
    open val isSpectator: Boolean get() = false
    open val readySeats: List<String> get() = emptyList()
    open val readyTargets: List<String> get() = emptyList()
    open suspend fun setReady(seatId: String, ready: Boolean) {}
    abstract val busy: Boolean
    open val offline: Boolean get() = false
    val isKp: Boolean get() = Seat.KP in mine
    /** 结算时用来认出这一局：第一条事件的编号。改名、导入到别的设备都不变，加入者也看得到。 */
    val settleKey: String get() = view.log.firstOrNull()?.id.orEmpty()

    /** 输入框里还没发出的内容；没有时为空 */
    abstract var unsent: Unsent?

    /** 每局一份的私人笔记（不进模型提示词，不发给其他玩家）。 */
    abstract var notes: String

    /** 人物与地点备注（按存档存本地设置）。 */
    abstract var worldNotes: WorldNotes

    /** 常用检定：固定在输入框上方的技能名（按角色卡保存）。 */
    open fun pinnedSkills(characterId: String): List<String> = emptyList()
    open fun togglePin(characterId: String, skill: String) {}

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

    /** 整理物品，含义同 move_item 动作。add、discard 和改名改数量只有房主能用。 */
    abstract suspend fun item(seatId: String, m: ItemMsg)

    /** 移动自己的棋子 */
    abstract suspend fun stepToken(seatId: String, to: String)

    private val points = MutableSharedFlow<Pair<String, String>>(extraBufferCapacity = 8)

    /** 有人指了某个格子：名字和坐标 */
    val pointed: SharedFlow<Pair<String, String>> = points
    protected fun showPoint(name: String, at: String) {
        points.tryEmit(name to at)
    }

    /** 在地图上指一下某个格子，只显示几秒，不写进记录 */
    abstract fun point(at: String)

    /** 改动线索墙 */
    abstract suspend fun wall(seatId: String, m: WallMsg)

    /** 按安全牌：立刻停止生成，记录里不写是谁 */
    abstract suspend fun safety(kind: SafetyKind)

    /** 投票，结束前可以改投 */
    abstract suspend fun cast(seatId: String, voteId: String, option: Int)

    /** 这次投票已投几人、共几人；没有投票时为空 */
    abstract val ballots: BallotsMsg?

    /** 本机座位投过什么，只在本机显示 */
    protected val own: MutableMap<Pair<String, String>, Int> = HashMap()
    fun castBy(voteId: String, seatId: String): Int? = own[voteId to seatId]

    /** 现实时间的倒计时；没有时为空 */
    var timer: Countdown? = null
        private set
    protected fun setTimer(title: String, seconds: Int) {
        timer = if (seconds > 0) Countdown(title, seconds, System.currentTimeMillis() + seconds * 1000L) else null
        bump(logChanged = false)
    }

    abstract fun answer(gateId: String, ok: Boolean)
    abstract fun close()
}

/** @param reply true 为同意 */
data class JoinRequest(val clientId: String, val name: String, val address: String, val reply: (Boolean) -> Unit)

/** 本机主持（AI 或真人 KP）的一局，可开启局域网房间。 */
class HostTable private constructor(private val s: Services, game: Game, library: Library, log: List<GameEvent>, campaign: Campaign?) : Table(), Gates {
    var game: Game = game
        private set
    var library: Library = library
        private set
    private var server: RoomServer? = null
    private var beacon: RoomBeacon? = null
    private var roomScope: CoroutineScope? = null
    private val readySet = linkedSetOf<String>()
    var room: RoomHost? = null
        private set
    var roomSave: RoomSave? = null
        private set
    val roomPort: Int get() = server?.port ?: 0
    val joins: MutableList<JoinRequest> = mutableListOf()
    private val waiting = mutableListOf<Pair<GateInfo, CompletableDeferred<Boolean>>>()
    private val limits = mutableMapOf<Role, Limits>()
    private var working = false

    private val votes = HashMap<String, Int>()
    private var votesOf = ""
    private var progressNow: TurnProgress? = null
    private var lastErrorNow: TurnError? = null
    private var retryAction: (suspend () -> Unit)? = null
    private var lastModel: String? = null
    private var ponderJob: Job? = null
    private var ideasNow: Triple<String, Int, List<String>>? = null
    private val pendingUsage = mutableListOf<Triple<String, LlmProfile, TokenUsage>>()

    override val progress: TurnProgress? get() = progressNow
    override val lastError: TurnError? get() = lastErrorNow
    val usage: GameUsage get() = s.store.setting<GameUsage>("usage:${game.id}") ?: GameUsage()

    fun clearUsage() {
        s.store.removeSetting("usage:${game.id}")
        bump(logChanged = false)
    }

    fun dismissError() {
        lastErrorNow = null
        retryAction = null
        bump(logChanged = false)
    }

    suspend fun retry() {
        retryAction?.invoke()
    }

    private fun recordCall(role: Role, profile: LlmProfile, tokens: TokenUsage?) {
        lastModel = profile.name
        if (tokens == null || tokens.empty) return
        synchronized(pendingUsage) { pendingUsage += Triple(role.key, profile, tokens) }
    }

    private suspend fun flushUsage() {
        val batch = synchronized(pendingUsage) {
            if (pendingUsage.isEmpty()) return
            pendingUsage.toList().also { pendingUsage.clear() }
        }
        val now = System.currentTimeMillis()
        withContext(Dispatchers.IO) {
            var u = s.store.setting<GameUsage>("usage:${game.id}") ?: GameUsage()
            for ((_, group) in batch.groupBy { it.first to it.second.id }) {
                val roleKey = group[0].first
                val profile = group[0].second
                val total = group.fold(TokenUsage.Zero) { acc, x -> acc.add(x.third) }
                u = u.add(TurnUsage(now, roleKey, profile.name, profile.model, total, profile.estimateCost(total), profile.priceUnit.ifEmpty { "¥" }))
            }
            s.store.setSetting("usage:${game.id}", u)
        }
    }

    val session: Session = Session(
        SessionOptions(
            seats = game.seats, log = log, library = library, house = game.house, gates = this,
            append = { items, by -> withContext(Dispatchers.IO) { s.store.append(this@HostTable.game.id, items, by) } },
            chat = { role, r, onText ->
                lastModel = s.profileFor(role, this@HostTable.game).name
                s.chatTracked(
                    role, r, this@HostTable.game, onText,
                    { setThinking() },
                    { from, to, _ ->
                        lastModel = to.name
                        notify("主接口“${from.name}”暂时不可用，已自动切换到备用接口“${to.name}”")
                    },
                    { profile, tokens -> recordCall(role, profile, tokens) },
                )
            },
            limits = { limits[it] ?: Limits(32000, 4000) },
            onChanged = {
                room?.sync()
                bump()
            },
            onDraft = {
                draft = it
                room?.draftChanged(it)
                bump(logChanged = false)
            },
            onProgress = {
                if (it == null || session.busy) {
                    progressNow = it
                    bump(logChanged = false)
                }
            },
            system = game.system,
            campaign = campaign,
            picture = { s.drawPicture?.invoke(it) },
            safety = game.limits,
        ),
    )

    private fun setThinking() {
        if (session.busy) {
            progressNow = TurnProgress("思考中", progressNow?.step ?: 0, progressNow?.startedAt ?: System.currentTimeMillis())
            bump(logChanged = false)
        }
    }

    /** 开局后修改存档名称、模型、模组、故事书、规则书或额外要求，下一轮起生效。 */
    suspend fun updateGame(updated: Game) {
        val title = updated.title.trim()
        if (title.isEmpty()) throw CocException("请填写存档名称")
        val next = game.copy(title = title.take(60), moduleId = updated.moduleId, bookIds = updated.bookIds.toList(), models = LinkedHashMap(updated.models), house = updated.house, campaignId = updated.campaignId, tableIds = updated.tableIds?.ifEmpty { null }, lines = limit(updated.lines), veils = limit(updated.veils))
        val (lib, camp) = withContext(Dispatchers.IO) {
            s.store.save(next)
            Library(next.moduleId?.let(s.store::book), next.bookIds.mapNotNull(s.store::book), next.tableIds.orEmpty().mapNotNull(s.store::table)) to next.campaignId?.let(s.store::campaign)
        }
        game = next
        library = lib
        session.updateConfig(lib, next.house, camp, next.limits)
        lastErrorNow = null
        bump()
    }

    private fun limit(s: String?) = s?.trim()?.take(1000)?.ifEmpty { null }

    companion object {
        fun daysSince(prevMs: Long, nowMs: Long): Int = if (prevMs <= 0L || nowMs <= prevMs) 0 else ((nowMs - prevMs) / 86_400_000L).toInt()

        suspend fun open(s: Services, gameId: String): HostTable = withContext(Dispatchers.IO) {
            val game = s.store.game(gameId) ?: throw CocException("找不到这个存档")
            HostTable(
                s, game,
                Library(game.moduleId?.let(s.store::book), game.bookIds.mapNotNull(s.store::book), game.tableIds.orEmpty().mapNotNull(s.store::table)),
                s.store.log(gameId),
                game.campaignId?.let(s.store::campaign),
            )
        }
    }

    override val title: String get() = game.title
    override val system: RuleSystem get() = game.system
    override val defaultCheck: CheckExtra? get() = if (system == RuleSystem.Custom) library.check?.let { CheckExtra(dice = it.dice, low = it.low) } else null
    override val busy: Boolean get() = working || session.busy
    override val gates: List<GateInfo> get() = waiting.map { it.first }
    override val mine: List<String> get() = session.state.seats.filter { it.control == Control.Local }.map { it.id }
    override val readySeats: List<String> get() = readySet.toList()
    override val readyTargets: List<String>
        get() = session.state.investigators
            .filter { it.control != Control.Ai && (it.control != Control.Remote || room?.online(it.id) == true) }
            .map { it.id }

    private fun clearReady() {
        if (readySet.isEmpty()) return
        readySet.clear()
        room?.readyChanged(emptyList())
    }

    private fun pruneReady() {
        val valid = readyTargets.toSet()
        if (readySet.removeAll { it !in valid }) room?.readyChanged(readySeats)
    }

    override suspend fun setReady(seatId: String, ready: Boolean) {
        if (seatId == Seat.SPECTATOR || seatId == Seat.KP) throw CocException("不能为该座位切换准备状态")
        val changed = if (ready) readySet.add(seatId) else readySet.remove(seatId)
        if (changed) {
            room?.readyChanged(readySeats)
            bump(logChanged = false)
        }
        if (aiKp && !busy && !session.state.paused) {
            val targets = readyTargets
            if (targets.size >= 2 && targets.all { it in readySet }) run()
        }
    }

    override var unsent: Unsent?
        get() = s.store.setting<Unsent>("unsent:${game.id}")
        set(v) = if (v == null) s.store.removeSetting("unsent:${game.id}") else s.store.setSetting("unsent:${game.id}", v)

    override var notes: String
        get() = s.store.setting<String>("notes:${game.id}").orEmpty()
        set(v) = if (v.isEmpty()) s.store.removeSetting("notes:${game.id}") else s.store.setSetting("notes:${game.id}", v)

    override var worldNotes: WorldNotes
        get() = s.store.setting<WorldNotes>("world:${game.id}") ?: WorldNotes()
        set(v) {
            if (v.npcs.isEmpty() && v.places.isEmpty()) s.store.removeSetting("world:${game.id}")
            else s.store.setSetting("world:${game.id}", v)
            bump(logChanged = false)
        }

    /** 记录打开时间戳，并返回上一次打开的时间戳（首次为 0）。 */
    fun touchOpened(): Long {
        val key = "opened:${game.id}"
        val prev = s.store.setting<Long>(key) ?: 0L
        s.store.setSetting(key, System.currentTimeMillis())
        return prev
    }

    /** 生成无剧透的“上次讲到”回顾（按视角与最新序号本地缓存）。 */
    suspend fun generateRecap(forceRefresh: Boolean = false): String {
        val viewer = if (isKp) Seat.KP else mine.firstOrNull() ?: "viewer"
        val key = "recap:${game.id}:$viewer"
        val lastSeq = view.state.lastSeq
        if (!forceRefresh) {
            val cached = withContext(Dispatchers.IO) { s.store.setting<RecapCache>(key) }
            if (cached != null && cached.lastSeq == lastSeq && cached.text.isNotEmpty()) return cached.text
        }
        val log = session.log
        val hasProfile = withContext(Dispatchers.IO) { s.store.profiles().isNotEmpty() }
        if (!hasProfile) return Prompts.localRecap(session.state.seats, log, viewer)
        val p = s.profileFor(Role.Summary, game)
        val req = Prompts.recap(session.state.seats, log, viewer, Limits(p.contextTokens, minOf(p.maxTokens, p.contextTokens / 3)), game.system)
        val res = s.chat(Role.Summary, req, game)
        val text = res.text.trim()
        if (text.isEmpty()) return Prompts.localRecap(session.state.seats, log, viewer)
        withContext(Dispatchers.IO) { s.store.setSetting(key, RecapCache(lastSeq, text, System.currentTimeMillis())) }
        return text
    }

    /** 正在想“行动灵感”，不占用整桌，期间可以照常发言。 */
    val pondering: Boolean get() = ponderJob != null

    /** 该座位当前可用的行动灵感。局面有新变化后自动作废。 */
    fun ideasFor(seatId: String): List<String> =
        ideasNow?.takeIf { it.first == seatId && it.second == session.state.lastSeq }?.third.orEmpty()

    fun clearIdeas() {
        ideasNow = null
        bump(logChanged = false)
    }

    /** 给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。 */
    suspend fun ponder(seatId: String) {
        if (busy || pondering) throw CocException("请等这一轮结束再试")
        val state = session.state
        if (seatId == Seat.KP || seatId !in mine || state.seat(seatId)?.character == null) throw CocException("只能为本机操作的角色想点子")
        val seq = state.lastSeq
        val log = session.log
        val shared = mine.size > 1
        val avoid = ideasFor(seatId)
        val job = Job(currentCoroutineContext()[Job])
        ponderJob = job
        bump(logChanged = false)
        try {
            val text = withContext(job) {
                val p = s.profileFor(Role.Player, game)
                val req = Prompts.ideas(state.seats, log, seatId, Limits(p.contextTokens, minOf(p.maxTokens, p.contextTokens / 3)), game.system, shared, avoid, game.limits)
                s.chatTracked(Role.Player, req, game, {}, {}, { _, _, _ -> }, { profile, tokens ->
                    if (tokens != null && !tokens.empty) synchronized(pendingUsage) { pendingUsage += Triple(Role.Player.key, profile, tokens) }
                }).text
            }
            flushUsage()
            // 想的时候局面已经变了，这一批就不再适用
            if (session.state.lastSeq != seq) return
            val items = Prompts.parseIdeas(text)
            if (items.isEmpty()) throw CocException("模型没有给出可用的建议，可以再试一次")
            ideasNow = Triple(seatId, seq, items)
        } catch (e: Exception) {
            // 用户点了取消；如果是整个页面关闭，仍要把取消传出去
            currentCoroutineContext().ensureActive()
            if (!job.isCancelled) throw e
        } finally {
            job.cancel()
            ponderJob = null
            bump(logChanged = false)
        }
    }

    fun stopPondering() {
        ponderJob?.cancel()
    }

    /** 从当前可见记录提取战役草稿（供用户审阅后保存）。 */
    suspend fun extractCampaignFacts(existing: Campaign?): CampaignDraft {
        val vis = view.state
        val hasProfile = withContext(Dispatchers.IO) { s.store.profiles().isNotEmpty() }
        if (!hasProfile) {
            val clues = vis.clueList.map { "${it.title}：${it.text}" }
            val places = WorldDirectory.build(vis).filter { it.kind == "place" }.map { it.name }
            val facts = if (places.isNotEmpty()) listOf("曾到访：${places.joinToString("、")}") else emptyList()
            return CampaignDraft(
                ((existing?.facts.orEmpty()) + facts).distinct(),
                existing?.relations.orEmpty(),
                ((existing?.openClues.orEmpty()) + clues).distinct(),
            )
        }
        val res = s.chat(Role.Summary, Prompts.campaignFacts(vis, existing, game.system), game)
        return Campaign.parseDraft(res.text)
    }

    /**
     * 让模型把地图图片整理成格子，结果由用户核对后再保存。
     * @param picture 已经叠好坐标网格的图片
     * @return 草稿，以及跳过了哪些写错的内容
     */
    suspend fun readMap(picture: String, width: Int, height: Int): Pair<BattleMap, List<String>> = try {
        val r = s.chatTracked(Role.Vision, Prompts.readMap(picture, width, height), game, {}, {}, { _, _, _ -> }, { profile, tokens ->
            if (tokens != null && !tokens.empty) synchronized(pendingUsage) { pendingUsage += Triple(Role.Vision.key, profile, tokens) }
        })
        Prompts.parseMap(r.text, width, height)
    } catch (e: LlmException) {
        throw if (e.kind != LlmErrorKind.Request) e else CocException("${e.message}\n如果这个模型不支持图片，请在“本局设置”里另选一个读图模型，或手动画墙和标注。")
    } finally {
        flushUsage()
    }

    fun branch(upToSeq: Int, title: String? = null): Game = s.store.branchGame(game.id, upToSeq, title)

    override fun pinnedSkills(characterId: String): List<String> =
        s.store.setting<List<String>>("pins:$characterId") ?: emptyList()

    override fun togglePin(characterId: String, skill: String) {
        val list = pinnedSkills(characterId).toMutableList()
        if (!list.remove(skill)) {
            if (list.size >= 8) list.removeAt(0)
            list += skill
        }
        if (list.isEmpty()) s.store.removeSetting("pins:$characterId") else s.store.setSetting("pins:$characterId", list)
        bump(logChanged = false)
    }

    override fun makeView(): View {
        val log = session.log
        val mine = mine
        if (Seat.KP in mine) return View(log, session.state)
        // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层；敌人精确数值对玩家隐藏
        val seen = mine.ifEmpty { listOf("-") }.flatMapTo(HashSet()) { id -> GameLog.visible(log, id).map { it.seq } }
        val viewer = mine.firstOrNull() ?: "viewer"
        val visible = log.filter { it.seq in seen }.map { e ->
            if (e is CombatEvent && e.combat != null) e.copy(combat = e.combat.publicFor(viewer)) else e
        }
        val all = (visible + MapFog.party(log)).sortedBy { it.seq }
        return View(all, GameLog.replay(game.seats, all))
    }

    // ---------- 掷骰等待 ----------

    private suspend fun gate(seat: Seat, kind: GateKind, text: String, cost: Int? = null): Boolean {
        if (seat.control == Control.Remote) return room?.ask(GateInfo(newId(), seat.id, kind, text, cost)) ?: (kind == GateKind.Roll)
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
    private val autoRun: Boolean get() = aiKp && !busy && !session.state.paused && session.state.investigators.count { it.control != Control.Ai } == 1

    /** 占用整桌直到完成，期间其他人不能推进。 */
    private suspend fun work(aside: Boolean = false, run: suspend () -> Unit) {
        if (busy) throw CocException("上一轮还在进行中")
        // aside 为不推进剧情的事，暂停时也可以用
        if (session.state.paused && !aside) throw CocException("现在是暂停状态，点“继续”后再往下玩")
        clearReady()
        working = true
        lastErrorNow = null
        retryAction = null
        lastModel = null
        room?.busyChanged(true)
        bump(logChanged = false)
        try {
            for (role in Role.entries) limits[role] = s.profileFor(role, game).let { Limits(it.contextTokens, minOf(it.maxTokens, it.contextTokens / 3)) }
            run()
        } catch (e: LlmException) {
            if (e.kind != LlmErrorKind.Aborted) {
                lastErrorNow = TurnError(e.message.orEmpty(), lastModel)
                retryAction = { work(aside, run) }
            }
            throw e
        } catch (e: CocException) {
            lastErrorNow = TurnError(e.message.orEmpty(), lastModel)
            retryAction = { work(aside, run) }
            throw e
        } finally {
            flushUsage()
            progressNow = null
            working = false
            room?.busyChanged(false)
            bump(logChanged = false)
        }
    }

    /** 当前战斗行动者若为可行动的 AI 队友，返回该座位；否则返回 null。 */
    fun currentCombatAiMate(s: GameState): Seat? {
        val c = s.combat ?: return null
        if (c.order.isEmpty()) return null
        val id = c.order[c.turn.coerceIn(0, c.order.lastIndex)].seatId ?: return null
        return mates.find { it.id == id }
    }

    /** AI KP 推进：非战斗时让未发言 AI 队友行动再由 KP 回应；战斗中严格按行动顺序。 */
    private suspend fun run(ooc: Boolean = false) = work {
        if (ooc || session.state.combat == null) {
            val messages = session.state.events.filterIsInstance<MessageEvent>()
            val lastKp = messages.lastOrNull { it.by == Seat.KP }?.seq ?: 0
            val spoke = messages.filter { it.seq > lastKp }.map { it.by }.toSet()
            if (!ooc && lastKp > 0 && spoke.isNotEmpty() && s.prefs.value.autoMates) for (m in mates) if (m.id !in spoke) session.playerTurn(m.id)
            if (session.kpTurn(if (ooc) "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" else null)) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
            return@work
        }
        val acted = HashSet<String>()
        val messages0 = session.state.events.filterIsInstance<MessageEvent>()
        val lastKp0 = messages0.lastOrNull { it.by == Seat.KP }?.seq ?: 0
        val spoke0 = messages0.filter { it.seq > lastKp0 }.map { it.by }.toSet()
        val first = if (s.prefs.value.autoMates) currentCombatAiMate(session.state) else null
        if (first != null && first.id !in spoke0) {
            acted += first.id
            session.playerTurn(first.id)
        }
        if (session.kpTurn()) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
        val limit = mates.size
        var i = 0
        while (i++ < limit && s.prefs.value.autoMates) {
            val next = currentCombatAiMate(session.state) ?: break
            if (!acted.add(next.id)) break
            session.playerTurn(next.id)
            if (session.kpTurn()) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
        }
    }

    /** 目前能行动的 AI 调查员 */
    val mates: List<Seat>
        get() = session.state.let { st -> st.investigators.filter { it.control == Control.Ai && st.status.getValue(it.id).let { x -> x.life == LifeState.Ok && x.sanity != Sanity.Permanent } } }

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean) {
        lastErrorNow = null
        retryAction = null
        session.say(seatId, channel, text, secret)
        if (autoRun) run(channel == Channel.Ooc)
    }

    override suspend fun advance() = if (aiKp) run() else work {
        val c = session.state.combat
        if (c != null) {
            val cur = c.order[c.turn.coerceIn(0, c.order.lastIndex)]
            val mate = currentCombatAiMate(session.state) ?: throw CocException("当前战斗轮到 ${cur.name}，不是 AI 队友的回合")
            session.playerTurn(mate.id)
            return@work
        }
        for (m in mates) session.playerTurn(m.id)
    }
    suspend fun mateTurn(seatId: String) = work { session.playerTurn(seatId) }
    suspend fun ask(question: String) = work(aside = true) { session.ask(question) }
    fun stop() = session.stop()

    /** 当前末尾有连续的 KP 叙述，可以“换个说法”而不重掷骰子。 */
    val canRewrite: Boolean
        get() = !busy && aiKp && session.state.events.lastOrNull { !Desk.aside(it) }.let { it is MessageEvent && it.by == Seat.KP && it.channel != Channel.Ooc }

    /** KP 最近一轮是否包含骰子、检定、理智、状态、线索、场景或战斗变动。 */
    val turnHasMechanics: Boolean
        get() {
            val events = session.state.events
            val last = lastSpoken(events)
            return events.any {
                it.seq > last && (it is RollEvent || it is CheckEvent || it is TestEvent || it is SanEvent || it is StatusEvent || it is StashEvent || it is MapEvent || it is ClockEvent || it is DrawEvent || it is ClueEvent || it is SceneEvent || it is CombatEvent)
            }
        }

    /** 只重写末尾的 KP 叙述，保留这一轮已经掷出的骰子和状态变化。 */
    suspend fun rewrite() {
        if (busy) throw CocException("上一轮还在进行中")
        // 贴便签、投票这类事不打断叙述
        val tail = session.state.events.filter { !Desk.aside(it) }.takeLastWhile { it is MessageEvent && it.by == Seat.KP && it.channel != Channel.Ooc }
        if (tail.isEmpty()) throw CocException("当前没有可以重写的叙述")
        session.retractFrom(tail.first().seq)
        work {
            if (session.kpTurn("请根据以上已经发生的结果，换一种写法重新叙述这一段。不要重复之前已经写过的段落，也不要要求新的检定、掷骰或改动数值。", allowTools = false)) {
                notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
            }
        }
    }

    /** 丢弃 KP 最近一轮，重新生成。 */
    suspend fun regenerate() {
        if (busy) throw CocException("上一轮还在进行中")
        val events = session.state.events
        val last = lastSpoken(events)
        events.firstOrNull { it.seq > last && it !is SeatEvent && !Desk.aside(it) }?.let { session.retractFrom(it.seq) }
        work {
            if (session.kpTurn()) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
        }
    }

    // ---------- 座位管理 ----------

    private fun nextSeatId(): String {
        val ids = game.seats.map { it.id } + session.log.filterIsInstance<SeatEvent>().map { it.seat.id }
        val max = ids.mapNotNull { if (it.startsWith('p')) it.substring(1).toIntOrNull() else null }.maxOrNull() ?: 0
        return "p${max + 1}"
    }

    suspend fun setKpControl(control: Control) {
        if (control == Control.Remote) throw CocException("KP 座位不能设为局域网玩家")
        val kp = session.state.seat(Seat.KP) ?: Seat(Seat.KP, "KP")
        session.setSeat(kp.copy(control = control))
    }

    suspend fun addSeat(control: Control, name: String, character: Character?) {
        val seats = session.state.seats
        if (seats.count { it.id != Seat.KP } >= 8) throw CocException("最多只能有 8 个角色座位")
        if (control != Control.Remote && character == null) throw CocException("请先选择角色卡")
        if (character != null && character.system != game.system) throw CocException("这一局用的是${RpgSystem.label(game.system)}，请换一张对应的角色卡")
        if (character != null && seats.any { it.character?.name == character.name }) throw CocException("已经有名叫“${character.name}”的角色了，请换一张卡或改名")
        val id = nextSeatId()
        val label = name.trim().ifEmpty {
            when (control) {
                Control.Ai -> "AI"
                Control.Remote -> "空位 ${id.substring(1)}"
                Control.Local -> "玩家"
            }
        }
        session.setSeat(Seat(id, label, control, character))
    }

    suspend fun updateSeat(seatId: String, control: Control, name: String, character: Character?) {
        if (seatId == Seat.KP) throw CocException("请用 KP 切换功能修改主持方式")
        val seats = session.state.seats
        val old = seats.find { it.id == seatId } ?: throw CocException("找不到这个座位")
        if (control != Control.Remote && character == null) throw CocException("请先选择角色卡")
        if (character != null && character.system != game.system) throw CocException("这一局用的是${RpgSystem.label(game.system)}，请换一张对应的角色卡")
        if (character != null && seats.any { it.id != seatId && it.character?.name == character.name }) throw CocException("已经有名叫“${character.name}”的角色了，请换一张卡或改名")
        if (old.control == Control.Remote && control != Control.Remote) room?.release(seatId)
        val label = name.trim().ifEmpty { if (control == Control.Ai) "AI" else old.name }
        session.setSeat(old.copy(control = control, name = label, character = character))
    }

    suspend fun removeSeat(seatId: String) {
        if (seatId == Seat.KP) throw CocException("不能移除 KP 座位")
        val old = session.state.seats.find { it.id == seatId } ?: throw CocException("找不到这个座位")
        room?.release(seatId)
        session.setSeat(old, removed = true)
    }

    /** 添加一个留给局域网玩家的空位。 */
    suspend fun addRemoteSeat() = addSeat(Control.Remote, "", null)

    // ---------- 桌面工具 ----------

    override suspend fun wall(seatId: String, m: WallMsg) {
        session.act("wall", m.toArgs(seatId), seatId)
    }

    override suspend fun safety(kind: SafetyKind) {
        if (kind == SafetyKind.Resume) return session.safety(kind)
        while (busy) {
            // 可能正好在两段生成之间，所以一直请求到真的停下
            stop()
            delay(30)
        }
        session.safety(kind)
        // AI 主持时直接换方向，不用再有人开口
        if (kind == SafetyKind.Pause || !aiKp || busy || session.state.paused) return
        work {
            val hint = if (kind == SafetyKind.Skip) "有人按了“跳过”。不要描述被跳过的内容，直接从之后的场景接着讲。" else "有人按了“淡化”。用一两句话把当前内容带过，然后接着往下讲。"
            if (session.kpTurn(hint)) notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”")
        }
    }

    fun startTimer(title: String, seconds: Int) {
        val t = title.trim().take(40).ifEmpty { "倒计时" }
        if (seconds !in 1..24 * 3600) throw CocException("倒计时应在 1 秒到 24 小时之间")
        setTimer(t, seconds)
        room?.deskChanged(TimerMsg(t, seconds))
    }

    fun stopTimer() {
        setTimer("", 0)
        room?.deskChanged(TimerMsg("", 0))
    }

    /** 能投票的人就是 readyTargets：真人玩家。AI 队友和旁观者不投。 */
    override val ballots: BallotsMsg? get() = session.state.vote?.let { BallotsMsg(it.voteId, votes(it).size, readyTargets.size) }

    /** 重开软件后内存里没有选票，需要大家重新投。 */
    private fun votes(v: VoteEvent): MutableMap<String, Int> {
        if (votesOf != v.voteId) votes.clear()
        votesOf = v.voteId
        return votes
    }

    suspend fun startVote(title: String, options: List<String>) {
        val t = title.trim()
        val list = options.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        if (t.length !in 1..80) throw CocException("请写明要投票决定什么（1–80 字）")
        if (list.size !in 2..8 || list.any { it.length > 40 }) throw CocException("需要 2–8 个不同的选项，每个最多 40 字")
        if (session.state.vote != null) throw CocException("上一次投票还没有结束")
        if (readyTargets.isEmpty()) throw CocException("没有可以投票的真人玩家")
        session.vote(VoteEvent(newId(), t, list))
        ballotsChanged()
    }

    override suspend fun cast(seatId: String, voteId: String, option: Int) {
        val v = session.state.vote?.takeIf { it.voteId == voteId } ?: throw CocException("这次投票已经结束")
        val voters = readyTargets
        if (seatId !in voters) throw CocException("只有真人玩家可以投票")
        if (option !in v.options.indices) throw CocException("没有这个选项")
        val all = votes(v)
        all[seatId] = option
        if (seatId in mine) own[voteId to seatId] = option
        ballotsChanged()
        // 人到齐就公布，不用再点一次
        if (voters.all { it in all }) endVote()
    }

    /** @param cancel 作废，不公布票数 */
    suspend fun endVote(cancel: Boolean = false) {
        val v = session.state.vote ?: return
        val all = votes(v)
        val voters = readyTargets
        // 中途离场的人不计票
        val counts = v.options.indices.map { i -> all.count { it.value == i && it.key in voters } }
        session.vote(if (cancel) v.copy(cancelled = true) else v.copy(counts = counts))
        all.clear()
    }

    private fun ballotsChanged() {
        ballots?.let { room?.deskChanged(it) }
        bump(logChanged = false)
    }

    // ---------- 房间 ----------

    fun openRoom(
        port: Int,
        scope: CoroutineScope,
        discoveryPort: Int = Discovery.DEFAULT_PORT,
        beaconTargets: List<String> = emptyList(),
    ) {
        if (server != null) return
        roomScope = scope
        val key = "room:${game.id}"
        val save = s.store.setting<RoomSave>(key) ?: RoomSave(SecureRandom().nextInt(1_000_000).toString().padStart(6, '0'))
        val srv = RoomServer(
            port,
            scope,
            onConnect = { id, addr -> room?.connect(id, addr) },
            onMessage = { id, data -> scope.launch { room?.message(id, data) } },
            onDisconnect = { id -> room?.disconnect(id) },
        )
        server = srv
        s.store.setSetting(key, save)
        roomSave = save
        room = RoomHost(
            RoomHostOptions(
                save = save,
                saveChanged = { s.store.setSetting(key, save) },
                send = { id, data -> server?.send(id, data) },
                kick = { id -> server?.kick(id) },
                title = { game.title },
                system = game.system,
                check = { defaultCheck },
                baseSeats = { game.seats },
                seats = { session.state.seats },
                log = { session.log },
                busy = { busy },
                ready = { readySeats },
                onReady = { seatId, ready -> setReady(seatId, ready) },
                desk = { listOfNotNull(timer?.takeIf { it.left > 0 }?.let { TimerMsg(it.title, it.left) }, ballots) },
                approve = { id, name, address ->
                    val done = CompletableDeferred<Boolean>()
                    joins += JoinRequest(id, name, address) { ok ->
                        if (done.complete(ok)) {
                            joins.removeAll { it.clientId == id }
                            bump(logChanged = false)
                        }
                    }
                    bump(logChanged = false)
                    done.await()
                },
                assign = { seatId, name, character ->
                    val seats = session.state.seats
                    if (character != null && character.system != game.system) throw CocException("这一局用的是${RpgSystem.label(game.system)}，请换一张对应的角色卡")
                    if (character != null && seats.any { it.id != seatId && it.character?.name == character.name }) throw CocException("已经有名叫“${character.name}”的角色了，请换一张卡或改名")
                    val seat = seats.first { it.id == seatId }
                    session.setSeat(seat.copy(name = name, character = character ?: seat.character))
                },
                act = { seatId, msg -> guestAct(seatId, msg) },
                changed = {
                    joins.filter { room?.isConnected(it.clientId) != true }.toList().forEach { it.reply(false) }
                    pruneReady()
                    bump(logChanged = false)
                },
            ),
        )
        beacon = RoomBeacon(
            info = {
                val cur = server ?: return@RoomBeacon null
                val r = room ?: return@RoomBeacon null
                BeaconInfo(game.title, game.system, cur.port, r.seatedCount, r.openSeats().size)
            },
            scope = scope,
            discoveryPort = discoveryPort,
            extraTargets = beaconTargets,
        )
        bump(logChanged = false)
    }

    override suspend fun item(seatId: String, m: ItemMsg) {
        session.act("move_item", m.toArgs(seatId), seatId)
    }

    override suspend fun stepToken(seatId: String, to: String) {
        session.act("step_token", buildJsonObject {
            put("character", seatId)
            put("to", to)
        }, seatId)
    }

    override fun point(at: String) = point(if (isKp) "KP" else session.state.seats.find { it.id in mine }?.displayName ?: title, at)
    private fun point(name: String, at: String) {
        showPoint(name, at)
        room?.point(name, at)
    }

    /** 玩家最后一次发言。整理物品不算发言，否则“整轮重来”会找不到要重来的内容。 */
    private fun lastSpoken(events: List<GameEvent>): Int = events.lastOrNull { it is MessageEvent && it.by != Seat.KP }?.seq ?: 0

    private suspend fun guestAct(seatId: String, msg: GuestMsg) {
        when (msg) {
            is SayMsg -> say(seatId, msg.channel, msg.text, msg.secret)
            is CheckMsg -> check(seatId, msg.skill, msg.extra)
            is RollMsg -> roll(msg.expr)
            is ItemMsg -> {
                val d = msg.detail
                if (d == null) item(seatId, msg)
                else {
                    val cur = session.state.status.getValue(seatId).held.find { it.id == msg.item } ?: throw CocException("这件物品已经不在背包里了")
                    item(seatId, msg.copy(detail = d.copy(name = cur.name, count = cur.count)))
                }
            }
            is TokenMsg -> stepToken(seatId, msg.to)
            is PointMsg -> point(session.state.seat(seatId)?.displayName.orEmpty(), msg.at)
            is WallMsg -> wall(seatId, msg)
            // 座位编号到此为止，不再往下传
            is SafetyMsg -> safety(msg.kind)
            is BallotMsg -> cast(seatId, msg.voteId, msg.option)
            is AdvanceMsg -> if (aiKp) advance() else throw CocException("由 KP 决定何时推进")
            is PushMsg -> {
                val ok = session.state.events.filterIsInstance<CheckEvent>().any { it.checkId == msg.checkId && it.seatId == seatId && it.vis !is Visibility.Kp }
                if (!ok) throw CocException("只能对自己的检定孤注一掷")
                push(msg.checkId, msg.how)
            }
            else -> Unit
        }
    }

    fun closeRoom() {
        beacon?.close()
        beacon = null
        val srv = server
        server = null
        room = null
        roomSave = null
        roomScope = null
        pruneReady()
        joins.toList().forEach { it.reply(false) }
        srv?.close()
        bump(logChanged = false)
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

    override fun close() {
        stop()
        stopPondering()
        closeRoom()
    }
}

/** 加入别人的房间。 */
class GuestTable(private val s: Services, info: JoinInfo, scope: CoroutineScope, retryMs: Long = 1000) : Table() {
    val guest: RoomGuest = RoomGuest(info, s.http, scope, retryMs, ::notify, { s.store.setSetting("lastRoom", info.copy(token = it)) }, ::showPoint, ::setTimer) { refresh() }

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
    override val isSpectator: Boolean get() = guest.seatId == Seat.SPECTATOR
    override val mine: List<String> get() = if (isSpectator) emptyList() else listOf(guest.seatId)
    override val readySeats: List<String> get() = guest.ready
    override val readyTargets: List<String> get() = view.state.investigators.filter { it.control != Control.Ai }.map { it.id }
    override suspend fun setReady(seatId: String, ready: Boolean) = guest.setReady(ready)
    override val busy: Boolean get() = guest.busy
    override val offline: Boolean get() = guest.status == GuestStatus.Offline
    override val gates: List<GateInfo> get() = guest.gates
    private val room = "${info.host}:${info.port}/${info.code}"

    /** 只留最近一个房间的 */
    override var unsent: Unsent?
        get() = s.store.setting<Unsent>("unsent:guest")?.takeIf { it.room == room }
        set(v) = if (v == null) s.store.removeSetting("unsent:guest") else s.store.setSetting("unsent:guest", v.copy(room = room))

    override var notes: String
        get() = s.store.setting<String>("notes:guest:$room").orEmpty()
        set(v) = if (v.isEmpty()) s.store.removeSetting("notes:guest:$room") else s.store.setSetting("notes:guest:$room", v)

    override var worldNotes: WorldNotes
        get() = s.store.setting<WorldNotes>("world:guest:$room") ?: WorldNotes()
        set(v) {
            if (v.npcs.isEmpty() && v.places.isEmpty()) s.store.removeSetting("world:guest:$room")
            else s.store.setSetting("world:guest:$room", v)
            bump(logChanged = false)
        }

    override fun pinnedSkills(characterId: String): List<String> =
        s.store.setting<List<String>>("pins:$characterId") ?: emptyList()

    override fun togglePin(characterId: String, skill: String) {
        val list = pinnedSkills(characterId).toMutableList()
        if (!list.remove(skill)) {
            if (list.size >= 8) list.removeAt(0)
            list += skill
        }
        if (list.isEmpty()) s.store.removeSetting("pins:$characterId") else s.store.setSetting("pins:$characterId", list)
        bump(logChanged = false)
    }

    override fun makeView() = View(guest.log, GameLog.replay(guest.seats, guest.log))

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean) = guest.act(SayMsg(channel, text, secret))
    override suspend fun check(seatId: String, skill: String, extra: CheckExtra?) = guest.act(CheckMsg(skill, extra))
    override suspend fun roll(expr: String) = guest.act(RollMsg(expr))
    override suspend fun push(checkId: String, how: String) = guest.act(PushMsg(checkId, how))
    override suspend fun advance() = guest.act(AdvanceMsg)
    override suspend fun item(seatId: String, m: ItemMsg) = guest.act(m)
    override suspend fun stepToken(seatId: String, to: String) = guest.act(TokenMsg(to))
    override fun point(at: String) = guest.act(PointMsg(at))
    override suspend fun wall(seatId: String, m: WallMsg) = guest.act(m)
    override suspend fun safety(kind: SafetyKind) = guest.act(SafetyMsg(kind))
    override suspend fun cast(seatId: String, voteId: String, option: Int) {
        guest.act(BallotMsg(voteId, option))
        own[voteId to seatId] = option
        bump(logChanged = false)
    }
    override val ballots: BallotsMsg? get() = guest.ballots?.takeIf { it.voteId == view.state.vote?.voteId }
    override fun answer(gateId: String, ok: Boolean) = guest.answer(gateId, ok)
    override fun close() = guest.close()
}
