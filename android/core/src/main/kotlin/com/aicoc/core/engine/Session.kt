package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.data.Campaign
import com.aicoc.core.llm.AssistantMessage
import com.aicoc.core.llm.ChatMessage
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.ChatResult
import com.aicoc.core.llm.LlmErrorKind
import com.aicoc.core.llm.LlmException
import com.aicoc.core.llm.StopReason
import com.aicoc.core.llm.ToolCall
import com.aicoc.core.llm.ToolDef
import com.aicoc.core.llm.ToolMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** Vision 用来读图，没有单独设置时用 KP 的模型 */
enum class Role(val key: String) { Kp("kp"), Player("player"), Summary("summary"), Vision("vision") }

/** @param private 只有 KP 能看到，如助理的回答 */
@Serializable
data class Draft(val seatId: String, val text: String, val private: Boolean = false)

/** 生成期间的当前阶段与步骤，用于等待提示。 */
@Serializable
data class TurnProgress(val phase: String, val step: Int = 0, val startedAt: Long = 0)

class SessionOptions(
    val seats: List<Seat>,
    val log: List<GameEvent>,
    val library: Library,
    val house: String,
    /** 写入存储，返回带序号的事件。第二个参数是发起者座位。 */
    val append: suspend (List<GameEvent>, String) -> List<GameEvent>,
    val chat: suspend (Role, ChatRequest, (String) -> Unit) -> ChatResult,
    val limits: (Role) -> Limits,
    val gates: Gates? = null,
    val rng: Rng = Dice.crypto,
    val onChanged: () -> Unit = {},
    /** 正在生成的文字；null 表示清空 */
    val onDraft: (Draft?) -> Unit = {},
    val onProgress: (TurnProgress?) -> Unit = {},
    val system: RuleSystem = RuleSystem.Coc7,
    val campaign: Campaign? = null,
    /** 把当前地图画成带坐标的图片（data: URL）。由界面提供，没有底图或做不到时返回空 */
    val picture: (suspend (MapState) -> String?)? = null,
    /** 安全边界的说明，见 Desk.limits */
    val safety: String = "",
)

/** 一局游戏的回合流程。所有方法都在同一线程（界面线程）调用。 */
class Session(private val o: SessionOptions) {
    private companion object {
        const val MAX_STEPS = 12
    }

    private var library = o.library
    private var house = o.house
    private var campaign = o.campaign
    private var safety = o.safety
    private fun tools(): List<ToolDef> = Actions.toolsFor(o.system, library.rules.isNotEmpty(), o.picture != null && state.board?.tiles?.isNotEmpty() == true, library.tables.isNotEmpty())
    private fun lookupTools(): List<ToolDef> = tools().filter { it.name.startsWith("lookup_") }

    var log: List<GameEvent> = o.log
        private set
    private var cached: GameState? = null
    private val writing = Mutex()
    private var running: Job? = null

    val state: GameState get() = cached ?: GameLog.replay(o.seats, log).also { cached = it }
    val busy: Boolean get() = running != null

    /** 停止时连同写到一半的文字一起丢掉 */
    private var discard = false

    // 最后一步仍在调用工具，主持人还没有机会说明结果。
    internal var hitCombatStepLimit = false
        private set

    /** @param discard 不保留写到一半的文字 */
    fun stop(discard: Boolean = false) {
        if (discard) this.discard = true
        running?.cancel()
    }

    /** 所有写入排队进行。不可中断，否则内存与存储会不一致。 */
    private suspend fun emit(items: List<GameEvent>, by: String = Seat.KP) = update(by) { items }

    /** 排到时才按最新状态生成事件，中间不会插入别的写入。 */
    private suspend fun update(by: String = Seat.KP, build: (GameState) -> List<GameEvent>) = withContext(NonCancellable) {
        val wrote = writing.withLock {
            val items = build(state)
            if (items.isNotEmpty()) {
                log = log + o.append(items, by)
                cached = null
            }
            items.isNotEmpty()
        }
        if (wrote) o.onChanged()
    }

    private fun context(by: String = Seat.KP): ActionContext = ActionContext({ state }, { emit(it, by) }, o.rng, o.gates, { library.searchModule(it, 5) }, { library.searchLore(it, 5) }, o.system, { library.searchRules(it, 5) }, library.check, { update(by, it) }, ::lookMap, library.tables)

    /** 带着问题看一次底图。结果只交给 KP，不写进记录。 */
    private suspend fun lookMap(question: String): String {
        val board = state.board?.takeIf { it.tiles.isNotEmpty() }
        val picture = board?.let { o.picture?.invoke(it) } ?: throw CocException("当前地图没有底图可看，请以地图文字说明为准")
        return o.chat(Role.Vision, Prompts.lookMap(board, picture, question)) {}.text.trim().ifEmpty { throw CocException("读图模型没有回答，请以地图文字说明为准") }
    }

