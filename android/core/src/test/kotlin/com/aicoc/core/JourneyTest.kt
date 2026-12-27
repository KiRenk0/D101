package com.aicoc.core

import com.aicoc.core.data.Campaign
import com.aicoc.core.data.Game
import com.aicoc.core.engine.Actions
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.BaseMsg
import com.aicoc.core.net.MemoryMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0.20：时间、赶路、休整、据点，以及跨局延续。 */
class JourneyTest {
    private val lin = Character.create("林默").copy(items = listOf("账本"))
    private val zhou = Character.create("周岚")

    private fun services() = Services(memoryStore(), MemorySecrets(), OkHttpClient(), MockLlm { _, _ -> Reply("好。") }.client(MemorySecrets())).also {
        it.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        it.setPrefs(Prefs(manualRoll = false))
        it.store.save(Campaign("c", "诊所"))
    }

    private suspend fun start(s: Services, id: String, system: RuleSystem = RuleSystem.Coc7, vararg cards: Character): HostTable {
        val list = if (cards.isEmpty()) listOf(lin, zhou) else cards.toList()
        s.store.save(Game(id, id, listOf(Seat(Seat.KP, "KP")) + list.mapIndexed { i, c -> Seat("p${i + 1}", "玩家", character = c) }, system = system, campaignId = "c"))
        return HostTable.open(s, id)
    }

    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private suspend fun map(t: HostTable, risk: Int = 0) {
        t.go("region", """{"action":"place","name":"旅店"}""")
        t.go("region", """{"action":"place","name":"码头"}""")
        t.go("region", """{"action":"place","name":"诊所"}""")
        t.go("region", """{"action":"place","name":"SECRET_地下室","hidden":true}""")
        t.go("region", """{"action":"route","name":"旅店","to":"码头","hours":10}""")
        t.go("region", """{"action":"route","name":"码头","to":"诊所","hours":20,"risk":$risk}""")
        t.go("region", """{"action":"route","name":"诊所","to":"SECRET_地下室","hours":1}""")
    }

    @Test fun detoursCostTimeAndTheWorldMovesOn() = runBlocking {
        val t = start(services(), "g")
        t.go("clock", """{"action":"start","title":"转移病人","size":3,"each_day":1}""")
        t.go("consequence", """{"cause":"绕路救人","effect":"沈医生先走了","when":"day","after_days":1}""")
        t.go("remember", """{"kind":"goal","text":"赶在天亮前到诊所","due_days":1}""")
        map(t)
        assertEquals("旅店", t.session.state.places.single { it.item.id == t.session.state.here }.item.name)
        val text = t.go("travel", """{"to":"诊所"}""")
        assertEquals(30, t.session.state.hours)
        has("到了诊所", text)
        has("可以兑现的后果", text)
        has("已经过了期限", text)
        assertEquals(1, t.session.state.clocks[0].clock.filled)
        val kp = (Prompts.kp(t.session.state, t.library, "", Limits(32000, 1000)).messages.last() as UserMessage).content
        has("时间：第 2 天上午", kp)
        lacks("SECRET", json.encodeToString(logForDevice(t.session.log, "p1")))
        assertEquals(1, GameLog.replay(emptyList(), logForDevice(t.session.log, "p1")).routes.count { it.item.hours == 20 })
        fails<CocException> { t.go("travel", """{"to":"诊所"}""") }
        Unit
    }

    @Test fun hidingAndFindingPlaces() = runBlocking {
        val t = start(services(), "g")
        map(t)
        fun known() = GameLog.replay(emptyList(), logForDevice(t.session.log, "p1")).let { it.places.map { p -> p.item.name } to it.routes.size }
        t.go("region", """{"action":"place","name":"码头","hidden":true}""")
        assertEquals(2 to 0, known().first.size to known().second)
        fails<CocException> { t.go("region", """{"action":"place","name":"旅店","hidden":true}""") }
        t.go("travel", """{"to":"SECRET_地下室"}""")
        assertTrue("SECRET_地下室" in known().first)
        assertEquals(3, known().second)
        t.go("remember", """{"kind":"goal","text":"救人","due_days":1}""")
        val m = t.session.state.memories[0].memory
        t.memory("p1", MemoryMsg("edit", m.id, due = m.due, dueDays = 5))
        assertEquals("第 ${Journey.day(t.session.state.hours + 120)} 天" to (t.session.state.hours + 120), t.session.state.memories[0].memory.due to t.session.state.memories[0].memory.dueAt)
        t.go("base", """{"action":"set","name":"阁楼","place":"旅店"}""")
        t.go("base", """{"action":"set","name":"阁楼","place":""}""")
        assertEquals("", t.session.state.bases[0].item.place)
    }

    @Test fun restCannotBeTakenTwice() = runBlocking {
        val t = start(services(), "g")
        t.go("apply_damage", """{"investigator":"林默","damage":"4"}""")
        val hurt = t.session.state.status.getValue("p1").hp
        fails<CocException> { t.go("downtime", """{"character":"林默","days":1}""") }
        t.go("pass_time", """{"days":3}""")
        t.go("downtime", """{"character":"林默","days":2}""")
        assertEquals(hurt + 2, t.session.state.status.getValue("p1").hp)
        has("只有 1 天空闲", fails<CocException> { t.go("downtime", """{"character":"林默","days":2}""") }.message)
        t.go("downtime", """{"character":"周岚","action":"work","project":"练习摄影","need":3,"days":3,"skill":"技艺:摄影"}""")
        assertTrue("技艺:摄影" in t.session.state.status.getValue("p2").ticked)
        t.go("pass_time", """{"days":3}""")
        has("已经完成", fails<CocException> { t.go("downtime", """{"character":"周岚","action":"work","project":"练习摄影","days":3}""") }.message)
        t.addSeat(Control.Local, "丙", Character.create("顾长风"))
        assertEquals(0, Actions.freeDays(t.session.state, "p3"))
    }

