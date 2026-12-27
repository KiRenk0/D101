package com.aicoc.core

import com.aicoc.core.net.GuestStatus
import com.aicoc.core.net.ItemMsg
import com.aicoc.core.net.JoinInfo
import com.aicoc.core.net.RoomGuest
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
 * 只在设置 AICOC_LAN=地址:房间端口:房间码 时运行，房间须是新建的 COC7 局。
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
        assumeTrue(room.size == 3)
        val answer = CompletableDeferred<String>()
        val ws = http.newWebSocket(Request.Builder().url("ws://${room[0]}:${room[1]}").build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("""{"t":"join","v":4,"code":"${room[2]}","name":"旧版","lastSeq":0}""")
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

    @Test fun itemsWorkAcrossPlatforms() = runBlocking {
        assumeTrue(room.size == 3)
        val errors = mutableListOf<String>()
        val info = JoinInfo(room[0], room[1].toInt(), room[2], "小李")
        var g = RoomGuest(info, http, this, 100, { errors += it })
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
