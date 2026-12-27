package com.aicoc.core

import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.logForDevice
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MapTest {
    private val cellar = """
        {"title":"地窖","width":10,"height":6,
         "rooms":[{"name":"前厅","from":"A1","to":"D6"},{"name":"SECRET_ROOM","from":"E1","to":"H6"}],
         "doors":[{"at":"D3","side":"e"},{"at":"H2","side":"e","kind":"window"}],
         "labels":[{"at":"G5","text":"SECRET_LABEL","secret":true},{"at":"F2","text":"HALL_LABEL"}],
         "tokens":[{"name":"林默","at":"A3"},{"name":"食尸鬼","at":"F3"},{"name":"潜伏者","at":"C6","hidden":true}]}
    """

    private fun make(): Session {
        var last = 0
        return Session(SessionOptions(
            seats = listOf(Seat(Seat.KP, "KP"), Seat("p1", "甲", character = Character.create("林默")), Seat("p2", "乙", character = Character.create("周岚"))),
            log = emptyList(), library = Library(null, emptyList()), house = "",
            append = { list, by -> list.map { GameLog.stamp(last++, it, by) } },
            chat = { _, _, _ -> error("不该请求模型") }, limits = { Limits(32000, 1000) }, rng = { 1 },
        ))
    }

    private suspend fun Session.go(name: String, args: String, by: String = Seat.KP) = act(name, json.parseToJsonElement(args).jsonObject, by)
    private fun Session.sent(viewer: String = "p1", after: Int = 0) = logForDevice(log, viewer, after)
    private fun Session.player() = GameLog.replay(emptyList(), sent()).board!!
    private fun text(log: List<GameEvent>) = json.encodeToString(log)

    @Test fun playersNeverReceiveWhatTheyHaveNotSeen() = runBlocking {
        val s = make()
        has("SECRET_ROOM", s.go("draw_map", cellar))
        // 没写位置的角色自动站到队友旁边
        assertNotNull(s.state.board!!.token("p2"))
        for (viewer in listOf("p1", Seat.SPECTATOR)) for (secret in listOf("SECRET_ROOM", "SECRET_LABEL", "HALL_LABEL", "食尸鬼", "潜伏者")) lacks(secret, text(s.sent(viewer)))
        has("前厅", text(s.sent()))
        assertEquals("????", s.player().map.rows[0].substring(4, 8))
        val mate = Prompts.player(s.state.seats, s.log, "p2", Limits(32000, 1000))
        val prompt = mate.system + (mate.messages[0] as UserMessage).content
        has("地图《地窖》", prompt)
        lacks("食尸鬼", prompt)
        lacks("SECRET", prompt)
        assertTrue(s.log.filterIsInstance<MapEvent>().all { it.vis == Visibility.Kp })

        // 开门之后看得见门正对的地方，隐藏的仍然不出现；关门后敌人消失，走过的地形还在
        s.go("map_door", """{"at":"D3","side":"e","open":true}""")
        assertEquals(listOf("林默", "周岚", "食尸鬼").sorted(), s.player().tokens.map { it.name }.sorted())
        s.go("map_door", """{"at":"D3","side":"e","open":false}""")
        assertEquals(2, s.player().tokens.size)
        assertEquals('.', s.player().map.rows[2][5])
        s.go("move_token", """{"token":"潜伏者","hidden":false}""")
        assertEquals(Cell(2, 5), s.player().tokens.find { it.name == "潜伏者" }?.at)
    }

    @Test fun tilesFollowExplorationAndSurviveRetract() = runBlocking {
        val s = make()
        s.go("draw_map", cellar)
        val tiles = JsonObject((0 until 60).associate { Cell(it % 10, it / 10).toString() to JsonPrimitive("T${it % 10}_${it / 10}") })
        val before = s.state.lastSeq
        s.act("edit_map", JsonObject(mapOf("map" to json.encodeToJsonElement(s.state.board!!.map), "tiles" to tiles, "tile_head" to JsonPrimitive("HEAD"))))
        assertEquals("T0_0", s.player().tiles["A1"])
        lacks("T5_2", text(s.sent()))

        // 每次只补发新看到的小图；撤回后再开一次会重新发送
        val seq = s.state.lastSeq
        s.go("map_door", """{"at":"D3","side":"e","open":true}""")
        val delta = s.sent(after = seq).filterIsInstance<MapEvent>().single().tiles!!
        assertTrue("F3" in delta && "A1" !in delta)
        s.retractFrom(seq + 1)
        assertTrue("F3" !in s.player().tiles)
        s.go("map_door", """{"at":"D3","side":"e","open":true}""")
        val steps = (1..s.state.lastSeq).flatMap { i -> logForDevice(s.log.filter { it.seq <= i }, "p1", i - 1) }
        assertEquals(s.player(), GameLog.replay(emptyList(), steps).board)
        assertEquals("T5_2", s.player().tiles["F3"])
        // 换成开头相同的另一张底图：已探索的格子也要重发
        val other = JsonObject(tiles.mapValues { JsonPrimitive("N" + (it.value as JsonPrimitive).content) })
        s.act("edit_map", JsonObject(mapOf("map" to json.encodeToJsonElement(s.state.board!!.map), "tiles" to other, "tile_head" to JsonPrimitive("HEAD"))))
        assertEquals("NT0_0", s.player().tiles["A1"])
        s.retractFrom(before + 1)
        assertTrue(s.state.board!!.tiles.isEmpty())
    }

    @Test fun movingObeysTurnsWallsAndSpeed() = runBlocking {
        val s = make()
        s.go("draw_map", cellar)
        s.go("step_token", """{"character":"p1","to":"D3"}""", "p1")
        has("没有探索", fails<CocException> { s.go("step_token", """{"character":"p1","to":"F3"}""", "p1") }.message)
        s.go("combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":99,"hp":8},{"name":"深潜者","dex":1}]}""")
        has("走不到", fails<CocException> { s.go("move_token", """{"token":"食尸鬼","to":"B1"}""") }.message)
        assertNotNull(s.state.board!!.tokens.find { it.name == "深潜者" })
        has("轮到 食尸鬼", fails<CocException> { s.go("step_token", """{"character":"p1","to":"C3"}""", "p1") }.message)
        s.go("combat", """{"action":"next"}""")
        // MOV 8：每轮 40 码，每格 2 码，共 20 格
        fun turn() = s.state.combat!!.let { it.order[it.turn].seatId!! }
        fun left() = MapRules.left(s.state.board!!.token(turn())!!, s.state.seat(turn())!!.character, s.state.board!!.map, s.state.combat)
        val me = turn()
        assertEquals(20, left())
        val target = if (s.state.board!!.token(me)!!.at == Cell(1, 0)) "C1" else "B1"
        s.go("step_token", """{"character":"$me","to":"$target"}""", me)
        assertEquals(20 - s.state.board!!.token(me)!!.moved, left())
        s.go("move_token", """{"token":"$me","speed":2}""")
        has("还能走 0 格", fails<CocException> { s.go("step_token", """{"character":"$me","to":"D6"}""", me) }.message)
        s.go("move_token", """{"token":"$me","to":"D6","force":true}""")
        assertEquals(Cell(3, 5), s.state.board!!.token(me)!!.at)
    }

    @Test fun badPlansLeaveNothingBehind() = runBlocking {
        val s = make()
        s.go("draw_map", """{"title":"空地","width":"12","height":12,"tokens":[{"name":"林默","at":"A1"},{"name":"狼","at":"L12"}],"rooms":null}""")
        lacks("狼", s.go("map_area", """{"origin":"林默","length":20}"""))
        val seq = s.state.lastSeq
        for (bad in listOf(""""tokens":[{"name":"狼","at":"Z99"}]""", """"rooms":"两间"""", """"rooms":[{"from":"A1"}]""", """"labels":[{"at":"A1"}]""")) {
            fails<CocException> { s.go("draw_map", """{"title":"坏图","width":12,"height":12,$bad}""") }
        }
        assertEquals(seq, s.state.lastSeq)
        s.go("switch_map", "{}")
        assertNull(s.state.board)
        assertNull(GameLog.replay(emptyList(), s.sent()).board)
        s.go("switch_map", """{"title":"空地"}""")
        assertEquals(Cell(11, 11), s.state.board!!.token("狼")!!.at)
    }

    @Test fun biggestMapStaysFast() = runBlocking {
        val s = make()
        s.go("draw_map", """{"title":"原野","width":60,"height":60,"tokens":[{"name":"林默","at":"A1"}]}""")
        val start = System.nanoTime()
        s.go("step_token", """{"character":"p1","to":"BH60"}""", "p1")
        val step = (System.nanoTime() - start) / 1_000_000
        assertTrue("移动 $step 毫秒", step < 4000)
    }

    @Test fun draftsSkipMistakes() {
        val (map, notes) = Prompts.parseMap("""好的：{"rooms":[{"name":"厅","from":"A1","to":"C3"},{"name":"坏","from":"B2","to":"D4"}],"doors":[{"at":"C2","side":"e"}],"labels":[{"at":"Z9","text":"x"}]}""", 6, 4)
        assertEquals(listOf("厅"), map.areas.map { it.name })
        assertEquals(2, notes.size)
        assertTrue(map.edges.any { it.kind == EdgeKind.Door })
        fails<CocException> { Prompts.parseMap("看不清", 6, 4) }
    }
}
