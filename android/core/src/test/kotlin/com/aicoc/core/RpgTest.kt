package com.aicoc.core

import com.aicoc.core.data.AutoBackup
import com.aicoc.core.data.Backup
import com.aicoc.core.data.Game
import com.aicoc.core.data.ImportReport
import com.aicoc.core.engine.*
import com.aicoc.core.importer.CardDraft
import com.aicoc.core.importer.RpgText
import com.aicoc.core.llm.ChatRequest
import com.aicoc.core.llm.ChatResult
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.ToolCall
import com.aicoc.core.llm.ToolMessage
import com.aicoc.core.llm.UserMessage
import com.aicoc.core.net.CheckExtra
import com.aicoc.core.net.CheckMsg
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.HostMsg
import com.aicoc.core.net.LobbyMsg
import com.aicoc.core.net.logForDevice
import com.aicoc.core.play.HostTable
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import com.aicoc.core.play.Unsent
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** D&D、赛博朋克与通用规则。数值由共用用例核对，这里检查动作、提示词与存取。期望值按规则手算，与 Windows 端相同。 */
class RpgTest {
    private fun make(s: RuleSystem, job: String, origin: String, level: Int = 0, name: String = "甲") = RpgChargen.build(RpgChargen.suggest(s, job, origin, level).copy(name = name))
    private fun fighter(level: Int = 1) = make(RuleSystem.Dnd5e, "战士", "人类", level)
    private fun solo(name: String = "甲") = make(RuleSystem.Cpred, "独狼", "东亚", name = name)
    private fun free() = RpgChargen.blank(RuleSystem.Custom, "甲").let {
        it.copy(rpg = it.rpg!!.copy(stats = mapOf("力量" to 3), skills = mapOf("潜行" to 60), resources = listOf(RpgResource("法力", 4, 6))))
    }

