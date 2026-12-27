package com.aicoc.core

import com.aicoc.core.data.Backup
import com.aicoc.core.data.Game
import com.aicoc.core.data.ImportReport
import com.aicoc.core.data.Store
import com.aicoc.core.engine.*
import com.aicoc.core.importer.CardDraft
import com.aicoc.core.importer.Documents
import com.aicoc.core.importer.Importer
import com.aicoc.core.importer.LoreEntry
import com.aicoc.core.importer.SheetData
import com.aicoc.core.importer.Tavern
import com.aicoc.core.importer.XlsxCard
import com.aicoc.core.llm.*
import com.aicoc.core.net.GateKind
import com.aicoc.core.net.RoomLink
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

internal inline fun <reified T : Throwable> fails(run: () -> Unit): T {
    try {
        run()
    } catch (e: Throwable) {
        if (e is T) return e
        throw e
    }
    throw AssertionError("应当失败，却成功了")
}

internal fun has(part: String, s: String?) = assertTrue("“$s” 应包含 “$part”", part in s.orEmpty())
internal fun lacks(part: String, s: String) = assertFalse("不应包含 “$part”", part in s)

class LlmTest {
    private val tools = listOf(ToolDef("roll_dice", "掷骰", args("""{"type":"object","properties":{"expr":{"type":"string"}},"additionalProperties":false}""")))
    private val hello = listOf(UserMessage("你好"))
    private fun profile(kind: ProviderKind, mode: ToolMode = ToolMode.Native) = LlmProfile("x", kind = kind, baseUrl = "http://mock", model = "m1", maxTokens = 1000, toolMode = mode, hasKey = true)
    private fun MockLlm.keyed() = client(MemorySecrets().apply { set("llm-x", "TESTKEY") })

    @Test fun sendsThinkingSettings() = runBlocking {
        suspend fun sent(p: LlmProfile) = MockLlm { _, _ -> Reply("ok") }.also { it.keyed().chat(p, ChatRequest("", hello)) }.requests[0].json
        fun on(k: ProviderKind, m: String) = profile(k).copy(model = m, temperature = 0.5, thinking = ThinkingMode.On, effort = Effort.Low)
        val o = sent(on(ProviderKind.Openai, "m1"))
        assertEquals("low" to "0.5", o.getValue("reasoning_effort").jsonPrimitive.content to o.getValue("temperature").jsonPrimitive.content)
        val a = sent(on(ProviderKind.Anthropic, "claude-opus-5-6"))
        assertEquals(args("""{"type":"adaptive"}"""), a["thinking"])
        assertEquals(args("""{"effort":"low"}"""), a["output_config"])
        assertNull(a["temperature"])
        assertEquals("0.5", sent(on(ProviderKind.Anthropic, "claude-opus-5-6").copy(thinking = ThinkingMode.Off)).getValue("temperature").jsonPrimitive.content)
        assertEquals(args("""{"thinkingLevel":"low"}"""), sent(on(ProviderKind.Gemini, "gemini-3-flash")).getValue("generationConfig").jsonObject["thinkingConfig"])

        suspend fun refused(p: LlmProfile) = fails<LlmException> { MockLlm { _, _ -> Reply(status = 400) }.keyed().chat(p, ChatRequest("", hello)) }.message.orEmpty()
        has("跟随模型", refused(on(ProviderKind.Openai, "m1")))
        lacks("跟随模型", refused(profile(ProviderKind.Openai)))
    }

    @Test fun keepsOpenRouterReasoning() = runBlocking {
        val raw = """
data: {"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"先"}]}}]}

data: {"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"想","signature":"SIG"},{"type":"reasoning.encrypted","index":1,"data":"X"}]}}]}

data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}

""".trimStart()
        val mock = MockLlm { _, n -> if (n == 1) Reply(raw = raw) else Reply("ok") }
        val client = mock.keyed()
        val r = client.chat(profile(ProviderKind.Openai), ChatRequest("", hello))
        client.chat(profile(ProviderKind.Openai), ChatRequest("", hello + AssistantMessage(r.text, native = r.native) + hello))
        has("""reasoning_details":[{"type":"reasoning.text","index":0,"text":"先想","signature":"SIG"},{"type":"reasoning.encrypted","index":1,"data":"X"}]""", mock.requests[1].body)
    }

    @Test fun streamsAndRoundTripsTools() = runBlocking {
        for (kind in ProviderKind.entries) {
            val mock = MockLlm { _, n -> if (n == 1) Reply("先掷个骰子。", listOf("roll_dice" to """{"expr":"1D6"}""", "roll_dice" to """{"expr":"1D8"}"""), "想") else Reply("结果是四点。") }
            val client = mock.keyed()
            val shown = mutableListOf<String>()
            val r1 = client.chat(profile(kind), ChatRequest("系统", hello, tools)) { shown += it }
            assertTrue(shown.size > 1)
            assertEquals("先掷个骰子。", shown.joinToString(""))
            assertEquals("先掷个骰子。" to StopReason.Tool, r1.text to r1.stop)
            assertEquals(listOf("1D6", "1D8"), r1.toolCalls.map { it.args.getValue("expr").jsonPrimitive.content })
            val next = hello + AssistantMessage(r1.text, r1.toolCalls, r1.native) + r1.toolCalls.map { ToolMessage(it.id, it.name, "4") }
            assertEquals("结果是四点。", client.chat(profile(kind), ChatRequest("系统", next, tools)).text)
            val (a, b) = mock.requests
            has("TESTKEY", a.headers)
            lacks("TESTKEY", a.url + a.body)
            lacks("temperature", a.body)
            // 思考内容与签名必须原样带回
            has(if (kind == ProviderKind.Openai) "\"reasoning_content\":\"想\"" else "SIG", b.body)
            if (kind == ProviderKind.Anthropic) {
                val m = b.json.getValue("messages").jsonArray.map { it.jsonObject }
                assertEquals(listOf("user", "assistant", "user"), m.map { it.getValue("role").jsonPrimitive.content })
                assertEquals(2, m[2].getValue("content").jsonArray.size)
            }
            if (kind == ProviderKind.Gemini) lacks("additionalProperties", a.body)
        }
    }

    @Test fun jsonModeRetriesAndErrors() = runBlocking {
        for (kind in ProviderKind.entries) {
            val block = MockLlm { _, _ -> Reply("请稍等。\n```tool\n{\"name\":\"roll_dice\",\"arguments\":{\"expr\":\"1D6\"}}\n```") }
            var shown = ""
            val r = block.keyed().chat(profile(kind, ToolMode.Json), ChatRequest("s", hello, tools)) { shown += it }
            assertEquals(Triple("请稍等。", "请稍等。", StopReason.Tool), Triple(shown.trim(), r.text, r.stop))
            assertNull(block.requests[0].json["tools"])

            val native = NativeContent(kind, "别的模型", JsonArray(listOf(JsonObject(mapOf("signature" to JsonPrimitive("SIG"))))))
            val other = MockLlm { _, _ -> Reply("ok") }
            other.keyed().chat(profile(kind), ChatRequest("", hello + AssistantMessage("前文", native = native) + hello))
            lacks("SIG", other.requests[0].body)

            assertEquals("好了", MockLlm { _, n -> if (n < 3) Reply(status = if (n == 1) 503 else 429) else Reply("好了") }.keyed().chat(profile(kind), ChatRequest("", hello)).text)

            val denied = MockLlm { _, _ -> Reply(status = 401) }
            val e = fails<LlmException> { denied.keyed().chat(profile(kind), ChatRequest("", hello)) }
            assertEquals(LlmErrorKind.Auth to 1, e.kind to denied.requests.size)
            lacks("abcdefghijkl", e.message!!)

            val broken = MockLlm { _, _ -> Reply("半截", midError = true) }
            assertEquals(LlmErrorKind.Server, fails<LlmException> { broken.keyed().chat(profile(kind), ChatRequest("", hello)) }.kind)
            assertEquals(1, broken.requests.size)
        }
        suspend fun fail(r: Reply) = fails<LlmException> { MockLlm { _, _ -> r }.keyed().chat(profile(ProviderKind.Openai), ChatRequest("", hello)) }.message
        has("请检查接口地址", fail(Reply(raw = "<!doctype html><html></html>")))
        has("跳转", fail(Reply(raw = "", status = 302)))
        has("重新填写", fails<LlmException> { MockLlm { _, _ -> Reply("x") }.client().chat(profile(ProviderKind.Openai), ChatRequest("", hello)) }.message)
        val bad = profile(ProviderKind.Openai).copy(baseUrl = "没有协议")
        has("http://", fails<LlmException> { MockLlm { _, _ -> Reply("x") }.keyed().chat(bad, ChatRequest("", hello)) }.message)
    }

    @Test fun modelsAndParsers() = runBlocking {
        val list = MockLlm { _, _ -> Reply(raw = """{"data":[{"id":"b"},{"id":"a"}]}""") }
        assertEquals(listOf("a", "b"), list.keyed().listModels(profile(ProviderKind.Openai)))
        assertEquals("http://mock/v1/models", list.requests[0].url)
        assertTrue(MockLlm { _, _ -> Reply(calls = listOf("roll_dice" to """{"expr":"1D6"}""")) }.keyed().test(profile(ProviderKind.Openai)).tools)
        assertTrue(Preset.all.any { it.label == "DeepSeek" })
        val sse = "event: a\r\ndata: {\"x\":1}\r\n\r\n: 注释\ndata: 一\ndata:二\n\ndata: 尾"
        val tool = "甲```js\n1\n```乙\n```tool\n{\"name\":\"a\",\"arguments\":{}}\n```丙"
        for (size in 1..60) {
            val got = mutableListOf<String>()
            SseParser { got += it }.apply { sse.chunked(size).forEach(::push) }.end()
            assertEquals(listOf("{\"x\":1}", "一\n二", "尾"), got)
            var shown = ""
            ToolBlockFilter { shown += it }.apply { tool.chunked(size).forEach(::push) }.end()
            assertEquals("甲```js\n1\n```乙\n丙", shown)
        }
        assertTrue(JsonTools.extract("```tool\n{坏的}\n```").second[0].error != null)
    }
}

