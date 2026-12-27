package com.aicoc.core

import com.aicoc.core.data.Game
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.llm.ChatResult
import com.aicoc.core.llm.LlmErrorKind
import com.aicoc.core.llm.LlmException
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.HeldMsg
import com.aicoc.core.net.HoldMsg
import com.aicoc.core.net.HostMsg
import com.aicoc.core.net.InviteMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.ReadyMsg
import com.aicoc.core.net.ReadyStateMsg
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.SayMsg
import com.aicoc.core.net.Stance
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0.14：点名、沉默、插话、让过和开桌约定。 */
class BanterTest {
    private val http = OkHttpClient()

    private fun at(id: String, name: String, c: Control = Control.Ai) = Seat(id, id, c, Character.create(name))

    private suspend fun open(mock: MockLlm, pace: Pace?, manual: Boolean, vararg seats: Seat): HostTable {
        val s = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets()))
        s.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        s.setPrefs(Prefs(manualRoll = manual))
        s.store.save(Game("g", "雨夜诊所", listOf(Seat(Seat.KP, "KP", Control.Ai)) + seats, pace = pace))
        return HostTable.open(s, "g")
    }

    private fun Seen.messages(): List<String> = json.getValue("messages").jsonArray.map { it.jsonObject.getValue("content").jsonPrimitive.content }
    private val Seen.system: String get() = messages().first()
    private val Seen.request: String get() = messages().last()
    private val Seen.isMate: Boolean get() = "跑团里扮演调查员" in system
    private fun MockLlm.mates() = requests.filter { it.isMate }
    private fun said(t: HostTable) = t.session.state.events.filterIsInstance<MessageEvent>().map { it.text }

    private suspend fun until(what: String, ok: () -> Boolean) {
        repeat(600) {
            if (ok()) return
            delay(15)
        }
        throw AssertionError("等不到：$what")
    }

    @Test fun onlyTheCalledMateAnswers() = runBlocking {
        val mock = MockLlm { r, _ -> Reply(if (!r.isMate) "雨还在下。" else if ("扮演调查员 周岚" in r.system) "周岚应声。" else "长风应声。") }
        val t = open(mock, null, false, at("p1", "林默", Control.Local), at("p2", "周岚"), at("p3", "顾长风"))
        t.advance()
        t.say("p1", Channel.Say, "长风，你去看后门。", false)
        assertEquals(listOf("雨还在下。", "长风，你去看后门。", "长风应声。", "雨还在下。"), said(t))
        lacks("可以不说话", mock.mates().last().body)
        // 私下告诉主持人的话，队友听不到，不算点名
        mock.requests.clear()
        t.say("p1", Channel.Action, "我怀疑周岚拿了账本", true)
        has("可以不说话", mock.mates().single().body)
    }

    @Test fun matesMayStaySilentAndPaceDecidesHowMany() = runBlocking {
        for ((pace, asked) in listOf(PaceMates.Quiet to 0, PaceMates.Normal to 1, PaceMates.Lively to 2)) {
            val mock = MockLlm { r, _ -> Reply(if (r.isMate) "【沉默】" else "医生摇了摇头。") }
            val t = open(mock, Pace(PaceLength.Short, pace), false, at("p1", "林默", Control.Local), at("p2", "周岚"), at("p3", "顾长风"))
            val drafts = mutableListOf<String>()
            val watch = launch(start = CoroutineStart.UNDISPATCHED) { t.changes.collect { t.draft?.let { drafts += it.text } } }
            t.advance()
            t.say("p1", Channel.Say, "沈医生，账本在哪里？", false)
            watch.cancel()
            assertEquals(asked, mock.mates().size)
            assertEquals(listOf("医生摇了摇头。", "沈医生，账本在哪里？", "医生摇了摇头。"), said(t))
            assertTrue(drafts.none { '沉' in it || '【' in it })
            has("每次大约 50–120 字", mock.requests[0].body)
            // 与 C# 写出的完全一样，默认值不写
            assertEquals(if (pace == PaceMates.Normal) """{"length":"short"}""" else """{"length":"short","mates":"${pace.name.lowercase()}"}""", json.encodeToString(t.game.pace))
        }
    }

    /** 直接看会话送出的每一段草稿，不经过会合并变化的界面通知。 */
    @Test fun silenceNeverAppearsInDrafts() = runBlocking {
        var reply = "【沉默】"
        val drafts = mutableListOf<String>()
        val s = Session(
            SessionOptions(
                seats = listOf(Seat(Seat.KP, "KP", Control.Ai), at("p2", "周岚")), log = emptyList(), library = Library(null, emptyList()), house = "",
                append = { items, by -> items.mapIndexed { i, e -> GameLog.stamp(i, e, by) } },
                chat = { _, _, onText ->
                    for (c in reply) onText(c.toString())
                    ChatResult(reply)
                },
                limits = { Limits(32000, 1000) }, onDraft = { d -> d?.let { drafts += it.text } },
            ),
        )
        assertFalse(s.playerTurn("p2", mayPass = true))
        assertTrue(drafts.isEmpty())
        assertTrue(s.log.isEmpty())
        reply = "【小声】别出声。"
        assertTrue(s.playerTurn("p2", mayPass = true))
        assertEquals("【小", drafts.first())
        assertEquals(reply, drafts.last())
    }

    @Test fun holdStopsBeforeTheNextActionAndKeepsRolledDice() = runBlocking {
        var kp = 0
        val mock = MockLlm { _, _ ->
            if (++kp == 1) Reply("你贴着墙。", listOf("request_check" to """{"investigator":"林默","skill":"潜行"}""", "set_scene" to """{"title":"药房","description":"门开了"}"""))
            else Reply("门仍然关着。")
        }
        val t = open(mock, null, true, at("p1", "林默", Control.Local))
        val turn = async { t.advance() }
        until("等待掷骰") { t.gates.isNotEmpty() }
        // 正在等掷骰时喊停：这一骰照常掷完，后面的开门不再发生
        t.hold("p1", true)
        assertTrue(t.busy)
        t.say("p1", Channel.Say, "先别开门！", false)
        assertEquals(1, kp)
        while (!turn.isCompleted) {
            t.gates.firstOrNull()?.let { t.answer(it.id, it.kind == GateKind.Roll) }
            delay(5)
        }
        turn.await()
        assertEquals(listOf("你贴着墙。", "先别开门！", "门仍然关着。"), said(t))
        assertEquals(1, t.session.state.events.filterIsInstance<CheckEvent>().distinctBy { it.checkId }.size)
        assertNull(t.session.state.scene)
        has("林默插话了", mock.requests.last().request)
        assertNull(t.holder)
    }

    @Test fun holdCutsNarrationThenResumes() = runBlocking {
        var kp = 0
        val mock = MockLlm { _, _ -> if (++kp == 1) Reply("你走向后门，" + "雨声很大。".repeat(300), delayMs = 15) else Reply("接着讲。") }
        val t = open(mock, null, false, at("p1", "林默", Control.Local), at("p2", "周岚", Control.Local))
        val turn = async { t.advance() }
        until("开始叙述") { (t.draft?.text?.length ?: 0) > 20 }
        t.hold("p1", true)
        turn.await()
        assertFalse(t.busy)
        assertNull(t.lastError)
        assertEquals("p1", t.holder)
        val cut = said(t).single()
        assertTrue(cut.startsWith("你走向后门") && cut.length < 1400)
        // 同一时间只听一个人说
        has("林默", fails<CocException> { t.hold("p2", true) }.message)
        // 收回后从停下的地方接着讲
        t.hold("p1", false)
        assertEquals(listOf(cut, "接着讲。"), said(t))
        has("从停下的地方接着讲", mock.requests.last().request)
        // 两名真人时，没喊停就只记录，不自动推进
        t.say("p2", Channel.Say, "我看看窗外", false)
        assertEquals(2, kp)
    }

    @Test fun holdDuringRetryStillResumes() = runBlocking {
        var kp = 0
        val mock = MockLlm { _, _ ->
            when (++kp) {
                1 -> Reply(status = 400)
                2 -> Reply("雨声很大。".repeat(300), delayMs = 15)
                else -> Reply("接着讲。")
            }
        }
        val t = open(mock, null, false, at("p1", "林默", Control.Local))
        fails<LlmException> { t.advance() }
        val again = async { t.retry() }
        until("重试后开始叙述") { (t.draft?.text?.length ?: 0) > 20 }
        t.hold("p1", true)
        t.say("p1", Channel.Say, "等一下", false)
        again.await()
        until("说完后接着讲") { !t.busy }
        assertEquals("接着讲。", said(t).last())
        has("林默插话了", mock.requests.last().request)
    }

    /** “【沉”停在半截时也不留下。 */
    @Test fun halfWrittenSilenceIsNotKept() = runBlocking {
        lateinit var s: Session
        val written = mutableListOf<GameEvent>()
        s = Session(
            SessionOptions(
                seats = listOf(Seat(Seat.KP, "KP", Control.Ai), at("p2", "周岚")), log = emptyList(), library = Library(null, emptyList()), house = "",
                append = { items, by -> items.mapIndexed { i, e -> GameLog.stamp(i, e, by) }.also { written += it } },
                chat = { _, _, onText ->
                    onText("【沉")
                    kotlinx.coroutines.awaitCancellation()
                },
                limits = { Limits(32000, 1000) },
            ),
        )
        val turn = async { runCatching { s.playerTurn("p2", mayPass = true) } }
        delay(50)
        s.stop()
        assertEquals(LlmErrorKind.Aborted, (turn.await().exceptionOrNull() as LlmException).kind)
        assertTrue(written.isEmpty())
    }

    /** 喊过“等等”之后，停止和关闭界面仍然是整轮取消，不会接着讲。 */
    @Test fun stoppingAfterHoldStillCancelsTheTurn() = runBlocking {
        var kp = 0
        val mock = MockLlm { _, _ ->
            kp++
            Reply("雨声很大。".repeat(300), delayMs = 15)
        }
        val t = open(mock, null, false, at("p1", "林默", Control.Local))
        val stopped = async { runCatching { t.advance() } }
        until("开始叙述") { t.draft != null }
        t.hold("p1", true)
        t.say("p1", Channel.Say, "等一下", false)
        t.stop()
        assertEquals(LlmErrorKind.Aborted, (stopped.await().exceptionOrNull() as LlmException).kind)
        assertEquals(1, kp)

        // 上一次的“等等”不影响新的一轮
        val closed = launch { t.advance() }
        until("重新开始叙述") { t.draft != null }
        assertNull(t.holder)
        t.hold("p1", true)
        t.say("p1", Channel.Say, "再等一下", false)
        closed.cancel()
        closed.join()
        assertTrue(closed.isCancelled)
        delay(50)
        assertFalse(t.busy)
        assertEquals(2, kp)
    }

    @Test fun stancesAndInvitesTravelOverTheNetwork() = runBlocking {
        val net = CoroutineScope(coroutineContext + Job())
        val mock = MockLlm { _, _ -> Reply("好。") }
        val t = open(mock, null, false, at("p1", "林默", Control.Local), Seat("p2", "空位", Control.Remote))
        try {
            t.openRoom(0, net, 48921, listOf("127.0.0.1"))
            val g = RoomGuest(JoinInfo("127.0.0.1", t.roomPort, t.roomSave!!.code, "小李"), http, net, retryMs = 20)
            until("加入请求") { t.joins.isNotEmpty() }
            t.joins[0].reply(true)
            until("大厅") { g.status == GuestStatus.Lobby }
            g.sit("p2", Character.create("周岚"))
            until("入座") { g.status == GuestStatus.Playing }

            // 还要补充的人没说完之前，不会自动推进
            t.setStance("p1", Stance.Done)
            g.setStance(Stance.More)
            until("还要补充") { t.stances["p2"] == Stance.More }
            assertTrue(mock.requests.isEmpty())
            assertEquals(listOf("p1"), t.readySeats)
            g.setStance(Stance.Pass)
            until("全员表态后推进") { mock.requests.size == 1 && !t.busy }
            has("周岚这轮选择让过", mock.requests[0].request)
            until("清空表态") { g.ready.isEmpty() }

            // 加入者请主持人问问别人；记录里没有这件事
            val before = t.session.log.size
            g.act(InviteMsg("p1"))
            g.act(HoldMsg(true))
            until("喊等等") { t.holder == "p2" && g.holder == "p2" }
            assertEquals(before, t.session.log.size)
            g.act(SayMsg(Channel.Say, "我有个想法"))
            until("说完后放下") { t.holder == null && g.holder == null }
            t.advance()
            has("让林默参与进来", mock.requests.last().request)
            t.advance()
            lacks("参与进来", mock.requests.last().request)
        } finally {
            t.closeRoom()
            net.cancel()
        }
    }

    @Test fun playersCanStillAskOneMateToAct() = runBlocking {
        val mock = MockLlm { r, _ -> Reply(if (r.isMate) "周岚推了推门。" else "好。") }
        val t = open(mock, Pace(mates = PaceMates.Quiet), false, at("p1", "林默", Control.Local), at("p2", "周岚"))
        t.advance()
        t.mateTurn("p2")
        assertEquals(listOf("好。", "周岚推了推门。"), said(t))
        assertEquals(2, mock.requests.size)
    }

    @Test fun combatOrderIgnoresCalledNames() = runBlocking {
        val mock = MockLlm { r, _ -> Reply(if (r.isMate) "应声。" else "刀光一闪。") }
        val t = open(mock, null, false, at("p1", "林默", Control.Local), at("p2", "周岚"))
        t.session.act("combat", args("""{"action":"start","npcs":[{"name":"护工","dex":99,"hp":9}]}"""))
        t.say("p1", Channel.Say, "周岚，快躲开！", false)
        assertTrue(mock.mates().isEmpty())
    }

    /** 字段名与 C# 端写出的 JSON 一致。 */
    @Test fun messagesMatchTheWireFormat() {
        fun guest(m: GuestMsg, wire: String) {
            assertEquals(wire, json.encodeToString<GuestMsg>(m))
            assertEquals(m, json.decodeFromString<GuestMsg>(wire))
        }
        fun host(m: HostMsg, wire: String) {
            assertEquals(wire, json.encodeToString<HostMsg>(m))
            assertEquals(m, json.decodeFromString<HostMsg>(wire))
        }
        guest(ReadyMsg(Stance.Pass), """{"t":"ready","as":"pass"}""")
        guest(ReadyMsg(), """{"t":"ready"}""")
        guest(HoldMsg(true), """{"t":"hold","on":true}""")
        guest(InviteMsg("p1"), """{"t":"invite","seatId":"p1"}""")
        host(ReadyStateMsg(mapOf("p1" to Stance.Done, "p2" to Stance.More)), """{"t":"ready","ready":{"p1":"done","p2":"more"}}""")
        host(HeldMsg("p1"), """{"t":"held","seatId":"p1"}""")
        host(HeldMsg(), """{"t":"held"}""")
        assertEquals("""{"mates":"quiet","stop":"rare"}""", json.encodeToString(Pace(mates = PaceMates.Quiet, stop = PaceStop.Rare)))
        assertEquals("{}", json.encodeToString(Pace()))
        lacks("pace", json.encodeToString(Game("g")))
    }
}
