package com.aicoc.core.net

import com.aicoc.core.Backpack
import com.aicoc.core.Cell
import com.aicoc.core.Channel
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.Control
import com.aicoc.core.GameEvent
import com.aicoc.core.GameLog
import com.aicoc.core.Memories
import com.aicoc.core.RuleSystem
import com.aicoc.core.SafetyKind
import com.aicoc.core.Seat
import com.aicoc.core.engine.Draft
import com.aicoc.core.json
import com.aicoc.core.llm.LlmErrorKind
import com.aicoc.core.llm.LlmException
import com.aicoc.core.newId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.Serializable
import java.io.IOException

@Serializable
data class TokenInfo(val name: String, val seatId: String)

/** 房间码和已入座玩家的凭证，按存档保存，重连时免审批。 */
@Serializable
data class RoomSave(
    val code: String,
    val tokens: MutableMap<String, TokenInfo> = linkedMapOf(),
)

class RoomHostOptions(
    val save: RoomSave,
    val saveChanged: () -> Unit,
    val send: (String, String) -> Unit,
    val kick: (String) -> Unit,
    val title: () -> String,
    val system: RuleSystem = RuleSystem.Coc7,
    val check: () -> CheckExtra? = { null },
    /** 开局时的座位；其后的变化在日志里 */
    val baseSeats: () -> List<Seat>,
    val seats: () -> List<Seat>,
    val log: () -> List<GameEvent>,
    val busy: () -> Boolean,
    /** 参数为连接编号、称呼、地址；房主同意后返回 true */
    val approve: suspend (String, String, String) -> Boolean,
    val assign: suspend (String, String, Character?) -> Unit,
    val act: suspend (String, GuestMsg) -> Unit,
    val ready: () -> Map<String, Stance> = { emptyMap() },
    val onReady: suspend (String, Stance?) -> Unit = { _, _ -> },
    val changed: () -> Unit = {},
    /** 新入座的人需要补发的倒计时、投票人数等，参数为座位编号 */
    val desk: (String) -> List<HostMsg> = { emptyList() },
)

/** 房主一侧的逻辑：鉴权、入座、旁观、准备、按可见范围分发。所有方法都在同一线程调用。 */
class RoomHost(private val o: RoomHostOptions) {
    private enum class Stage { New, Waiting, Lobby, Seated }

    private class Client(val address: String) {
        var name: String = ""
        var stage: Stage = Stage.New
        var token: String = ""
        var seatId: String = ""
        var sent: Int = 0
    }

    private data class Gate(val info: GateInfo, val done: (Boolean) -> Unit)

    private val clients = linkedMapOf<String, Client>()
    private val gates = linkedMapOf<String, Gate>()
    private val wrong = linkedMapOf<String, Int>()
    private val fog = com.aicoc.core.MapFogTracker()

    val seatedCount: Int get() = clients.values.count { it.stage == Stage.Seated && it.seatId != Seat.SPECTATOR }
    val spectatorCount: Int get() = clients.values.count { it.stage == Stage.Seated && it.seatId == Seat.SPECTATOR }
    fun isConnected(clientId: String): Boolean = clientId in clients
    fun online(seatId: String): Boolean = seatId != Seat.SPECTATOR && clients.values.any { it.stage == Stage.Seated && it.seatId == seatId }
    fun taken(seatId: String): Boolean = o.save.tokens.values.any { it.seatId == seatId }

    private fun send(id: String, m: HostMsg) = o.send(id, json.encodeToString<HostMsg>(m))

    private fun deny(id: String, reason: String) {
        send(id, DeniedMsg(reason))
        clients.remove(id)
        o.kick(id)
        o.changed()
    }

    fun openSeats(): List<OpenSeat> = o.seats()
        .filter { it.control == Control.Remote && it.id != Seat.KP && !taken(it.id) }
        .map { s -> OpenSeat(s.id, s.name, s.character?.let { SeatCard(it.name, it.occupation) }) }

    fun connect(id: String, address: String) {
        if ((wrong[address] ?: 0) >= 8) o.kick(id)
        else clients[id] = Client(address)
    }

