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
import com.aicoc.core.net.HeldMsg
import com.aicoc.core.net.HoldMsg
import com.aicoc.core.net.IdeasMsg
import com.aicoc.core.net.InviteMsg
import com.aicoc.core.net.ItemMsg
import com.aicoc.core.net.BaseMsg
import com.aicoc.core.Party
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.MemoryMsg
import com.aicoc.core.net.PointMsg
import com.aicoc.core.net.PonderMsg
import com.aicoc.core.net.PushMsg
import com.aicoc.core.net.RollMsg
import com.aicoc.core.net.RoomBeacon
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.RoomHost
import com.aicoc.core.net.RoomHostOptions
import com.aicoc.core.net.RoomSave
import com.aicoc.core.net.RoomServer
import com.aicoc.core.net.RulingMsg
import com.aicoc.core.net.SafetyMsg
import com.aicoc.core.net.SayMsg
import com.aicoc.core.net.ShareMsg
import com.aicoc.core.net.Stance
import com.aicoc.core.net.TalkMsg
import com.aicoc.core.net.TimerMsg
import com.aicoc.core.net.TokenMsg
import com.aicoc.core.net.WallMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.net.publicFor
import kotlinx.coroutines.CancellationException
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
    val read: Boolean = false,
    val readRate: Int = 0,
    val readVolume: Int = 80,
    val soundVolume: Int = 40,
    val readVoice: String = "",
    val calm: Boolean = false,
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
 * @param whisper 只说给这些座位听
 */