    /** 开局后更换模组、故事书、规则书、战役或额外要求，下一轮起生效。 */
    fun updateConfig(library: Library, house: String, campaign: Campaign? = null, safety: String = "") {
        this.safety = safety
        this.library = library
        this.house = house
        this.campaign = campaign
        o.onChanged()
    }

    // ---------- 真人操作 ----------

    /** @param secret 只让 KP 知道；自己仍能看到 */
    suspend fun say(seatId: String, channel: Channel, text: String, secret: Boolean = false) {
        val seat = state.seat(seatId) ?: throw CocException("座位不存在")
        if (text.isBlank()) return
        val vis = if (!secret) Visibility.Public else if (seatId == Seat.KP) Visibility.Kp else Visibility.Seats(listOf(seatId))
        emit(listOf(MessageEvent(channel, seat.displayName, text.trim(), vis)), seatId)
    }

    suspend fun narrate(text: String, vis: Visibility = Visibility.Public) {
        if (text.isNotBlank()) emit(listOf(MessageEvent(Channel.Narration, "KP", text.trim(), vis)))
    }

    suspend fun npc(name: String, text: String, vis: Visibility = Visibility.Public) {
        if (text.isNotBlank()) emit(listOf(MessageEvent(Channel.Npc, name.trim().ifEmpty { "NPC" }, text.trim(), vis)))
    }

    /** 真人 KP 直接使用与 AI KP 相同的动作。 */
    suspend fun act(name: String, args: JsonObject): String = act(name, args, Seat.KP)

    /** @param by 发起者座位；玩家整理自己的物品时为他的座位 */
    suspend fun act(name: String, args: JsonObject, by: String): String = Actions.run(context(by), name, args)

    suspend fun push(checkId: String, how: String): String {
        val seatId = state.events.filterIsInstance<CheckEvent>().lastOrNull { it.checkId == checkId }?.seatId
        if (seatId != null && how.isNotBlank()) say(seatId, Channel.Action, "（孤注一掷）${how.trim()}")
        return Actions.push(context(), checkId)
    }

    /** 撤回到某条之前。线索墙、投票和安全牌不随剧情撤回，按原来的发起者重新写入。 */
    suspend fun retractFrom(seq: Int) {
        if (busy) throw CocException("请先停止正在进行的生成")
        withContext(NonCancellable) {
            writing.withLock {
                val kept = Desk.kept(state.events, seq)
                log = log + o.append(listOf(RetractEvent(seq)), Seat.KP)
                for (e in kept) log = log + o.append(listOf(e), e.by)
                cached = null
            }
            o.onChanged()
        }
    }

    /** 安全牌。不记发起者。 */
    suspend fun safety(kind: SafetyKind) = update(Desk.ANYONE) { s ->
        val same = (kind == SafetyKind.Pause && s.paused) || (kind == SafetyKind.Resume && !s.paused)
        if (same) emptyList() else listOf(SafetyEvent(kind))
    }

    /** 投票的开始和结束由房主写入，票数在外面算好。 */
    suspend fun vote(e: VoteEvent) = emit(listOf(e))

    suspend fun setSeat(seat: Seat, removed: Boolean = false) {
        if (busy) throw CocException("请先停止正在进行的生成")
        emit(listOf(SeatEvent(seat, removed)))
    }

    /** 房主手动修正数值，不触发伤害或昏迷检定。 */
    suspend fun correctStatus(seatId: String, target: Status, reason: String = "") {
        if (busy) throw CocException("请先停止正在进行的生成")
        val seat = Actions.findSeat(state, seatId)
        val before = state.status.getValue(seat.id)
        val diff = Status.diff(seat.character!!, before, target, reason) ?: return
        emit(listOf(StatusEvent(seat.id, diff.first, diff.second)))
    }

    /** 查看或修改前情摘要。强制仅 KP 可见，不会发给其他设备。 */
    suspend fun setSummary(text: String) {
        if (busy) throw CocException("请先停止正在进行的生成")
        val trimmed = text.trim()
        val cur = state.summary
        if (cur == null && trimmed.isEmpty()) return
        emit(listOf(SummaryEvent(if (trimmed.isEmpty()) 0 else cur?.upToSeq ?: 0, trimmed)))
    }