class EngineTest {
    private class FakeGates(val luck: (Int) -> Boolean = { false }) : Gates {
        val asked = mutableListOf<String>()
        override suspend fun confirmRoll(seat: Seat, what: String) {
            asked += seat.name + what
        }

        override suspend fun offerLuck(seat: Seat, result: CheckResult, cost: Int) = luck(cost)
    }

    private fun card(name: String, dex: Int = 55) =
        Character.create(name, Attrs(STR = 50, CON = 60, SIZ = 60, DEX = dex, APP = 45, INT = 70, POW = 60, EDU = 75), 25, mapOf("侦查" to 60)).copy(luck = 40, backstory = "BACK_$name")

    private val module = Book("m", title = "雾港", text = "# 真相\nSECRET_TRUTH 镇长献祭了守塔人。\n# 灯塔\n地下室藏着祭坛。")

    private inner class Fixture(
        rolls: List<Int> = emptyList(), replies: List<(Role, ChatRequest) -> ChatResult> = emptyList(), gates: Gates? = null, kp: Control = Control.Ai,
        module: Book = this@EngineTest.module, books: List<Book> = emptyList(), context: Int = 32000, log: List<GameEvent> = emptyList(),
    ) {
        val seen = mutableListOf<Pair<Role, ChatRequest>>()
        private var used = 0
        private var last = log.lastOrNull()?.seq ?: 0
        val s: Session = Session(
            SessionOptions(
                seats = listOf(Seat(Seat.KP, "KP", kp), Seat("p1", "甲", Control.Local, card("林默")), Seat("p2", "乙", Control.Ai, card("周岚", 70))),
                log = log, library = Library(module, books), house = "", gates = gates, limits = { Limits(context, 1000) },
                rng = { sides -> rolls.getOrNull(used++)?.takeIf { it <= sides } ?: error("第 $used 次掷骰没有给定点数或超出 D$sides") },
                append = { items, by -> items.map { GameLog.stamp(last++, it, by) } },
                chat = { role, r, onText ->
                    seen += role to r
                    val res = replies[seen.size - 1](role, r)
                    if (res.text.isNotEmpty()) onText(res.text)
                    delay(1)
                    res
                },
            ),
        )

        val p1 get() = s.state.status.getValue("p1")
        suspend fun act(name: String, a: String) = s.act(name, args(a))
        fun sent(i: Int) = seen[i].second.let { r ->
            r.system + r.messages.joinToString("\n") {
                when (it) {
                    is UserMessage -> it.content
                    is AssistantMessage -> it.content
                    is ToolMessage -> it.content
                }
            }
        }
    }

    private fun say(text: String, vararg calls: Pair<String, String>): (Role, ChatRequest) -> ChatResult =
        { _, _ -> ChatResult(text, calls.mapIndexed { i, (n, a) -> ToolCall("c$i", n, args(a)) }, if (calls.isEmpty()) StopReason.End else StopReason.Tool) }

    @Test fun checksLuckAndPush() = runBlocking {
        val gates = FakeGates()
        var t = Fixture(listOf(5, 3, 5, 3), gates = gates)
        has("通过", t.act("request_check", """{"investigator":"林默","skill":"侦察","reason":"地板"}"""))
        t.act("request_check", """{"investigator":"周岚","skill":"侦查"}""")
        assertEquals(listOf("甲侦查检定：地板"), gates.asked)
        assertEquals(listOf("侦查"), t.p1.ticked)

        t = Fixture(listOf(7, 6), gates = FakeGates { it == 7 })
        has("花费 7 点幸运", t.act("request_check", """{"investigator":"林默","skill":"侦查"}"""))
        assertEquals(33 to 0, t.p1.luck to t.p1.ticked.size)

        t = Fixture(listOf(5, 3), gates = gates)
        t.act("request_check", """{"investigator":"林默","skill":"侦查","hidden":true,"reason":"SECRET"}""")
        assertEquals(emptyList<GameEvent>(), GameLog.visible(t.s.log, "p1"))

        t = Fixture(listOf(7, 8, 9, 9))
        t.act("request_check", """{"investigator":"林默","skill":"侦查"}""")
        val id = t.s.state.events.filterIsInstance<CheckEvent>().single().checkId
        has("未通过", t.s.push(id, "我趴下来细看"))
        has("只能孤注一掷一次", fails<CocException> { t.s.push(id, "") }.message)
    }

    @Test fun aiAttackWaitsForRegisteredHpBeforeRolling() = runBlocking {
        val hit = "attack" to """{"investigator":"p1","target":"守卫","weapon":"徒手"}"""
        val start = "combat" to """{"action":"start","npcs":[{"name":"守卫","dex":10,"hp":9}]}"""
        val incomplete = "combat" to """{"action":"start","npcs":[{"name":"守卫","dex":10}]}"""
        val t = Fixture(listOf(5, 1, 2), replies = listOf(say("", hit), say("", incomplete), say("", start, hit), say("守卫踉跄了一下。")))
        t.s.kpTurn()
        has("先用 combat start", t.sent(1))
        has("填写 hp", t.sent(2))
        assertEquals(1, t.s.log.count { it is CheckEvent })
        assertEquals(1, t.s.log.count { it is RollEvent })
        assertEquals(7, Actions.findEnemy(t.s.state, "守卫")?.hp)
    }

    @Test fun sanityInjuryAndCombat() = runBlocking {
        // 失败 99；损失 6；智力 11 成功；疯狂症状 4（偏执猜忌）；疯狂 4 轮
        var t = Fixture(listOf(9, 9, 6, 1, 1, 4, 4))
        val text = t.act("san_check", """{"investigator":"林默","loss":"1/1D6"}""")
        has("理智 60 → 54", text)
        has("偏执猜忌", text)
        has("持续 4 轮", text)
        assertEquals(Triple(54, 6, Sanity.Temporary), Triple(t.p1.san, t.p1.sanLostToday, t.p1.sanity))
        assertEquals(4, t.p1.conditionRounds?.get("疯狂发作：偏执猜忌"))

        t = Fixture(listOf(6, 9, 9))
        has("昏迷", t.act("apply_damage", """{"investigator":"林默","damage":"1D6"}"""))
        assertEquals(Triple(6, true, LifeState.Unconscious), Triple(t.p1.hp, t.p1.majorWound, t.p1.life))
        t.act("update_status", """{"investigator":"林默","hp":"3","add_items":["绷带"],"heal_major_wound":true}""")
        assertEquals(listOf(9, false, LifeState.Ok, listOf("绷带")), listOf(t.p1.hp, t.p1.majorWound, t.p1.life, t.p1.items))
        t.act("update_status", """{"investigator":"林默","mythos":45,"san":10}""")
        assertEquals(54, t.p1.san)

        t = Fixture(listOf(10, 8, 10, 2))
        has("深潜者命中", t.act("opposed_check", """{"investigator":"林默","skill":"闪避","npc":"深潜者","npc_skill":"爪击","npc_value":50,"kind":"melee"}"""))
        has("周岚(70) → 食尸鬼(65) → 林默(55)", t.act("combat", """{"action":"start","npcs":[{"name":"食尸鬼","dex":65}]}"""))
        t.act("update_status", """{"investigator":"林默","hp":-99}""")
        t.act("combat", """{"action":"next"}""")
        has("第 2 轮，轮到 周岚", t.act("combat", """{"action":"next"}"""))
    }

    @Test fun badArgumentsAreExplained() = runBlocking {
        for ((name, a, want) in listOf(
            Triple("request_check", """{"investigator":"路人","skill":"侦查"}""", "林默、周岚"), Triple("request_check", """{"skill":"侦查"}""", "参数不正确"),
            Triple("request_check", """{"investigator":"林默","skill":"侦查","bonus":9}""", "须在 -2–2 之间"), Triple("whisper", """{"to":[],"text":"x"}""", "参数不正确"),
            Triple("roll_dice", """{"expr":"999D9"}""", "无法识别"), Triple("constructor", "{}", "没有名为"),
        )) {
            val t = Fixture()
            has(want, fails<CocException> { t.act(name, a) }.message)
            assertEquals(0, t.s.log.size)
        }
    }

    @Test fun kpTurnAndStop() = runBlocking {
        val t = Fixture(
            listOf(5, 3),
            listOf(say("你俯身查看。", "set_scene" to """{"title":"码头"}""", "request_check" to """{"investigator":"林默","skill":"侦查"}""", "request_check" to """{"investigator":"无名","skill":"侦查"}"""), say("木板下有一枚铜扣。")),
        )
        t.s.say("p1", Channel.Action, "我检查地板")
        assertFalse(t.s.kpTurn())
        assertEquals(listOf("MessageEvent", "MessageEvent", "SceneEvent", "CheckEvent", "StatusEvent", "MessageEvent"), t.s.state.events.map { it::class.simpleName })
        assertEquals(listOf(false, false, true), t.seen[1].second.messages.filterIsInstance<ToolMessage>().map { it.isError })
        has("SECRET_TRUTH", t.seen[0].second.system)

        lateinit var x: Fixture
        x = Fixture(replies = listOf({ _, _ -> x.s.stop(); ChatResult("写到一半") }))
        assertEquals(LlmErrorKind.Aborted, fails<LlmException> { x.s.kpTurn() }.kind)
        assertEquals("写到一半", (x.s.state.events.last() as MessageEvent).text)
        assertFalse(x.s.busy)
    }

