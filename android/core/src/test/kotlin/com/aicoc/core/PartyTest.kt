package com.aicoc.core

import com.aicoc.core.data.Game
import com.aicoc.core.data.Transcript
import com.aicoc.core.engine.Draft
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.AssistantMessage
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.DraftMsg
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.HostMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.SayMsg
import com.aicoc.core.net.ShareMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import com.aicoc.core.play.Unsent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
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

/** 0.16：递纸条、分头行动、转述和公共桌面。重点是谁都不能看到不该看的。 */
class PartyTest {
    private val http = OkHttpClient()
    private val split = """{"action":"split","groups":[{"title":"诊所组","members":["林默","周岚"]},{"title":"后门组","members":["顾长风"]}]}"""

    private fun at(id: String, name: String, c: Control = Control.Local) = Seat(id, id, c, if (c == Control.Remote) null else Character.create(name))

    private suspend fun open(mock: MockLlm, kp: Control, vararg seats: Seat): HostTable {
        val s = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets()))
        s.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        s.setPrefs(Prefs(manualRoll = false))
        s.store.save(Game("g", "雨夜诊所", listOf(Seat(Seat.KP, "KP", kp)) + seats))
        return HostTable.open(s, "g")
    }

    private fun quiet() = MockLlm { _, _ -> Reply("好。") }
    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private fun HostTable.wire(viewer: String) = json.encodeToString(logForDevice(session.log, viewer))
    private inline fun <reified T : GameEvent> HostTable.all() = session.state.events.filterIsInstance<T>()
    private fun body(r: ChatRequest) = r.messages.joinToString("\n") { if (it is UserMessage) it.content else (it as? AssistantMessage)?.content.orEmpty() }
    private fun Seen.messages(): List<String> = json.getValue("messages").jsonArray.map { it.jsonObject.getValue("content").jsonPrimitive.content }
    private val Seen.isMate: Boolean get() = "跑团里扮演" in messages().first()
    private fun none(text: String, vararg bad: String) = bad.forEach { lacks(it, text) }

    private suspend fun until(what: String, ok: () -> Boolean) {
        repeat(600) {
            if (ok()) return
            delay(15)
        }
        throw AssertionError("等不到：$what")
    }

    private suspend fun join(t: HostTable, net: CoroutineScope, seat: String?, name: String = "", token: String? = null, onChanged: () -> Unit = {}): RoomGuest {
        val g = RoomGuest(JoinInfo("127.0.0.1", t.roomPort, t.roomSave!!.code, seat ?: "路人", token), http, net, retryMs = 20, onChanged = onChanged)
        if (token == null) {
            until("加入请求") { t.joins.isNotEmpty() }
            t.joins[0].reply(true)
            until("大厅") { g.status == GuestStatus.Lobby }
            if (seat == null) g.spectate() else g.sit(seat, Character.create(name))
        }
        until("入座") { g.status == GuestStatus.Playing }
        return g
    }

    @Test fun notesReachOnlyTheirReaders() = runBlocking {
        val mock = MockLlm { r, _ -> Reply(if (r.isMate) "REPLY_ZHOU" else "好。") }
        val t = open(mock, Control.Ai, at("p1", "林默"), at("p2", "周岚", Control.Ai), at("p3", "顾长风", Control.Ai))
        t.say("p1", Channel.Say, "NOTE_LIN", false, listOf("p2"))
        // 只有收到纸条的 AI 队友私下回答，主持人不推进
        val asked = mock.requests.single()
        assertTrue(asked.isMate)
        has("林默私下对周岚说了话", asked.messages().last())
        for (viewer in listOf("p3", Seat.SPECTATOR)) none(t.wire(viewer), "NOTE_LIN", "REPLY_ZHOU")
        has("NOTE_LIN", t.wire("p1").substringBefore("REPLY_ZHOU", ""))
        fails<CocException> { t.say("p1", Channel.Say, "x", false, listOf("p9")) }
        // 导出、公共桌面和别的队友的提示词里都没有
        lacks("NOTE_LIN", Transcript.toMarkdown("t", RuleSystem.Coc7, t.session.state.seats, t.session.log))
        lacks("NOTE_LIN", json.encodeToString(t.publicView().log))
        lacks("NOTE_LIN", body(Prompts.player(t.game.seats, t.session.log, "p3", Limits(32000, 1000))))
        has("NOTE_LIN", body(Prompts.kp(t.session.state, t.library, "", Limits(32000, 1000))))
    }

    @Test fun splitGroupsNeverSeeEachOther() = runBlocking {
        var n = 0
        val mock = MockLlm { _, _ ->
            when (++n) {
                1 -> Reply("你们分头走。", listOf("split_party" to split, "set_scene" to """{"title":"SECRET_PHARMACY","description":""}"""))
                2 -> Reply("SECRET_LEDGER 就在柜子里。", listOf("apply_damage" to """{"investigator":"林默","damage":"2"}""", "split_party" to """{"action":"focus","to":"顾长风"}"""))
                3 -> Reply("SECRET_ALLEY 里有人抽烟。")
                else -> Reply("好。")
            }
        }
        val net = CoroutineScope(coroutineContext + Job())
        val t = open(mock, Control.Ai, at("p1", "林默"), at("p2", "空位", Control.Remote), at("p3", "空位", Control.Remote))
        try {
            t.openRoom(0, net, 48923, listOf("127.0.0.1"))
            val zhou = join(t, net, "p2", "周岚")
            var back: RoomGuest? = null
            val drafts = mutableListOf<String>()
            val gu = join(t, net, "p3", "顾长风", onChanged = { back?.draft?.let { drafts += it.text } })
            back = gu
            val spec = join(t, net, null)
            fun seen(g: RoomGuest) = json.encodeToString(g.log)
            t.advance()
            until("镜头切到后门组") { (gu.log.lastOrNull() as? MessageEvent)?.text == "SECRET_ALLEY 里有人抽烟。" }
            none(seen(gu), "SECRET_PHARMACY", "SECRET_LEDGER")
            assertTrue(drafts.isNotEmpty() && drafts.none { "LEDGER" in it })
            has("SECRET_LEDGER", seen(zhou))
            lacks("SECRET_ALLEY", seen(zhou))
            lacks("SECRET", seen(spec))
            lacks("SECRET_ALLEY", json.encodeToString(t.view.log))
            lacks("SECRET", json.encodeToString(t.publicView().log))
            lacks("SECRET", json.encodeToString(spec.log))
            // 受伤也不会让另一组知道
            assertTrue(t.all<StatusEvent>().any { it.seatId == "p1" })
            assertTrue(gu.log.none { it is StatusEvent && it.seatId == "p1" })

            // 只等镜头所在那组；只有一个人时，说完就推进
            assertEquals(listOf("p3"), t.readyTargets)
            t.say("p1", Channel.Action, "SECRET_LIN_WAITS", false)
            assertEquals(3, n)
            gu.act(SayMsg(Channel.Action, "我躲到垃圾桶后面"))
            until("后门组推进") { n == 4 && !t.busy }
            has("镜头在“后门组”", mock.requests.last().messages().last())

            // 共用地图不能动，也不能隔着两处转交东西
            has("分头行动", fails<CocException> { t.go("draw_map", """{"title":"x","width":5,"height":5}""") }.message)
            fails<CocException> { t.point("A1") }
            t.go("update_status", """{"investigator":"林默","add_items":["账本"]}""")
            has("不在这里", fails<CocException> { t.go("move_item", """{"investigator":"林默","action":"give","item":"账本","to":"顾长风"}""") }.message)
            has("公共物品", fails<CocException> { t.go("move_item", """{"investigator":"林默","action":"stash","item":"账本"}""") }.message)
            // 投票仍然算全体
            t.startVote("要不要会合", listOf("要", "不要"))
            assertEquals(3, t.ballots!!.total)
            t.endVote(true)

            // 断线重连后仍然只有该看的
            val token = gu.token
            gu.close()
            val again = join(t, net, "p3", token = token)
            none(seen(again), "SECRET_PHARMACY", "SECRET_LEDGER", "SECRET_LIN", "账本")

            // 会合：伤势补上，经历不补
            t.go("split_party", """{"action":"join"}""")
            until("会合") { GameLog.replay(again.seats, again.log).split == null && again.log.any { it is StatusEvent && it.seatId == "p1" } }
            assertEquals(t.session.state.status.getValue("p1").hp, GameLog.replay(again.seats, again.log).status.getValue("p1").hp)
            none(seen(again), "SECRET_PHARMACY", "SECRET_LEDGER", "SECRET_LIN", "账本")

            // 由玩家决定告诉大家什么
            val ledger = t.all<MessageEvent>().single { it.text.startsWith("SECRET_LEDGER") }
            again.act(ShareMsg(ledger.id))
            val before = t.session.log.size
            delay(100)
            assertEquals(before, t.session.log.size)
            zhou.act(ShareMsg(ledger.id))
            until("周岚转述") { "SECRET_LEDGER" in seen(again) }
            assertTrue(again.log.any { it is MessageEvent && it.by == "p2" && "告诉了大家" in it.text })
        } finally {
            t.closeRoom()
            net.cancel()
        }
    }

    @Test fun sharedCluesKeepTheirCard() = runBlocking {
        val t = open(quiet(), Control.Local, at("p1", "林默"), at("p2", "周岚"), at("p3", "顾长风"))
        t.go("give_clue", """{"title":"药瓶","text":"标签被撕掉了","to":["林默"]}""")
        t.go("split_party", split)
        val clue = t.session.state.clueList.single()
        t.share("p1", clue.id)
        // 分头时只告诉身边的人
        val now = t.session.state.clueList.single()
        assertEquals(clue.clueId to Visibility.Seats(listOf("p1", "p2")), now.clueId to now.vis)
        fails<CocException> { t.share("p3", now.id) }
        t.go("split_party", """{"action":"join"}""")
        t.share("p2", now.id)
        assertEquals(Visibility.Public, t.session.state.clueList.single().vis)
    }

    @Test fun splitRulesAreChecked() = runBlocking {
        val t = open(quiet(), Control.Local, at("p1", "林默"), at("p2", "周岚"), at("p3", "顾长风", Control.Ai))
        suspend fun refused(a: String, why: String) = has(why, fails<CocException> { t.go("split_party", a) }.message)
        refused("""{"action":"join"}""", "没有分头行动")
        refused("""{"action":"split","groups":[{"title":"甲","members":["林默"]},{"title":"乙","members":["周岚"]}]}""", "顾长风")
        refused("""{"action":"split","groups":[{"title":"甲","members":["林默","周岚"]},{"title":"乙","members":["林默","顾长风"]}]}""", "同时在两组")
        t.go("split_party", split)
        // 战斗只有在场的人参加，打完才能会合或切换
        t.go("combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""")
        assertEquals(listOf("p1", "p2"), t.session.state.combat!!.order.mapNotNull { it.seatId }.sorted())
        refused("""{"action":"join"}""", "结束")
        refused("""{"action":"focus","to":"后门组"}""", "结束")
        lacks("护工", t.wire("p3"))
        t.go("combat", """{"action":"end"}""")
        t.go("split_party", """{"action":"focus","to":"后门组"}""")
        assertEquals("后门组", t.session.state.focusGroup!!.title)
    }

    /** 几个人共用一台设备时，草稿、回顾都只能是每个人都能看的。 */
    @Test fun sharedScreensShowOnlyWhatEveryoneMaySee() = runBlocking {
        var n = 0
        val mock = MockLlm { _, _ ->
            when (++n) {
                1 -> Reply("SECRET_LEDGER 就在柜子里。".repeat(20), delayMs = 1)
                else -> Reply("好。")
            }
        }
        val t = open(mock, Control.Ai, at("p1", "林默"), at("p2", "周岚"), at("p3", "顾长风"))
        t.session.narrate("雨还在下。")
        t.go("split_party", split)
        val drafts = mutableListOf<Draft>()
        val watch = launch(start = CoroutineStart.UNDISPATCHED) { t.changes.collect { t.draft?.let { drafts += it } } }
        t.advance()
        watch.cancel()
        assertTrue(drafts.isEmpty())
        t.generateRecap()
        val asked = mock.requests.last().body
        has("雨还在下", asked)
        lacks("SECRET_LEDGER", asked)
    }

    /** 字段名与 C# 端写出的 JSON 一致。 */
    @Test fun messagesMatchTheWireFormat() {
        fun guest(m: GuestMsg, wire: String) {
            assertEquals(wire, json.encodeToString<GuestMsg>(m))
            assertEquals(m, json.decodeFromString<GuestMsg>(wire))
        }
        guest(SayMsg(Channel.Say, "嘘", to = listOf("p2")), """{"t":"say","channel":"say","text":"嘘","secret":false,"to":["p2"]}""")
        guest(SayMsg(Channel.Say, "嘘"), """{"t":"say","channel":"say","text":"嘘","secret":false}""")
        guest(ShareMsg("e1"), """{"t":"share","eventId":"e1"}""")
        assertFalse("\"to\"" in json.encodeToString<HostMsg>(DraftMsg(Draft("p1", "x"))))
        assertFalse("whisper" in json.encodeToString(Unsent("x")))
        assertNull(json.decodeFromString<Unsent>("""{"text":"x"}""").whisper)
    }
}
