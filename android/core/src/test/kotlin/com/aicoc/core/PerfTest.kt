package com.aicoc.core

import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookKind
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.JoinMsg
import com.aicoc.core.net.PROTOCOL_VERSION
import com.aicoc.core.net.RoomHost
import com.aicoc.core.net.RoomHostOptions
import com.aicoc.core.net.RoomSave
import com.aicoc.core.net.SitMsg
import com.aicoc.core.net.SpectateMsg
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.system.measureNanoTime

class PerfTest {
    private fun buildLongLog(count: Int): Pair<List<Seat>, MutableList<GameEvent>> {
        val seats = listOf(
            Seat(Seat.KP, "KP", Control.Ai),
            Seat("p1", "甲", Control.Local, Character.create("林默")),
            Seat("p2", "乙", Control.Ai, Character.create("周岚")),
            Seat("p3", "丙", Control.Remote, Character.create("顾长风")),
            Seat("p4", "丁", Control.Remote, Character.create("苏白")),
        )
        val list = ArrayList<GameEvent>(count)
        val map = BattleMap("m1", "庄园", 20, 20, rows = List(20) { ".".repeat(20) }, fog = FogMode.Sight)
        var seq = 0
        list += GameLog.stamp(seq++, SceneEvent("大厅", "昏暗的大厅里传来滴水声", "午夜"), Seat.KP)
        list += GameLog.stamp(seq++, MapEvent(
            "m1", map = map, active = true,
            tokens = listOf(MapToken("p1", "林默", 2, 2, seatId = "p1"), MapToken("f1", "食尸鬼", 15, 15)),
            explored = CellSet.encode(20, 20) { it.x < 6 && it.y < 6 },
            visible = CellSet.encode(20, 20) { it.x < 4 && it.y < 4 },
        ), Seat.KP)
        while (seq < count) {
            val ev: GameEvent = when (seq % 10) {
                0, 1, 2, 3 -> MessageEvent(Channel.Narration, "KP", "第 $seq 段叙述：走廊尽头的油灯微微摇曳，潮湿的石墙上渗出水珠。")
                4 -> MessageEvent(Channel.Say, "林默", "我检查第 $seq 处痕迹。", by = "p1")
                5 -> StatusEvent("p1", StatusPatch(hp = 10 - (seq % 3), san = 60 - (seq % 5)), "变动 $seq")
                6 -> ClueEvent("c${seq % 20}", "线索 ${seq % 20}", "这是第 $seq 条线索的内容。")
                7 -> MemoryEvent(Memory("mem${seq % 15}", MemoryKind.Promise, "回忆 $seq", who = listOf("p1", "p2"), names = listOf("林默", "周岚")))
                8 -> WallEvent(pin = WallPin("pin${seq % 15}", PinKind.Note, "便签 ${seq % 15}", seq % 10 * 100, seq % 5 * 100))
                else -> CombatEvent(Combat(1 + seq / 100, seq % 3, listOf(Combatant("p1", "林默", 60, "p1"), Combatant("f1", "食尸鬼", 50, hp = 12, hpMax = 12))))
            }
            list += GameLog.stamp(seq++, ev, ev.by, ev.vis)
        }
        return seats to list
    }

    private fun buildMap60(): BattleMap {
        val rows = ArrayList<String>(60)
        val edges = ArrayList<MapEdge>()
        for (y in 0 until 60) {
            val chars = CharArray(60) { x -> if (x % 12 == 6 && y % 5 != 2) '#' else if ((x + y) % 13 == 0) '~' else '.' }
            rows += String(chars)
            for (x in 0 until 60 step 6) {
                edges += MapEdge(x, y, "w", if (y % 7 == 0) EdgeKind.Door else EdgeKind.Wall, open = y % 14 == 0)
            }
        }
        return BattleMap("m60", "大迷宫", 60, 60, rows = rows, edges = edges, fog = FogMode.Sight)
    }

    private fun buildBigBook(chunksTarget: Int): Book {
        val sb = StringBuilder()
        val topics = listOf("庄园", "秘室", "地下室", "图书室", "钟楼", "码头", "密教", "石板", "祭坛", "灯塔", "档案", "船长", "咒文", "银钥匙", "黑影", "迷雾")
        for (i in 0 until chunksTarget) {
            val t1 = topics[i % topics.size]
            val t2 = topics[(i * 7 + 3) % topics.size]
            sb.append("## 第${i + 1}节 ${t1}与${t2}\n")
            for (j in 0 until 18) sb.append("在古老的${t1}深处，调查员发现了关于${t2}的残破手记（编号$i-$j）。stone key and shadow altar mark ${i}_${j}。")
            sb.append('\n')
        }
        return Book("bigbook", BookRole.Module, BookKind.Text, "长篇测试模组", sb.toString())
    }

