package com.aicoc.core

import com.aicoc.core.data.Game
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0.19：物件、光与声、配合，以及不打也能过。 */
class SceneTest {
    private val clinic = """{"title":"诊所","width":9,"height":3,"tokens":[{"name":"林默","at":"A2"},{"name":"周岚","at":"A1"},{"name":"护工","at":"H2"},{"name":"SECRET_GUARD","at":"I3","hidden":true}]}"""

    private fun card(name: String, s: RuleSystem) =
        (if (s == RuleSystem.Dnd5e) RpgChargen.suggest(s, "战士", "人类", 1) else RpgChargen.suggest(s, "独狼", "东亚", 0)).let { RpgChargen.build(it.copy(name = name)) }

    private suspend fun open(system: RuleSystem = RuleSystem.Coc7, a: Character = Character.create("林默"), b: Character = Character.create("周岚")): HostTable {
        val s = Services(memoryStore(), MemorySecrets(), OkHttpClient(), MockLlm { _, _ -> Reply("好。") }.client(MemorySecrets()))
        s.store.save(LlmProfile("x", "模拟", baseUrl = "http://mock/v1", model = "m"))
        s.setPrefs(Prefs(manualRoll = false))
        s.store.save(Game("g", "雨夜诊所", listOf(Seat(Seat.KP, "KP"), Seat("p1", "甲", character = a), Seat("p2", "乙", character = b)), system = system))
        return HostTable.open(s, "g")
    }

    private suspend fun HostTable.go(name: String, a: String) = session.act(name, args(a))
    private fun HostTable.sent(viewer: String = "p1") = logForDevice(session.log, viewer)
    private fun HostTable.player() = GameLog.replay(game.seats, sent()).board!!
    private fun MapState.has(name: String) = tokens.any { it.name == name }

    @Test fun cartBlocksTheDoorAndDarknessHidesTheEscape() = runBlocking {
        val t = open()
        t.go("draw_map", clinic)
        assertTrue(t.player().has("护工"))
        // 拉闸：远处看不清了
        t.go("prop", """{"name":"配电箱","at":"B1","state":"拉下"}""")
        t.go("set_light", """{"dark":true}""")
        assertTrue(!t.player().has("护工") && t.player().map.dark)
        // 点起提灯又看得见；放下就看不见
        t.go("prop", """{"name":"林默","light":9}""")
        assertTrue(t.player().has("护工"))
        t.go("prop", """{"name":"林默","light":0}""")
        assertTrue(!t.player().has("护工"))
        // 三辆推车把走廊堵死：挡路，也挡视线
        for (at in listOf("E1", "E2", "E3")) t.go("prop", """{"name":"推车$at","at":"$at","blocks":"sight","state":"横过来"}""")
        has("视线被挡", MapRules.describe(t.session.state.board!!, true))
        lacks("SECRET_GUARD", json.encodeToString(t.sent()))
        val why = fails<CocException> { t.stepToken("p1", "G2") }.message.orEmpty()
        assertTrue(why, listOf("走不到", "有东西挡着", "还没有探索").any { it in why })
        t.go("combat", """{"action":"start","npcs":[{"name":"护工","dex":1,"hp":9}]}""")
        has("走不到", fails<CocException> { t.go("move_token", """{"token":"护工","to":"B2"}""") }.message)
        // 挪开一辆就能过；不挡路的东西可以直接走过去
        t.go("prop", """{"name":"推车E2","at":"E2","blocks":"none","state":"翻倒"}""")
        t.go("move_token", """{"token":"护工","to":"D2","force":false,"speed":99}""")
        t.go("prop", """{"name":"推车E1","remove":true}""")
        assertTrue(!t.session.state.board!!.has("推车E1"))
        assertEquals("战斗结束：成功撤离", t.go("combat", """{"action":"end","outcome":"fled"}"""))
    }

    @Test fun unseenPropsStillStopTheWalker() = runBlocking {
        val t = open()
        t.go("draw_map", clinic)
        t.go("prop", """{"name":"SECRET_绊索","at":"C2","blocks":"move","hidden":true}""")
        // 斜着绕也会经过 C 列，三格都放上才没有别的路
        for (at in listOf("C1", "C3")) t.go("prop", """{"name":"SECRET_绊索$at","at":"$at","blocks":"move","hidden":true}""")
        has("有东西挡着", fails<CocException> { t.stepToken("p1", "E2") }.message)
        lacks("SECRET", json.encodeToString(t.sent()))
        assertEquals(Cell(0, 1), t.session.state.board!!.token("p1")!!.at)
    }

