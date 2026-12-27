package com.aicoc.core

import com.aicoc.core.data.Campaign
import com.aicoc.core.data.Game
import com.aicoc.core.data.Transcript
import com.aicoc.core.engine.Actions
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.MemoryMsg
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.TalkMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.net.publicFor
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0.17：共同回忆、立场、谈心和跨局延续。 */
class MemoryTest {
    private val http = OkHttpClient()
    private val lin = Character.create("林默")
    private val gu = Character.create("顾长风")
    private val zhou = Character.create("周岚").copy(persona = Persona(cares = "SECRET_妹妹", line = "不伤害病人", want = "找回父亲的怀表"))

    private fun services(mock: MockLlm) = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets())).also {
        it.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        it.setPrefs(Prefs(manualRoll = false))
    }

    private suspend fun start(s: Services, id: String, campaign: String? = null, third: Control = Control.Ai): HostTable {
        val seats = listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = lin), Seat("p2", "AI", Control.Ai, zhou), Seat("p3", "丙", third, if (third == Control.Remote) null else gu))
        s.store.save(Game(id, id, seats, campaignId = campaign))
        return HostTable.open(s, id)
    }

    private fun quiet() = MockLlm { _, _ -> Reply("好。") }
    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private fun text(r: ChatRequest) = "${r.system}\n${r.messages.filterIsInstance<UserMessage>().joinToString("\n") { it.content }}"
    private fun mate(t: HostTable, seat: String) = text(Prompts.player(t.game.seats, t.session.log, seat, Limits(32000, 1000)))
    private fun wire(t: HostTable, viewer: String) = json.encodeToString(logForDevice(t.session.log, viewer))

    private suspend fun until(what: String, ok: () -> Boolean) {
        repeat(600) {
            if (ok()) return
            delay(15)
        }
        throw AssertionError("等不到：$what")
    }

    @Test fun onlyWitnessesRememberAcrossGames() = runBlocking {
        var n = 0
        val mock = MockLlm { _, _ -> if (++n == 1) Reply("沈医生压低声音。", listOf("remember" to """{"kind":"promise","text":"PROMISE_替沈医生保密","present":["林默","周岚"]}""")) else Reply("好。") }
        val s = services(mock)
        s.store.save(Campaign("c", "诊所"))
        val one = start(s, "one", "c")
        one.advance()
        val m = one.session.state.memories.single().memory
        assertEquals(MemoryKind.Promise to listOf("林默", "周岚"), m.kind to m.names)
        assertEquals(one.session.state.events[0].id, m.eventId)
        has("PROMISE_", mate(one, "p2"))
        for (x in listOf(mate(one, "p3"), wire(one, "p3"), wire(one, Seat.SPECTATOR), Transcript.toMarkdown("t", RuleSystem.Coc7, one.session.state.seats, one.session.log, true))) lacks("PROMISE_", x)
        val camp = s.store.campaign("c")!!
        s.store.save(camp.copy(memories = Memories.merge(camp.memories, one.session.state)))

        // 下一局：主持人开场就知道，在场的人记得，别人仍不知道
        val two = start(s, "two", "c")
        assertTrue(two.session.log.isEmpty())
        two.advance()
        has("PROMISE_", mock.requests.last().body)
        assertEquals(Visibility.Public, two.session.log[0].vis)
        has("PROMISE_", mate(two, "p2"))
        lacks("PROMISE_", mate(two, "p3"))
        // 兑现之后写明已了结；玩家删掉记错的，撤回剧情、重开、存回战役都不会再冒出来
        val id = two.session.state.memories.single().memory.id
        two.go("remember", """{"action":"close","id":"${id.take(8)}"}""")
        has("已了结", mate(two, "p2"))
        fails<CocException> { two.memory("p3", MemoryMsg("remove", id)) }
        two.memory("p1", MemoryMsg("remove", id))
        two.session.retractFrom(1)
        two.session.recall()
        assertTrue(two.session.state.memories.isEmpty())
        assertTrue(Memories.merge(s.store.campaign("c")!!.memories, two.session.state).isEmpty())
        assertTrue(HostTable.open(s, "two").session.state.memories.isEmpty())
    }

    @Test fun retractedRecallComesBack() = runBlocking {
        val s = services(quiet())
        s.store.save(Campaign("c", memories = listOf(Memory("m1", MemoryKind.Joke, "推车会自己走", listOf(lin.id), listOf("林默")))))
        val t = start(s, "g", "c")
        t.advance()
        assertEquals(1, t.session.state.memories.size)
        t.session.retractFrom(1)
        assertTrue(t.session.state.memories.isEmpty())
        t.advance()
        assertEquals(1, t.session.state.memories.size)
        // 重新打开已经有记录的局时，补上战役里后来新增的
        val camp = s.store.campaign("c")!!
        s.store.save(camp.copy(memories = camp.memories.orEmpty() + Memory("m2", MemoryKind.Favor, "医生帮过忙", listOf(lin.id), listOf("林默"))))
        val again = HostTable.open(s, "g")
        assertEquals(2, again.session.state.memories.size)
        assertEquals(s.store.log("g"), again.session.log)
    }

    @Test fun oneQuestAtATimeAndModelsCannotRewrite() = runBlocking {
        val t = start(services(quiet()), "g")
        t.go("remember", """{"kind":"quest","text":"找回怀表","present":["周岚"]}""")
        has("还有一件心事", fails<CocException> { t.go("remember", """{"kind":"quest","text":"寄出那封信","present":["顾长风"]}""") }.message)
        // 没在场的人不能替别人记
        fails<CocException> { t.memory("p1", MemoryMsg("add", kind = MemoryKind.Joke, text = "x", present = listOf("p2"))) }
        t.memory("p1", MemoryMsg("add", kind = MemoryKind.Joke, text = "推车会自己走", present = listOf("p1", "p2")))
        val joke = t.session.state.memories[1].memory
        // 改成只有自己在场后，周岚那边随之消失
        t.memory("p1", MemoryMsg("edit", joke.id, text = "推车自己滚下坡", present = listOf("p1")))
        lacks("推车", mate(t, "p2"))
        assertEquals("推车自己滚下坡", GameLog.replay(t.game.seats, logForDevice(t.session.log, "p1")).memories.single().memory.text)
        lacks("remove", json.encodeToString(Actions.toolsFor(RuleSystem.Coc7).single { it.name == "remember" }))
    }

    @Test fun talkStaysInCharacterAndDoesNotMoveThePlot() = runBlocking {
        val mock = MockLlm { _, _ -> Reply("“怀表是父亲留下的。”") }
        val t = start(services(mock), "g", third = Control.Remote)
        t.talk("p1", "p2", "你一直在摸口袋，丢了什么？")
        val asked = mock.requests.single().body
        has("林默来找周岚聊天", asked)
        has("找回父亲的怀表", asked)
        has("最后怎么做由真人玩家决定", asked)
        assertEquals(listOf("p1", "p2"), t.session.log.map { it.by })
        fails<CocException> { t.talk("p1", "p3", "在吗") }
        t.go("combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""")
        fails<CocException> { t.talk("p1", "p2", "在吗") }
        // 立场只有本人和 KP 知道
        lacks("SECRET_妹妹", json.encodeToString(t.game.seats.map { it.publicFor("p1") }))
        has("SECRET_妹妹", Prompts.kp(t.session.state, t.library, "", Limits(32000, 1000)).system)
        fails<CocException> { zhou.copy(persona = Persona(want = "长".repeat(301))).validated() }
        lacks("persona", json.encodeToString(lin))
    }

    @Test fun lateSeatsRecallTheirOwnPast() = runBlocking {
        val net = CoroutineScope(coroutineContext + Job())
        val s = services(quiet())
        s.store.save(Campaign("c", memories = listOf(Memory("m1", MemoryKind.Favor, "FAVOR_救过林默", listOf(lin.id, gu.id), listOf("林默", "顾长风")))))
        val t = start(s, "g", "c", Control.Remote)
        t.advance()
        lacks("FAVOR_", wire(t, "p3"))
        try {
            t.openRoom(0, net, 48924, listOf("127.0.0.1"))
            val g = RoomGuest(JoinInfo("127.0.0.1", t.roomPort, t.roomSave!!.code, "小顾"), http, net, retryMs = 20)
            until("加入请求") { t.joins.isNotEmpty() }
            t.joins[0].reply(true)
            until("大厅") { g.status == GuestStatus.Lobby }
            g.sit("p3", gu)
            until("入座后想起往事") { "FAVOR_" in json.encodeToString(g.log) }
        } finally {
            t.closeRoom()
            net.cancel()
        }
    }

    /** 字段名与 C# 端写出的 JSON 一致。 */
    @Test fun messagesMatchTheWireFormat() {
        fun guest(m: GuestMsg, wire: String) {
            assertEquals(wire, json.encodeToString<GuestMsg>(m))
            assertEquals(m, json.decodeFromString<GuestMsg>(wire))
        }
        guest(TalkMsg("p2", "在吗"), """{"t":"talk","seatId":"p2","text":"在吗"}""")
        guest(MemoryMsg("close", "m1"), """{"t":"memory","action":"close","id":"m1"}""")
        guest(MemoryMsg("add", kind = MemoryKind.Joke, text = "x", present = listOf("p1")), """{"t":"memory","action":"add","kind":"joke","text":"x","present":["p1"]}""")
        guest(MemoryMsg("add", kind = MemoryKind.Goal, text = "x", due = "天亮前"), """{"t":"memory","action":"add","kind":"goal","text":"x","due":"天亮前"}""")
        assertEquals("""{"id":"m1","kind":"quest","text":"x","who":[],"names":[]}""", json.encodeToString(Memory("m1", MemoryKind.Quest, "x")))
        lacks("memories", json.encodeToString(Campaign("c")))
    }
}