    /** 发放图片手书（地图、信件、照片），可指定只给某些玩家。 */
    suspend fun sendHandout(title: String, caption: String, image: String, vis: Visibility = Visibility.Public) {
        if (busy) throw CocException("请先停止正在进行的生成")
        val t = title.trim()
        if (t.isEmpty() || t.length > 80) throw CocException("请填写手书标题（1–80 字）")
        val cap = caption.trim()
        if (cap.length > 1000) throw CocException("手书说明不能超过 1000 字")
        if (!image.startsWith("data:image/", ignoreCase = true) || image.length > 1_600_000) {
            throw CocException("手书图片格式不正确或体积过大")
        }
        emit(listOf(HandoutEvent(newId(), t, cap, image, vis)))
    }

    // ---------- AI ----------

    private var turnStarted = 0L

    fun reportThinking(phase: String = "思考中", step: Int = 0) = setProgress(phase, step)
    private fun setProgress(phase: String, step: Int = 0) = o.onProgress(TurnProgress(phase, step, turnStarted))

    private fun toolLabel(name: String): String = when (name) {
        "lookup_module" -> "查模组"
        "lookup_lore" -> "查资料"
        "lookup_rules" -> "查规则书"
        "request_check", "opposed_check", "npc_check" -> "处理检定"
        "san_check" -> "理智检定"
        "attack" -> "计算攻击"
        "npc_attack", "apply_damage" -> "计算伤害"
        "roll_dice" -> "掷骰"
        "combat" -> "更新战斗"
        "give_clue" -> "记录线索"
        "move_item" -> "整理物品"
        "clock" -> "推进进度钟"
        "draw_table" -> "抽表"
        "look_map" -> "看地图"
        "draw_map" -> "画地图"
        "move_token", "map_area", "map_door", "reveal_map", "switch_map" -> "更新地图"
        "set_scene" -> "切换场景"
        else -> "执行工具"
    }

    private suspend fun <T> turn(run: suspend () -> T): T {
        if (running != null) throw CocException("上一轮还在进行中")
        turnStarted = System.currentTimeMillis()
        discard = false
        try {
            return coroutineScope {
                val job = async { run() }
                running = job
                job.await()
            }
        } catch (_: CancellationException) {
            // 整个界面被关闭时照常向上取消；只有用户点“停止”才转成提示
            currentCoroutineContext().ensureActive()
            throw LlmException.aborted()
        } finally {
            running = null
            o.onProgress(null)
            o.onDraft(null)
            o.onChanged()
        }
    }

    /** 流式请求一次；中途停止时保留已经写出的文字。 */
    private suspend fun stream(role: Role, r: ChatRequest, seatId: String, private: Boolean = false, step: Int = 0, keep: suspend (String) -> Unit): ChatResult {
        val text = StringBuilder()
        var started = false
        try {
            val res = o.chat(role, r) {
                if (!started) {
                    started = true
                    setProgress("正在输出", step)
                }
                text.append(it)
                o.onDraft(Draft(seatId, text.toString(), private))
            }
            currentCoroutineContext().ensureActive()
            if (res.stop == StopReason.Refusal) throw LlmException(LlmErrorKind.Request, "模型拒绝了这次内容。可以换个描述方式，或在设置里换一个模型")
            return res
        } catch (e: CancellationException) {
            if (text.isNotBlank() && !discard) withContext(NonCancellable) { keep(text.toString()) }
            throw e
        }
    }

    private suspend fun answer(c: ToolCall, allowed: List<ToolDef>, allTools: List<ToolDef>): ToolMessage = try {
        if (c.error != null) throw CocException(c.error)
        if (allowed !== allTools && allowed.none { it.name == c.name }) throw CocException("助理不能使用这个工具")
        ToolMessage(c.id, c.name, Actions.run(context(), c.name, c.args, fromModel = true))
    } catch (e: CocException) {
        ToolMessage(c.id, c.name, e.message.orEmpty(), true)
    }

    /** AI KP 推进一轮：叙述与工具调用交替，直到把行动权交回玩家。返回叙述是否被长度上限截断。 */
    suspend fun kpTurn(hint: String? = null, allowTools: Boolean = true): Boolean = turn {
        hitCombatStepLimit = false
        summarize()
        val request = Prompts.kp(state, library, house, o.limits(Role.Kp), hint, o.system, campaign, safety)
        val activeTools = if (allowTools) tools() else emptyList()
        val added = mutableListOf<ChatMessage>()
        var spoke = false
        var truncated = false
        for (step in 0 until MAX_STEPS) {
            setProgress("等待模型响应", step + 1)
            val r = stream(Role.Kp, ChatRequest(request.system, request.messages + added, activeTools), Seat.KP, step = step + 1) { narrate(it) }
            if (r.text.isNotBlank()) {
                narrate(r.text)
                spoke = true
            }
            o.onDraft(null)
            truncated = r.stop == StopReason.Length
            if (!allowTools || r.toolCalls.isEmpty()) break
            added += AssistantMessage(r.text, r.toolCalls, r.native)
            for (c in r.toolCalls) {
                currentCoroutineContext().ensureActive()
                setProgress(toolLabel(c.name), step + 1)
                added += answer(c, activeTools, activeTools)
            }
            currentCoroutineContext().ensureActive()
            hitCombatStepLimit = step + 1 == MAX_STEPS && state.combat != null
        }
        if (spoke || hitCombatStepLimit) truncated else throw LlmException(LlmErrorKind.Protocol, "模型没有输出叙述内容，可以重试或换一个模型")
    }

