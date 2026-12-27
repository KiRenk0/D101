package com.aicoc.core

import com.aicoc.core.net.BallotMsg
import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.ItemMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.RoomGuest
import com.aicoc.core.net.SafetyMsg
import com.aicoc.core.net.WallMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * 加入由 Windows 核心（windows/AiCoc.LanHost）开的房间，核对两端的联机消息真的互通。
 * 只在设置 AICOC_LAN=地址:房间端口:房间码:控制端口 时运行，房间须是新建的 COC7 局。
 */
class LanTest {
    private val room = System.getenv("AICOC_LAN").orEmpty().split(':')
    private val http = OkHttpClient()

    private suspend fun until(what: String, ok: () -> Boolean) = try {
        withTimeout(15_000) { while (!ok()) delay(20) }
    } catch (e: kotlinx.coroutines.TimeoutCancellationException) {
        throw AssertionError("等不到：$what", e)
    }

    @Test fun oldVersionIsTurnedAway() = runBlocking {
        assumeTrue(room.size == 4)
        val answer = CompletableDeferred<String>()
        val ws = http.newWebSocket(Request.Builder().url("ws://${room[0]}:${room[1]}").build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("""{"t":"join","v":6,"code":"${room[2]}","name":"旧版","lastSeq":0}""")
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                answer.complete(text)
            }
        })
        val text = withTimeout(10_000) { answer.await() }
        ws.cancel()
        has("denied", text)
        has("版本不一致", text)
    }

    /** 让 Windows 端的 KP 执行一个动作 */
    private suspend fun kp(name: String, args: String): String = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        val body = okhttp3.RequestBody.create(null, args.toByteArray())
        http.newCall(Request.Builder().url("http://${room[0]}:${room[3]}/act/$name").post(body).build()).execute().use {
            check(it.isSuccessful) { "$name 失败" }
            it.body.string()
        }
    }

    @Test fun everythingWorksAcrossPlatforms() = runBlocking {
        assumeTrue(room.size == 4)
        val errors = mutableListOf<String>()
        val points = mutableListOf<String>()
        val timers = mutableListOf<Pair<String, Int>>()
        val info = JoinInfo(room[0], room[1].toInt(), room[2], "小李")
        var g = RoomGuest(info, http, this, 100, { errors += it }, onPoint = { name, at -> points += "$name $at" }, onTimer = { title, s -> timers += title to s })
        until("进入大厅") { g.status == GuestStatus.Lobby }
        val watch = BagItem("怀表", "怀表", note = "GUEST_SECRET", weight = 0.1)
        val bag = listOf(BagItem("背包", "背包", container = true, capacity = 8.0), BagItem("绷带", "绷带", 3, BagKind.Consumable, inside = "背包"), watch)
        g.sit("p2", Character.create("李联机").copy(items = bag.map(Backpack::format), bag = bag))
        until("入座") { g.status == GuestStatus.Playing && g.seatId == "p2" }
        fun state() = GameLog.replay(g.seats, g.log)
        fun mine() = state().status.getValue("p2").held
        assertEquals("细节原样传到房主再传回", bag, mine())

        suspend fun act(m: ItemMsg, what: String, ok: () -> Boolean) {
            g.act(m)
            until(what, ok)
        }
        act(ItemMsg("use", "绷带"), "使用后减少") { mine().any { it.name == "绷带" && it.count == 2 } }
        act(ItemMsg("stash", "绷带", 1), "放进公共物品") { state().stash.sumOf { it.count } == 1 && mine().any { it.name == "绷带" && it.count == 1 } }
        act(ItemMsg("take", "绷带"), "取回公共物品") { state().stash.isEmpty() }
        // 改名和数量会被房主忽略，说明可以改
        act(ItemMsg("edit", "怀表", detail = watch.copy(name = "金条", count = 99, note = "停在四点")), "修改说明") { mine().any { it.note == "停在四点" } }
        assertEquals(BagItem("怀表", "怀表", note = "停在四点", weight = 0.1), mine().single { it.id == "怀表" })
        act(ItemMsg("add", "金条"), "拒绝凭空添加") { errors.size == 1 }
        act(ItemMsg("give", "不存在", to = "p1"), "拒绝不存在的物品") { errors.size == 2 }
        has("没有“不存在”", errors[1])
        act(ItemMsg("give", "怀表", to = "p1", secret = true), "转交给房主") { mine().none { it.name == "怀表" } }

        // 地图：只收到看得见的部分，走自己的棋子由房主检查
        errors.clear()
        kp("draw_map", """{"title":"地窖","width":8,"height":4,"rooms":[{"name":"前厅","from":"A1","to":"D4"},{"name":"SECRET_ROOM","from":"E1","to":"H4"}],
            "doors":[{"at":"D2","side":"e"}],"labels":[{"at":"B2","text":"HIDDEN_LABEL","secret":true}],"tokens":[{"name":"李联机","at":"A2"},{"name":"食尸鬼","at":"F2"}]}""")
        until("收到地图") { state().board != null }
        val map = kp("switch_map", """{"title":"地窖"}""")
        has("地窖", map)
        fun board() = state().board!!
        assertEquals("....????", board().map.rows[0])
        assertEquals(Cell(0, 1), board().token("p2")!!.at)
        for (word in listOf("SECRET_ROOM", "HIDDEN_LABEL", "食尸鬼")) lacks(word, json.encodeToString(g.log))
        g.act(com.aicoc.core.net.TokenMsg("D3"))
        until("棋子移动") { board().token("p2")!!.at == Cell(3, 2) }
        g.act(com.aicoc.core.net.TokenMsg("F2"))
        until("不能去没探索的地方") { errors.size == 1 }
        kp("map_door", """{"at":"D2","side":"e","open":true}""")
        until("开门后看见敌人") { board().tokens.any { it.name == "食尸鬼" } }
        g.act(com.aicoc.core.net.PointMsg("C2"))
        until("指一下") { points == listOf("李联机 C2") }

        // 行程与据点：时间、公开地点/路线同步，隐藏地点不外泄，据点存取互通
        kp("region", """{"action":"place","name":"旅店"}""")
        kp("region", """{"action":"place","name":"SECRET_地窖","hidden":true}""")
        kp("pass_time", """{"days":1}""")
        kp("base", """{"action":"set","name":"阁楼","place":"旅店"}""")
        until("收到时间与据点") { state().hours >= 24 && state().bases.any { it.item.name == "阁楼" } }
        lacks("SECRET_地窖", json.encodeToString(g.log))
        val loft = state().bases.single { it.item.name == "阁楼" }.item.id
        g.act(com.aicoc.core.net.BaseMsg("store", loft, "绷带", 1))
        until("存入据点") { state().bases.single { it.item.id == loft }.item.items.sumOf { it.count } == 1 }
        g.act(com.aicoc.core.net.BaseMsg("take", loft, "绷带", 1))
        until("从据点取回") { state().bases.single { it.item.id == loft }.item.items.isEmpty() }

        // 桌面：只给 KP 的钟和暗抽不外传，线索墙、投票、倒计时和安全牌互通
        errors.clear()
        kp("clock", """{"action":"start","title":"HIDDEN_CLOCK","hidden":true}""")
        kp("clock", """{"action":"start","title":"涨潮","size":4,"by":1}""")
        kp("draw_table", """{"table":"扑克牌","hidden":true}""")
        kp("draw_table", """{"table":"扑克牌"}""")
        kp("give_clue", """{"title":"半封信","text":"落款被撕掉了","to":["李联机"]}""")
        until("收到桌面和线索") { state().clocks.size == 1 && state().clueList.size == 1 && g.log.count { it is DrawEvent } == 1 }
        assertEquals(1, state().clocks[0].clock.filled)
        assertEquals(52, g.log.filterIsInstance<DrawEvent>().single().left)
        lacks("HIDDEN_CLOCK", json.encodeToString(g.log))
        g.act(WallMsg("pin", kind = PinKind.Clue, ref = state().clueList[0].clueId, x = 20, y = 30))
        g.act(WallMsg("pin", kind = PinKind.Note, text = "信是谁撕的？", x = 300, y = 30))
        until("钉上线索墙") { state().pins.size == 2 }
        val (clue, note) = state().pins
        assertEquals(Visibility.Seats(listOf("p2")), clue.vis)
        g.act(WallMsg("link", from = clue.pin!!.id, to = note.pin!!.id, text = "同一种墨水"))
        until("连线") { state().links.singleOrNull()?.link?.text == "同一种墨水" }
        g.act(WallMsg("move", "不存在", x = 1, y = 1))
        until("拒绝不存在的卡") { errors.size == 1 }

        kp("start_vote", """{"title":"往哪走","options":["左","右"]}""")
        until("开始投票") { state().vote != null && g.ballots?.total == 2 }
        g.act(BallotMsg(state().vote!!.voteId, 1))
        until("已投一人") { g.ballots?.count == 1 }
        kp("cast", """{"seat":"p1","option":1}""")
        until("公布结果") { g.log.any { it is VoteEvent && it.counts == listOf(0, 2) } }
        kp("start_timer", """{"title":"沙漏","seconds":90}""")
        until("倒计时") { timers == listOf("沙漏" to 90) }

        g.act(SafetyMsg(SafetyKind.Pause))
        until("暂停") { state().paused }
        g.act(SafetyMsg(SafetyKind.Resume))
        until("继续") { !state().paused }
        val told = g.log.count { it is MessageEvent }
        g.act(SafetyMsg(SafetyKind.Skip))
        until("AI 换个方向接着讲") { g.log.count { it is MessageEvent } >= told + 2 && !g.busy }
        assertEquals(listOf(Desk.ANYONE), g.log.filterIsInstance<SafetyEvent>().map { it.by }.distinct())

        // 断线重连后与原来完全一致；房主角色的物品不在其中
        val before = g.log
        val token = g.token
        g.close()
        g = RoomGuest(info.copy(token = token), http, this, 100)
        until("重新入座") { g.status == GuestStatus.Playing && g.log.size == before.size }
        assertEquals(before, g.log)
        assertEquals(emptyList<BagItem>(), state().status.getValue("p1").held.filter { it.name != "怀表" })
        g.close()
    }
}
