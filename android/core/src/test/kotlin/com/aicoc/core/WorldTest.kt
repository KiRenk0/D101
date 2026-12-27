package com.aicoc.core

import com.aicoc.core.data.Backup
import com.aicoc.core.data.Campaign
import com.aicoc.core.data.Game
import com.aicoc.core.data.Transcript
import com.aicoc.core.llm.LlmProfile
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

/** 0.18：后果、口碑、没人管的事、结局回访，以及分支互不影响。 */
class WorldTest {
    private val lin = Character.create("林默")
    private val zhou = Character.create("周岚")

    private fun services(mock: MockLlm) = Services(memoryStore(), MemorySecrets(), OkHttpClient(), mock.client(MemorySecrets())).also {
        it.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        it.setPrefs(Prefs(manualRoll = false))
        it.store.save(Campaign("c", "诊所"))
    }

    private suspend fun start(s: Services, id: String): HostTable {
        s.store.save(Game(id, id, listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = lin), Seat("p2", "AI", Control.Ai, zhou)), campaignId = "c"))
        return HostTable.open(s, id)
    }

    private fun quiet() = MockLlm { _, _ -> Reply("好。") }
    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private fun save(s: Services, t: HostTable) = s.store.save(Ledger.save(s.store.campaign("c")!!, t.session.state))

    @Test fun choicesChangeLaterTreatmentButStaySecret() = runBlocking {
        val mock = quiet()
        val s = services(mock)
        val one = start(s, "one")
        one.go("set_scene", """{"title":"街口"}""")
        one.go("consequence", """{"cause":"烧掉账本","effect":"SECRET_沈医生拒绝看诊","knows":"沈医生","when":"scene","at":"诊所"}""")
        one.go("consequence", """{"cause":"放走护工","effect":"SECRET_护工回来报信","when":"next_game"}""")
        // 不知道的人不会改变态度
        has("怎么知道", fails<CocException> { one.go("standing", """{"who":"镇长","change":-1,"reason":"账本烧了","heard":""}""") }.message)
        one.go("standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"SECRET_账本烧了","heard":"闻到烟味"}""")
        one.go("standing", """{"who":"沈医生","place":"诊所","change":-2,"reason":"又来打听","heard":"当面"}""")
        assertEquals(-3, one.session.state.standings.single().item.level)
        has("可以兑现", one.go("set_scene", """{"title":"诊所大厅"}"""))
        one.advance()
        has("【可以兑现】烧掉账本", mock.requests.last().body)
        has("沈医生（诊所）：势不两立", mock.requests.last().body)
        for (viewer in listOf("p1", "p2", Seat.SPECTATOR)) lacks("SECRET", json.encodeToString(logForDevice(one.session.log, viewer)))
        lacks("SECRET", Transcript.toMarkdown("t", RuleSystem.Coc7, one.session.state.seats, one.session.log))
        one.go("consequence", """{"action":"done","id":"${one.session.state.consequences[0].item.id.take(8)}"}""")
        save(s, one)

        val two = start(s, "two")
        two.advance()
        has("【可以兑现】放走护工", mock.requests.last().body)
        lacks("烧掉账本 →", mock.requests.last().body)
        assertEquals(-3, two.session.state.standings.single().item.level)
    }

    @Test fun branchesDoNotAffectEachOther() = runBlocking {
        val s = services(quiet())
        val a = start(s, "a")
        a.say("p1", Channel.Action, "我拿着账本", false)
        a.memory("p1", MemoryMsg("add", kind = MemoryKind.Promise, text = "分开前的承诺", present = listOf("p1", "p2")))
        val copy = a.branch(a.session.state.lastSeq, "另一条路")
        a.go("consequence", """{"cause":"交出账本","effect":"沈医生欠你们一次"}""")
        a.memory("p1", MemoryMsg("add", kind = MemoryKind.Joke, text = "只在甲分支的笑话", present = listOf("p1")))
        save(s, a)
        val b = HostTable.open(s, copy.id)
        b.advance()
        assertEquals(a.session.state.story, b.session.state.story)
        assertTrue(b.session.state.consequences.isEmpty())
        assertEquals(listOf("分开前的承诺"), b.session.state.memories.map { it.memory.text })
        // “看原文”指向新存档里的那一条
        assertTrue(b.session.state.events.any { it.id == b.session.state.memories[0].memory.eventId })
        b.go("consequence", """{"cause":"烧掉账本","effect":"再也没人看诊"}""")
        save(s, b)
        // 以最后保存的那条分支为准，不会混在一起
        val c = s.store.campaign("c")!!
        assertEquals(listOf("烧掉账本"), c.consequences!!.map { it.cause })
        assertEquals(listOf("分开前的承诺"), c.memories!!.map { it.text })
        assertEquals(listOf("交出账本"), a.session.state.consequences.map { it.item.cause })
        // 分支的分支仍是同一个故事
        assertEquals(copy.story, b.branch(1).story)
    }

    @Test fun importedCampaignStillKnowsRenumberedCards() {
        val s = services(quiet())
        s.store.save(lin)
        s.store.save(s.store.campaign("c")!!.copy(memories = listOf(Memory("m", MemoryKind.Joke, "推车会自己走", listOf(lin.id), listOf("林默")))))
        val file = Backup.export(s.store)
        val other = memoryStore()
        other.save(lin.copy(occupation = "另一个版本"))
        Backup.import(other, file)
        val copy = other.characters().single { it.id != lin.id }
        assertEquals(listOf(lin.id, copy.id), other.campaign("c")!!.memories!!.single().who)
    }

    @Test fun ignoredTroubleGrowsWithEveryScene() = runBlocking {
        val t = start(services(quiet()), "g")
        t.go("clock", """{"action":"start","title":"SECRET_病人转移","size":3,"each_scene":2,"hidden":true}""")
        t.go("set_scene", """{"title":"旅店"}""")
        assertEquals(0, t.session.state.clocks[0].clock.filled)
        t.go("set_scene", """{"title":"码头"}""")
        has("已满", t.go("set_scene", """{"title":"酒馆"}"""))
        assertEquals(3, t.session.state.clocks[0].clock.filled)
        lacks("SECRET", json.encodeToString(logForDevice(t.session.log, "p1")))
    }

    @Test fun endingUsesOnlyWhatPlayersLived() = runBlocking {
        val mock = MockLlm { _, _ -> Reply("你们烧掉了账本，诊所从此闭门。") }
        val s = services(mock)
        val t = start(s, "g")
        t.session.narrate("账本在炉子里卷曲。")
        t.go("whisper", """{"to":["周岚"],"text":"SECRET_只有周岚知道"}""")
        t.go("consequence", """{"cause":"偷听","effect":"SECRET_还没发生"}""")
        t.go("remember", """{"kind":"goal","text":"查清送药推车","due":"周五天亮前"}""")
        t.session.say("p1", Channel.Say, "SECRET_只告诉主持人", true)
        t.extractCampaignFacts(null)
        lacks("SECRET_", mock.requests.last().body)
        val text = t.writeEnding()
        lacks("SECRET", mock.requests.last().body)
        has("账本在炉子里卷曲", mock.requests.last().body)
        has("之前几局的结局", s.store.campaign("c")!!.copy(endings = listOf(com.aicoc.core.data.CampaignEnding("g", "故事", text))).toContext())
        has("（期限：周五天亮前）", Memories.line(t.session.state.memories.single().memory))
    }

    @Test fun hiddenStandingBecomingPublicDoesNotLeakOldReasons() = runBlocking {
        val t = start(services(quiet()), "g")
        t.go("standing", """{"who":"沈医生","place":"诊所","change":-1,"reason":"SECRET_暗中举报","heard":"线人"}""")
        t.go("standing", """{"who":"沈医生","place":"诊所","change":-1,"reason":"当面质问","heard":"争吵","shown":true}""")
        val p1 = GameLog.replay(emptyList(), logForDevice(t.session.log, "p1"))
        val standing = p1.standings.single().item
        assertTrue(standing.shown)
        lacks("SECRET", json.encodeToString(logForDevice(t.session.log, "p1")))
        assertEquals(listOf("当面质问（争吵）"), standing.reasons)
    }

    /** 字段名与 C# 端写出的 JSON 一致。 */
    @Test fun eventsMatchTheWireFormat() {
        val c = Consequence("c1", "甲", "乙", whenever = ConsequenceWhen.NextGame, game = "e1")
        assertEquals("""{"id":"c1","cause":"甲","effect":"乙","knows":"","when":"nextGame","game":"e1"}""", json.encodeToString(c))
        assertEquals("""{"id":"s1","name":"沈医生","level":-1,"place":"","reasons":[]}""", json.encodeToString(Standing("s1", "沈医生", -1)))
        // 标成公开也没有用：写入时改回，读取时再挡一次
        val leaked = ConsequenceEvent(c, vis = Visibility.Public)
        assertEquals(Visibility.Kp, GameLog.stamp(0, leaked, Seat.KP).vis)
        assertTrue(GameLog.visible(listOf(leaked), "p1").isEmpty())
        val plain = json.encodeToString(Campaign("c")) + json.encodeToString(Game("g")) + json.encodeToString(GameClock("k", "钟", 6, 0))
        for (x in listOf("consequences", "standings", "endings", "story", "eachScene")) lacks(x, plain)
    }
}