    fun disconnect(id: String) {
        val c = clients.remove(id) ?: return
        // 掉线的玩家不能卡住整桌，等待中的掷骰按默认处理
        if (c.stage == Stage.Seated && c.seatId != Seat.SPECTATOR && !online(c.seatId)) {
            gates.values.filter { it.info.seatId == c.seatId }.toList().forEach { it.done(it.info.kind == GateKind.Roll) }
        }
        o.changed()
    }

    private fun validate(m: GuestMsg) {
        fun need(ok: Boolean) {
            if (!ok) throw CocException("房主无法识别这次操作")
        }
        fun filled(s: String?, max: Int) = !s.isNullOrBlank() && s.length <= max
        when (m) {
            is JoinMsg -> need(m.v == PROTOCOL_VERSION && m.code.length <= 20 && filled(m.name, 40) && m.lastSeq >= 0)
            is SitMsg -> {
                need(filled(m.seatId, 80))
                m.character?.validated()
            }
            is SayMsg -> need((m.channel == Channel.Say || m.channel == Channel.Action || m.channel == Channel.Ooc) && filled(m.text, 4000) && (m.to == null || (m.to.size <= 8 && m.to.all { filled(it, 80) })))
            is CheckMsg -> need(
                filled(m.skill, 40) && (m.extra == null || (
                    m.extra.advantage in -1..1 && m.extra.luck in 0..10 && (m.extra.dice == null || m.extra.dice.length <= 40)
                    )),
            )
            is RollMsg -> need(filled(m.expr, 100))
            is PushMsg -> need(filled(m.checkId, 80) && m.how.length <= 4000)
            is BaseMsg -> need(
                m.action in setOf("store", "take") && filled(m.base, 80) && filled(m.item, 210) && (m.count == null || m.count in 1..Backpack.MAX_COUNT),
            )
            is ItemMsg -> need(
                m.action in ItemMsg.allowed && filled(m.item, 210) && (m.count == null || m.count in 1..Backpack.MAX_COUNT) && (m.to?.length ?: 0) <= 80 &&
                    (m.container?.length ?: 0) <= 210 && (m.action == "edit") == (m.detail != null) && (m.detail == null || Backpack.valid(m.detail)),
            )
            is WallMsg -> need(
                m.action.length <= 20 && listOf(m.id, m.ref, m.title, m.from, m.to).all { (it?.length ?: 0) <= 80 } && (m.text?.length ?: 0) <= 500,
            )
            is SafetyMsg, is BallotMsg -> Unit
            is TokenMsg -> Cell.parse(m.to)
            is PointMsg -> Cell.parse(m.at)
            is InviteMsg -> need(filled(m.seatId, 80))
            is RulingMsg -> need(filled(m.rulingId, 80) && (m.helper?.length ?: 0) <= 80)
            is ShareMsg -> need(filled(m.eventId, 80))
            is TalkMsg -> need(filled(m.seatId, 80) && filled(m.text, 2000))
            is MemoryMsg -> need(
                (m.dueDays == null || m.dueDays in 1..3650) && filled(m.action, 20) && (m.due?.length ?: 0) <= 40 && (m.id?.length ?: 0) <= 80 && (m.text?.length ?: 0) <= Memories.MAX_TEXT && (m.present == null || (m.present.size <= 8 && m.present.all { filled(it, 80) })),
            )
            is AnswerMsg, AdvanceMsg, SpectateMsg, is ReadyMsg, is HoldMsg, is PonderMsg -> Unit
        }
    }