    /** 让一名 AI 调查员行动。 */
    suspend fun playerTurn(seatId: String) = turn {
        val seat = Actions.findSeat(state, seatId)
        val st = state.status.getValue(seat.id)
        if (st.life != LifeState.Ok || st.sanity == Sanity.Permanent) throw CocException("${seat.displayName}目前无法行动")
        val prefix = Regex("\\A${Regex.escape(seat.displayName)}$S*[:：]$S*")
        suspend fun save(t: String) = say(seat.id, Channel.Action, t.trim().replace(prefix, ""))
        setProgress("等待 ${seat.displayName} 行动")
        val r = stream(Role.Player, Prompts.player(o.seats, log, seat.id, o.limits(Role.Player), o.system, campaign, safety), seat.id) { save(it) }
        if (r.text.isBlank()) throw LlmException(LlmErrorKind.Protocol, "模型没有输出内容，可以重试")
        save(r.text)
    }

    /** 真人 KP 向助理提问，只有 KP 可见。 */
    suspend fun ask(question: String) {
        val q = question.trim()
        if (q.isEmpty()) return
        turn {
            val request = Prompts.assistant(state, library, house, o.limits(Role.Kp), q, o.system, campaign, safety)
            val allTools = tools()
            val lookups = lookupTools()
            emit(listOf(AssistantEvent("user", q)))
            suspend fun save(t: String) = emit(listOf(AssistantEvent("assistant", t.trim())))
            val added = mutableListOf<ChatMessage>()
            for (step in 0 until 5) {
                setProgress("助理思考中", step + 1)
                val r = stream(Role.Kp, ChatRequest(request.system, request.messages + added, lookups), Seat.KP, true, step + 1) { save(it) }
                if (r.toolCalls.isEmpty()) {
                    if (r.text.isBlank()) throw LlmException(LlmErrorKind.Protocol, "模型没有输出内容，可以重试")
                    save(r.text)
                    return@turn
                }
                added += AssistantMessage(r.text, r.toolCalls, r.native)
                // 助理只能查资料，不能改动游戏
                for (c in r.toolCalls) {
                    setProgress(toolLabel(c.name), step + 1)
                    added += answer(c, lookups, allTools)
                }
            }
            throw LlmException(LlmErrorKind.Protocol, "助理查阅次数过多仍没有答复，请换个问法")
        }
    }

    /** 对话接近上限时，把较早的部分压缩成摘要。原始记录不删除。 */
    private suspend fun summarize() {
        val s = state
        val budget = Prompts.historyBudget(s, library, house, o.limits(Role.Kp), o.system, campaign, safety)
        val pending = Prompts.unsummarized(s)
        val sizes = pending.map { Retrieval.estimateTokens(Prompts.eventText(it, s.seats)) + 4 }
        if (sizes.sum() <= budget * 0.8) return
        // 保留最近约四成预算的原文
        var keep = 0
        var cut = pending.size
        while (cut > 0 && keep + sizes[cut - 1] <= budget * 0.4) keep += sizes[--cut]
        cut = minOf(cut, pending.size - 1)
        // 摘要模型的窗口可能更小，分批压缩
        setProgress("整理前情摘要")
        val limit = o.limits(Role.Summary)
        val room = maxOf(1500, limit.context - limit.output - 2500)
        var from = 0
        while (from < cut) {
            var to = from
            var used = 0
            while (to < cut && (to == from || used + sizes[to] <= room)) used += sizes[to++]
            val r = o.chat(Role.Summary, Prompts.summarize(state, pending.subList(from, to), o.system)) {}
            if (r.text.isBlank() || r.stop == StopReason.Refusal) throw LlmException(LlmErrorKind.Protocol, "生成前情摘要失败，请重试或更换摘要模型")
            emit(listOf(SummaryEvent(pending[to - 1].seq, r.text.trim())))
            from = to
        }
    }
}