    @Test fun humanKpCarriesCampaignAndGuardsDowntime() = runBlocking {
        val s = services()
        s.store.save(s.store.campaign("c")!!.copy(time = CampaignTime(72, "previous"), places = listOf(RegionPlace("inn", "旅店")), bases = listOf(HomeBase("loft", "阁楼", place = "inn"))))
        val t = start(s, "g")
        t.session.narrate("药房的灯还亮着。")
        assertEquals(72, t.session.state.hours)
        assertEquals(0, Actions.freeDays(t.session.state, "p1"))
        fails<CocException> { t.baseItem("p1", BaseMsg("store", "loft", "账本")) }
        t.go("region", """{"action":"here","name":"旅店"}""")
        t.baseItem("p1", BaseMsg("store", "loft", "账本"))
        assertEquals(1, t.session.state.bases.single().item.items.size)

        // 项目 ID 限本人，战斗中禁休整
        t.go("pass_time", """{"days":5}""")
        t.go("downtime", """{"character":"周岚","action":"work","project":"打听消息","need":10,"days":2}""")
        val pid = t.session.state.projects.single().id
        fails<CocException> { t.go("downtime", """{"character":"林默","action":"drop","project":"$pid"}""") }
        t.go("downtime", """{"character":"林默","action":"work","project":"$pid","need":5,"days":1}""")
        assertEquals(2, t.session.state.projects.size)
        assertEquals(2, t.session.state.projects.single { it.id == pid }.done)
        t.go("combat", """{"action":"start","npcs":[{"name":"护工","dex":40,"hp":10}]}""")
        fails<CocException> { t.go("downtime", """{"character":"林默","days":1}""") }
        t.go("combat", """{"action":"end"}""")

        // 重伤第 1 周极难成功痊愈后，余下 3 天按轻伤每天 +1（2 -> 7 -> 10）
        val card = Character.create("林默").copy(attrs = Attrs(50, 60, 60, 50, 50, 50, 50, 50), hp = 11, mp = 10, san = 50)
        val st = Status.initial(card).copy(hp = 2, majorWound = true)
        val q = ArrayDeque(listOf(8, 10, 3, 2))
        val (patch, note) = Journey.heal(card, st, 10) { q.removeFirst() }
        assertEquals(10, patch.hp)
        assertEquals(false, patch.majorWound)
        has("重伤痊愈", note)
    }

    @Test fun releaseV1BranchSettleAndPrivacyFlow() = runBlocking {
        val s = services()
        val card = Character.create("林默").copy(id = "lin-v1", items = listOf("账本"), luck = 50)
        s.store.save(card)
        val t = start(s, "v1a", RuleSystem.Coc7, card, zhou)
        t.go("set_scene", """{"title":"雨夜诊所"}""")
        t.go("whisper", """{"to":["林默"],"text":"SECRET_密信"}""")
        t.go("give_clue", """{"title":"门牌","text":"后门朝巷"}""")
        t.go("consequence", """{"cause":"拿走账本","effect":"护工盘查","when":"day","after_days":1}""")
        t.go("standing", """{"who":"沈医生","place":"诊所","change":1,"reason":"替我保密","heard":"当面","shown":true}""")
        t.go("region", """{"action":"place","name":"诊所"}""")
        t.go("base", """{"action":"set","name":"阁楼","place":"诊所"}""")
        t.go("update_status", """{"investigator":"林默","hp":-2,"luck":-5,"tick":["侦查"]}""")

        // 分支独立：改动分支不影响原存档
        val branchGame = t.branch(t.session.state.lastSeq, "分支线")
        val b = HostTable.open(s, branchGame.id)
        b.go("pass_time", """{"days":2}""")
        b.go("standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"失约","heard":"传闻","shown":true}""")
        assertEquals(48, b.session.state.hours)
        assertEquals(-1, b.session.state.standings.single().item.level)
        assertEquals(0, t.session.state.hours)
        assertEquals(1, t.session.state.standings.single().item.level)

        // 重复结团不重复计算
        fun settle() = s.store.save(Sheet.settle(t.view.state.seats[1].character!!, t.view.state.status.getValue("p1"), { 99 }, latest = s.store.character("lin-v1"), game = t.settleKey).character)
        settle()
        val afterFirst = s.store.character("lin-v1")!!
        settle()
        val afterSecond = s.store.character("lin-v1")!!
        assertEquals(afterFirst.luck, afterSecond.luck)
        assertEquals(afterFirst.hp, afterSecond.hp)
        assertEquals(1, afterSecond.settled!!.size)

        // 私密内容不泄露给队友或旁观者
        lacks("SECRET_", json.encodeToString(logForDevice(t.session.log, Seat.SPECTATOR)))
        lacks("SECRET_", json.encodeToString(logForDevice(t.session.log, "p2")))
    }
}