    @Test fun longHistoryAndModules() = runBlocking {
        val log = List(60) { GameLog.stamp(it, MessageEvent(Channel.Action, "林默", "第${it}句${"走".repeat(150)}"), "p1") }
        val t = Fixture(log = log, context = 9000, replies = List(8) { { role, _ -> ChatResult(if (role == Role.Summary) "早先的经过" else "继续。") } })
        t.s.kpTurn()
        assertEquals(Role.Summary to Role.Kp, t.seen.first().first to t.seen.last().first)
        val sent = t.sent(t.seen.size - 1)
        has("<前情摘要>\n早先的经过", sent)
        has("第59句", sent)
        lacks("第0句", sent)
        t.s.retractFrom(1)
        assertNull(t.s.state.summary)

        val long = Book("l", title = "长", text = "# 前言\n${"无关内容。".repeat(3000)}\n# 灯塔\n地下室藏着祭坛，钥匙在钟里。", index = ModuleIndex(scenes = listOf(IndexItem("灯塔", "废弃"))))
        val m = Fixture(module = long, replies = listOf(say("好。")), context = 16000)
        m.s.say("p1", Channel.Action, "我去灯塔的地下室")
        m.s.kpTurn()
        has("灯塔：废弃", m.seen[0].second.system)
        has("钥匙在钟里", m.sent(0))
    }

    @Test fun teammatesOnlySeeTheirSeat() = runBlocking {
        val lore = Book("s", BookRole.Story, BookKind.Lorebook, entries = listOf(LoreEntry("1", content = "SECRET_LORE", constant = true)))
        val t = Fixture(listOf(5, 3), listOf(say("SECRET_ADVICE"), say("周岚：她举起提灯。")), kp = Control.Local, books = listOf(lore))
        t.s.narrate("PUBLIC_FOG")
        t.s.narrate("SECRET_NOTE", Visibility.Kp)
        t.act("whisper", """{"to":["林默"],"text":"SECRET_WHISPER"}""")
        t.act("give_clue", """{"title":"信","text":"SECRET_CLUE","to":["林默"]}""")
        t.act("request_check", """{"investigator":"周岚","skill":"侦查","hidden":true,"reason":"SECRET_ROLL"}""")
        t.s.say("p1", Channel.Action, "SECRET_ACTION", true)
        t.s.ask("真相是什么")
        has("SECRET_TRUTH", t.sent(0))
        has("SECRET_LORE", t.sent(0))
        t.s.playerTurn("p2")
        has("PUBLIC_FOG", t.sent(1))
        lacks("SECRET", t.sent(1))
        lacks("BACK_林默", t.sent(1))
        assertEquals("她举起提灯。", (t.s.state.events.last() as MessageEvent).text)
        lacks("SECRET", json.encodeToString(logForDevice(t.s.log, "p2")))
        has("SECRET_ACTION", json.encodeToString(logForDevice(t.s.log, "p1")))
    }

    // ---------- AI 车卡与整理 ----------

    private class Script(private vararg val replies: String) {
        val seen = mutableListOf<ChatRequest>()
        val ask: Ask = {
            seen += it
            ChatResult(replies[seen.size - 1])
        }

        fun last(i: Int) = (seen[i].messages.last() as UserMessage).content
    }

    private fun persona(job: String) = """{"name":"周岚","age":"28","gender":"女","occupation":"$job","residence":"上海","birthplace":"苏州","backstory":"追查失踪案。","items":["相机"]}"""

    @Test fun aiLibrary() = runBlocking {
        val bad = """{"occupation":{"侦查":9999},"interest":{}}"""
        val s = Script(persona("猎魔人"), "```json\n${persona("记者")}\n```", bad, bad, """{"occupation":{"侦查":50,"话术":40},"interest":{"聆听":30}}""")
        val (c, notes) = AiLibrary.createCard(s.ask, AiCardOptions("不信邪的女记者", keep = CardDraft(CardSource.Tavern, name = "苏晚")))
        assertEquals(listOf("苏晚", "记者", CardSource.Ai, listOf("相机"), c.attrs.POW), listOf(c.name, c.occupation, c.source, c.items, c.san))
        has("猎魔人", s.last(1))
        has("职业点超支", s.last(3))
        assertTrue(notes.any { "由程序按它的意图调整" in it })
        c.validated()

        val d = AiLibrary.extractCard(Script("""{"name":"林默","age":null,"attrs":{"STR":"50","敏捷":55},"luck":null,"skills":{"射击（手枪）":50,"家传剑法":30},"weapons":[{"name":"左轮","damage":"1D10","range":15}]}""").ask, "原文", CardSource.Document)
        assertEquals(mapOf(Attr.STR to 50, Attr.DEX to 55), d.attrs)
        assertEquals(mapOf("射击:手枪" to 50, "家传剑法" to 30), d.skills)
        assertEquals(listOf(null, null, "15"), listOf(d.age, d.luck, d.weapons.single().range))

        has("连续 3 次", fails<LlmException> { AiLibrary.askJson(Script("不会", "不会", "不会").ask, "", "") { it } }.message)

        fun part(note: String) = """{"npcs":[{"name":"陈四","note":"$note"}],"scenes":[{"name":"$note"}]}"""
        val index = AiLibrary.indexModule(Script(part("守塔人"), part("已失踪")).ask, Retrieval.splitChunks("第一章 雾\n${"甲".repeat(600)}\n第二章 塔\n${"乙".repeat(600)}"), 800)
        assertEquals(listOf(IndexItem("陈四", "守塔人 已失踪")), index.npcs)
        assertEquals(listOf("守塔人", "已失踪"), index.scenes.map { it.name })
    }
}

class DataTest {
    private fun msg(text: String) = MessageEvent(Channel.Narration, "KP", text)
    private fun game(id: String, vararg seats: Seat) = Game(id, "局$id", seats.toList(), "sample-bell", createdAt = 1)
    private fun texts(log: List<GameEvent>) = log.filterIsInstance<MessageEvent>().map { it.text }

