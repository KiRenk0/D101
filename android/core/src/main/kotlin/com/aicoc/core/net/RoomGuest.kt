package com.aicoc.core.net

import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.GameEvent
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.engine.Draft
import com.aicoc.core.json
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.net.Proxy
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.channels.Channel as Mailbox

enum class GuestStatus { Connecting, Waiting, Lobby, Playing, Offline, Denied }

/** @param token 上次入座时得到的凭证，用来直接回到原座位 */
@Serializable
data class JoinInfo(val host: String, val port: Int, val code: String, val name: String, val token: String? = null)

/** 加入者一侧：连接、断线重连、维护本机可见的日志。所有状态只在 scope 的线程上读写。 */
class RoomGuest(
    private val info: JoinInfo,
    http: OkHttpClient,
    scope: CoroutineScope,
    private val retryMs: Long = 1000,
    private val onFailed: (String) -> Unit = {},
    private val onToken: (String) -> Unit = {},
    /** 有人在地图上指了某个格子：名字和坐标 */
    private val onPoint: (String, String) -> Unit = { _, _ -> },
    /** 倒计时：标题和剩余秒数，0 表示停止 */
    private val onTimer: (String, Int) -> Unit = { _, _ -> },
    private val onChanged: () -> Unit = {},
) {
    // 局域网直连，不走系统代理
    private val http = http.newBuilder().proxy(Proxy.NO_PROXY).connectTimeout(10, TimeUnit.SECONDS).pingInterval(15, TimeUnit.SECONDS).readTimeout(0, TimeUnit.SECONDS).build()
    private var ws: WebSocket? = null

    var status = GuestStatus.Connecting
        private set
    var reason = ""
        private set
    var title = ""
        private set
    var system = RuleSystem.Coc7
        private set
    var check: CheckExtra? = null
        private set
    var open: List<OpenSeat> = emptyList()
        private set
    var seatId = ""
        private set
    var seats: List<Seat> = emptyList()
        private set
    var log: List<GameEvent> = emptyList()
        private set
    var ballots: BallotsMsg? = null
        private set
    var draft: Draft? = null
        private set
    var busy = false
        private set
    var ready: Map<String, Stance> = emptyMap()
        private set

    /** 谁喊了“等等” */
    var holder: String? = null
        private set
    var ideas = IdeasMsg(emptyList(), false, 0)
        private set

    /** 收到灵感时的局面；之后有新内容就不再适用 */
    var ideasSeq = 0
        private set
    var gates: List<GateInfo> = emptyList()
        private set
    var token: String? = info.token
        private set

    private val job: Job = scope.launch { run() }

    private suspend fun run() {
        var tries = 0
        while (true) {
            val request = try {
                Request.Builder().url("ws://${info.host}:${info.port}").build()
            } catch (_: IllegalArgumentException) {
                status = GuestStatus.Denied
                reason = "房间地址不正确"
                onChanged()
                return
            }
            val inbox = Mailbox<String>(Mailbox.UNLIMITED)
            val socket = http.newWebSocket(request, object : WebSocketListener() {
                override fun onMessage(webSocket: WebSocket, text: String) {
                    inbox.trySend(text)
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(1000, null)
                    inbox.close()
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    inbox.close()
                }
            })
            ws = socket
            // 连上之前发送的消息会排队
            send(JoinMsg(PROTOCOL_VERSION, info.code, info.name, token, log.lastOrNull()?.seq ?: 0))
            try {
                for (text in inbox) {
                    tries = 0
                    receive(withContext(Dispatchers.Default) { json.decodeFromString<HostMsg>(text) })
                    if (status == GuestStatus.Denied) break
                }
            } catch (_: IllegalArgumentException) {
                // 看不懂的消息：断开重来
            } finally {
                ws = null
                socket.cancel()
            }
            draft = null
            busy = false
            ready = emptyMap()
            holder = null
            ideas = ideas.copy(pondering = false)
            gates = emptyList()
            if (status == GuestStatus.Denied) {
                onChanged()
                return
            }
            status = GuestStatus.Offline
            onChanged()
            delay(minOf(10_000, retryMs shl minOf(4, tries++)))
        }
    }

    private fun receive(m: HostMsg) {
        when (m) {
            WaitMsg -> status = GuestStatus.Waiting
            is DeniedMsg -> {
                status = GuestStatus.Denied
                reason = m.reason
            }
            is LobbyMsg -> {
                status = GuestStatus.Lobby
                title = m.title
                open = m.seats
                system = m.system
            }
            is WelcomeMsg -> {
                status = GuestStatus.Playing
                title = m.title
                seatId = m.seatId
                seats = m.seats
                busy = m.busy
                system = m.system
                check = m.check
                ready = m.ready.orEmpty()
                log = log.filter { it.seq <= m.from } + m.events
                if (m.token != token) {
                    token = m.token
                    onToken(m.token)
                }
            }
            is EventsMsg -> {
                val last = log.lastOrNull()?.seq ?: 0
                log = log + m.events.filter { it.seq > last }
            }
            is DraftMsg -> draft = m.draft
            is BusyMsg -> busy = m.busy
            is ReadyStateMsg -> ready = m.ready
            is IdeasMsg -> {
                ideas = m
                ideasSeq = log.lastOrNull()?.seq ?: 0
            }
            is HeldMsg -> holder = m.seatId
            is GateMsg -> gates = gates.filter { it.id != m.gate.id } + m.gate
            is GateDoneMsg -> gates = gates.filter { it.id != m.id }
            is ErrorMsg -> onFailed(m.text)
            is PointedMsg -> onPoint(m.name, m.at)
            is TimerMsg -> onTimer(m.title, m.seconds)
            is BallotsMsg -> ballots = m
        }
        onChanged()
    }

    private fun send(m: GuestMsg) {
        ws?.send(json.encodeToString<GuestMsg>(m))
    }

    /** 掉线时操作会丢失，直接告诉用户。 */
    fun act(m: GuestMsg) {
        if (status != GuestStatus.Playing) throw CocException("与房主的连接已断开，正在重连")
        send(m)
    }

    fun sit(seatId: String, character: Character?) = send(SitMsg(seatId, character?.copy(settled = null)))

    fun spectate() = send(SpectateMsg)

    fun setStance(stance: Stance?) = act(ReadyMsg(stance))

    fun dropIdeas() {
        ideas = ideas.copy(items = emptyList())
        onChanged()
    }

    fun answer(id: String, ok: Boolean) {
        act(AnswerMsg(id, ok))
        gates = gates.filter { it.id != id }
        onChanged()
    }

    fun close() = job.cancel()
}