@Serializable
data class Unsent(val text: String, val seat: String = "", val mode: Channel? = null, val to: String = "public", val npc: String = "", val secret: Boolean = false, val room: String? = null, val whisper: List<String>? = null)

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
    private var publicCache: View? = null
    private var publicDirty = true
    private var publicBaseCount = -1
    private var publicLastSeq = -1
    private var publicLog = ArrayList<GameEvent>()
    private var publicLive = ArrayList<GameEvent>()
    private val publicFog = MapFogTracker()
    private val version = MutableStateFlow(0)
    private val logVersion = MutableStateFlow(0)
    private val messages = MutableSharedFlow<String>(extraBufferCapacity = 16)

    /** 每次有变化时递增，界面据此刷新 */
    val changes: StateFlow<Int> = version

    /** 仅在日志变化时递增，流式草稿更新不触发日志/视图重组 */
    val logChanges: StateFlow<Int> = logVersion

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

    /** 各座位的表态：说完了、让过、还要补充 */
    open val stances: Map<String, Stance> get() = emptyMap()

    /** 不用再等的座位：说完了或让过 */
    val readySeats: List<String> get() = stances.filterValues { it != Stance.More }.keys.toList()
    open val readyTargets: List<String> get() = emptyList()

    /** @param stance 空表示收回 */
    open suspend fun setStance(seatId: String, stance: Stance?) {}
    suspend fun setReady(seatId: String, ready: Boolean) = setStance(seatId, if (ready) Stance.Done else null)

    /** 谁喊了“等等”；没有时为空 */
    open val holder: String? get() = null

    /** 喊“等等”，或者收回后继续。 */
    open suspend fun hold(seatId: String, on: Boolean) {}

    /** 请主持人问问某人。不显示是谁提的。 */
    open suspend fun invite(seatId: String) {}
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
        if (logChanged) {
            cached = null
            publicDirty = true
            logVersion.value++
        }
        version.value++
    }

    /** 增量或缓存构建公开视角，避免 UI 每帧重放。 */
    protected fun buildPublicView(baseSeats: List<Seat>, rawLog: List<GameEvent>, isGuest: Boolean): View {
        val top = rawLog.lastOrNull()?.seq ?: 0
        if (!publicDirty) publicCache?.let { if (publicBaseCount == rawLog.size && publicLastSeq == top) return it }

        var canInc = publicCache != null && rawLog.size >= publicBaseCount && publicBaseCount >= 0 && top >= publicLastSeq
        if (canInc) {
            if (rawLog.size == publicBaseCount && top == publicLastSeq) {
                publicDirty = false
                return publicCache!!
            }
            for (i in publicBaseCount until rawLog.size) if (rawLog[i] is RetractEvent) { canInc = false; break }
            if (canInc) {
                val addedPub = if (isGuest) {
                    ArrayList<GameEvent>().apply {
                        for (i in publicBaseCount until rawLog.size) {
                            val e = rawLog[i]
                            if (e.vis == Visibility.Public) add(e)
                        }
                    }
                } else logForDevice(rawLog, Seat.SPECTATOR, publicLastSeq, publicFog)
                if (addedPub.isNotEmpty()) {
                    publicLog.addAll(addedPub)
                    publicLive.addAll(addedPub)
                    val pubTop = publicLog.lastOrNull()?.seq ?: 0
                    val firstId = publicLog.firstOrNull()?.id
                    val nextState = GameLog.advance(publicCache!!.state, GameLog.ListSlice(publicLive, publicLive.size), addedPub, pubTop, firstId)
                    if (nextState != null) {
                        publicBaseCount = rawLog.size
                        publicLastSeq = top
                        publicDirty = false
                        return View(GameLog.ListSlice(publicLog, publicLog.size), nextState).also { publicCache = it }
                    }
                } else {
                    publicBaseCount = rawLog.size
                    publicLastSeq = top
                    publicDirty = false
                    return publicCache!!
                }
            }
        }

        val full = if (isGuest) {
            rawLog.filter { it.vis == Visibility.Public || it is RetractEvent }
        } else {
            logForDevice(rawLog, Seat.SPECTATOR, 0, publicFog)
        }
        publicLog = ArrayList(full)
        publicLive = ArrayList(GameLog.live(full))
        val state = GameLog.replay(baseSeats.map { it.publicFor(Seat.SPECTATOR) }, full)
        publicBaseCount = rawLog.size
        publicLastSeq = top
        publicDirty = false
        return View(GameLog.ListSlice(publicLog, publicLog.size), state).also { publicCache = it }
    }

    protected fun notify(text: String) {
        messages.tryEmit(text)
    }

    /** @param to 只说给这些座位听 */
    abstract suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean, to: List<String>? = null)

    /** 把只有自己这边知道的一条内容告诉大家。 */
    abstract suspend fun share(seatId: String, eventId: String)

    /** 核对共同回忆，含义同 remember 动作 */
    abstract suspend fun memory(seatId: String, m: MemoryMsg)

    /** 休整时找一名 AI 同伴聊天，不推进剧情。 */
    abstract suspend fun talk(seatId: String, mateId: String, text: String)

    /** 谁都可以看的内容，给摊在桌上的公共屏幕用。 */
    abstract fun publicView(): View

    /** 几个人共用这台设备，私密内容要由本人点开。 */
    val shared: Boolean get() = !isKp && mine.size > 1
    abstract suspend fun check(seatId: String, skill: String, extra: CheckExtra? = null)

    /** @param seatId 谁掷的；空表示由本机第一个座位掷 */
    abstract suspend fun roll(expr: String, seatId: String? = null)
    abstract suspend fun push(checkId: String, how: String)
    abstract suspend fun advance()

    /** 整理物品，含义同 move_item 动作。add、discard 和改名改数量只有房主能用。 */
    abstract suspend fun baseItem(seatId: String, m: BaseMsg)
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

    // ---------- 行动灵感 ----------

    /** 本机可以请求行动灵感 */
    abstract val canPonder: Boolean

    /** 正在为本机的座位想，不占用整桌，期间可以照常发言 */
    abstract val pondering: Boolean

    /** 该座位当前可用的行动灵感。局面有新变化后自动作废。 */
    abstract fun ideasFor(seatId: String): List<String>
    abstract suspend fun ponder(seatId: String)
    abstract fun stopPondering()
    abstract fun clearIdeas()

    /**
     * 回答主持人的裁定。
     * @param helper 想请谁帮忙，座位编号
     */
    abstract suspend fun answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String? = null)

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
    private val ready = linkedMapOf<String, Stance>()
    private val invited = HashSet<String>()

    /** 这一轮因“等等”而停下，还没接着讲 */
    private var cut = false

    /** 停稳后要做什么：接着讲，或回应刚插进来的话 */
    private var said: Channel? = null
    private var goOn = false

    /** 已经结算、还没来得及告诉主持人的事 */
    private var carry = ""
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
    private val ponders = HashMap<String, Job>()

    /** 键为座位编号，值为想出来时的局面和内容 */
    private val ideas = HashMap<String, Pair<Int, List<String>>>()

    /** 每名加入者这次开桌已经请求了几次 */
    private val asked = HashMap<String, Int>()
    private val pendingUsage = mutableListOf<Triple<String, LlmProfile, TokenUsage>>()
    private val viewFog = MapFogTracker()
    private var playerViewCache: View? = null
    private var playerVisRaw = ArrayList<GameEvent>()
    private var playerVisLive = ArrayList<GameEvent>()
    private var playerBaseCount = -1
    private var playerLastSeq = -1
    private var playerMineKey = ""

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
                // 分头行动或私下说话时，本机看不到的不显示；共用屏幕时只要有一人不该看就不显示
                val to = it?.to
                draft = if (to != null && !isKp && (mine.isEmpty() || !to.containsAll(mine))) null else it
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
            pace = game.pace,
            story = game.story,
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
        val next = game.copy(title = title.take(60), moduleId = updated.moduleId, bookIds = updated.bookIds.toList(), models = LinkedHashMap(updated.models), house = updated.house, campaignId = updated.campaignId, tableIds = updated.tableIds?.ifEmpty { null }, lines = limit(updated.lines), veils = limit(updated.veils), pace = updated.pace?.takeIf { it != Pace() }, guestIdeas = updated.guestIdeas?.takeIf { it != Game.DEFAULT_GUEST_IDEAS }?.coerceIn(0, 999))
        val (lib, camp) = withContext(Dispatchers.IO) {
            s.store.save(next)
            Library(next.moduleId?.let(s.store::book), next.bookIds.mapNotNull(s.store::book), next.tableIds.orEmpty().mapNotNull(s.store::table)) to next.campaignId?.let(s.store::campaign)
        }
        game = next
        library = lib
        session.updateConfig(lib, next.house, camp, next.limits, next.pace)
        for (seat in session.state.seats) if (seat.control == Control.Remote) sendIdeas(seat.id)
        lastErrorNow = null
        bump()
    }

    private fun limit(s: String?) = s?.trim()?.take(1000)?.ifEmpty { null }

    companion object {
        private const val GO_ON = "刚才停了一下，现在从停下的地方接着讲。不要重复已经写过的内容，已经掷出的骰子照旧算数。"
        private const val CUT_OFF = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"

        fun daysSince(prevMs: Long, nowMs: Long): Int = if (prevMs <= 0L || nowMs <= prevMs) 0 else ((nowMs - prevMs) / 86_400_000L).toInt()

        suspend fun open(s: Services, gameId: String): HostTable = withContext(Dispatchers.IO) {
            val game = s.store.game(gameId) ?: throw CocException("找不到这个存档")
            val campaign = game.campaignId?.let(s.store::campaign)
            val log = s.store.log(gameId)
            // 新开的局等有了第一条记录再写，免得各设备认这一局的编号不同
            val missing = if (log.isEmpty()) emptyList() else GameLog.replay(game.seats, log).copy(branchOf = game.story).let { state ->
                (Memories.recall(state, campaign) + Ledger.recall(state, campaign)).map { Party.scoped(state, it, Seat.KP) }
            }
            HostTable(
                s, game,
                Library(game.moduleId?.let(s.store::book), game.bookIds.mapNotNull(s.store::book), game.tableIds.orEmpty().mapNotNull(s.store::table)),
                if (missing.isEmpty()) log else log + s.store.append(gameId, missing, Seat.KP),
                campaign,
            )
        }
    }

    override val title: String get() = game.title
    override val system: RuleSystem get() = game.system
    override val defaultCheck: CheckExtra? get() = if (system == RuleSystem.Custom) library.check?.let { CheckExtra(dice = it.dice, low = it.low) } else null
    override val busy: Boolean get() = working || session.busy
    override val gates: List<GateInfo> get() = waiting.map { it.first }
    override val mine: List<String> get() = session.state.seats.filter { it.control == Control.Local }.map { it.id }
    override val stances: Map<String, Stance> get() = ready.toMap()
    override var holder: String? = null
        private set

    /** 在座的真人玩家 */
    private val present: List<String>
        get() = session.state.investigators
            .filter { it.control != Control.Ai && (it.control != Control.Remote || room?.online(it.id) == true) }
            .map { it.id }

    /** 这一轮要等的人；分头行动时只等镜头所在的那组 */
    override val readyTargets: List<String> get() = present.filter(::inFocus)
    private fun inFocus(seatId: String): Boolean = session.state.focusGroup?.seats?.contains(seatId) != false

    private fun clearReady() {
        if (ready.isEmpty()) return
        ready.clear()
        room?.readyChanged(ready)
    }

    private fun pruneReady() {
        val valid = readyTargets.toSet()
        if (ready.keys.retainAll(valid)) room?.readyChanged(ready)
        holder?.let { if (it !in valid) changeHolder(null) }
    }

    override suspend fun setStance(seatId: String, stance: Stance?) {
        if (seatId == Seat.SPECTATOR || seatId == Seat.KP) throw CocException("不能为该座位切换准备状态")
        val old = if (stance == null) ready.remove(seatId) else ready.put(seatId, stance)
        if (old != stance) {
            room?.readyChanged(ready)
            bump(logChanged = false)
        }
        if (aiKp && !busy && !session.state.paused && holder == null) {
            val targets = readyTargets
            if (targets.size >= 2 && targets.all { it in readySeats }) run()
        }
    }

    // ---------- 插话 ----------

    private fun changeHolder(seatId: String?) {
        if (holder == seatId) return
        holder = seatId
        room?.deskChanged(HeldMsg(seatId))
        bump(logChanged = false)
    }

    private fun nameOf(seatId: String): String = session.state.seat(seatId)?.displayName.orEmpty()

    /** AI 主持时在下一个还没结算的动作前停下；真人主持时只是举手示意。 */
    override suspend fun hold(seatId: String, on: Boolean) {
        if (on) {
            if (seatId !in readyTargets) throw CocException("只有在座的真人玩家可以插话")
            holder?.let { if (it != seatId) throw CocException("${nameOf(it)}已经喊了“等等”，先听完再说") }
            changeHolder(seatId)
            if (aiKp && advancing) session.hold()
            return
        }
        // KP 可以替人收回，免得有人离开后卡住
        if (holder == null || (holder != seatId && seatId != Seat.KP)) return
        changeHolder(null)
        if (advancing) goOn = true
        else if (cut && aiKp && !busy && !session.state.paused) run(note = GO_ON)
    }

    override suspend fun invite(seatId: String) {
        if (seatId !in readyTargets) throw CocException("只能请主持人问在座的真人玩家")
        invited += seatId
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
        // 共用屏幕时只回顾大家都知道的
        val viewer = if (isKp) Seat.KP else mine.singleOrNull() ?: Seat.SPECTATOR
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

    override val canPonder: Boolean get() = true
    override val pondering: Boolean get() = ponders.keys.any { it in mine }

    override fun ideasFor(seatId: String): List<String> = ideas[seatId]?.takeIf { it.first == session.state.lastSeq }?.second.orEmpty()

    override fun clearIdeas() {
        ideas -= mine
        bump(logChanged = false)
    }

    private fun ideasLeft(seatId: String): Int = maxOf(0, (game.guestIdeas ?: Game.DEFAULT_GUEST_IDEAS) - (asked[seatId] ?: 0))
    private fun ideasOf(seatId: String) = IdeasMsg(ideasFor(seatId), seatId in ponders, ideasLeft(seatId))
    private fun sendIdeas(seatId: String) {
        room?.toSeat(seatId, ideasOf(seatId))
    }

    /** 替加入者想，用房主的接口，次数由房主限制。 */
    private suspend fun ponderFor(seatId: String) {
        if (ideasLeft(seatId) == 0) throw CocException(if (game.guestIdeas == 0) "房主没有开放行动灵感" else "这次开桌的行动灵感次数用完了")
        asked[seatId] = (asked[seatId] ?: 0) + 1
        try {
            think(seatId) { sendIdeas(seatId) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // 没有得到结果，不算次数
            asked[seatId] = asked.getValue(seatId) - 1
            throw e
        } finally {
            sendIdeas(seatId)
        }
    }

    override suspend fun ponder(seatId: String) = think(seatId)

    /**
     * 给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。
     * @param started 已经开始想时调用
     */
    private suspend fun think(seatId: String, started: () -> Unit = {}) {
        if (busy || seatId in ponders) throw CocException("请等这一轮结束再试")
        val state = session.state
        val seat = state.seat(seatId)
        if (seatId == Seat.KP || seat?.character == null || seat.control == Control.Ai) throw CocException("只能为真人玩家的角色想点子")
        val seq = state.lastSeq
        val log = session.log
        val shared = seat.control == Control.Local && mine.size > 1
        val avoid = ideasFor(seatId)
        val job = Job(currentCoroutineContext()[Job])
        ponders[seatId] = job
        bump(logChanged = false)
        started()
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
            ideas[seatId] = seq to items
        } catch (e: Exception) {
            // 用户点了取消；如果是整个页面关闭，仍要把取消传出去
            currentCoroutineContext().ensureActive()
            if (!job.isCancelled) throw e
        } finally {
            job.cancel()
            ponders -= seatId
            bump(logChanged = false)
        }
    }

    override fun stopPondering() = mine.forEach(::stopPondering)
    private fun stopPondering(seatId: String) {
        ponders[seatId]?.cancel()
    }

    override suspend fun answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String?) {
        val args = buildJsonObject {
            put("seat", seatId)
            put("ruling", rulingId)
            put("choice", choice.name)
            put("helper", helper)
        }
        if (busy || !inFocus(seatId)) throw CocException("请等镜头转回来、这一轮结束再决定")
        // 放弃后由玩家重新说要做什么；真人 KP 自己接着讲
        if (!aiKp || choice == RulingChoice.Drop) session.actInTurn("answer_ruling", args, seatId) else run(onlyCalled = true, before = { session.actInTurn("answer_ruling", args, seatId) })
    }

    /** 写一份结局回访草稿，由玩家核对后再存进战役。 */
    suspend fun writeEnding(): String {
        val p = s.profileFor(Role.Summary, game)
        // 玩家主持方看到的记录里可能有幕后内容，这里一律用大家都能看的
        return s.chat(Role.Summary, Prompts.ending(publicView().state, Limits(p.contextTokens, minOf(p.maxTokens, p.contextTokens / 3)), game.system), game).text.trim()
    }

    /** 从全桌公开记录提取战役草稿（供用户审阅后保存）。 */
    suspend fun extractCampaignFacts(existing: Campaign?): CampaignDraft {
        val vis = publicView().state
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
        val mineKey = mine.joinToString(",")
        val top = log.lastOrNull()?.seq ?: 0
        val viewer = mine.firstOrNull() ?: "viewer"
        viewFog.feed(log)
        val prev = playerViewCache
        if (prev != null && playerMineKey == mineKey && log.size >= playerBaseCount && playerBaseCount >= 0 && top >= playerLastSeq) {
            if (log.size == playerBaseCount && top == playerLastSeq) return prev
            var canInc = true
            val added = ArrayList<GameEvent>()
            for (i in playerBaseCount until log.size) {
                val e = log[i]
                if (e is RetractEvent) { canInc = false; break }
                val see = if (mine.isEmpty()) GameLog.isVisible(e, "-") else mine.any { GameLog.isVisible(e, it) }
                if (see) added += if (e is CombatEvent && e.combat != null) e.copy(combat = e.combat.publicFor(viewer)) else e
            }
            if (canInc) {
                val maps = viewFog.after(playerLastSeq)
                if (maps.isNotEmpty()) {
                    added.addAll(maps)
                    added.sortBy { it.seq }
                }
                if (added.isNotEmpty()) {
                    playerVisRaw.addAll(added)
                    playerVisLive.addAll(added)
                    val visTop = playerVisRaw.lastOrNull()?.seq ?: 0
                    val firstId = playerVisRaw.firstOrNull()?.id
                    val nextState = GameLog.advance(prev.state, GameLog.ListSlice(playerVisLive, playerVisLive.size), added, visTop, firstId)
                    if (nextState != null) {
                        playerBaseCount = log.size
                        playerLastSeq = top
                        return View(GameLog.ListSlice(playerVisRaw, playerVisRaw.size), nextState).also { playerViewCache = it }
                    }
                } else {
                    playerBaseCount = log.size
                    playerLastSeq = top
                    return prev
                }
            }
        }
        // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层；敌人精确数值对玩家隐藏
        val visible = ArrayList<GameEvent>(log.size)
        for (i in log.indices) {
            val e = log[i]
            val see = if (mine.isEmpty()) GameLog.isVisible(e, "-") else mine.any { GameLog.isVisible(e, it) }
            if (see) visible += if (e is CombatEvent && e.combat != null) e.copy(combat = e.combat.publicFor(viewer)) else e
        }
        val allMaps = viewFog.after(0)
        if (allMaps.isNotEmpty()) {
            visible.addAll(allMaps)
            visible.sortBy { it.seq }
        }
        playerVisRaw = visible
        val replayed = GameLog.replay(game.seats, visible)
        playerVisLive = ArrayList(replayed.events)
        playerBaseCount = log.size
        playerLastSeq = top
        playerMineKey = mineKey
        return View(GameLog.ListSlice(playerVisRaw, playerVisRaw.size), replayed).also { playerViewCache = it }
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
    private val autoRun: Boolean get() = aiKp && !busy && !session.state.paused && session.state.investigators.count { it.control != Control.Ai && inFocus(it.id) } == 1

    /**
     * 占用整桌直到完成，期间其他人不能推进。
     * @param aside 不推进剧情，暂停时也可以用
     * @param keepReady 不算新的一轮，保留各人的表态
     * @param retry 出错后点“重试”时做什么；空表示原样再做一遍
     */
    private suspend fun work(aside: Boolean = false, keepReady: Boolean = false, retry: (suspend () -> Unit)? = null, run: suspend () -> Unit) {
        if (busy) throw CocException("上一轮还在进行中")
        if (session.state.paused && !aside) throw CocException("现在是暂停状态，点“继续”后再往下玩")
        if (!keepReady) clearReady()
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
                retryAction = retry ?: { work(aside, keepReady, run = run) }
            }
            throw e
        } catch (e: CocException) {
            lastErrorNow = TurnError(e.message.orEmpty(), lastModel)
            retryAction = retry ?: { work(aside, keepReady, run = run) }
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

    /** 正在推进剧情，可以被“等等”打断。助理答话等不算。 */
    private var advancing = false
    private val stopped: Boolean get() = holder != null || session.held

    /** 这一轮要提醒主持人的事：谁让过、该给谁机会。 */
    private fun reminders(): String {
        fun names(seats: Collection<String>) = seats.joinToString("、", transform = ::nameOf)
        val players = readyTargets
        val passed = ready.filterValues { it == Stance.Pass }.keys
        val quiet = if (players.size > 1) Banter.quiet(session.state.events.filterIsInstance<MessageEvent>().map { it.by }, players) else emptyList()
        val ask = players.filter { it !in passed && (it in invited || it in quiet) }
        val here = session.state.focusGroup
        return listOfNotNull(
            if (here != null && Party.stayed(session.state.events) >= 3 && present.any { it !in here.seats }) "镜头在这一组停得有点久了，把眼前这一小段收住，然后用 split_party focus 切到另一组。" else null,
            if (passed.isEmpty()) null else "${names(passed)}这轮选择让过，不必追问，也不要替角色做决定。",
            if (ask.isEmpty()) null else "找机会自然地让${names(ask)}参与进来，例如让某个人物看向或问到对应的角色。不要催促，也不要提到有人这样要求。",
        ).joinToString("\n")
    }

    /**
     * AI KP 推进。有人喊“等等”时中途停下，插话的人说完后接着讲。
     * @param before 先结算的事，结果附在给主持人的提醒里。出错重试时不会再做一遍
     */
    private suspend fun run(ooc: Boolean = false, note: String = "", onlyCalled: Boolean = false, before: (suspend () -> String)? = null) {
        var first = before
        var notes = if (ooc) "" else listOf(carry, note, reminders()).filter { it.isNotEmpty() }.joinToString("\n")
        if (!busy && !session.state.paused) {
            invited.clear()
            cut = false
            said = null
            goOn = false
            changeHolder(null)
        }
        suspend fun once() {
            advancing = true
            session.held = false
            try {
                first?.let { settle ->
                    notes = listOf(settle(), notes).filter { it.isNotEmpty() }.joinToString("\n")
                    first = null
                }
                // 这时被“等等”打断，结果要留到接着讲的时候说
                if (!ooc) carry = if (stopped) notes else ""
                if (!stopped) round(ooc, notes, onlyCalled)
            } finally {
                advancing = false
                cut = stopped
                if (session.log.isNotEmpty()) session.recall()
            }
        }
        suspend fun go() {
            work(retry = { go() }) { once() }
            val channel = said
            if (channel != null) interjected(channel) else if (goOn && cut) run(note = GO_ON)
        }
        go()
    }

    /** 插话的人说完了，主持人从插话处接着处理。 */
    private suspend fun interjected(channel: Channel) {
        val name = holder?.let(::nameOf) ?: "有人"
        run(channel == Channel.Ooc, "刚才讲到一半时，${name}插话了。已经写下的叙述和掷出的骰子都算数；还没写出来的打算作废，先从插话的内容接着处理。", onlyCalled = true)
    }

    /** 不在战斗中时，该开口的 AI 队友。被点名的一定回应；否则按约定最多请几位，可以沉默。 */
    private suspend fun mingle(messages: List<MessageEvent>, lastKp: Int, spoke: Set<String>, onlyCalled: Boolean) {
        val free = mates.filter { it.id !in spoke }
        // 私下告诉主持人或别人的话，队友听不到
        val heard = messages.filter { x -> x.seq > lastKp && x.by != Seat.KP && free.all { x.vis.canSee(it.id) } }.map { it.text }
        val called = Banter.called(free.map { it.id to it.displayName }, heard)
        for (id in called) {
            session.playerTurn(id)
            if (stopped) return
        }
        if (called.isNotEmpty() || onlyCalled) return
        val count = when ((game.pace ?: Pace()).mates) {
            PaceMates.Quiet -> 0
            PaceMates.Normal -> 1
            PaceMates.Lively -> 2
        }
        for (id in Banter.waiting(free.map { it.id }, messages.map { it.by }, count)) {
            session.playerTurn(id, mayPass = true)
            if (stopped) return
        }
    }

    /** 一轮：非战斗时先请该开口的队友说话，再由 KP 回应；战斗中严格按行动顺序。 */
    private suspend fun round(ooc: Boolean, note: String, onlyCalled: Boolean) {
        val acted = HashSet<String>()
        if (!ooc && s.prefs.value.autoMates) {
            val messages = session.state.events.filterIsInstance<MessageEvent>()
            val lastKp = messages.lastOrNull { it.by == Seat.KP }?.seq ?: 0
            val spoke = messages.filter { it.seq > lastKp }.map { it.by }.toSet()
            if (session.state.combat == null) {
                if (lastKp > 0 && spoke.isNotEmpty()) mingle(messages, lastKp, spoke, onlyCalled)
            } else {
                val first = currentCombatAiMate(session.state)
                if (first != null && first.id !in spoke) {
                    acted += first.id
                    session.playerTurn(first.id)
                }
            }
        }
        if (stopped) return
        if (session.kpTurn(if (ooc) "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" else null, note = note)) notify(CUT_OFF)
        // KP 可能刚刚开战。开战前说过话的队友，轮到时仍要行动。
        if (stopped || ooc || session.state.combat == null || session.state.rulings.isNotEmpty()) return
        val limit = mates.size
        var i = 0
        while (i++ < limit && s.prefs.value.autoMates) {
            val next = currentCombatAiMate(session.state) ?: break
            if (!acted.add(next.id)) break
            session.playerTurn(next.id)
            if (stopped) return
            if (session.kpTurn()) notify(CUT_OFF)
            if (stopped || session.state.rulings.isNotEmpty()) return
        }
        if (session.hitCombatStepLimit) notify("本次战斗结算已到工具调用步数上限。已完成的操作已保存，可点“KP 继续”接着结算。")
    }

    /** 目前能行动的 AI 调查员 */
    val mates: List<Seat> get() = allMates.filter { inFocus(it.id) }
    private val allMates: List<Seat>
        get() = session.state.let { st -> st.investigators.filter { it.control == Control.Ai && st.status.getValue(it.id).let { x -> x.life == LifeState.Ok && x.sanity != Sanity.Permanent } } }

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean, to: List<String>?) {
        lastErrorNow = null
        retryAction = null
        session.say(seatId, channel, text, secret, to)
        if (!to.isNullOrEmpty()) {
            // 纸条不推进剧情；收到的 AI 队友私下回一句
            val asked = allMates.filter { it.id in to }.take(2)
            if (asked.isNotEmpty() && !busy && !session.state.paused) work(keepReady = true) {
                for (m in asked) session.playerTurn(m.id, replyTo = listOf(seatId) + to.filter { it != m.id })
            }
            return
        }
        if (holder == seatId) {
            // 还在停下的过程中：等掷骰等收尾后再接着讲
            if (advancing) {
                said = channel
                return
            }
            if (cut && aiKp && !busy && !session.state.paused) return interjected(channel)
            changeHolder(null)
        }
        // 镜头不在自己这边时，说的话先记下，等切过来再回应
        if (autoRun && inFocus(seatId) && holder == null) run(channel == Channel.Ooc)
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
        get() {
            if (busy || !aiKp) return false
            val events = session.state.events
            for (i in events.lastIndex downTo 0) {
                val e = events[i]
                if (!Desk.aside(e)) return e is MessageEvent && e.by == Seat.KP && e.channel != Channel.Ooc
            }
            return false
        }

    /** KP 最近一轮是否包含骰子、检定、理智、状态、线索、场景或战斗变动。 */
    val turnHasMechanics: Boolean
        get() {
            val events = session.state.events
            val last = lastSpoken(events)
            for (i in events.lastIndex downTo 0) {
                val it = events[i]
                if (it.seq <= last) break
                if (it is RollEvent || it is CheckEvent || it is TestEvent || it is SanEvent || it is StatusEvent || it is StashEvent || it is MapEvent || it is ClockEvent || it is DrawEvent || it is ClueEvent || it is SceneEvent || it is CombatEvent) return true
            }
            return false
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
                notify(CUT_OFF)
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
            if (session.kpTurn()) notify(CUT_OFF)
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

    /** 入座或换卡后，补上这名角色该记得的事。 */
    private suspend fun setSeat(seat: Seat) {
        session.setSeat(seat)
        session.recall()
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
        setSeat(Seat(id, label, control, character))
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
        setSeat(old.copy(control = control, name = label, character = character))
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
            session.stop(discard = kind != SafetyKind.Pause)
            delay(30)
        }
        session.safety(kind)
        // AI 主持时直接换方向，不用再有人开口
        if (kind == SafetyKind.Pause || !aiKp || busy || session.state.paused) return
        work {
            val hint = if (kind == SafetyKind.Skip) "有人按了“跳过”。不要描述被跳过的内容，直接从之后的场景接着讲。" else "有人按了“淡化”。用一两句话把当前内容带过，然后接着往下讲。"
            if (session.kpTurn(hint)) notify(CUT_OFF)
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

    /** 能投票的人就是 present：真人玩家，不论在哪一组。AI 队友和旁观者不投。 */
    override val ballots: BallotsMsg? get() = session.state.vote?.let { BallotsMsg(it.voteId, votes(it).size, present.size) }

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
        if (present.isEmpty()) throw CocException("没有可以投票的真人玩家")
        session.vote(VoteEvent(newId(), t, list))
        ballotsChanged()
    }

    override suspend fun cast(seatId: String, voteId: String, option: Int) {
        val v = session.state.vote?.takeIf { it.voteId == voteId } ?: throw CocException("这次投票已经结束")
        val voters = present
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
        val voters = present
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
                ready = { stances },
                onReady = { seatId, stance -> setStance(seatId, stance) },
                desk = { seat -> listOfNotNull(ideasOf(seat), timer?.takeIf { it.left > 0 }?.let { TimerMsg(it.title, it.left) }, ballots, holder?.let(::HeldMsg)) },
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
                    setSeat(seat.copy(name = name, character = character ?: seat.character))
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

    override suspend fun baseItem(seatId: String, m: BaseMsg) {
        session.act("base", m.toArgs(seatId), seatId)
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
        if (session.state.split != null) throw CocException("分头行动时不能在共用的地图上指位置")
        showPoint(name, at)
        room?.point(name, at)
    }

    /** 玩家最后一次发言。整理物品不算发言，否则“整轮重来”会找不到要重来的内容。 */
    private fun lastSpoken(events: List<GameEvent>): Int = events.lastOrNull { it is MessageEvent && it.by != Seat.KP }?.seq ?: 0

    private suspend fun guestAct(seatId: String, msg: GuestMsg) {
        when (msg) {
            is SayMsg -> say(seatId, msg.channel, msg.text, msg.secret, msg.to)
            is CheckMsg -> check(seatId, msg.skill, msg.extra)
            is RollMsg -> roll(msg.expr, seatId)
            is BaseMsg -> baseItem(seatId, msg)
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
            is HoldMsg -> hold(seatId, msg.on)
            is InviteMsg -> invite(msg.seatId)
            is RulingMsg -> answerRuling(seatId, msg.rulingId, msg.choice, msg.helper)
            is ShareMsg -> share(seatId, msg.eventId)
            is MemoryMsg -> memory(seatId, msg)
            is TalkMsg -> talk(seatId, msg.seatId, msg.text)
            is PonderMsg -> if (msg.off) stopPondering(seatId) else ponderFor(seatId)
            is AdvanceMsg -> {
                if (!inFocus(seatId) || holder != null) throw CocException("请先等当前发言结束")
                if (aiKp) advance() else throw CocException("由 KP 决定何时推进")
            }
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

    override suspend fun share(seatId: String, eventId: String) = session.share(seatId, eventId)

    override suspend fun memory(seatId: String, m: MemoryMsg) {
        session.act("remember", m.toArgs(seatId), seatId)
    }

    override suspend fun talk(seatId: String, mateId: String, text: String) {
        val s = session.state
        if (s.combat != null) throw CocException("战斗中没空聊天")
        if (busy) throw CocException("请等这一轮结束再聊")
        val mate = allMates.find { it.id == mateId } ?: throw CocException("只能找目前能说话的 AI 同伴聊天")
        if (!s.together(seatId, mateId)) throw CocException("${mate.displayName}不在这里")
        session.say(seatId, Channel.Say, text)
        work(keepReady = true) { session.playerTurn(mateId, talk = nameOf(seatId)) }
    }

    override fun publicView(): View = buildPublicView(game.seats, session.log, false)

    override suspend fun roll(expr: String, seatId: String?) {
        session.act("roll_dice", buildJsonObject {
            put("expr", expr)
            put("label", "自由掷骰")
        }, seatId ?: if (isKp) Seat.KP else mine.firstOrNull() ?: Seat.KP)
    }

    override suspend fun push(checkId: String, how: String) {
        session.push(checkId, how)
        val seat = session.state.events.filterIsInstance<CheckEvent>().lastOrNull { it.checkId == checkId }?.seatId
        if (autoRun && (seat == null || inFocus(seat))) run()
    }

    override fun close() {
        stop()
        ponders.keys.toList().forEach(::stopPondering)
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
    override val stances: Map<String, Stance> get() = guest.ready
    override val holder: String? get() = guest.holder
    override val readyTargets: List<String> get() = view.state.let { s -> s.investigators.filter { it.control != Control.Ai && s.focusGroup?.seats?.contains(it.id) != false }.map { it.id } }
    override suspend fun setStance(seatId: String, stance: Stance?) = guest.setStance(stance)
    override suspend fun hold(seatId: String, on: Boolean) = guest.act(HoldMsg(on))
    override suspend fun invite(seatId: String) = guest.act(InviteMsg(seatId))
    override suspend fun answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String?) = guest.act(RulingMsg(rulingId, choice, helper))
    override val canPonder: Boolean get() = !isSpectator && guest.ideas.let { it.left > 0 || it.pondering || it.items.isNotEmpty() }
    override val pondering: Boolean get() = guest.ideas.pondering
    override fun ideasFor(seatId: String): List<String> = if (seatId == guest.seatId && guest.ideasSeq == view.state.lastSeq) guest.ideas.items else emptyList()
    override suspend fun ponder(seatId: String) = guest.act(PonderMsg())
    override fun stopPondering() = guest.act(PonderMsg(true))
    override fun clearIdeas() = guest.dropIdeas()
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

    private var guestViewCache: View? = null
    private var guestLive = ArrayList<GameEvent>()
    private var guestBaseCount = -1
    private var guestLastSeq = -1
    private var guestSeatsRef: List<Seat>? = null

    override fun makeView(): View {
        val log = guest.log
        val seats = guest.seats
        val top = log.lastOrNull()?.seq ?: 0
        val prev = guestViewCache
        if (prev != null && guestSeatsRef === seats && log.size >= guestBaseCount && guestBaseCount >= 0 && top >= guestLastSeq) {
            if (log.size == guestBaseCount && top == guestLastSeq) return prev
            var canInc = true
            val added = ArrayList<GameEvent>(log.size - guestBaseCount)
            for (i in guestBaseCount until log.size) {
                val e = log[i]
                if (e is RetractEvent) { canInc = false; break }
                added += e
            }
            if (canInc) {
                guestLive.addAll(added)
                val next = GameLog.advance(prev.state, GameLog.ListSlice(guestLive, guestLive.size), added, top)
                if (next != null) {
                    guestBaseCount = log.size
                    guestLastSeq = top
                    return View(GameLog.ListSlice(guestLive, guestLive.size), next).also { guestViewCache = it }
                }
            }
        }
        val state = GameLog.replay(seats, log)
        guestLive = ArrayList(state.events)
        guestBaseCount = log.size
        guestLastSeq = top
        guestSeatsRef = seats
        return View(log, state).also { guestViewCache = it }
    }

    override suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean, to: List<String>?) = guest.act(SayMsg(channel, text, secret, to?.ifEmpty { null }))
    override suspend fun share(seatId: String, eventId: String) = guest.act(ShareMsg(eventId))
    override suspend fun memory(seatId: String, m: MemoryMsg) = guest.act(m)
    override suspend fun talk(seatId: String, mateId: String, text: String) = guest.act(TalkMsg(mateId, text))
    override fun publicView(): View = buildPublicView(guest.seats, guest.log, true)
    override suspend fun check(seatId: String, skill: String, extra: CheckExtra?) = guest.act(CheckMsg(skill, extra))
    override suspend fun roll(expr: String, seatId: String?) = guest.act(RollMsg(expr))
    override suspend fun push(checkId: String, how: String) = guest.act(PushMsg(checkId, how))
    override suspend fun advance() = guest.act(AdvanceMsg)
    override suspend fun baseItem(seatId: String, m: BaseMsg) = guest.act(m)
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
