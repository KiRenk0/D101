package com.aicoc.core

import com.aicoc.core.data.Backup
import com.aicoc.core.data.Game
import com.aicoc.core.data.Transcript
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.BallotMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.SafetyMsg
import com.aicoc.core.net.WallMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DeskTest {
    private val http = OkHttpClient()

    private suspend fun open(mock: MockLlm, second: Control? = null): Pair<Services, HostTable> {
        val s = Services(memoryStore(), MemorySecrets(), http, mock.client(MemorySecrets()))
        s.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        s.store.installTables()
        s.setPrefs(Prefs(manualRoll = false))
        s.store.save(
            Game(
                "g", "桌",
                listOfNotNull(
                    Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "甲", character = Character.create("林默")),
                    second?.let { Seat("p2", "乙", it, if (it == Control.Remote) null else Character.create("周岚")) },
                ),
                tableIds = listOf("sample-poker", "sample-night"), lines = "虐待动物", veils = "血腥",
            ),
        )
        return s to HostTable.open(s, "g")
    }

    private fun quiet() = MockLlm { _, _ -> Reply("好。") }
    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private fun HostTable.sent(viewer: String) = logForDevice(session.log, viewer)
    private fun HostTable.seen(viewer: String) = GameLog.replay(emptyList(), sent(viewer))
    private inline fun <reified T : GameEvent> HostTable.all() = session.log.filterIsInstance<T>()

    private suspend fun until(what: String, ok: () -> Boolean) {
        repeat(600) {
            if (ok()) return
            delay(15)
        }
        throw AssertionError("等不到：$what")
    }

    /** 房间的收发都放在测试自己的线程上，与应用里一致。 */
    private fun room(second: Control, mock: MockLlm, run: suspend CoroutineScope.(HostTable, CoroutineScope) -> Unit) = runBlocking {
        val net = CoroutineScope(coroutineContext + Job())
        val (_, t) = open(mock, second)
        try {
            t.openRoom(0, net, 48920, listOf("127.0.0.1"))
            run(t, net)
        } finally {
            t.closeRoom()
            net.cancel()
        }
    }

    private suspend fun join(t: HostTable, net: CoroutineScope, name: String, seat: String?, onTimer: (String, Int) -> Unit = { _, _ -> }, onFailed: (String) -> Unit = {}): RoomGuest {
        val g = RoomGuest(JoinInfo("127.0.0.1", t.roomPort, t.roomSave!!.code, name), http, net, retryMs = 20, onFailed = onFailed, onTimer = onTimer)
        until("加入请求") { t.joins.isNotEmpty() }
        t.joins[0].reply(true)
        until("大厅") { g.status == GuestStatus.Lobby }
        if (seat == null) g.spectate() else g.sit(seat, Character.create("周岚"))
        until("入座") { g.status == GuestStatus.Playing }
        return g
    }

    @Test fun decksNeverRepeatAndModelsCannotChooseTheCard() = runBlocking {
        val (_, t) = open(quiet())
        repeat(6) { t.go("draw_table", """{"table":"扑克牌","count":9,"hidden":true}""") }
        assertEquals(54, t.all<DrawEvent>().map { it.text }.distinct().size)
        assertEquals(0, t.all<DrawEvent>().last().left)
        val next = t.go("draw_table", """{"table":"扑克牌","text":"大王","result":"大王"}""")
        has("重新洗牌", next)
        has("还剩 53 张", next)
        // 玩家看不到暗抽，也看不到表里有什么
        assertEquals(1, t.sent("p1").filterIsInstance<DrawEvent>().size)
        lacks("钟敲了十三下", json.encodeToString(t.sent("p1")))
        t.go("draw_table", """{"table":"扑克牌","count":0,"shuffle":true}""")
        assertTrue(Desk.drawn(t.session.state.events, "sample-poker").isEmpty())
        fails<CocException> { t.go("draw_table", """{"table":"不存在"}""") }
        // 撤回之后，抽出的牌回到牌堆
        t.go("draw_table", """{"table":"扑克牌"}""")
        t.session.retractFrom(t.session.state.lastSeq)
        assertTrue(Desk.drawn(t.session.state.events, "sample-poker").isEmpty())
    }

    @Test fun combatStepLimitOffersContinuationWithoutRepeatingActions() = runBlocking {
        val mock = MockLlm { _, n -> if (n <= 12) Reply(calls = listOf("combat" to """{"action":"next"}""")) else Reply("战斗继续。") }
        val (_, t) = open(mock)
        val notices = mutableListOf<String>()
        val listener = launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) { t.notices.collect { notices += it } }
        try {
            t.go("combat", """{"action":"start","npcs":[{"name":"守卫","dex":99,"hp":9}]}""")
            t.advance()
            until("继续提示") { notices.isNotEmpty() }
            assertEquals(12, mock.requests.size)
            has("KP 继续", notices.single())
            val fight = t.session.state.combat!!
            assertNull(fight.order[fight.turn].seatId)
            assertEquals(7, fight.round)
            t.advance()
            assertTrue(!t.session.hitCombatStepLimit)
            assertEquals(13, mock.requests.size)
            assertEquals(13, t.all<CombatEvent>().size)
        } finally {
            listener.cancel()
        }
    }

    @Test fun clocksAdvanceWithRoundsAndStayHidden() = runBlocking {
        val (_, t) = open(quiet())
        t.go("clock", """{"action":"start","title":"SECRET_RITUAL","size":3,"each_round":1,"hidden":true}""")
        t.go("clock", """{"action":"start","title":"涨潮","by":2}""")
        t.go("combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":1}]}""")
        t.go("combat", """{"action":"next"}""")
        assertEquals(0, t.session.state.clocks[0].clock.filled)
        has("SECRET_RITUAL", t.go("combat", """{"action":"next"}"""))
        assertEquals(1, t.session.state.clocks[0].clock.filled)
        has("已满", t.go("clock", """{"action":"advance","title":"SECRET_RITUAL","by":9}"""))
        val kp = Prompts.kp(t.session.state, t.library, "", Limits(32000, 1000), safety = t.game.limits)
        val tail = (kp.messages.last() as UserMessage).content
        has("SECRET_RITUAL 3/3（已满）（仅KP）", tail)
        has("扑克牌（牌堆，剩 54 张）", tail)
        lacks("钟敲了十三下", tail)
        has("绝不出现，也不要暗示：虐待动物", kp.system)
        lacks("SECRET_RITUAL", json.encodeToString(t.sent("p1")))
        // 公开的改为只给 KP 后，玩家那边消失
        t.go("clock", """{"action":"edit","title":"涨潮","hidden":true}""")
        assertTrue(t.seen("p1").clocks.isEmpty())
        assertEquals(2, t.session.state.clocks.size)
        t.go("clock", """{"action":"edit","title":"涨潮","hidden":false}""")
        assertEquals(2, t.seen("p1").clocks.single().clock.filled)
    }

    @Test fun safetyStopsAtOnceAndNeverSaysWho() {
        var calls = 0
        val mock = MockLlm { _, _ -> if (++calls == 1) Reply("长长的叙述。".repeat(400), delayMs = 5) else Reply("画面一转，天亮了。") }
        room(Control.Remote, mock) { t, net ->
            val errors = mutableListOf<String>()
            val g = join(t, net, "小李", "p2")
            val spec = join(t, net, "路人", null, onFailed = { errors += it })
            val turn = async { runCatching { t.advance() } }
            until("开始输出") { t.draft != null }
            spec.act(SafetyMsg(SafetyKind.Skip))
            assertTrue(turn.await().isFailure)
            until("换个方向接着讲") { !t.busy && calls == 2 }
            has("有人按了“跳过”", mock.requests.last().body)
            // 写到一半的内容正是不想看的，一并清掉
            assertEquals(listOf("画面一转，天亮了。"), t.all<MessageEvent>().map { it.text })
            lacks("长长的叙述", mock.requests.last().body)
            // 记录、发出的数据和导出里都没有是谁
            val e = t.all<SafetyEvent>().single()
            assertEquals(Triple(Desk.ANYONE, SafetyKind.Skip, Visibility.Public as Visibility), Triple(e.by, e.kind, e.vis))
            has("安全牌：跳过", Transcript.toMarkdown("t", RuleSystem.Coc7, t.session.state.seats, t.session.log))

            // 暂停后谁也不能推进，在座的人可以继续，旁观者不行
            g.act(SafetyMsg(SafetyKind.Pause))
            until("旁观者也看到暂停") { spec.log.count { it is SafetyEvent } == 2 }
            has("暂停", fails<CocException> { t.advance() }.message)
            spec.act(SafetyMsg(SafetyKind.Resume))
            until("旁观者不能继续") { errors.size == 1 }
            assertTrue(t.session.state.paused)
            assertTrue(t.all<SafetyEvent>().all { it.by == Desk.ANYONE })
            g.act(SafetyMsg(SafetyKind.Resume))
            until("继续") { !t.session.state.paused }
            assertEquals(2, calls)
        }
    }

    /** KP 在这一轮里开战并停在 AI 队友的回合时，队友接着行动，直到轮到真人。 */
    @Test fun combatStartedMidTurnDoesNotStallOnAiMate() = runBlocking {
        var mates = 0
        var kp = 0
        val mock = MockLlm { r, _ ->
            val system = r.json.getValue("messages").jsonArray[0].jsonObject.getValue("content").jsonPrimitive.content
            when {
                "跑团里扮演调查员" in system -> Reply("队友行动${++mates}。")
                r.lastRole == "tool" -> Reply("接着讲。")
                else -> when (++kp) {
                    1 -> Reply("开场。")
                    2 -> Reply("怪物扑来。", listOf("combat" to """{"action":"start","npcs":[{"name":"食尸鬼","dex":10,"hp":9}]}"""))
                    else -> Reply("轮到下一位。", listOf("combat" to """{"action":"next"}"""))
                }
            }
        }
        val (s, _) = open(mock, Control.Ai)
        fun card(name: String, dex: Int) = Character.create(name).let { it.copy(attrs = it.attrs.copy(DEX = dex)) }
        s.store.save(Game("f", "开战", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = card("甲", 50)), Seat("p2", "AI", Control.Ai, card("乙", 90)))))
        val t = HostTable.open(s, "f")
        t.advance()
        t.say("p1", Channel.Action, "我冲上去", false)
        assertEquals(2, mates)
        val c = t.session.state.combat!!
        assertEquals("p1", c.order[c.turn].seatId)
    }

    @Test fun wallKeepsPrivateCluesPrivateAndSurvivesRetract() = runBlocking {
        val (_, t) = open(MockLlm { _, _ -> Reply("重写。") }, Control.Local)
        t.go("give_clue", """{"title":"CLUE_A","text":"TEXT_A","to":["林默"]}""")
        t.go("give_clue", """{"title":"CLUE_B","text":"TEXT_B","to":["周岚"]}""")
        t.session.narrate("一段叙述")
        val (a, b) = t.session.state.clueList.map { it.clueId }
        suspend fun pin(seat: String, kind: PinKind, id: String? = null, text: String? = null) = t.wall(seat, WallMsg("pin", kind = kind, ref = id, text = text, x = 10, y = 20))
        fun id(title: String) = t.session.state.pins.single { it.pin!!.title == title }.pin!!.id
        pin("p1", PinKind.Clue, a)
        pin("p2", PinKind.Clue, b)
        pin("p1", PinKind.Note, text = "管家在说谎")
        fails<CocException> { pin("p1", PinKind.Clue, b) }
        // KP 看得到两张，但不能替大家连起来
        has("泄露", fails<CocException> { t.wall(Seat.KP, WallMsg("link", from = id("CLUE_A"), to = id("CLUE_B"))) }.message)
        has("不在墙上", fails<CocException> { t.wall("p1", WallMsg("move", id("CLUE_B"), x = 1, y = 1)) }.message)
        t.wall("p1", WallMsg("link", from = id("CLUE_A"), to = id(""), text = "LINK_A"))
        val other = json.encodeToString(t.sent("p2"))
        for (secret in listOf("CLUE_A", "TEXT_A", "LINK_A")) lacks(secret, other)
        has("管家在说谎", other)
        // 提示词里有推理，记录和导出里没有零碎的移动
        has("CLUE_A — ：LINK_A", Desk.notes(t.session.state))
        lacks("管家在说谎", Transcript.toMarkdown("t", RuleSystem.Coc7, t.session.state.seats, t.session.log, true))

        // 贴了便签仍能换个说法，墙上的内容还在，发起者不变
        assertTrue(t.canRewrite)
        t.rewrite()
        assertEquals(listOf("重写。"), t.session.state.events.filterIsInstance<MessageEvent>().map { it.text })
        assertEquals(3, t.session.state.pins.size)
        assertEquals(1, t.session.state.links.size)
        assertTrue(t.session.state.pins.any { it.by == "p2" })
        assertEquals(listOf("管家在说谎"), t.seen("p2").pins.map { it.pin!! }.filter { it.kind == PinKind.Note }.map { it.text })
        // 线索后来公开了：别人再钉时沿用同一张
        t.go("give_clue", """{"title":"CLUE_A","text":"TEXT_A"}""")
        pin("p2", PinKind.Clue, a)
        assertEquals(3, t.session.state.pins.size)
        assertEquals(Visibility.Public, t.session.state.pins.single { it.pin!!.title == "CLUE_A" }.vis)
        t.wall("p1", WallMsg("remove", id("CLUE_A")))
        assertTrue(t.session.state.links.isEmpty())
    }

    @Test fun votesStaySecretUntilCounted() = room(Control.Remote, quiet()) { t, net ->
        val timers = mutableListOf<Pair<String, Int>>()
        val g = join(t, net, "小李", "p2", onTimer = { title, s -> timers += title to s })
        fails<CocException> { t.startVote("往哪走", listOf("左", "左")) }
        t.startVote("往哪走", listOf("左", "右"))
        val id = t.session.state.vote!!.voteId
        until("开始投票") { g.ballots?.let { it.count == 0 && it.total == 2 } == true }
        t.cast("p1", id, 0)
        t.cast("p1", id, 1)
        until("只看到人数") { g.ballots?.count == 1 }
        lacks("counts", json.encodeToString(t.session.log))
        fails<CocException> { t.cast("p9", id, 0) }
        g.act(BallotMsg(id, 1))
        until("到齐后公布") { g.log.any { it is VoteEvent && it.counts == listOf(0, 2) } }
        assertNull(t.session.state.vote)
        has("右 2 票", Prompts.eventText(t.all<VoteEvent>().last(), emptyList()))

        // 倒计时发的是剩余秒数，后来的人也能收到
        t.startTimer("沙漏", 90)
        until("倒计时") { timers.size == 1 }
        assertEquals("沙漏" to 90, timers[0])
        assertNotNull(t.timer)
        var got = 0
        join(t, net, "路人", null, onTimer = { _, s -> got = s })
        until("补发剩余时间") { got in 81..90 }
        t.stopTimer()
        until("停止") { timers.size == 2 && timers[1].second == 0 }
    }

    @Test fun tablesTravelWithBackups() = runBlocking {
        val (s, _) = open(quiet())
        val other = memoryStore()
        other.save(RandomTable.parse("晴\n雨", false, "sample-night", "别的表"))
        Backup.import(other, Backup.export(s.store, "g"))
        assertEquals(3, other.tables().size)
        val g = other.game("g")!!
        assertEquals("雨夜的小插曲（导入）", other.table(g.tableIds!![1])!!.title)
        assertEquals("虐待动物" to "血腥", g.lines to g.veils)
        assertEquals(0, Backup.import(other, Backup.export(other)).copied)
    }
}