    @Test fun noiseReachesOnlyThoseNearbyAndRaisesTheAlarm() = runBlocking {
        val t = open()
        t.go("draw_map", clinic)
        t.go("clock", """{"action":"start","title":"警戒","size":4,"hidden":true}""")
        fails<CocException> { t.go("noise", """{"what":"撞门","at":"Z9","alarm":"警戒"}""") }
        assertEquals(0, t.session.state.clocks.single().clock.filled)
        has("附近没有人", t.go("noise", """{"what":"低语","at":"A2","loud":"quiet"}"""))
        val heard = t.go("noise", """{"what":"推车撞上铁门","at":"C2","alarm":"警戒","by":2}""")
        has("护工", heard)
        has("SECRET_GUARD（隐藏）", heard)
        assertEquals(2, t.session.state.clocks[0].clock.filled)
        lacks("SECRET_GUARD", json.encodeToString(t.sent()))
        // 没有地图也能用
        t.go("switch_map", "{}")
        has("请按距离和遮挡判断", t.go("noise", """{"what":"枪声","loud":"loud"}"""))
        t.go("set_scene", """{"title":"药房"}""")
        t.go("prop", """{"name":"药柜","state":"锁被撬开"}""")
        t.go("prop", """{"name":"夹层","state":"SECRET_账本在里面","hidden":true}""")
        val kp = Prompts.kp(t.session.state, Library(null, emptyList()), "", Limits(32000, 1000))
        has("药柜（锁被撬开）", (kp.messages.last() as UserMessage).content)
        lacks("SECRET_账本", json.encodeToString(t.sent()))
        // 地图没展开时，移除的是场景里的那件；从没记过的说清楚
        t.go("prop", """{"name":"药柜","remove":true}""")
        assertEquals(listOf("夹层"), t.session.state.props.map { it.prop.name })
        has("没有记过", fails<CocException> { t.go("prop", """{"name":"推车","remove":true}""") }.message)
    }

    @Test fun helpFollowsEachRuleSystemAndIsSpentOnce() = runBlocking {
        val t = open()
        t.go("assist", """{"helper":"周岚","target":"林默","how":"托着梯子"}""")
        fails<CocException> { t.go("assist", """{"helper":"周岚","target":"林默","how":"再托一次"}""") }
        t.go("assist", """{"helper":"周岚","target":"林默","kind":"cover","how":"推车挡着"}""")
        t.check("p1", "攀爬")
        t.check("p1", "攀爬")
        assertEquals(listOf(1, 0), t.session.log.filterIsInstance<CheckEvent>().map { it.result.roll.bonus })
        assertEquals(BoostKind.Cover, t.session.state.boosts.values.single().kind)
        t.go("set_scene", """{"title":"屋顶"}""")
        assertTrue(t.session.state.boosts.isEmpty())
        fails<CocException> { t.go("assist", """{"helper":"林默","target":"林默","how":"自己来"}""") }
        Unit
    }

    @Test fun helpInOtherRuleSystems() = runBlocking {
        val help = """{"helper":"周岚","target":"林默","how":"搭把手"}"""
        val d = open(RuleSystem.Dnd5e, card("林默", RuleSystem.Dnd5e), card("周岚", RuleSystem.Dnd5e))
        d.go("assist", help)
        d.go("assist", """{"helper":"周岚","target":"林默","kind":"cover","how":"举着盾"}""")
        // 暗骰用不上配合，也不会用掉
        d.go("request_check", """{"character":"林默","name":"察觉","dc":10,"hidden":true}""")
        repeat(2) { d.go("request_check", """{"character":"林默","name":"察觉","dc":10}""") }
        assertEquals(listOf(0, 1, 0), d.session.log.filterIsInstance<TestEvent>().map { it.result.mode })
        val armor = d.session.state.seat("p1")!!.character!!.rpg!!.armor
        repeat(2) { d.go("npc_attack", """{"npc":"地精","character":"林默","to_hit":4,"damage":"1"}""") }
        assertEquals(listOf(armor + 2, armor), d.session.log.filterIsInstance<TestEvent>().filter { it.seatId == null }.map { it.result.target })

        val c = open(RuleSystem.Cpred, card("林默", RuleSystem.Cpred), card("周岚", RuleSystem.Cpred))
        c.go("assist", help)
        repeat(2) { c.go("request_check", """{"character":"林默","name":"察觉","dv":13}""") }
        val (one, two) = c.session.log.filterIsInstance<TestEvent>().map { it.result.modifier }
        assertEquals(two + 1, one)
    }

    @Test fun splitPartiesKeepTheSharedMapUntouched() = runBlocking {
        val t = open()
        t.go("draw_map", clinic)
        t.go("split_party", """{"action":"split","groups":[{"title":"前门","members":["林默"]},{"title":"后门","members":["周岚"]}]}""")
        val map = t.session.state.board
        t.go("prop", """{"name":"SECRET_推车","at":"C2","state":"翻倒"}""")
        assertEquals(map, t.session.state.board)
        assertEquals("SECRET_推车", t.session.state.propsHere.single().prop.name)
        // 只有镜头所在的那组知道
        has("SECRET_推车", json.encodeToString(t.sent("p1")))
        lacks("SECRET_推车", json.encodeToString(t.sent("p2")))
        fails<CocException> { t.go("set_light", """{"dark":true}""") }
        has("身边", fails<CocException> { t.go("assist", """{"helper":"周岚","target":"林默","how":"扶一把"}""") }.message)
    }

    /** 字段名与 C# 端写出的 JSON 一致；没有用到的新字段不写。 */
    @Test fun eventsMatchTheWireFormat() {
        val e: GameEvent = BoostEvent("p1", "p2", BoostKind.Help, "托着")
        val wire = json.encodeToString(e)
        has(""""type":"boost","seatId":"p1","from":"p2","kind":"help","how":"托着","vis":"public"""", wire)
        has(""""prop":{"id":"a","name":"柜子","place":"","state":""}""", json.encodeToString<GameEvent>(PropEvent(SceneProp("a", "柜子", "", ""))))
        has(""""prop":{"block":"sight","state":"翻倒"},"light":3""", json.encodeToString(MapToken("a", "a", prop = MapProp(PropBlock.Sight, "翻倒"), light = 3)))
        val plain = json.encodeToString(MapToken("a", "a")) + json.encodeToString(BattleMap())
        for (x in listOf("prop", "light", "dark")) lacks(x, plain)
    }
}
