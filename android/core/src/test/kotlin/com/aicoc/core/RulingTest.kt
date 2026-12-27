package com.aicoc.core

import com.aicoc.core.data.Game
import com.aicoc.core.data.Transcript
import com.aicoc.core.engine.Actions
import com.aicoc.core.llm.LlmException
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.HostMsg
import com.aicoc.core.net.IdeasMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.PonderMsg
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.RulingMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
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

/** 0.15：先问清再掷骰、桌规、加入者的行动灵感。 */
class RulingTest {
    private val http = OkHttpClient()
    private val offer = """{"investigator":"林默","skill":"潜行","difficulty":"hard","goal":"躲进送药推车混进去","risk":"被护工撞见会挨盘问","fail":"SECRET_BOILER"}"""

    private fun at(id: String, name: String, c: Control = Control.Local) = Seat(id, id, c, Character.create(name))
    private val empty = Seat("p2", "空位", Control.Remote)

    private suspend fun open(mock: MockLlm, kp: Control = Control.Ai, ideas: Int? = null, vararg more: Seat, manual: Boolean = false): HostTable {
        val s = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets()))
        s.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        s.setPrefs(Prefs(manualRoll = manual))
        s.store.save(Game("g", "雨夜诊所", listOf(Seat(Seat.KP, "KP", kp), at("p1", "林默")) + more, guestIdeas = ideas))
        return HostTable.open(s, "g")
    }

    private val Seen.request: String get() = json.getValue("messages").jsonArray.last().jsonObject.getValue("content").jsonPrimitive.content
    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private inline fun <reified T : GameEvent> HostTable.all() = session.state.events.filterIsInstance<T>()
    private val HostTable.asked: String get() = view.state.rulings[0].rulingId

    private suspend fun until(what: String, ok: () -> Boolean) {
        repeat(600) {
            if (ok()) return
            delay(15)
        }
        throw AssertionError("等不到：$what")
    }

    private fun room(mock: MockLlm, kp: Control, ideas: Int?, run: suspend (HostTable, RoomGuest, List<String>) -> Unit) = runBlocking {
        val net = CoroutineScope(coroutineContext + Job())
        val t = open(mock, kp, ideas, empty)
        try {
            t.go("whisper", """{"to":["林默"],"text":"WHISPER_LIN"}""")
            t.openRoom(0, net, 48922, listOf("127.0.0.1"))
            val errors = mutableListOf<String>()
            val g = RoomGuest(JoinInfo("127.0.0.1", t.roomPort, t.roomSave!!.code, "小李"), http, net, retryMs = 20, onFailed = { errors += it })
            until("加入请求") { t.joins.isNotEmpty() }
            t.joins[0].reply(true)
            until("大厅") { g.status == GuestStatus.Lobby }
            g.sit("p2", Character.create("周岚"))
            until("入座") { g.status == GuestStatus.Playing }
            run(t, g, errors)
        } finally {
            t.closeRoom()
            net.cancel()
        }
    }

    @Test fun offerStopsTheTurnThenRollsOnlyWhenAccepted() = runBlocking<Unit> {
        var n = 0
        val mock = MockLlm { _, _ -> if (++n == 1) Reply("推车就停在后门。", listOf("offer_ruling" to offer, "set_scene" to """{"title":"诊所内","description":""}""")) else Reply("雨声盖住了轮子的响动。") }
        val t = open(mock)
        t.say("p1", Channel.Action, "我躲进送药推车混进去", false)
        // 问完就停：没有掷骰，也没有先把人写进诊所
        assertEquals(1, n)
        assertFalse(t.busy)
        val r = t.view.state.rulings.single()
        assertEquals(Triple("躲进送药推车混进去", "潜行（困难）", "被护工撞见会挨盘问"), Triple(r.goal, r.check, r.risk))
        assertNull(t.session.state.scene)
        assertTrue(t.all<CheckEvent>().isEmpty())
        // 失败的后果只有 KP 知道
        lacks("SECRET_BOILER", json.encodeToString(t.view.log))
        lacks("SECRET_BOILER", json.encodeToString(logForDevice(t.session.log, "p1")))
        lacks("SECRET_BOILER", Transcript.toMarkdown("t", RuleSystem.Coc7, t.session.state.seats, t.session.log))

        fails<CocException> { t.answerRuling("p9", r.rulingId, RulingChoice.Do) }
        t.answerRuling("p1", r.rulingId, RulingChoice.Do)
        assertEquals(listOf(Triple("潜行", Difficulty.Hard, "躲进送药推车混进去")), t.all<CheckEvent>().map { Triple(it.skillName, it.result.difficulty, it.reason) }.distinct())
        has("林默决定照做", mock.requests.last().request)
        has("SECRET_BOILER", mock.requests.last().request)
        assertTrue(t.view.state.rulings.isEmpty())
        fails<CocException> { t.answerRuling("p1", r.rulingId, RulingChoice.Do) }
    }

    @Test fun safetyStopsEvenWhileWaitingForTheRoll() = runBlocking {
        val mock = MockLlm { _, _ -> Reply("天亮了。") }
        val t = open(mock, manual = true)
        t.go("offer_ruling", offer)
        val turn = async { runCatching { t.answerRuling("p1", t.asked, RulingChoice.Do) } }
        until("等待掷骰") { t.gates.isNotEmpty() }
        t.safety(SafetyKind.Pause)
        assertTrue(turn.await().exceptionOrNull() is LlmException)
        assertTrue(t.session.state.paused)
        assertFalse(t.busy)
        assertTrue(t.gates.isEmpty())
        assertTrue(t.session.log.none { it is CheckEvent })
        assertTrue(mock.requests.isEmpty())
    }

    /** 等掷骰时喊“等等”：结算结果和失败的后果留到接着讲时再告诉主持人。 */
    @Test fun settledResultSurvivesAnInterruption() = runBlocking {
        val mock = MockLlm { _, _ -> Reply("好。") }
        val t = open(mock, manual = true)
        t.go("offer_ruling", offer)
        val turn = async { t.answerRuling("p1", t.asked, RulingChoice.Do) }
        until("等待掷骰") { t.gates.isNotEmpty() }
        t.hold("p1", true)
        while (!turn.isCompleted) {
            t.gates.firstOrNull()?.let { t.answer(it.id, it.kind == com.aicoc.core.net.GateKind.Roll) }
            delay(5)
        }
        turn.await()
        assertTrue(mock.requests.isEmpty())
        assertEquals("p1", t.holder)
        t.say("p1", Channel.Say, "我先屏住呼吸", false)
        val told = mock.requests.single().request
        for (x in listOf("林默决定照做", "SECRET_BOILER", "林默插话了")) has(x, told)
        // 说过一次就不再重复
        t.advance()
        lacks("林默决定照做，结果如下", mock.requests.last().request)
    }

    @Test fun retryAfterAnErrorDoesNotRollAgain() = runBlocking {
        var n = 0
        val mock = MockLlm { _, _ -> if (++n == 1) Reply(status = 400) else Reply("好。") }
        val t = open(mock)
        t.go("offer_ruling", offer)
        fails<LlmException> { t.answerRuling("p1", t.asked, RulingChoice.Do) }
        val rolled = t.session.log.count { it is CheckEvent }
        assertTrue(rolled > 0)
        t.retry()
        assertEquals(rolled, t.session.log.count { it is CheckEvent })
        has("林默决定照做", mock.requests.last().request)
    }

    @Test fun changingMindHelpAndDrop() = runBlocking {
        val mock = MockLlm { _, _ -> Reply("好。") }
        val t = open(mock, more = arrayOf(at("p2", "周岚", Control.Ai)))
        // AI 队友不用征求同意；写错技能时马上报错，不会等到答应之后
        fails<CocException> { t.go("offer_ruling", offer.replace("林默", "周岚")) }
        fails<CocException> { t.go("offer_ruling", """{"investigator":"林默","goal":"敲门","fail":""}""") }
        t.go("offer_ruling", offer)
        t.answerRuling("p1", t.asked, RulingChoice.Drop)
        assertTrue(mock.requests.isEmpty())
        t.go("offer_ruling", offer)
        t.answerRuling("p1", t.asked, RulingChoice.Help, "p2")
        has("林默想请周岚帮忙", mock.requests.last().request)
        assertTrue(t.all<CheckEvent>().isEmpty())
        // 直接改口：重新写行动就算
        t.go("offer_ruling", offer)
        t.say("p1", Channel.Action, "算了，我去敲门", false)
        assertTrue(t.view.state.rulings.isEmpty())
        // 只有代价、不用掷骰
        t.go("offer_ruling", """{"investigator":"林默","goal":"翻过后墙","risk":"衣服会湿透","fail":""}""")
        t.answerRuling("p1", t.asked, RulingChoice.Do)
        has("不用掷骰，直接叙述结果", mock.requests.last().request)
    }

    @Test fun humanKpRulesOnceAndKeepsTheHouseRule() {
        val mock = MockLlm { _, _ -> Reply("好。") }
        room(mock, Control.Local, null) { t, g, _ ->
            t.go("offer_ruling", offer.replace("林默", "周岚"))
            until("加入者看到裁定") { g.log.any { it is RulingEvent } }
            assertTrue(g.log.none { it is RulingNoteEvent })
            g.act(RulingMsg(g.log.filterIsInstance<RulingEvent>().single().rulingId, RulingChoice.Do))
            until("由加入者掷骰") { t.all<CheckEvent>().isNotEmpty() || g.gates.isNotEmpty() }
            g.gates.firstOrNull()?.let { g.answer(it.id, true) }
            until("照做后掷骰") { t.all<CheckEvent>().isNotEmpty() }
            until("等候幸运或结算完毕") { !t.busy || g.gates.any { it.kind == GateKind.Luck } }
            g.gates.firstOrNull { it.kind == GateKind.Luck }?.let { g.answer(it.id, false) }
            until("裁定已完成") { !t.busy }
            assertTrue(mock.requests.isEmpty())

            t.go("house_rule", """{"text":"推车里只能藏一个人"}""")
            fails<CocException> { t.go("house_rule", """{"text":"推车里只能藏一个人"}""") }
            // 撤回剧情不会丢掉桌规，之后换 AI 主持也照此处理
            t.session.retractFrom(1)
            val rule = t.session.state.houseRules.single()
            until("加入者看到桌规") { GameLog.replay(emptyList(), g.log).houseRules.size == 1 }
            t.setKpControl(Control.Ai)
            t.advance()
            has("推车里只能藏一个人", mock.requests.last().body)
            t.go("house_rule", """{"id":"${rule.ruleId}","remove":true}""")
            assertTrue(t.session.state.houseRules.isEmpty())
        }
    }

    @Test fun guestsGetTheirOwnIdeasWithinTheHostsLimit() {
        val mock = MockLlm { _, _ -> Reply("- 翻看登记簿\n- 向沈医生搭话", delayMs = 5) }
        room(mock, Control.Ai, 1) { t, g, errors ->
            until("还能用一次") { g.ideas.left == 1 }
            g.act(PonderMsg())
            until("正在想") { g.ideas.pondering }
            assertFalse(t.pondering)
            until("收到灵感") { !g.ideas.pondering && g.ideas.items.size == 2 }
            assertEquals(IdeasMsg(listOf("翻看登记簿", "向沈医生搭话"), false, 0), g.ideas)
            // 只用本人看得到的内容；房主自己的灵感互不影响
            lacks("WHISPER_LIN", mock.requests.single().body)
            assertTrue(t.ideasFor("p1").isEmpty())
            g.act(PonderMsg())
            until("次数用完") { errors.size == 1 }
            has("次数用完", errors[0])
            assertEquals(1, mock.requests.size)
            t.updateGame(t.game.copy(guestIdeas = 0))
            until("关闭") { g.ideas.left == 0 }
            t.updateGame(t.game.copy(guestIdeas = 5))
            until("放宽后可以再用") { g.ideas.left == 4 }
        }
    }

    @Test fun failedIdeasDoNotCountAndGuestsCanStop() {
        var n = 0
        val mock = MockLlm { _, _ -> if (++n == 1) Reply(status = 400) else Reply("- 翻看登记簿\n".repeat(200), delayMs = 10) }
        room(mock, Control.Ai, 2) { t, g, errors ->
            until("还能用两次") { g.ideas.left == 2 }
            g.act(PonderMsg())
            until("报错") { errors.size == 1 }
            until("失败不算次数") { !g.ideas.pondering && g.ideas.left == 2 }
            g.act(PonderMsg())
            until("正在想") { g.ideas.pondering && n == 2 }
            // 两个座位各想各的
            assertTrue(t.ideasFor("p2").isEmpty() && !t.pondering)
            g.act(PonderMsg(true))
            until("停下") { !g.ideas.pondering }
            assertTrue(g.ideas.items.isEmpty())
            assertEquals(1, errors.size)
        }
    }

    @Test fun hostCannotDecideForAPlayerOrSilentlyAddHouseRules() = runBlocking {
        var n = 0
        val mock = MockLlm { _, _ ->
            if (++n == 1) Reply("", listOf("house_rule" to """{"text":"玩家必须答应"}""", "answer_ruling" to """{"ruling":"known","seat":"kp","choice":"do"}"""))
            else Reply("你可以再想想。")
        }
        val store = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets()))
        store.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        store.setPrefs(Prefs(manualRoll = false))
        store.store.save(Game("g2", "雨夜诊所", listOf(Seat(Seat.KP, "KP", Control.Ai), at("p1", "林默"))))
        store.store.append("g2", listOf(RulingEvent("known", "p1", "进药房", risk = "会被看见")), Seat.KP)
        val reopened = HostTable.open(store, "g2")
        reopened.advance()
        assertEquals(1, reopened.session.state.rulings.size)
        assertTrue(reopened.session.state.houseRules.isEmpty())
        assertTrue(reopened.session.log.none { it is RulingAnswerEvent })
    }

    @Test fun everyRuleSystemHasItsOwnRulingTool() {
        for ((s, field) in mapOf(RuleSystem.Coc7 to "difficulty", RuleSystem.Dnd5e to "dc", RuleSystem.Cpred to "dv", RuleSystem.Custom to "dice"))
            has("\"$field\"", json.encodeToString(Actions.toolsFor(s).single { it.name == "offer_ruling" }))
    }

    /** 字段名与 C# 端写出的 JSON 一致。 */
    @Test fun messagesMatchTheWireFormat() {
        fun guest(m: GuestMsg, wire: String) {
            assertEquals(wire, json.encodeToString<GuestMsg>(m))
            assertEquals(m, json.decodeFromString<GuestMsg>(wire))
        }
        guest(RulingMsg("r1", RulingChoice.Help, "p2"), """{"t":"ruling","rulingId":"r1","choice":"help","helper":"p2"}""")
        guest(RulingMsg("r1", RulingChoice.Do), """{"t":"ruling","rulingId":"r1","choice":"do"}""")
        guest(PonderMsg(), """{"t":"ponder","off":false}""")
        assertEquals("""{"t":"ideas","items":["看窗外"],"pondering":false,"left":3}""", json.encodeToString<HostMsg>(IdeasMsg(listOf("看窗外"), false, 3)))
        val note: GameEvent = RulingNoteEvent("r1", args("""{"skill":"潜行","bonus":1}"""), "后果", id = "e", seq = 1)
        assertEquals(note, json.decodeFromString<GameEvent>(json.encodeToString(note)))
        // 就算发来的事件标成公开，写入时也强制只给 KP
        assertEquals(Visibility.Kp, GameLog.stamp(0, RulingNoteEvent("r1", vis = Visibility.Public), Seat.KP).vis)
        lacks("removed", json.encodeToString<GameEvent>(HouseRuleEvent("h1", "一条")))
        lacks("guestIdeas", json.encodeToString(Game("g")))
    }
}