    private fun measure(name: String, block: () -> Unit) {
        val ns = measureNanoTime(block)
        println("[PERF-KT] %-32s | %9.3f ms".format(name, ns / 1_000_000.0))
    }

    @Test fun benchmarkAll() = runBlocking {
        val (seats, baseLog) = buildLongLog(2000)
        // warmup
        GameLog.replay(seats, baseLog.take(100))
        Retrieval.tokenize("温暖测试 hello world 123")

        measure("1a. GameLog.replay(2000) x10") {
            repeat(10) { GameLog.replay(seats, baseLog) }
        }
        measure("1b. Session append+state x100") {
            var seq = baseLog.last().seq
            val s = Session(SessionOptions(
                seats, baseLog, Library(null, emptyList()), "",
                append = { items, by -> items.map { GameLog.stamp(seq++, it, by, it.vis) } },
                chat = { _, _, _ -> error("unused") }, limits = { Limits(32000, 4000) },
            ))
            runBlocking {
                repeat(100) { i ->
                    s.say("p1", Channel.Say, "行动 $i")
                    s.state
                }
            }
        }
        val map = buildMap60()
        val grid = MapGrid(map)
        val mState = MapState(
            map, listOf(MapToken("p1", "林默", 1, 1, seatId = "p1", sight = 12)),
            explored = CellSet.encode(60, 60) { it.x < 40 && it.y < 40 },
            visible = CellSet.encode(60, 60) { it.x < 15 && it.y < 15 },
        )
        measure("3a. MapGrid.path(60x60) x20") {
            repeat(20) { assertNotNull(grid.path(Cell(1, 1), Cell(55, 55))) }
        }
        measure("3b. MapGrid.reach(60x60,b=20) x10") {
            repeat(10) { grid.reach(Cell(2, 2), 20) }
        }
        measure("3c. MapGrid.view(r=12) x50") {
            repeat(50) { grid.view(Cell(20, 20), 1, 12) }
        }
        measure("3d. MapGrid.area(circle,8) x50") {
            repeat(50) { grid.area("circle", Cell(20, 20), 8) }
        }
        measure("3e. CellSet.has(3600x20)") {
            var hits = 0
            repeat(20) {
                for (y in 0 until 60) for (x in 0 until 60) if (CellSet.has(mState.explored, 60, x, y)) hits++
            }
            assertTrue(hits > 0)
        }
        measure("3f. MapState.look(60x60) x10") {
            repeat(10) { mState.look() }
        }
        measure("3g. MapState.public(60x60) x20") {
            repeat(20) { mState.public() }
        }
        val book = buildBigBook(500)
        val chunks = Retrieval.splitChunks(book.text)
        measure("4a. Retrieval.tokenize(big)") { Retrieval.tokenize(book.text) }
        lateinit var idx: Bm25
        measure("4b. Bm25 build(500 chunks)") { idx = Bm25(chunks) }
        measure("4c. Bm25.search x200") {
            repeat(200) { assertTrue(idx.search("庄园 秘室 银钥匙 stone altar", 5).isNotEmpty()) }
        }
        measure("4d. Library(bigBook)") { Library(book, emptyList()) }

        var sent = 0
        val host = RoomHost(RoomHostOptions(
            save = RoomSave("123456"),
            saveChanged = {},
            send = { _, d -> sent += d.length },
            kick = {},
            title = { "压测" },
            baseSeats = { seats },
            seats = { seats },
            log = { baseLog },
            busy = { false },
            approve = { _, _, _ -> true },
            assign = { _, _, _ -> },
            act = { _, _ -> },
        ))
        for (p in 1..4) {
            val cid = "c$p"
            host.connect(cid, "127.0.0.1")
            host.message(cid, json.encodeToString<GuestMsg>(JoinMsg(PROTOCOL_VERSION, "123456", "P$p", null, 0)))
            if (p >= 3) host.message(cid, json.encodeToString<GuestMsg>(SitMsg("p$p", null)))
            else host.message(cid, json.encodeToString<GuestMsg>(SpectateMsg))
        }
        measure("6. RoomHost.sync(2000,4p) x50") {
            var seq = baseLog.last().seq
            repeat(50) { i ->
                baseLog += GameLog.stamp(seq++, MessageEvent(Channel.Narration, "KP", "同步消息 $i"), Seat.KP)
                host.sync()
            }
        }
        assertTrue(sent > 0)
    }
}