    suspend fun message(id: String, raw: String) {
        val c = clients[id] ?: return
        val m = try {
            json.decodeFromString<GuestMsg>(raw).also(::validate)
        } catch (e: Exception) {
            if (e !is IllegalArgumentException && e !is CocException && e !is NullPointerException) throw e
            if (c.stage == Stage.New) deny(id, "两端软件版本不一致，请都更新到最新版")
            else send(id, ErrorMsg(if (e is CocException) e.message.orEmpty() else "房主无法识别这次操作"))
            return
        }
        try {
            when {
                m is JoinMsg && c.stage == Stage.New -> join(id, c, m)
                m is SitMsg && c.stage == Stage.Lobby -> sit(id, c, m)
                m is SpectateMsg && c.stage == Stage.Lobby -> spectate(id, c)
                m is AnswerMsg && c.stage == Stage.Seated -> {
                    if (c.seatId == Seat.SPECTATOR) send(id, ErrorMsg("旁观者只能观看，不能操作"))
                    else gates[m.id]?.takeIf { it.info.seatId == c.seatId }?.done?.invoke(m.ok)
                }
                // 安全牌人人可按，包括旁观者；“继续”留给在座的人
                m is SafetyMsg && c.stage == Stage.Seated -> {
                    if (c.seatId == Seat.SPECTATOR && m.kind == SafetyKind.Resume) send(id, ErrorMsg("由在座的玩家决定何时继续"))
                    else o.act(c.seatId, m)
                }
                m is ReadyMsg && c.stage == Stage.Seated -> {
                    if (c.seatId == Seat.SPECTATOR) send(id, ErrorMsg("旁观者只能观看，不能操作"))
                    else o.onReady(c.seatId, m.stance)
                }
                (m is SayMsg || m is CheckMsg || m is RollMsg || m is PushMsg || m is AdvanceMsg || m is HoldMsg || m is InviteMsg || m is RulingMsg || m is PonderMsg || m is ShareMsg || m is MemoryMsg || m is TalkMsg || m is BaseMsg || m is ItemMsg || m is TokenMsg || m is PointMsg || m is WallMsg || m is BallotMsg) && c.stage == Stage.Seated -> {
                    if (c.seatId == Seat.SPECTATOR) send(id, ErrorMsg("旁观者只能观看，不能操作"))
                    else o.act(c.seatId, m)
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: LlmException) {
            if (id in clients && e.kind != LlmErrorKind.Aborted) send(id, ErrorMsg(e.message.orEmpty()))
        } catch (e: CocException) {
            if (id in clients) send(id, ErrorMsg(e.message.orEmpty()))
        }
    }

    private suspend fun join(id: String, c: Client, m: JoinMsg) {
        if (m.code != o.save.code) {
            wrong[c.address] = (wrong[c.address] ?: 0) + 1
            deny(id, "房间码不正确")
            return
        }
        c.name = m.name.trim()
        val known = m.token?.let { o.save.tokens[it] }
        if (m.token != null && known != null) {
            clients.entries.filter { it.key != id && it.value.token == m.token }.map { it.key }.forEach { deny(it, "你在另一处重新加入了") }
            c.token = m.token
            welcome(id, c, known.seatId, m.lastSeq)
            return
        }
        c.stage = Stage.Waiting
        send(id, WaitMsg)
        o.changed()
        val ok = o.approve(id, c.name, c.address)
        if (id !in clients) return
        if (!ok) {
            deny(id, "房主没有同意加入")
            return
        }
        c.stage = Stage.Lobby
        send(id, LobbyMsg(o.title(), openSeats(), o.system))
        o.changed()
    }

    private suspend fun sit(id: String, c: Client, m: SitMsg) {
        val open = openSeats().find { it.id == m.seatId }
        if (open == null) {
            send(id, LobbyMsg(o.title(), openSeats(), o.system))
            throw CocException("这个座位已经有人了")
        }
        if (open.character == null && m.character == null) throw CocException("请选择一张角色卡")
        val token = newId()
        o.save.tokens[token] = TokenInfo(c.name, m.seatId)
        try {
            o.assign(m.seatId, c.name, if (open.character == null) m.character else null)
        } catch (e: Throwable) {
            o.save.tokens.remove(token)
            throw e
        }
        o.saveChanged()
        // 等待期间可能已掉线；凭证保留，对方重新加入后仍可由房主收回座位
        if (id in clients) {
            c.token = token
            welcome(id, c, m.seatId, 0)
        }
        clients.entries.filter { it.value.stage == Stage.Lobby }.map { it.key }.forEach { send(it, LobbyMsg(o.title(), openSeats(), o.system)) }
    }

    private fun spectate(id: String, c: Client) {
        val token = newId()
        o.save.tokens[token] = TokenInfo(c.name, Seat.SPECTATOR)
        o.saveChanged()
        c.token = token
        welcome(id, c, Seat.SPECTATOR, 0)
    }

    private fun welcome(id: String, c: Client, seatId: String, lastSeq: Int) {
        val log = o.log()
        val top = log.lastOrNull()?.seq ?: 0
        val from = if (lastSeq <= top) lastSeq else 0
        c.stage = Stage.Seated
        c.seatId = seatId
        c.sent = top
        send(
            id,
            WelcomeMsg(
                o.title(), seatId, c.token, o.baseSeats().map { it.publicFor(seatId) },
                from, logForDevice(log, seatId, from, fog), o.busy(), o.system, o.check(), o.ready(),
            ),
        )
        if (seatId != Seat.SPECTATOR) {
            gates.values.filter { it.info.seatId == seatId }.forEach { send(id, GateMsg(it.info)) }
        }
        o.desk(seatId).forEach { send(id, it) }
        o.changed()
    }

    /** 日志有新内容时调用，把各人可见的部分发出去。 */
    fun sync() {
        val log = o.log()
        val top = log.lastOrNull()?.seq ?: 0
        var any = false
        for (c in clients.values) if (c.stage == Stage.Seated && c.sent < top) { any = true; break }
        if (!any) return
        fog.feed(log)
        for ((id, c) in clients) {
            if (c.stage != Stage.Seated || c.sent >= top) continue
            val events = logForDevice(log, c.seatId, c.sent, fog)
            c.sent = top
            if (events.isNotEmpty()) send(id, EventsMsg(events))
        }
    }

    private fun broadcast(m: HostMsg) {
        var raw: String? = null
        for ((id, c) in clients) {
            if (c.stage != Stage.Seated) continue
            val s = raw ?: json.encodeToString<HostMsg>(m).also { raw = it }
            o.send(id, s)
        }
    }

    fun draftChanged(d: Draft?) {
        if (d?.private == true) return
        val to = d?.to
        if (to == null) broadcast(DraftMsg(d))
        else {
            val raw = json.encodeToString<HostMsg>(DraftMsg(d.copy(to = null)))
            for ((id, c) in clients) {
                if (c.stage == Stage.Seated && c.seatId in to) o.send(id, raw)
            }
        }
    }

    fun deskChanged(m: HostMsg) = broadcast(m)

    fun point(name: String, at: String) = broadcast(PointedMsg(name, at))

    fun busyChanged(busy: Boolean) = broadcast(BusyMsg(busy))

    fun readyChanged(ready: Map<String, Stance>) = broadcast(ReadyStateMsg(ready.toMap()))

    fun toSeat(seatId: String, m: HostMsg) {
        for ((id, c) in clients) {
            if (c.stage == Stage.Seated && c.seatId == seatId) send(id, m)
        }
    }

    /** 请远程玩家确认掷骰或花费幸运；不在线时直接取默认值。 */
    suspend fun ask(info: GateInfo): Boolean {
        if (!online(info.seatId)) return info.kind == GateKind.Roll
        val done = CompletableDeferred<Boolean>()
        gates[info.id] = Gate(info) { done.complete(it) }
        toSeat(info.seatId, GateMsg(info))
        return try {
            done.await()
        } finally {
            gates.remove(info.id)
            toSeat(info.seatId, GateDoneMsg(info.id))
        }
    }

    /** 收回座位，原来的人需要重新加入。 */
    fun release(seatId: String) {
        o.save.tokens.entries.filter { it.value.seatId == seatId }.map { it.key }.forEach { o.save.tokens.remove(it) }
        o.saveChanged()
        clients.entries.filter { it.value.seatId == seatId }.map { it.key }.forEach { deny(it, "房主收回了你的座位") }
        o.changed()
    }
}
