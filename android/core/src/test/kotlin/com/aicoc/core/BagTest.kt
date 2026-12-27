package com.aicoc.core

import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.engine.Session
import com.aicoc.core.engine.SessionOptions
import com.aicoc.core.net.logForDevice
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Test

class BagTest {
    private fun make(items: List<String> = listOf("绷带×3", "怀表")): Session {
        var last = 0
        fun card(name: String) = Character.create(name).copy(items = items)
        return Session(SessionOptions(
            seats = listOf(Seat(Seat.KP, "KP"), Seat("p1", "甲", character = card("林默")), Seat("p2", "乙", character = card("周岚"))),
            log = emptyList(), library = Library(null, emptyList()), house = "",
            // 写入要等一会儿，才能看出同时操作会不会互相覆盖
            append = { list, by ->
                delay(3)
                list.map { GameLog.stamp(last++, it, by) }
            },
            chat = { _, _, _ -> error("不该请求模型") }, limits = { Limits(32000, 1000) }, rng = { 1 },
        ))
    }

    private suspend fun Session.move(who: String, args: String) = act("move_item", JsonObject(json.parseToJsonElement(args).jsonObject + ("investigator" to JsonPrimitive(who))), who)
    private fun Session.total(name: String) = (state.status.values.flatMap { it.held } + state.stash).filter { it.name == name }.sumOf { it.count }

    @Test fun manyHandsNeverLoseOrCopyItems() = runBlocking {
        val s = make(listOf("绷带×50"))
        (1..20).flatMap {
            listOf(
                async { s.move("p1", """{"action":"give","item":"绷带","count":2,"to":"p2"}""") },
                async { s.move("p2", """{"action":"give","item":"绷带","count":1,"to":"p1"}""") },
                async { s.move("p1", """{"action":"stash","item":"绷带","count":1}""") },
            )
        }.awaitAll()
        assertEquals(100, s.total("绷带"))
        assertEquals(listOf(10, 70, 20), listOf(s.state.status.getValue("p1").held[0].count, s.state.status.getValue("p2").held[0].count, s.state.stash[0].count))
    }

    @Test fun usingEquippingAndPacking() = runBlocking {
        val s = make(listOf("绷带×2", "背包", "匕首"))
        has("还剩 1", s.move("p1", """{"action":"use","item":"绷带"}"""))
        has("用完", s.move("p1", """{"action":"use","item":"绷带"}"""))
        s.move("p1", """{"action":"edit","item":"背包","is_container":true,"capacity":"5"}""")
        s.move("p1", """{"action":"store","item":"匕首","container":"背包"}""")
        has("内有 匕首", Prompts.statusLine(s.state.seats[1], s.state.status.getValue("p1")))
        s.move("p1", """{"action":"equip","item":"匕首"}""")
        has("匕首（装备中）", Prompts.statusLine(s.state.seats[1], s.state.status.getValue("p1")))
        // 物品名写错时不能先把伤害写进去
        val hp = s.state.status.getValue("p1").hp
        fails<CocException> { s.act("update_status", json.parseToJsonElement("""{"investigator":"p1","hp":-3,"remove_items":["飞船"]}""").jsonObject) }
        assertEquals(hp, s.state.status.getValue("p1").hp)
    }

    @Test fun othersCannotSeeSecretHandoversOrDetails() = runBlocking {
        val s = make()
        s.move("p1", """{"action":"edit","item":"怀表","note":"SECRET_NOTE"}""")
        s.move("p1", """{"action":"give","item":"怀表","to":"p2","secret":true}""")
        val third = json.encodeToString(logForDevice(s.log, "p3"))
        lacks("SECRET_NOTE", third)
        lacks("怀表", third)
        has("SECRET_NOTE", json.encodeToString(logForDevice(s.log, "p2")))
        assertEquals(2, s.state.status.getValue("p2").held.count { it.name == "怀表" })
    }
}