    private fun filled(): Store = memoryStore().apply {
        installSamples()
        installSamples()
        save(game("g", Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = characters()[0])))
        append("g", listOf(msg("起雾了"), CheckEvent("c", "p1", "沈砚秋", "侦查", Rules.check(60), reason = "r")), Seat.KP)
        save(LlmProfile("x", "n", baseUrl = "http://a", model = "m", hasKey = true))
        setRawSetting("lastRoom", "\"SECRET_TOKEN\"")
    }

    @Test fun storeIsConsistent() {
        val s = memoryStore()
        s.save(game("a"))
        s.save(game("b"))
        val pool = Executors.newFixedThreadPool(8)
        repeat(20) { i -> pool.execute { s.append(if (i % 4 == 0) "b" else "a", listOf(msg("x"), msg("y")), Seat.KP) } }
        pool.shutdown()
        assertTrue(pool.awaitTermination(20, TimeUnit.SECONDS))
        assertEquals((1..30).toList(), s.log("a").map { it.seq })
        assertEquals((1..10).toList(), s.log("b").map { it.seq })

        s.installSamples()
        has("局a", fails<CocException> { s.deleteBook("sample-bell") }.message)
        fails<IllegalStateException> {
            s.transaction {
                s.deleteGame("a")
                error("x")
            }
        }
        assertEquals(30, s.log("a").size)
        // 修改不改变资料的排列顺序
        s.save(Book("z", title = "后来的"))
        s.save(s.book("sample-bell")!!.copy(title = "改名"))
        assertEquals(listOf("后来的", "改名"), s.books().map { it.title })
    }

    @Test fun backupRoundTrip() {
        val a = filled()
        val file = Backup.export(a)
        val b = memoryStore()
        assertEquals(ImportReport(5, 0, 0), Backup.import(b, file))
        assertEquals(listOf("起雾了"), texts(b.log("g")))
        assertFalse(b.profile("x")!!.hasKey)
        assertEquals(ImportReport(0, 0, 5), Backup.import(b, file))
        // 两台设备在不同时间载入同一份示例，不应多出副本
        b.save(b.book("sample-bell")!!.copy(createdAt = 12345))
        assertEquals(ImportReport(0, 0, 5), Backup.import(b, file))

        val one = Backup.export(a, "g")
        a.append("g", listOf(msg("新进度")), Seat.KP)
        a.save(a.book("sample-bell")!!.copy(text = "改过"))
        assertEquals(ImportReport(0, 2, 0), Backup.import(a, one))
        assertEquals(3, a.log("g").size)
        val copy = a.games().single { it.id != "g" }
        has("陈阿四", a.book(copy.moduleId!!)!!.text)
        has("不是本软件", fails<CocException> { Backup.import(a, byteArrayOf(1, 2, 3)) }.message)
    }

    private fun zip(vararg files: Pair<String, String>) = ByteArrayOutputStream().also { out ->
        ZipOutputStream(out).use { z -> files.forEach { (n, t) -> z.putNextEntry(ZipEntry(n)); z.write(t.toByteArray()) } }
    }.toByteArray()

    @Test fun readsRealFiles() {
        val main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        val sheets = XlsxCard.read(zip(
            "xl/workbook.xml" to """<workbook xmlns="$main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="人物卡" sheetId="1" r:id="rId7"/></sheets></workbook>""",
            "xl/_rels/workbook.xml.rels" to """<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId7" Type="t" Target="worksheets/sheet1.xml"/></Relationships>""",
            "xl/sharedStrings.xml" to """<sst xmlns="$main"><si><r><t>力</t></r><r><t>量</t></r><rPh sb="0" eb="1"><t>li</t></rPh></si></sst>""",
            "xl/worksheets/sheet1.xml" to """<worksheet xmlns="$main"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1"><f>SUM(1,2)</f><v>50</v></c><c r="D1" t="inlineStr"><is><t>65</t></is></c></row><row r="3"><c r="A3" t="e"><v>#REF!</v></c><c r="B3" t="str"><f>x</f><v> 侦探 </v></c><c r="AA3"><v>1.5</v></c></row></sheetData><mergeCells count="1"><mergeCell ref="A1:B2"/></mergeCells></worksheet>""",
        ))
        val rows = sheets.single().rows
        assertEquals(3 to 27, rows.size to rows[0].size)
        assertEquals(listOf("力量", SheetData.Merged, 50.0, 65.0), rows[0].take(4))
        assertEquals(listOf(null, "侦探"), rows[2].take(2))
        assertEquals(50, XlsxCard.parse(sheets).attrs[Attr.STR])
        has("无法读取", fails<CocException> { XlsxCard.read(byteArrayOf(1, 2, 3)) }.message)

        val w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        assertEquals("力量50 敏捷55\n\n侦查60", Documents.readDocx(zip("word/document.xml" to """<w:document xmlns:w="$w"><w:body><w:p><w:pPr><w:tabs><w:tab w:pos="1"/></w:tabs></w:pPr><w:r><w:t xml:space="preserve">力量50 </w:t></w:r><w:r><w:t>敏捷55</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p><w:r><w:t>侦查60</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>""")))

        fun b64(name: String) = Base64.getEncoder().encodeToString("""{"data":{"name":"$name","description":"管理员"}}""".toByteArray())
        fun png(vararg chunks: Pair<String, String>) = ByteArrayOutputStream().apply {
            write(byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10))
            for ((type, body) in chunks.toList() + ("IEND" to "")) {
                write(ByteBuffer.allocate(4).putInt(body.length).array())
                write((type + body).toByteArray(Charsets.ISO_8859_1))
                write(ByteArray(4))
            }
        }.toByteArray()
        assertEquals("苏晚", Tavern.parse(Tavern.readPng(png("tEXt" to "chara\u0000${b64("旧")}", "iTXt" to "ccv3\u0000\u0000\u0000\u0000\u0000${b64("苏晚")}"))).draft.name)
        has("没有角色卡数据", fails<CocException> { Tavern.readPng(png()) }.message)
        assertEquals("雾港", Documents.decode(byteArrayOf(0xce.toByte(), 0xed.toByte(), 0xb8.toByte(), 0xdb.toByte())))

        val imp = Importer { _, _ -> listOf("") }
        has("扫描图片", fails<CocException> { imp.book("a.pdf", byteArrayOf(1), BookRole.Module) }.message)
        has("另存为 .docx", fails<CocException> { imp.book("a.doc", byteArrayOf(1), BookRole.Module) }.message)
        assertEquals(60, imp.card("卡.st", ".st 力量50体质60体型65敏捷55外貌45智力70意志60教育75幸运40侦查60".toByteArray()).draft.skills["侦查"])
        assertEquals(RoomLink("192.168.1.2", 38917, "4821"), RoomLink.parse("aicoc://join?host=192.168.1.2&port=38917&code=4821"))
        assertNull(RoomLink.parse("aicoc://join?host=a%2Fb&port=1&code=1"))
        assertEquals("192.168.1.2:38917", Dice.address(" １９２.168。1.2：38917 "))
        assertEquals("https://a.b/v1", Dice.address("https：／／a。b/v1"))
    }

    @Test fun soloTable() = runBlocking {
        var kp = 0
        val mock = MockLlm { r, _ ->
            if ("跑团里扮演调查员" in r.body) Reply("他侧身挡在门边。") else if (r.lastRole == "tool") Reply("脚印通向灯塔。")
            else if (++kp == 1) Reply("渡船靠岸。") else Reply("你凑近木板。", listOf("request_check" to """{"investigator":"沈砚秋","skill":"侦查"}"""))
        }
        val store = memoryStore().apply { installSamples() }
        store.save(LlmProfile("x", baseUrl = "http://mock", model = "m"))
        val s = Services(store, MemorySecrets(), mock.http, mock.client())
        fun card(name: String) = store.characters().single { it.name == name }
        store.save(game("g", Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = card("沈砚秋")), Seat("p2", "AI", Control.Ai, card("顾长风"))))
        val t = HostTable.open(s, "g")
        t.advance()
        val turn = async { t.say("p1", Channel.Action, "我检查木板", false) }
        val clicks = launch {
            while (true) {
                t.gates.firstOrNull()?.let {
                    assertTrue(t.busy)
                    t.answer(it.id, it.kind == GateKind.Roll)
                }
                delay(5)
            }
        }
        turn.await()
        clicks.cancel()
        val want = listOf("渡船靠岸。", "我检查木板", "他侧身挡在门边。", "你凑近木板。", "脚印通向灯塔。")
        assertEquals(want, texts(t.view.log))
        assertNull(t.draft)
        lacks("陈阿四", mock.requests.single { "跑团里扮演调查员" in it.body }.body)
        s.setPrefs(Prefs(manualRoll = false))
        t.regenerate()
        assertEquals(want, texts(t.view.state.events))
        assertEquals(texts(t.view.log), texts(HostTable.open(s, "g").view.log))
        assertFalse(store.setting<Prefs>("prefs")!!.manualRoll)
        s.setPrefs(Prefs(uiFont = "serif", textFont = "file:楷体.ttf"))
        assertEquals("serif" to "file:楷体.ttf", store.setting<Prefs>("prefs")!!.let { it.uiFont to it.textFont })
        // 加入字体选择之前保存的设置照样能读
        val old = json.decodeFromString<Prefs>("""{"theme":"mythos","mode":"auto","scale":1.15,"manualRoll":false,"autoMates":true,"models":{}}""")
        assertEquals(Triple("", "", 1.15), Triple(old.uiFont, old.textFont, old.scale))
    }

    /** 按格式拼一个只有名称的字体文件。 */
    private fun font(vararg names: Triple<Int, Int, String>, tables: List<String> = listOf("cmap", "name"), head: Int = 0x00010000): ByteArray {
        val texts = names.map { it.third.toByteArray(Charsets.UTF_16BE) }
        val at = 12 + tables.size * 16
        val b = ByteBuffer.allocate(at + 6 + names.size * 12 + texts.sumOf { it.size })
        b.putInt(head).putShort(tables.size.toShort()).putShort(0).putShort(0).putShort(0)
        for (t in tables) b.put(t.toByteArray()).putInt(0).putInt(at).putInt(b.capacity() - at)
        b.putShort(0).putShort(names.size.toShort()).putShort((6 + names.size * 12).toShort())
        var used = 0
        names.forEachIndexed { i, (language, id, _) ->
            for (v in listOf(3, 1, language, id, texts[i].size, used)) b.putShort(v.toShort())
            used += texts[i].size
        }
        texts.forEach(b::put)
        return b.array()
    }

    @Test
    fun fontNames() {
        val names = arrayOf(Triple(0x0409, 4, "KaiTi Regular"), Triple(0x0804, 1, "楷体"), Triple(0x0804, 4, "楷体 常规"), Triple(0x0411, 4, "楷書"))
        assertEquals("楷体 常规", FontFile.name(font(*names)))
        assertEquals("KaiTi Regular", FontFile.name(font(names[0], names[3])))
        assertEquals("", FontFile.name(font(tables = listOf("cmap"))))
        assertEquals("楷体", FontFile.name(font(names[1], head = 0x4F54544F)))
        // 不是字体、没有文字的字体、残缺的文件
        assertNull(FontFile.name("只是一段文字，不是字体".toByteArray()))
        assertNull(FontFile.name(ByteArray(0)))
        assertNull(FontFile.name(font(names[1], tables = listOf("name"))))
        assertNull(FontFile.name(font(*names).copyOf(60)))
        for (f in listOf("simkai.ttf", "msyh.ttc").map { java.io.File("C:/Windows/Fonts", it) }.filter { it.isFile }) assertTrue(FontFile.name(f.readBytes())!!.isNotBlank())
    }

    @Test
    fun correctStatusMarksManualAndSkipsAutoChecks() = runBlocking {
        val store = memoryStore()
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), MockLlm { _, _ -> Reply("好。") }.client(MemorySecrets()))
        val card = Character.create("陈默").copy(id = "c1", hp = 12, san = 60, mp = 10, luck = 50, items = listOf("钥匙", "钥匙", "绷带"))
        store.save(Game("g", "局", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "我", Control.Local, card))))
        val t = HostTable.open(s, "g")
        val before = t.session.state.status.getValue("p1")
        val target = before.copy(hp = 2, san = 55, luck = 40, conditions = listOf("虚弱"), items = listOf("钥匙", "火柴"))
        t.session.correctStatus("p1", target, "AI 扣错")
        val ev = t.session.state.events.filterIsInstance<StatusEvent>().single()
        has("（手动修正）", ev.note)
        has("AI 扣错", ev.note)
        val after = t.session.state.status.getValue("p1")
        assertEquals(listOf(2, 55, 40, false, LifeState.Ok), listOf(after.hp, after.san, after.luck, after.majorWound, after.life))
        assertEquals(listOf("虚弱"), after.conditions)
        assertEquals(listOf("钥匙", "火柴"), after.items)
        assertTrue(t.session.state.events.filterIsInstance<CheckEvent>().isEmpty())
        t.session.correctStatus("p1", after)
        assertEquals(1, t.session.state.events.filterIsInstance<StatusEvent>().size)
    }

    @Test
    fun updateGameSummarySeatsAndRewrite() = runBlocking {
        var step = 0
        val mock = MockLlm { r, _ ->
            if (r.lastRole == "tool") return@MockLlm Reply("第一版叙述。")
            if (++step == 1) Reply("准备检定。", listOf("request_check" to """{"investigator":"沈砚秋","skill":"侦查"}"""))
            else Reply("换种说法后的叙述。")
        }
        val store = memoryStore()
        store.installSamples()
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), mock.client(MemorySecrets()))
        s.setPrefs(Prefs(manualRoll = false))
        store.save(com.aicoc.core.llm.LlmProfile("m2", "新模型", baseUrl = "http://mock/v1", model = "model-new"))
        store.save(Book("rb1", BookRole.Rules, BookKind.Text, "房规书", text = "# 检定\n掷 2D6"))
        val c1 = store.characters().first { it.name == "沈砚秋" }
        val c2 = store.characters().first { it.name == "顾长风" }
        store.save(Game("g", "原局名", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c1))))
        val t = HostTable.open(s, "g")
        t.updateGame(t.game.copy(title = "改后局名", house = "多描写雨声", bookIds = listOf("rb1"), models = mapOf("kp" to "m2")))
        t.session.setSummary("旧线索已锁定灯塔。")
        assertEquals("改后局名", t.title)
        assertEquals("旧线索已锁定灯塔。", t.session.state.summary!!.text)
        assertTrue(GameLog.visible(t.session.log, "p1").none { it is SummaryEvent })

        t.say("p1", Channel.Action, "我查看地板", false)
        assertTrue(t.canRewrite)
        assertTrue(t.turnHasMechanics)
        val rollBefore = t.session.state.events.filterIsInstance<CheckEvent>().single().result.roll.value
        t.rewrite()
        assertEquals(rollBefore, t.session.state.events.filterIsInstance<CheckEvent>().single().result.roll.value)
        val lastBody = mock.requests.last().body
        has("多描写雨声", lastBody)
        has("房规书", lastBody)
        has("旧线索已锁定灯塔。", lastBody)
        has("model-new", lastBody)
        lacks("request_check", lastBody)
        assertTrue(texts(t.view.state.events).contains("换种说法后的叙述。"))
        assertFalse(texts(t.view.state.events).contains("第一版叙述。"))

        // 座位管理不复用已删除的编号
        t.addSeat(Control.Ai, "队友", c2)
        val p2 = t.session.state.seats.single { it.character?.id == c2.id }
        assertEquals("p2", p2.id)
        t.setKpControl(Control.Local)
        assertTrue(t.isKp)
        t.removeSeat(p2.id)
        t.addSeat(Control.Ai, "新队友", c2)
        assertEquals("p3", t.session.state.seats.single { it.character?.id == c2.id }.id)
    }

    @Test
    fun transcriptAndCardPackRoundTrip() {
        val c = Character.create("沈砚秋").copy(id = "orig", skills = mapOf("侦查" to 70, "聆听" to 55), settled = listOf(SettledGame("g1", Status.initial(Character.create("沈砚秋")))))
        val imp = Importer { _, _ -> emptyList() }.card("shen.json", com.aicoc.core.importer.CardPack.write(c))
        val direct = imp.direct!!
        assertEquals("沈砚秋", direct.name)
        assertNull(direct.settled)
        assertFalse(imp.needsAi)
        assertEquals(70, direct.skills["侦查"])
        val st = com.aicoc.core.importer.CardPack.toSt(c)
        assertTrue(st.startsWith(".st 沈砚秋--"))
        val parsed = com.aicoc.core.importer.Drafts.toCharacter(com.aicoc.core.importer.TextCard.parse(st))
        assertEquals("沈砚秋", parsed.name)
        assertEquals(70, parsed.skills["侦查"])

        val seats = listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c))
        val log = listOf(
            GameLog.stamp(0, SceneEvent("码头", "<b>雾气</b>"), Seat.KP),
            GameLog.stamp(1, MessageEvent(Channel.Narration, "KP", "公开叙述 *斜体*"), Seat.KP),
            GameLog.stamp(2, MessageEvent(Channel.Narration, "KP", "SECRET_KP", Visibility.Kp), Seat.KP, Visibility.Kp),
        )
        val mdPub = com.aicoc.core.data.Transcript.toMarkdown("测试局", RuleSystem.Coc7, seats, log)
        has("公开叙述", mdPub)
        lacks("SECRET_KP", mdPub)
        val mdAll = com.aicoc.core.data.Transcript.toMarkdown("测试局", RuleSystem.Coc7, seats, log, includePrivate = true)
        has("SECRET_KP", mdAll)
        has("仅 KP 可见", mdAll)
        val html = com.aicoc.core.data.Transcript.toHtml("测试局", RuleSystem.Coc7, seats, log)
        has("&lt;b&gt;雾气&lt;/b&gt;", html)
        has("<em>斜体</em>", html)
        lacks("SECRET_KP", html)
        assertEquals("公开叙述 *斜体*", com.aicoc.core.data.Transcript.plain(log[1], seats))
    }

    @Test
    fun usageCachingFallbackAndRetry() = runBlocking {
        // OpenAI usage & reasoning callback
        val oaRaw = """
            data: {"choices":[{"delta":{"reasoning_content":"想"}}]}

            data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}

            data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":600}}}


        """.trimIndent() + "\n\n"
        val oaMock = MockLlm { _, _ -> Reply(raw = oaRaw) }
        var oaThought = false
        val oaProfile = com.aicoc.core.llm.LlmProfile("oa", "OA", com.aicoc.core.llm.ProviderKind.Openai, "http://mock/v1", "m1", priceInput = 10.0, priceCache = 2.0, priceOutput = 20.0)
        val oaRes = oaMock.client(MemorySecrets()).chat(oaProfile, com.aicoc.core.llm.ChatRequest("sys", listOf(com.aicoc.core.llm.UserMessage("hi"))), onThinking = { oaThought = true })
        assertTrue(oaThought)
        assertEquals(com.aicoc.core.llm.TokenUsage(1000, 200, 600), oaRes.usage)
        has("\"include_usage\":true", oaMock.requests[0].body)

        // Anthropic cache_control + usage + thinking callback
        val anRaw = """
            data: {"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":400,"cache_creation_input_tokens":50,"output_tokens":0}}}

            data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"嗯"}}

            data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"好"}}

            data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":80}}


        """.trimIndent() + "\n\n"
        val anMock = MockLlm { _, _ -> Reply(raw = anRaw) }
        var anThought = false
        val anProfile = com.aicoc.core.llm.LlmProfile("an", "AN", com.aicoc.core.llm.ProviderKind.Anthropic, "http://mock/v1", "claude-test")
        val anSys = "规则\n\n<模组_仅KP可见>\n模组\n</模组_仅KP可见>"
        val anMsgs = listOf(com.aicoc.core.llm.UserMessage("开场"), com.aicoc.core.llm.AssistantMessage("好"), com.aicoc.core.llm.UserMessage("继续"))
        val anRes = anMock.client(MemorySecrets()).chat(anProfile, com.aicoc.core.llm.ChatRequest(anSys, anMsgs), onThinking = { anThought = true })
        assertTrue(anThought)
        assertEquals(com.aicoc.core.llm.TokenUsage(550, 80, 400, 50), anRes.usage)
        has("\"cache_control\":{\"type\":\"ephemeral\"}", anMock.requests[0].body)

        // Gemini usageMetadata + thought callback
        val gmRaw = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"思\",\"thought\":true},{\"text\":\"好\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":300,\"candidatesTokenCount\":50,\"thoughtsTokenCount\":30,\"cachedContentTokenCount\":120}}\n\n"
        var gmThought = false
        val gmRes = MockLlm { _, _ -> Reply(raw = gmRaw) }.client(MemorySecrets()).chat(
            com.aicoc.core.llm.LlmProfile("gm", "GM", com.aicoc.core.llm.ProviderKind.Gemini, "http://mock/v1", "gemini-test"),
            com.aicoc.core.llm.ChatRequest("sys", listOf(com.aicoc.core.llm.UserMessage("hi"))),
            onThinking = { gmThought = true },
        )
        assertTrue(gmThought)
        assertEquals(com.aicoc.core.llm.TokenUsage(300, 80, 120), gmRes.usage)

        // Fallback + usage + error + retry + cleanup on HostTable
        val store = memoryStore()
        store.installSamples()
        val mock = MockLlm { r, _ ->
            if ("\"bad-model\"" in r.body) Reply(status = 503)
            else if ("\"fail-model\"" in r.body) Reply(status = 400)
            else Reply(raw = "data: {\"choices\":[{\"delta\":{\"content\":\"备用回应。\"},\"finish_reason\":\"stop\"}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":1000,\"completion_tokens\":200,\"prompt_tokens_details\":{\"cached_tokens\":400}}}\n\n")
        }
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), mock.client(MemorySecrets()))
        s.setPrefs(Prefs(manualRoll = false, models = mapOf("kp" to "bad", "fallback" to "good")))
        store.save(com.aicoc.core.llm.LlmProfile("bad", "主接口", baseUrl = "http://mock/v1", model = "bad-model"))
        store.save(com.aicoc.core.llm.LlmProfile("good", "备用接口", baseUrl = "http://mock/v1", model = "good-model", priceInput = 10.0, priceCache = 2.0, priceOutput = 20.0))
        val c1 = store.characters().first { it.name == "沈砚秋" }
        store.save(Game("g", "测试局", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c1))))
        val t = HostTable.open(s, "g")
        val notices = mutableListOf<String>()
        val job = kotlinx.coroutines.GlobalScope.launch { t.notices.collect { notices += it } }
        t.advance()
        kotlinx.coroutines.delay(50)
        job.cancel()
        assertTrue(texts(t.view.log).contains("备用回应。"))
        assertEquals(1000, t.usage.totalTokens.input)
        assertEquals(400, t.usage.totalTokens.cacheRead)
        assertEquals(0.0108, t.usage.totalCosts["¥"]!!, 1e-6)

        store.save(com.aicoc.core.llm.LlmProfile("fail", "坏接口", baseUrl = "http://mock/v1", model = "fail-model"))
        t.updateGame(t.game.copy(models = mapOf("kp" to "fail")))
        fails<com.aicoc.core.llm.LlmException> { t.advance() }
        assertEquals("坏接口", t.lastError!!.model)
        store.save(com.aicoc.core.llm.LlmProfile("fail", "坏接口", baseUrl = "http://mock/v1", model = "good-model"))
        t.retry()
        assertNull(t.lastError)
        assertEquals(2, t.usage.turns.size)

        store.deleteGame("g")
        assertNull(store.setting<com.aicoc.core.play.GameUsage>("usage:g"))
    }

    @Test
    fun combatEnemiesFirearmTimedStatusAndPins() = runBlocking {
        val store = memoryStore()
        val gun = Weapon(".38 左轮", "射击:手枪", "1D10", ammo = "6", malfunction = "96")
        val c1 = Character.create("沈砚秋", Attrs(DEX = 60, STR = 60, SIZ = 60, CON = 60, INT = 60, POW = 60, EDU = 60, APP = 60),
            skills = mapOf("射击:手枪" to 70, "侦查" to 65)).copy(id = "c1", weapons = listOf(gun))
        val c2 = Character.create("顾长风", Attrs(DEX = 80, STR = 60, SIZ = 60, CON = 60, INT = 60, POW = 60, EDU = 60, APP = 60)).copy(id = "c2")
        store.save(c1)
        store.save(c2)
        store.save(Game("g", "战斗局", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "我", Control.Local, c1), Seat("p2", "AI", Control.Ai, c2))))
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), MockLlm { _, _ -> Reply("好。") }.client(MemorySecrets()))
        s.setPrefs(Prefs(manualRoll = false))
        val t = HostTable.open(s, "g")

        t.togglePin("c1", "侦查")
        t.togglePin("c1", "射击:手枪")
        assertEquals(listOf("侦查", "射击:手枪"), t.pinnedSkills("c1"))
        t.togglePin("c1", "侦查")
        assertEquals(listOf("射击:手枪"), t.pinnedSkills("c1"))

        val startMsg = t.session.act("combat", kotlinx.serialization.json.buildJsonObject {
            put("action", kotlinx.serialization.json.JsonPrimitive("start"))
            put("npcs", json.parseToJsonElement("""[{"name":"食尸鬼","dex":50,"hp":50,"armor":1}]"""))
        })
        has("顾长风", startMsg)
        val kpEnemy = t.session.state.combat!!.order.single { it.seatId == null }
        assertEquals(listOf(50, 50, 1, "未受伤"), listOf(kpEnemy.hp, kpEnemy.hpMax, kpEnemy.armor, kpEnemy.injury))
        val plEnemy = com.aicoc.core.net.logForDevice(t.session.log, "p1").filterIsInstance<CombatEvent>().last().combat!!.order.single { it.seatId == null }
        assertNull(plEnemy.hp)
        assertNull(plEnemy.hpMax)
        assertNull(plEnemy.armor)
        assertEquals("未受伤", plEnemy.injury)

        val dmgMsg = t.session.act("apply_damage", kotlinx.serialization.json.buildJsonObject {
            put("investigator", kotlinx.serialization.json.JsonPrimitive("食尸鬼"))
            put("damage", kotlinx.serialization.json.JsonPrimitive("26"))
        })
        has("护甲挡下 1 点", dmgMsg)
        has("失去 25 点生命", dmgMsg)
        has("剩余 25/50", dmgMsg)
        has("重伤", dmgMsg)

        val shotMsg = t.session.act("attack", kotlinx.serialization.json.buildJsonObject {
            put("investigator", kotlinx.serialization.json.JsonPrimitive("p1"))
            put("weapon", kotlinx.serialization.json.JsonPrimitive(".38 左轮"))
            put("target", kotlinx.serialization.json.JsonPrimitive("食尸鬼"))
            put("shots", kotlinx.serialization.json.JsonPrimitive(2))
            put("mode", kotlinx.serialization.json.JsonPrimitive("multi"))
        })
        // 骰子是真的：掷到故障值时会提前卡壳，少打一发
        val left = t.session.state.status.getValue("p1").ammo?.get(".38 左轮")
        assertTrue("剩余 $left", if ("卡壳" in shotMsg) left == 4 || left == 5 else left == 4)
        val reloadMsg = t.session.act("attack", kotlinx.serialization.json.buildJsonObject {
            put("investigator", kotlinx.serialization.json.JsonPrimitive("p1"))
            put("weapon", kotlinx.serialization.json.JsonPrimitive(".38 左轮"))
            put("target", kotlinx.serialization.json.JsonPrimitive("食尸鬼"))
            put("reload", kotlinx.serialization.json.JsonPrimitive(true))
        })
        has("6/6", reloadMsg)
        assertEquals(6, t.session.state.status.getValue("p1").ammo?.get(".38 左轮"))

        t.session.act("update_status", kotlinx.serialization.json.buildJsonObject {
            put("investigator", kotlinx.serialization.json.JsonPrimitive("p1"))
            put("add_conditions", json.parseToJsonElement("""["中毒:1"]"""))
        })
        t.session.act("combat", kotlinx.serialization.json.buildJsonObject {
            put("action", kotlinx.serialization.json.JsonPrimitive("update"))
            put("target", kotlinx.serialization.json.JsonPrimitive("食尸鬼"))
            put("condition_rounds", json.parseToJsonElement("""{"眩晕":1}"""))
        })
        t.session.act("combat", kotlinx.serialization.json.buildJsonObject { put("action", kotlinx.serialization.json.JsonPrimitive("next")) })
        assertNull(t.currentCombatAiMate(t.session.state))
        fails<CocException> { t.advance() }
        t.session.act("combat", kotlinx.serialization.json.buildJsonObject { put("action", kotlinx.serialization.json.JsonPrimitive("next")) })
        val nextMsg = t.session.act("combat", kotlinx.serialization.json.buildJsonObject { put("action", kotlinx.serialization.json.JsonPrimitive("next")) })
        has("第 2 轮", nextMsg)
        has("中毒", nextMsg)
        has("眩晕", nextMsg)
        assertFalse("中毒" in t.session.state.status.getValue("p1").conditions)
        assertNull(t.session.state.status.getValue("p1").conditionRounds)
        assertNull(t.session.state.combat!!.order.single { it.seatId == null }.conditionRounds)
        assertEquals("p2", t.currentCombatAiMate(t.session.state)?.id)
    }

    @Test
    fun combatAiMateOrderAndRpgArmorWear() = runBlocking {
        val store = memoryStore()
        val c1 = Character.create("沈砚秋", Attrs(DEX = 90)).copy(id = "c1")
        val c2 = Character.create("顾长风", Attrs(DEX = 50)).copy(id = "c2")
        store.save(c1)
        store.save(c2)
        store.save(Game("g", "顺序局", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c1), Seat("p2", "AI", Control.Ai, c2))))
        store.save(com.aicoc.core.llm.LlmProfile("m1", "模拟", baseUrl = "http://mock/v1", model = "mock-1"))
        val mock = MockLlm { r, _ -> if ("跑团里扮演调查员" in r.body) Reply("AI行动。") else Reply("KP回应。") }
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), mock.client(MemorySecrets()))
        s.setPrefs(Prefs(manualRoll = false))
        val t = HostTable.open(s, "g")
        t.session.act("combat", kotlinx.serialization.json.buildJsonObject { put("action", kotlinx.serialization.json.JsonPrimitive("start")) })
        t.say("p1", Channel.Action, "我先观察四周", false)
        assertFalse("AI行动。" in texts(t.view.log))
        t.session.act("combat", kotlinx.serialization.json.buildJsonObject { put("action", kotlinx.serialization.json.JsonPrimitive("next")) })
        assertEquals("p2", t.currentCombatAiMate(t.session.state)?.id)
        t.advance()
        assertTrue("AI行动。" in texts(t.view.log))

        store.installSamples(RuleSystem.Cpred)
        val cpCard = store.characters().first { it.system == RuleSystem.Cpred }
        store.save(Game("gc", "CP", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "我", Control.Local, cpCard)), system = RuleSystem.Cpred))
        val tc = HostTable.open(s, "gc")
        tc.session.act("combat", kotlinx.serialization.json.buildJsonObject {
            put("action", kotlinx.serialization.json.JsonPrimitive("start"))
            put("npcs", json.parseToJsonElement("""[{"name":"安保","initiative":4,"hp":25,"sp":7,"head_sp":7}]"""))
        })
        val res = tc.session.act("apply_damage", kotlinx.serialization.json.buildJsonObject {
            put("character", kotlinx.serialization.json.JsonPrimitive("安保"))
            put("damage", kotlinx.serialization.json.JsonPrimitive("12"))
        })
        has("失去 5 点生命", res)
        has("护甲磨损为 6", res)
        val npc = tc.session.state.combat!!.order.single { it.seatId == null }
        assertEquals(Triple(20, 6, 7), Triple(npc.hp, npc.armor, npc.headArmor))
    }

    @Test
    fun v08CampaignRecapWorldSearchBranchAndLongModule() = runBlocking {
        val store = memoryStore()
        store.installSamples()
        assertEquals(1, store.books().size)
        val set = SampleSet.load(RuleSystem.Coc7)
        val manor = set.extraModules.single()
        assertEquals("sample-manor", manor.id)
        assertTrue(manor.text.length >= 5000)
        assertNotNull(manor.index)
        assertTrue(manor.index!!.scenes.size >= 6 && manor.index.npcs.size >= 6 && manor.index.clues.size >= 6)
        store.installLongSample()
        store.installLongSample()
        assertEquals(2, store.books().size)
        assertNotNull(store.book("sample-manor"))

        val shen = store.character("sample-shen")!!
        val gu = store.character("sample-gu")!!
        val camp = com.aicoc.core.data.Campaign(
            "camp1", "江南水脉",
            facts = listOf("耳纹与水脉异象相关"),
            relations = listOf("温砚冰愿意协助"),
            openClues = listOf("丙寅秋南洋潮声"),
        )
        store.save(camp)
        store.save(
            Game(
                "g08", "长团局",
                listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, shen), Seat("p2", "AI", Control.Ai, gu)),
                moduleId = "sample-manor", campaignId = "camp1",
            ),
        )
        store.save(com.aicoc.core.llm.LlmProfile("m1", "模拟", baseUrl = "http://mock/v1", model = "mock-1"))

        var recapCalls = 0
        var seenRecapPrompt = ""
        val mock = MockLlm { r, _ ->
            when {
                "上次讲到" in r.body -> {
                    recapCalls++
                    seenRecapPrompt = r.body
                    Reply("上次大家在青渚渡口遇到了徐老栓。")
                }
                "战役档案" in r.body -> Reply("## 已知事实\n- 水闸下有青石碑\n## 人物关系\n- 徐老栓赠予铜楔\n## 遗留线索\n- 异常水样去向")
                else -> Reply("好。")
            }
        }
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), mock.client(MemorySecrets()))
        val t = HostTable.open(s, "g08")

        t.notes = "先去诊所问问温医师"
        t.worldNotes = com.aicoc.core.data.WorldNotes(mapOf("神秘邮差" to "留下半张船票"), mapOf("青渚渡口" to "水在倒流"))
        assertEquals("先去诊所问问温医师", store.setting<String>("notes:g08"))

        t.session.act("set_scene", kotlinx.serialization.json.buildJsonObject {
            put("title", kotlinx.serialization.json.JsonPrimitive("青渚渡口"))
            put("time", kotlinx.serialization.json.JsonPrimitive("戌时"))
            put("description", kotlinx.serialization.json.JsonPrimitive("雾气初起"))
        })
        t.session.npc("徐老栓", "别碰井边的湿绳。")
        t.session.act("give_clue", kotlinx.serialization.json.buildJsonObject {
            put("title", kotlinx.serialization.json.JsonPrimitive("旧收条"))
            put("text", kotlinx.serialization.json.JsonPrimitive("光绪二十二年沉碑"))
        })
        t.session.narrate("SECRET_KP_NOTE", Visibility.Kp)
        t.session.setSummary("SECRET_SUMMARY_TEXT")
        val img = "data:image/jpeg;base64," + Base64.getEncoder().encodeToString(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 1, 2, 3, 4))
        t.session.sendHandout("渡口时刻表", "泛黄的旧船票", img, Visibility.Seats(listOf("p1")))
        fails<CocException> { t.session.sendHandout("坏图", "", "http://bad", Visibility.Public) }

        val kpReq = Prompts.kp(t.session.state, t.library, "", Limits(32000, 4000), system = RuleSystem.Coc7, campaign = camp)
        val plReq = Prompts.player(t.game.seats, t.session.log, "p2", Limits(32000, 4000), RuleSystem.Coc7, camp)
        has("耳纹与水脉异象相关", kpReq.system)
        has("温砚冰愿意协助", plReq.system)
        assertTrue("渡口时刻表" in kpReq.messages.joinToString { it.toString() })
        assertFalse("渡口时刻表" in plReq.messages.joinToString { it.toString() })
        assertFalse("base64," in kpReq.messages.joinToString { it.toString() })

        assertEquals(0L, t.touchOpened())
        val now = System.currentTimeMillis()
        assertEquals(3, HostTable.daysSince(now - 3L * 86_400_000L - 5000L, now))
        val localRecap = Prompts.localRecap(t.game.seats, t.session.log, "p1")
        has("青渚渡口", localRecap)
        has("渡口时刻表", localRecap)
        assertFalse("SECRET_KP_NOTE" in localRecap)
        assertFalse("SECRET_SUMMARY_TEXT" in localRecap)
        val r1 = t.generateRecap()
        val r2 = t.generateRecap()
        assertEquals(r1, r2)
        assertEquals(1, recapCalls)
        assertFalse("SECRET_KP_NOTE" in seenRecapPrompt)
        assertFalse("SECRET_SUMMARY_TEXT" in seenRecapPrompt)

        val draft = t.extractCampaignFacts(camp)
        assertEquals(listOf("水闸下有青石碑"), draft.facts)
        assertEquals(listOf("徐老栓赠予铜楔"), draft.relations)
        assertEquals(listOf("异常水样去向"), draft.openClues)

        val world = com.aicoc.core.data.WorldDirectory.build(t.view.state, t.worldNotes)
        assertTrue(world.any { it.kind == "npc" && it.name == "徐老栓" && !it.custom })
        assertTrue(world.any { it.kind == "npc" && it.name == "神秘邮差" && it.custom })
        assertTrue(world.any { it.kind == "place" && it.name == "青渚渡口" && it.note == "水在倒流" })
        assertTrue(world.none { it.name == "沈砚秋" || it.name == "顾长风" })

        val hits = com.aicoc.core.data.Transcript.search(t.view.state.events, t.view.state.seats, "时刻表")
        assertEquals(1, hits.size)
        assertEquals("手书", hits[0].kind)
        has("data:image/jpeg;base64,", com.aicoc.core.data.Transcript.toHtml(t.title, t.system, t.view.state.seats, t.view.log, includePrivate = true))
        val md = com.aicoc.core.data.Transcript.toMarkdown(t.title, t.system, t.view.state.seats, t.view.log, includePrivate = true)
        has("手书：渡口时刻表", md)
        assertFalse("base64," in md)

        val origCount = t.session.log.size
        val branch = t.branch(2, "青渚分支")
        assertEquals(origCount, store.log("g08").size)
        assertEquals(2, store.log(branch.id).size)
        assertNotEquals(store.log("g08")[0].id, store.log(branch.id)[0].id)
        assertEquals("先去诊所问问温医师", store.setting<String>("notes:${branch.id}"))

        val file = Backup.export(store)
        val entries = mutableListOf<String>()
        var jsonText = ""
        java.util.zip.ZipInputStream(java.io.ByteArrayInputStream(file)).use { z ->
            while (true) {
                val e = z.nextEntry ?: break
                entries += e.name
                if (e.name == "backup.json") jsonText = z.readBytes().decodeToString()
            }
        }
        assertTrue(entries.any { it.startsWith("handouts/") && it.endsWith(".jpg") })
        has("\"version\":2", jsonText)
        assertFalse("data:image/jpeg;base64," in jsonText)
        val target = memoryStore()
        Backup.import(target, file)
        assertNotNull(target.campaign("camp1"))
        assertEquals("先去诊所问问温医师", target.setting<String>("notes:g08"))
        assertEquals("水在倒流", target.setting<com.aicoc.core.data.WorldNotes>("world:g08")!!.places["青渚渡口"])
        assertEquals(img, target.log("g08").filterIsInstance<HandoutEvent>().single().image)

        val v1Zip = zip("backup.json" to """{"format":"aicoc-backup","version":1,"characters":[],"books":[],"games":[],"events":[],"profiles":[]}""")
        assertEquals(ImportReport(0, 0, 0), Backup.import(target, v1Zip))
    }

    @Test
    fun v09AndroidHostSpectatorReadyAndDiscovery() = runBlocking {
        val store = memoryStore()
        store.installSamples()
        val shen = store.character("sample-shen")!!
        val gu = store.character("sample-gu")!!
        store.save(
            Game(
                "g9", "手机开房测试",
                listOf(
                    Seat(Seat.KP, "KP", Control.Ai),
                    Seat("p1", "我", Control.Local, shen),
                    Seat("p2", "空位", Control.Remote),
                ),
            ),
        )
        store.save(com.aicoc.core.llm.LlmProfile("m1", "模拟", baseUrl = "http://mock/v1", model = "mock-1"))

        var kpCalls = 0
        val mock = MockLlm { _, _ ->
            kpCalls++
            Reply("第${kpCalls}次推进。")
        }
        val http = okhttp3.OkHttpClient()
        val s = Services(store, MemorySecrets(), http, mock.client(MemorySecrets()))
        val host = HostTable.open(s, "g9")
        host.session.narrate("公开消息", Visibility.Public)
        host.session.narrate("KP内幕", Visibility.Kp)
        host.session.narrate("私密给p1", Visibility.Seats(listOf("p1")))
        host.session.setSummary("SUMMARY_SECRET")
        host.session.ask("ASSISTANT_SECRET")
        val img = "data:image/jpeg;base64," + Base64.getEncoder().encodeToString(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 1, 2, 3, 4))
        host.session.sendHandout("私密手书", "不可外传", img, Visibility.Seats(listOf("p1")))

        val discoPort = 48919
        // 房间的收发必须与界面在同一线程，应用里也是这样
        val netScope = kotlinx.coroutines.CoroutineScope(coroutineContext + kotlinx.coroutines.SupervisorJob())
        try {
            host.openRoom(0, netScope, discoPort, listOf("127.0.0.1"))
            val code = host.roomSave!!.code
            val port = host.roomPort
            assertTrue(port > 0)

            suspend fun waitUntil(what: String, ok: () -> Boolean) {
                for (i in 0 until 400) {
                    if (ok()) return
                    delay(15)
                }
                throw AssertionError("等不到：$what")
            }

            // 局域网发现信标：先验原始报文不含房间码，再启动扫描器（单播仅投递给一个套接字）
            val rawSock = java.net.DatagramSocket(discoPort).apply { soTimeout = 4000 }
            try {
                val buf = ByteArray(2048)
                val pkt = java.net.DatagramPacket(buf, buf.size)
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { rawSock.receive(pkt) }
                val rawText = String(pkt.data, pkt.offset, pkt.length, Charsets.UTF_8)
                lacks(code, rawText)
            } finally {
                rawSock.close()
            }
            var discovered: List<com.aicoc.core.net.DiscoveredRoom> = emptyList()
            val scanner = com.aicoc.core.net.RoomScanner(netScope, { discovered = it }, discoPort, timeoutMs = 1200)
            try {
                waitUntil("自动发现房间") { discovered.any { it.port == port && it.host == "127.0.0.1" } }
                assertEquals(1, discovered.first { it.port == port }.open)
            } finally {
                scanner.close()
            }

            // 错误房间码被拒
            val wrong = com.aicoc.core.net.RoomGuest(
                com.aicoc.core.net.JoinInfo("127.0.0.1", port, if (code == "000000") "111111" else "000000", "错"),
                http, netScope, retryMs = 20,
            )
            try {
                waitUntil("拒绝错误房间码") { wrong.status == com.aicoc.core.net.GuestStatus.Denied }
                assertEquals("房间码不正确", wrong.reason)
            } finally {
                wrong.close()
            }

            // 旁观者：不占座位，仅看公开内容，操作被拒
            val specErrors = mutableListOf<String>()
            val spec = com.aicoc.core.net.RoomGuest(
                com.aicoc.core.net.JoinInfo("127.0.0.1", port, code, "看客"),
                http, netScope, retryMs = 20, onFailed = { specErrors += it },
            )
            try {
                waitUntil("旁观请求") { host.joins.isNotEmpty() }
                host.joins[0].reply(true)
                waitUntil("旁观大厅") { spec.status == com.aicoc.core.net.GuestStatus.Lobby }
                spec.spectate()
                waitUntil("旁观中") { spec.status == com.aicoc.core.net.GuestStatus.Playing }
                assertEquals(Seat.SPECTATOR, spec.seatId)
                assertEquals(0, host.room!!.seatedCount)
                assertEquals(1, host.room!!.spectatorCount)
                assertEquals(1, host.room!!.openSeats().size)
                val specWire = json.encodeToString(spec.log) + json.encodeToString(spec.seats)
                has("公开消息", specWire)
                for (bad in listOf("KP内幕", "私密给p1", "SUMMARY_SECRET", "ASSISTANT_SECRET", "私密手书", "兄长留下的怀表")) {
                    lacks(bad, specWire)
                }
                spec.act(com.aicoc.core.net.SayMsg(Channel.Say, "我想发言"))
                spec.setStance(com.aicoc.core.net.Stance.Done)
                waitUntil("旁观操作被拒") { specErrors.size >= 2 && specErrors.all { "旁观者" in it } }
            } finally {
                spec.close()
            }

            // 真实 WebSocket 加入、入座、“我说完了”自动推进、掉线清理
            val guest = com.aicoc.core.net.RoomGuest(
                com.aicoc.core.net.JoinInfo("127.0.0.1", port, code, "乙"),
                http, netScope, retryMs = 20,
            )
            try {
                waitUntil("乙加入请求") { host.joins.isNotEmpty() }
                host.joins[0].reply(true)
                waitUntil("乙大厅") { guest.status == com.aicoc.core.net.GuestStatus.Lobby }
                guest.sit("p2", gu)
                waitUntil("乙入座") { guest.status == com.aicoc.core.net.GuestStatus.Playing && host.room!!.online("p2") }

                kpCalls = 0
                host.say("p1", Channel.Action, "查看门锁", false)
                assertEquals(0, kpCalls)
                host.setReady("p1", true)
                waitUntil("同步p1准备") { "p1" in guest.ready }
                assertEquals(0, kpCalls)
                guest.setStance(com.aicoc.core.net.Stance.Done)
                waitUntil("全员准备自动推进") { kpCalls == 1 && !host.busy && host.readySeats.isEmpty() }

                host.setReady("p1", true)
                assertTrue("p1" in host.readySeats)
                host.advance()
                assertEquals(2, kpCalls)
                assertTrue(host.readySeats.isEmpty())

                guest.setStance(com.aicoc.core.net.Stance.Done)
                waitUntil("p2准备") { "p2" in host.readySeats }
                guest.close()
                waitUntil("p2掉线") { !host.room!!.online("p2") }
                assertFalse("p2" in host.readySeats)
                assertEquals(2, kpCalls)
            } finally {
                guest.close()
            }

            // RoomLink.toString() 往返
            val link = RoomLink("192.168.1.2", 38917, "4821")
            assertEquals(link, RoomLink.parse(link.toString()))

            // Backup.isBackup 识别
            val validZip = Backup.export(store)
            assertTrue(Backup.isBackup(validZip))
            assertFalse(Backup.isBackup(ByteArray(0)))
            assertFalse(Backup.isBackup("not a zip".toByteArray()))
            assertFalse(Backup.isBackup(zip("hello.txt" to "hi")))
        } finally {
            host.closeRoom()
            netScope.coroutineContext[kotlinx.coroutines.Job]?.cancel()
        }
    }

    /** 行动灵感：只看得到该座位知道的事，不进记录，局面一变就作废，可以取消。 */
    @Test
    fun v10Ideas() = runBlocking {
        val store = memoryStore()
        store.installSamples()
        store.save(com.aicoc.core.llm.LlmProfile("m1", "模拟", baseUrl = "http://mock/v1", model = "mock-1"))
        val module = store.books()[0]
        fun make(id: String, second: Control) = Game(
            id, "灵感",
            listOf(
                Seat(Seat.KP, "KP", Control.Ai),
                Seat("p1", "我", Control.Local, store.character("sample-shen")!!),
                Seat("p2", "乙", second, store.character("sample-gu")!!),
            ),
            moduleId = module.id, house = "SECRET_HOUSE",
        )
        store.save(make("g10", Control.Ai))
        store.save(make("g10s", Control.Local))
        var delayMs = 0L
        var reply = "好的：\n1. 翻看柜台后的账本\n2. 向掌柜打听昨夜的客人\n3. 躲在楼梯下等一等\n4. 推开后院的门"
        val mock = MockLlm { _, _ -> Reply(reply, delayMs = delayMs) }
        fun prompt() = mock.requests.last().body
        val s = Services(store, MemorySecrets(), okhttp3.OkHttpClient(), mock.client(MemorySecrets()))

        suspend fun fill(t: HostTable) {
            t.session.act("set_scene", args("""{"title":"客栈大堂"}"""))
            t.session.narrate("掌柜低头拨着算盘。")
            t.session.narrate("SECRET_KP_NOTE", Visibility.Kp)
            t.session.narrate("ONLY_P1", Visibility.Seats(listOf("p1")))
            t.session.narrate("ONLY_P2", Visibility.Seats(listOf("p2")))
            t.session.setSummary("SECRET_SUMMARY")
        }

        suspend fun fails(t: HostTable, seat: String) = assertTrue(runCatching { t.ponder(seat) }.exceptionOrNull() is CocException)

        val t = HostTable.open(s, "g10")
        fill(t)
        val before = t.session.log.size
        t.ponder("p1")
        assertEquals(listOf("翻看柜台后的账本", "向掌柜打听昨夜的客人", "躲在楼梯下等一等", "推开后院的门"), t.ideasFor("p1"))
        assertTrue(t.ideasFor("p2").isEmpty())
        assertEquals(before, t.session.log.size)
        has("掌柜低头拨着算盘", prompt())
        has("客栈大堂", prompt())
        has("ONLY_P1", prompt())
        for (bad in listOf("SECRET_", "ONLY_P2", module.text.take(12), "不要重复")) assertFalse(bad, bad in prompt())

        t.ponder("p1")
        has("推开后院的门", prompt())
        t.clearIdeas()
        assertTrue(t.ideasFor("p1").isEmpty())
        t.ponder("p1")
        assertEquals(4, t.ideasFor("p1").size)
        t.session.narrate("门外传来马蹄声。")
        assertTrue(t.ideasFor("p1").isEmpty())

        // 想的期间有人发言，迟到的建议不显示
        delayMs = 20
        val late = launch { t.ponder("p1") }
        while (!t.pondering) kotlinx.coroutines.yield()
        assertFalse(t.busy)
        fails(t, "p1")
        t.session.narrate("掌柜抬起头。")
        late.join()
        assertFalse(t.pondering)
        assertTrue(t.ideasFor("p1").isEmpty())

        // 取消不算出错
        val stopped = kotlinx.coroutines.CompletableDeferred<Throwable?>()
        launch { stopped.complete(runCatching { t.ponder("p1") }.exceptionOrNull()) }
        while (!t.pondering) kotlinx.coroutines.yield()
        t.stopPondering()
        assertNull(stopped.await())
        assertFalse(t.pondering)
        delayMs = 0

        fails(t, Seat.KP)
        fails(t, "p2")
        reply = "## 建议"
        fails(t, "p1")
        assertFalse(t.pondering)
        reply = "- 看看窗外"
        t.close()

        // 两名玩家共用屏幕：连自己的私密内容也不用
        val shared = HostTable.open(s, "g10s")
        fill(shared)
        shared.ponder("p1")
        assertEquals(listOf("看看窗外"), shared.ideasFor("p1"))
        has("掌柜低头拨着算盘", prompt())
        for (bad in listOf("SECRET_", "ONLY_")) assertFalse(bad, bad in prompt())
        shared.close()
    }
}
