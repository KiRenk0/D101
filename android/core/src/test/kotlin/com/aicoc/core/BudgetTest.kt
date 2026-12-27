package com.aicoc.core

import com.aicoc.core.engine.Actions
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Limits
import com.aicoc.core.engine.Prompts
import com.aicoc.core.llm.AssistantMessage
import com.aicoc.core.llm.UserMessage
import org.junit.Assert.assertTrue
import org.junit.Test

/** 工具说明也占上下文，预留的篇幅要够，否则小窗口的模型会超长。 */
class BudgetTest {
    @Test fun reserveCoversEveryTool() {
        for (system in RuleSystem.entries) {
            val need = Retrieval.estimateTokens(json.encodeToString(Actions.toolsFor(system, rules = true, picture = true, tables = true)))
            assertTrue("$system 的工具约 $need，只预留了 ${Prompts.toolReserve(system)}", Prompts.toolReserve(system) >= need)
        }
    }

    @Test fun wholeRequestFitsTheWindow() {
        fun long(s: String, n: Int) = (0 until n).joinToString("") { "第${it}段。$s\n\n" }
        val lib = Library(
            Book("m", title = "长模组", text = long("诊所的走廊尽头有一间上锁的药房，护工每晚十点换班。", 6000)),
            listOf(Book("r", role = BookRole.Rules, title = "长规则", text = long("检定失败时由主持人决定后果。", 6000))),
        )
        val log = (1..3000).map { i -> MessageEvent(Channel.Narration, "KP", "雨声盖住了轮子的响动，远处的灯一盏一盏地灭了。", id = "e$i", seq = i, by = if (i % 2 == 0) Seat.KP else "p1") }
        val s = GameLog.replay(listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "甲", character = Character.create("林默"))), log)
        val toolsCost = Retrieval.estimateTokens(json.encodeToString(Actions.toolsFor(RuleSystem.Coc7, rules = true, picture = true, tables = true)))
        for ((context, output) in listOf(32000 to 4000, 64000 to 8000, 200000 to 16000)) {
            val r = Prompts.kp(s, lib, "", Limits(context, output))
            val used = Retrieval.estimateTokens(r.system) + r.messages.sumOf {
                Retrieval.estimateTokens(when (it) { is UserMessage -> it.content; is AssistantMessage -> it.content; else -> "" }) + 4
            } + toolsCost
            assertTrue("约用 $used + 输出 $output，超过 $context", used + output <= context * 1.02)
        }
    }
}