    private class Play(me: Character, vararg rolls: Int, replies: List<ChatResult> = emptyList(), library: Library = Library(null, emptyList())) {
        val seen = mutableListOf<ChatRequest>()
        private var used = 0
        private var last = 0
        val s = Session(
            SessionOptions(
                system = me.system, library = library, house = "", log = emptyList(), limits = { Limits(32000, 1000) },
                seats = listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = me), Seat("p2", "AI", Control.Ai, me.copy(id = "b", name = "乙"))),
                rng = { sides -> rolls.getOrNull(used++)?.takeIf { it <= sides } ?: error("第 $used 次掷骰没有给定点数或超出 D$sides") },
                append = { items, by -> items.map { GameLog.stamp(last++, it, by) } },
                chat = { _, r, _ -> replies[seen.size].also { seen += r } },
            ),
        )
        private val name = me.name
        val p1 get() = s.state.status.getValue("p1")
        val test get() = s.log.filterIsInstance<TestEvent>().last()
        suspend fun act(tool: String, a: String) = s.act(tool, args(a.replace("@", name)))
    }

    @Test fun dndCombat() = runBlocking {
        val t = Play(fighter(), 20, 5, 6, 14, 4, 13, 1, 20, 1)
        has("造成 14 点伤害", t.act("attack", """{"character":"@","weapon":"长剑","target":"地精","target_ac":13}"""))
        val claw = """{"character":"@","npc":"地精","attack":"弯刀","to_hit":4,"damage":"1D6+2"}"""
        has("甲受到 6 点伤害", t.act("npc_attack", claw))
        assertEquals(6, t.p1.hp)
        has("没有命中", t.act("npc_attack", claw))
        t.act("apply_damage", """{"character":"@","damage":"31","half":true}""")
        assertEquals(0 to LifeState.Dying, t.p1.hp to t.p1.life)
        t.act("death_save", """{"character":"@"}""")
        assertEquals(2, t.p1.rpg!!.deathFails)
        t.act("death_save", """{"character":"@"}""")
        assertEquals(Triple(1, LifeState.Ok, 0), Triple(t.p1.hp, t.p1.life, t.p1.rpg!!.deathFails))
        t.act("rest", """{"kind":"short","hit_dice":1}""")
        assertEquals(listOf(4, 0, 1), listOf(t.p1.hp, t.p1.rpg!!.resources["生命骰"], t.s.state.status.getValue("p2").rpg!!.resources["生命骰"]))
        t.act("update_status", """{"character":"@","hp":3,"temp_hp":5,"resources":{"回气":-1},"add_items":["钥匙"]}""")
        assertEquals(listOf(7, 5, 0, "钥匙"), listOf(t.p1.hp, t.p1.rpg!!.tempHp, t.p1.rpg!!.resources["回气"], t.p1.items.last()))
        has("不足", fails<CocException> { t.act("update_status", """{"character":"@","resources":{"回气":-1}}""") }.message)
        t.act("apply_damage", """{"character":"@","damage":"6"}""")
        assertEquals(6 to 0, t.p1.hp to t.p1.rpg!!.tempHp)
        t.act("rest", """{"kind":"long"}""")
        assertEquals(12 to 1, t.p1.hp to t.p1.rpg!!.resources["回气"])
        t.act("apply_damage", """{"character":"@","damage":"24"}""")
        assertEquals(LifeState.Dead, t.p1.life)
    }

    @Test fun dndChecks() = runBlocking {
        val t = Play(fighter(), 4, 17, 17, 4, 9, 12, 10)
        has("成功", t.act("request_check", """{"character":"@","name":"运动","dc":20,"advantage":1}"""))
        assertEquals(17 to 22, t.test.result.kept to t.test.result.total)
        t.act("request_check", """{"character":"@","name":"dex 豁免","dc":10,"advantage":-1,"hidden":true}""")
        assertEquals(listOf(4, 6, Outcome.Fail, "敏捷豁免"), listOf(t.test.result.kept, t.test.result.total, t.test.result.outcome, t.test.skillName))
        assertFalse(logForDevice(t.s.log, "p1").any { it is TestEvent && it.skillName == "敏捷豁免" })
        has("平手", t.act("opposed_check", """{"character":"@","name":"力量","npc":"食人魔","npc_name":"力量","npc_modifier":0}"""))
        has("属性有", fails<CocException> { t.act("request_check", """{"character":"@","name":"侦探直觉","dc":10}""") }.message)
        has("没有名为 san_check", fails<CocException> { t.act("san_check", """{"investigator":"@","loss":"0/1"}""") }.message)
        has("的冒险者", fails<CocException> { t.act("rest", "{\"kind\":\"long\"}").let { t.act("death_save", """{"character":"丙"}""") } }.message)
        t.act("request_check", """{"character":"@","name":"察觉"}""")
        assertEquals(Outcome.None, t.test.result.outcome)
    }

    @Test fun cyberpunkCombat() = runBlocking {
        val t = Play(solo(), 1, 4, 5, 10, 6, 6, 6, 1, 1, 1, 2, 7, 5, 5, 4, 5, 6, 6)
        fun shoot(dv: Int) = """{"character":"@","weapon":"突击步枪","target":"安保","dv":$dv,"target_sp":11}"""
        has("没有命中", t.act("attack", shoot(15)))
        has("没有命中", t.act("attack", shoot(19)))
        val hit = t.act("attack", shoot(15))
        has("实际失去 9 点生命", hit)
        has("重创", hit)
        t.act("npc_attack", """{"character":"@","npc":"安保","attack":"手枪","base":10,"damage":"3D6"}""")
        assertEquals(42 to 1, t.p1.hp to t.p1.rpg!!.armorLost)
        t.act("request_check", """{"character":"@","name":"隐匿","dv":17,"luck":3}""")
        assertEquals(listOf(18, Outcome.Success, 2, 3), listOf(t.test.result.total, t.test.result.outcome, t.p1.luck, t.test.luckSpent))
        has("只剩 2 点幸运", fails<CocException> { t.act("request_check", """{"character":"@","name":"隐匿","dv":17,"luck":3}""") }.message)
        t.act("apply_damage", """{"character":"@","damage":"30","ignore_armor":true}""")
        assertEquals(12 to true, t.p1.hp to t.p1.majorWound)
        t.act("apply_damage", """{"character":"@","damage":"30"}""")
        assertEquals(0 to LifeState.Dying, t.p1.hp to t.p1.life)
        has("仍然濒死", t.act("death_save", """{"character":"@"}"""))
        has("死亡", t.act("death_save", """{"character":"@"}"""))
        assertEquals(LifeState.Dead, t.p1.life)
    }

    @Test fun customRulesAndInitiative() = runBlocking {
        val t = Play(free(), 45, 61, 12, 3)
        val sneak = """{"character":"@","name":"潜行","dice":"1D100","compare":"at_most"}"""
        has("成功", t.act("request_check", sneak))
        has("失败", t.act("request_check", sneak))
        t.act("request_check", """{"character":"@","name":"力量","dice":"1D20","target":15}""")
        assertEquals(15 to Outcome.Success, t.test.result.total to t.test.result.outcome)
        t.act("apply_damage", """{"character":"@","damage":"1D6+2","armor":1}""")
        assertEquals(6, t.p1.hp)
        t.act("update_status", """{"character":"@","resources":{"法力":-3}}""")
        t.act("apply_damage", """{"character":"@","damage":"9"}""")
        assertEquals(0 to LifeState.Unconscious, t.p1.hp to t.p1.life)
        t.act("rest", "{}")
        assertEquals(Triple(10, LifeState.Ok, 6), Triple(t.p1.hp, t.p1.life, t.p1.rpg!!.resources["法力"]))

        val d = Play(fighter(), 5, 18, 10)
        has("乙(20) → 地精(12) → 甲(7)", d.act("combat", """{"action":"start","npcs":[{"name":"地精","initiative":2}]}"""))
        d.act("apply_damage", """{"character":"@","damage":"12"}""")
        d.act("combat", """{"action":"next"}""")
        has("death_save", d.act("combat", """{"action":"next"}"""))
    }

    // ---------- 规则书 ----------

    @Test fun ruleBookDrivesTheGame() = runBlocking {
        val book = RulePack.sample()
        val me = book.sheet!!.newCard("甲").validated()
        assertEquals(listOf(12, 1, 0, 3), listOf(me.hpMax, me.rpg!!.stats["体魄"], me.rpg.skills["搏斗"], me.rpg.resources.single().max))
        fun tool(name: String, a: String) = ChatResult("", listOf(ToolCall("c", name, args(a))))
        val t = Play(
            me, 4, 4, 1, 2, 6, 5, library = Library(null, listOf(book)),
            replies = listOf(tool("lookup_rules", """{"query":"灯油 重掷"}"""), tool("request_check", """{"character":"甲","name":"体魄"}"""), ChatResult("门开了。"), ChatResult("书里写着目标为 8。")),
        )
        t.s.kpTurn()
        has("以规则书为准", t.seen[0].system)
        has("总值正好是 7 时", t.seen[0].system)
        assertTrue(t.seen[0].tools.any { it.name == "lookup_rules" })
        has("必须接受新的结果", (t.seen[1].messages.last() as ToolMessage).content)
        // 模型没有指明骰子和目标，按规则书：2D6 = 8，加体魄 1
        assertEquals(listOf("2D6", 9, 8, Outcome.Success), t.test.result.let { listOf(it.dice, it.total, it.target, it.outcome) })
        t.act("npc_check", """{"npc":"狼","name":"扑咬","value":1}""")
        assertEquals(4 to Outcome.Fail, t.test.result.let { it.total to it.outcome })
        // 指明了就按指明的
        t.act("request_check", """{"character":"@","name":"体魄","dice":"1D20","target":7}""")
        assertEquals(listOf("1D20", 7, 7), t.test.result.let { listOf(it.dice, it.total, it.target) })
        t.s.ask("目标是多少？")
        assertTrue(t.seen[3].tools.any { it.name == "lookup_rules" })
        // 没有选规则书时不给查阅工具
        val plain = Play(free(), replies = listOf(ChatResult("开场。")))
        plain.s.kpTurn()
        assertTrue(plain.seen[0].tools.none { it.name == "lookup_rules" })
        lacks("# 规则书", plain.seen[0].system)
    }

    @Test fun longRuleBookIsNotSentWhole() {
        val pages = (1..400).joinToString("\n") { "# 条目$it\n${"第${it}号条文写明了一种情况。".repeat(20)}" }
        val lib = Library(null, listOf(Book("r", BookRole.Rules, title = "大书", text = pages, sheet = RuleSheet("1D100", true, summary = "摘要在此"))))
        val s = GameLog.replay(listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", character = free())), emptyList())
        val limits = Limits(16000, 2000)
        val q = Prompts.kp(s, lib, "", limits, null, RuleSystem.Custom)
        has("摘要在此", q.system)
        has("条目12、条目13", q.system)
        lacks("第300号条文", q.system)
        assertTrue(Retrieval.estimateTokens(q.system + q.messages.filterIsInstance<UserMessage>().joinToString("") { it.content }) < 16000 * 0.6)
        has("第300号条文", lib.searchRules("条目300 第300号条文"))
        // 其他规则也能附加规则书；AI 队友看不到
        has("摘要在此", Prompts.kp(s, lib, "", limits).system)
        lacks("摘要在此", Prompts.player(s.seats, emptyList(), "p1", limits, RuleSystem.Custom).system)
    }

    @Test fun aiReadsRuleBooks() = runBlocking {
        val book = RulePack.sample().copy(sheet = null)
        val (ask, seen) = script(
            """{"dice":"两颗骰子","summary":"x"}""",
            """{"dice":"2d6","low":false,"target":8,"hp":12,"stats":{"体魄":1},"skills":{"搏斗":0},"resources":[{"name":"灯油","max":3,"rest":"long"}],"summary":"掷 2D6"}""",
        )
        val sheet = AiLibrary.readRules(ask, book)
        assertEquals(RuleSheet("2D6", false, 8, 12, mapOf("体魄" to 1), mapOf("搏斗" to 0), listOf(RpgResource("灯油", 3, 3, RestKind.Long)), "掷 2D6"), sheet)
        assertEquals(2, seen.size)
        val (ask2, seen2) = script("""{"name":"阿灯","hp":13,"stats":{"体魄":2}}""")
        val (c, notes) = AiLibrary.createCard(ask2, AiCardOptions(system = RuleSystem.Custom, rules = book.copy(sheet = sheet)))
        assertEquals(listOf(13, 2, 0, "灯油"), listOf(c.hpMax, c.rpg!!.stats["体魄"], c.rpg.skills["搏斗"], c.rpg.resources[0].name))
        has("单项最高 3", (seen2[0].messages[0] as UserMessage).content)
        has("灯火轻规则", notes[0])
    }

    /** 使用说明里的例子必须真能导入，资源可以不写当前值。 */
    @Test fun guideExampleImports() {
        val guide = java.io.File(System.getProperty("spec.dir")!!, "../../README.md").readText().substringAfter("```json").substringBefore("```")
        val b = com.aicoc.core.importer.Importer { _, _ -> emptyList() }.book("b.json", guide.toByteArray(), BookRole.Rules)
        val s = b.sheet!!
        assertEquals(listOf(RuleSystem.Custom, "2D6", 8, 12), listOf(b.system, s.dice, s.target, s.hp))
        assertEquals(com.aicoc.core.RpgResource("灯油", 3, 3, com.aicoc.core.RestKind.Long), s.resources.single())
        assertTrue(b.text.startsWith("# 检定\n"))
        assertEquals(com.aicoc.core.RpgResource("灯油", 0, 0), json.decodeFromString<com.aicoc.core.RpgResource>("""{"name":"灯油"}"""))
    }

    @Test fun ruleBooksTravel() = runBlocking {
        val store = memoryStore()
        store.installSamples(RuleSystem.Custom)
        store.installSamples(RuleSystem.Custom)
        val book = store.books().single()
        store.save(Game("g", "灯下", listOf(Seat(Seat.KP, "KP"), Seat("p1", "我", character = book.sheet!!.newCard("丙"))), bookIds = listOf(book.id), system = RuleSystem.Custom, createdAt = 1))
        has("灯下", fails<CocException> { store.deleteBook(book.id) }.message)
        val mock = MockLlm { _, _ -> Reply("好。") }
        val t = HostTable.open(Services(store, MemorySecrets(), mock.http, mock.client()).apply { setPrefs(Prefs(manualRoll = false)) }, "g")
        assertEquals(CheckExtra(dice = "2D6"), t.defaultCheck)
        t.check("p1", "体魄", t.defaultCheck)
        assertEquals("2D6" to 8, t.view.log.filterIsInstance<TestEvent>().single().result.let { it.dice to it.target })

        val copy = memoryStore()
        Backup.import(copy, Backup.export(store, "g"))
        assertEquals(book, copy.book(copy.game("g")!!.bookIds.single()))

        // 规则包从别的入口导入也认得
        val again = com.aicoc.core.importer.Importer { _, _ -> emptyList() }.book("a.json", RulePack.write(book).toByteArray(), BookRole.Module)
        assertEquals(book.copy(id = again.id, createdAt = again.createdAt), again)
    }

    @Test fun promptsFollowTheSystem() = runBlocking {
        val call = ChatResult("", listOf(ToolCall("c", "request_check", args("""{"character":"甲","name":"察觉","dc":10}"""))))
        for ((card, mark) in listOf(fighter() to "地下城主", solo() to "赛博朋克", free() to "通用规则")) {
            val t = Play(card, 15, replies = listOfNotNull(call.takeIf { card.system == RuleSystem.Dnd5e }, ChatResult("门开了。"), ChatResult("他拔剑。")))
            t.s.kpTurn()
            t.s.playerTurn("p2")
            has(mark, t.seen[0].system)
            // 没有地图、路线和空闲日子时，相关的工具不发
            assertEquals(
                Actions.toolsFor(card.system).map { it.name }.filterNot { it in setOf("set_light", "noise", "travel", "downtime", "base") },
                t.seen[0].tools.map { it.name },
            )
            val all = t.seen.joinToString("\n") { r -> r.system + r.messages.filterIsInstance<UserMessage>().joinToString("") { it.content } }
            for (word in listOf("调查员", "克苏鲁", "理智")) lacks(word, all)
        }
    }

    private fun script(vararg replies: String): Pair<Ask, List<ChatRequest>> {
        val seen = mutableListOf<ChatRequest>()
        return Pair({ r: ChatRequest -> ChatResult(replies[seen.size]).also { seen += r } }, seen)
    }

    @Test fun aiCards() = runBlocking {
        val who = """{"name":"凯","age":30,"gender":"男","class":"战士","origin":"人类","backstory":"退役士兵","items":["旧勋章"]}"""
        val (ask, seen) = script(
            who.replace("战士", "忍者"), who, """{"stats":{"力量":18},"skills":{"运动":1},"weapons":["长剑"],"armor":"链甲"}""",
            """{"stats":{"STR":15,"DEX":14,"CON":13,"INT":8,"WIS":12,"CHA":10},"skills":{"运动":1,"察觉":1},"weapons":["长剑"],"armor":"链甲","shield":true,"features":"战斗风格：防御"}""",
        )
        val c = AiLibrary.createCard(ask, AiCardOptions(system = RuleSystem.Dnd5e, level = 3)).character.validated()
        assertEquals(listOf("战士", 3, 16, 15, 18, "旧勋章"), listOf(c.occupation, c.rpg!!.level, c.rpg.stats["力量"], c.rpg.stats["敏捷"], c.rpg.armor, c.items.last()))
        has("战斗风格", c.rpg.features)
        has("各用一次", (seen[3].messages.last() as UserMessage).content)

        val bad = """{"stats":{"反应":8,"体格":8},"skills":{"手枪":6},"weapons":["重型手枪"],"armor":"凯夫拉"}"""
        val keep = CardDraft(CardSource.Tavern, name = "旧名", backstory = "旧背景")
        val (d, notes) = AiLibrary.createCard(script(who.replace("战士", "独狼").replace("人类", "东亚"), bad, bad, bad).first, AiCardOptions(system = RuleSystem.Cpred, keep = keep))
        has("由程序按它的意图调整", notes.joinToString())
        assertEquals(listOf(62, 86, 6, "旧名", "旧背景"), listOf(d.rpg!!.stats.values.sum(), RpgChargen.skillCost(RuleSystem.Cpred, d.rpg.skills), d.rpg.skills["手枪"], d.name, d.backstory))
        d.validated()

        val e = AiLibrary.createCard(
            script("""{"name":"阿树","level":2,"hp":14,"stats":{"体魄":4},"skills":{"射击":2},"weapons":[{"name":"猎枪","skill":"射击","damage":"2D6"}],"resources":[{"name":"法力","max":5,"rest":"long"}]}""").first,
            AiCardOptions(system = RuleSystem.Custom),
        ).character.validated()
        assertEquals(listOf(14, 4, 2, RpgResource("法力", 5, 5, RestKind.Long)), listOf(e.hpMax, e.rpg!!.stats["体魄"], e.rpg.skills["射击"], e.rpg.resources[0]))

        val x = AiLibrary.extractRpgCard(
            script("""{"name":"莉娅","class":"游荡者","level":3,"hp":21,"armor":15,"stats":{"DEX":17},"skills":{"潜行":2,"巧手":1},"saves":["DEX","INT"],"weapons":[{"name":"刺剑","skill":"灵巧","damage":"1D8"}]}""").first,
            RuleSystem.Dnd5e, "原文", CardSource.Document,
        ).character.validated()
        assertEquals(listOf(17, 10, 7, 5, 15), listOf(x.rpg!!.stats["敏捷"], x.rpg.stats["力量"], RpgRules.resolve(x, "隐匿").modifier, RpgRules.resolve(x, "敏捷豁免").modifier, x.rpg.armor))
        assertEquals(3, x.rpg.resources.single { it.name == RpgRules.HIT_DICE }.max)
    }

    @Test fun everyClassBuildsAValidCard() {
        for (s in listOf(RuleSystem.Dnd5e, RuleSystem.Cpred)) for (job in RpgSystem.of(s).classes) for (o in RpgSystem.of(s).origins) {
            val x = RpgChargen.suggest(s, job.name, o.name)
            assertEquals(emptyList<String>(), RpgChargen.check(x))
            val c = RpgChargen.build(x).validated()
            for (w in c.weapons) Dice.range(RpgRules.weaponDamage(c, w))
        }
    }

    @Test fun guessesTheSystem() {
        assertEquals(RuleSystem.Dnd5e, RpgText.guess("力量 16 敏捷 12 感知 10 魅力 8"))
        assertEquals(RuleSystem.Cpred, RpgText.guess("INT 8 REF 6 EMP 6"))
        assertEquals(RuleSystem.Coc7, RpgText.guess("力量50 体型65 教育75 魅力 感知"))
        assertEquals(RuleSystem.Coc7, RpgText.guess("TEMP REFER"))
    }

    @Test fun samplesBackupAndTable() = runBlocking {
        val store = memoryStore()
        for (s in listOf(RuleSystem.Dnd5e, RuleSystem.Cpred, RuleSystem.Cpred)) store.installSamples(s)
        assertEquals(4, store.characters().size)
        for (c in store.characters()) c.validated()
        assertEquals(setOf(RuleSystem.Dnd5e, RuleSystem.Cpred), store.books().map { it.system }.toSet())

        store.save(Game("g", "夜班", listOf(Seat(Seat.KP, "KP"), Seat("p1", "我", character = solo())), system = RuleSystem.Cpred, createdAt = 1))
        val mock = MockLlm { _, _ -> Reply("好。") }
        val services = Services(store, MemorySecrets(), mock.http, mock.client()).apply { setPrefs(Prefs(manualRoll = false)) }
        val t = HostTable.open(services, "g")
        assertEquals(RuleSystem.Cpred, t.system)
        t.check("p1", "隐匿", CheckExtra(luck = 2))
        val e = t.view.log.filterIsInstance<TestEvent>().single()
        assertEquals(2 to 3, e.luckSpent to t.view.state.status.getValue("p1").luck)

        val copy = memoryStore()
        Backup.import(copy, Backup.export(store))
        assertEquals(RuleSystem.Cpred, copy.game("g")!!.system)
        assertEquals(store.log("g"), copy.log("g"))
        assertEquals(store.characters().toSet(), copy.characters().toSet())

        // 结束后资源写回角色卡
        val f = fighter(5)
        val next = Sheet.settle(f, Status.initial(f).copy(hp = 9, items = listOf("绳子"), rpg = RpgState(mapOf(RpgRules.HIT_DICE to 2)))).character.validated()
        assertEquals(listOf(9, "绳子", 2, 1), listOf(next.hp, next.items.single(), next.rpg!!.resources[0].cur, next.rpg.resources[1].cur))
    }

    @Test fun settlingMergesIntoLatestCard() = runBlocking {
        val store = memoryStore()
        val card = Character.create("林晚").copy(id = "c", items = listOf("怀表"), backstory = "旧背景", luck = 50)
        store.save(card)
        store.save(Game("g", "夜班", listOf(Seat(Seat.KP, "KP"), Seat("p1", "我", character = card)), createdAt = 1))
        val mock = MockLlm { _, _ -> Reply("好。") }
        val services = Services(store, MemorySecrets(), mock.http, mock.client())
        fun settle(t: HostTable) = store.save(Sheet.settle(t.view.state.seats[1].character!!, t.view.state.status.getValue("p1"), latest = store.character("c"), game = t.settleKey).character)
        val t = HostTable.open(services, "g")
        assertEquals("", t.settleKey)
        t.session.act("update_status", json.decodeFromString("""{"investigator":"p1","luck":-5,"add_items":["SECRET_KEY"]}"""))
        // 开局后又在角色卡里改过
        store.save(card.copy(backstory = "新背景", items = listOf("怀表", "绷带")))
        settle(t)
        settle(t)
        val again = HostTable.open(services, "g")
        settle(again)
        again.session.act("update_status", json.decodeFromString("""{"investigator":"p1","luck":-1}"""))
        settle(again)
        val c = store.character("c")!!
        assertEquals(listOf<Any>("新背景", 44, listOf("怀表", "绷带", "SECRET_KEY"), 1), listOf(c.backstory, c.luck, c.items, c.settled!!.size))

        val copy = memoryStore()
        Backup.import(copy, Backup.export(store))
        assertEquals(c, copy.character("c"))
        // 别的玩家看不到结算记录；没有结算过的卡不多写字段
        val sent = json.encodeToString<List<GameEvent>>(logForDevice(listOf(SeatEvent(Seat("p1", "我", character = c), seq = 1)), "p2"))
        lacks("SECRET", sent)
        lacks("settled", json.encodeToString(card))
    }

    private fun withDir(run: (java.io.File) -> Unit) {
        val dir = java.nio.file.Files.createTempDirectory("aicoc-test-").toFile()
        try {
            run(dir)
        } finally {
            dir.deleteRecursively()
        }
    }

    private fun filled() = memoryStore().apply {
        installSamples()
        save(Game("g", "夜班", listOf(Seat(Seat.KP, "KP"), Seat("p1", "我", character = characters()[0])), createdAt = 1))
        append("g", listOf(MessageEvent(Channel.Narration, "KP", "起雾了")), Seat.KP)
        save(LlmProfile("x", "n", baseUrl = "http://a", model = "m", hasKey = true))
    }

    @Test fun autoBackupKeepsRecentDaysAndRestores() = withDir { root ->
        val dir = java.io.File(root, "backups")
        assertEquals(false, AutoBackup.run(memoryStore(), dir, "2026-12-25"))
        val s = filled()
        val days = (24..31).map { "2026-12-$it" } + "2027-01-01"
        for (d in days) assertEquals(true, AutoBackup.run(s, dir, d))
        assertEquals(false, AutoBackup.run(s, dir, days.last()))
        val all = AutoBackup.list(dir)
        assertEquals(days.reversed().take(7), all.map { it.day })
        assertEquals("1月1日", all[0].label)
        // 误删后找回；改过的默认不动，要求时才另存旧版本
        val secrets = MemorySecrets().apply { set("llm-x", "k") }
        val card = s.characters()[0]
        s.append("g", listOf(MessageEvent(Channel.Narration, "KP", "新进度")), Seat.KP)
        s.save(card.copy(backstory = "改过"))
        s.deleteCharacter(s.characters()[1].id)
        s.deleteProfile("x")
        assertEquals(ImportReport(2, 0, 3), AutoBackup.restore(s, secrets, all[0].file))
        assertEquals(listOf(2, 1, true, "改过"), listOf(s.characters().size, s.games().size, s.profile("x")!!.hasKey, s.character(card.id)!!.backstory))
        assertEquals(ImportReport(0, 2, 3), AutoBackup.restore(s, secrets, all[0].file, true))
    }

    @Test fun damagedDatabaseIsRebuiltFromBackup() = withDir { root ->
        val dir = java.io.File(root, "backups")
        val db = java.io.File(root, "main.db")
        val bad = "坏".repeat(3000)
        fun open() = AutoBackup.open(db, dir, MemorySecrets(), ::JdbcSql) { "NOTADB" in it.message.orEmpty() }
        fun refuse() {
            assertTrue(runCatching { open() }.isFailure)
            assertEquals(bad, db.readText())
        }
        db.writeText(bad)
        // 没有备份时不碰原来的文件
        refuse()
        AutoBackup.run(filled(), dir, "2026-12-24")
        java.io.File(dir, "auto-2026-12-25.zip").writeText("读不了的备份")
        val opened = open()
        has("12月24日", opened.notice)
        assertEquals(1, opened.store.log("g").size)
        opened.store.close()
        assertEquals(bad, root.listFiles()!!.single { ".damaged-" in it.name }.readText())
        open().let {
            assertEquals(null, it.notice)
            it.store.close()
        }
        // 备份全都读不了时恢复原状
        db.writeText(bad)
        java.io.File(dir, "auto-2026-12-24.zip").delete()
        refuse()
    }

    @Test fun unsentTextStaysWithItsGame() = runBlocking {
        val store = filled()
        store.save(Game("h", "别的局", listOf(Seat(Seat.KP, "KP")), createdAt = 1))
        val mock = MockLlm { _, _ -> Reply("好。") }
        val services = Services(store, MemorySecrets(), mock.http, mock.client())
        val text = Unsent("SECRET_DRAFT", "p1", Channel.Say, secret = true)
        HostTable.open(services, "g").unsent = text
        assertEquals(text, HostTable.open(services, "g").unsent)
        assertEquals(null, HostTable.open(services, "h").unsent)
        val copy = memoryStore()
        Backup.import(copy, Backup.export(store))
        assertEquals(null, copy.rawSetting("unsent:g"))
        store.deleteGame("g")
        assertEquals(null, store.rawSetting("unsent:g"))
    }

    @Test fun formatsStayCompatible() {
        // 旧存档与 COC 卡里没有规则字段
        assertFalse("system" in json.encodeToString(Character.create("甲")))
        assertFalse("system" in json.encodeToString(Game("g")))
        assertEquals(RuleSystem.Coc7, json.decodeFromString<Game>("""{"id":"g"}""").system)
        fails<CocException> { Character.create("甲").copy(system = RuleSystem.Dnd5e).validated() }
        fails<CocException> { fighter().copy(system = RuleSystem.Coc7).validated() }
        // 与 Windows 端的联机消息
        assertEquals("""{"t":"check","skill":"隐匿","extra":{"advantage":0,"luck":2,"low":false}}""", json.encodeToString<GuestMsg>(CheckMsg("隐匿", CheckExtra(luck = 2))))
        assertEquals(RuleSystem.Cpred, (json.decodeFromString<HostMsg>("""{"t":"lobby","title":"x","seats":[],"system":"cpred"}""") as LobbyMsg).system)
        // 队友看不到能力、资源与背景
        val c = solo().let { it.copy(backstory = "SECRET_A", rpg = it.rpg!!.copy(features = "SECRET_B")) }
        val log = listOf(SeatEvent(Seat("p1", "我", character = c), seq = 1), StatusEvent("p1", StatusPatch(rpg = RpgState(mapOf("人性" to 7), armorLost = 1)), "", seq = 2))
        val sent = json.encodeToString<List<GameEvent>>(logForDevice(log, "p2"))
        for (x in listOf("SECRET", "人性")) lacks(x, sent)
        assertTrue("\"armorLost\":1" in sent && "\"level\":4" in sent)
    }
}
