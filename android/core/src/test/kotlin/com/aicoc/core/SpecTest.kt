package com.aicoc.core

import com.aicoc.core.importer.Documents
import com.aicoc.core.importer.Drafts
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.Library
import com.aicoc.core.engine.Prompts
import com.aicoc.core.engine.RuleLibrary
import com.aicoc.core.engine.RulePack
import com.aicoc.core.engine.RuleSheet
import com.aicoc.core.importer.Lorebook
import com.aicoc.core.importer.RpgText
import com.aicoc.core.importer.SheetData
import com.aicoc.core.importer.Tavern
import com.aicoc.core.importer.TextCard
import com.aicoc.core.importer.XlsxCard
import com.aicoc.core.llm.Thinking
import com.aicoc.core.net.Updater
import com.aicoc.core.net.logForDevice
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import kotlin.math.abs

/** 逐条运行 shared/spec 里的标准用例，保证与 Windows 端行为一致。 */
class SpecTest {
    private inline fun <reified T> out(v: T): JsonElement = json.encodeToJsonElement(v)
    private inline fun <reified T> JsonElement.to(): T = json.decodeFromJsonElement(this)
    private inline fun <reified T> JsonElement.at(key: String): T = jsonObject.getValue(key).to()
    private fun JsonElement.int(key: String, fallback: Int = 0) = jsonObject[key]?.jsonPrimitive?.int ?: fallback
    private val JsonElement.s get() = jsonPrimitive.content
    private fun JsonElement.occ() = Chargen.find(at("occupation"))!!
    private fun obj(vararg p: Pair<String, JsonElement>) = JsonObject(p.toMap())

    private inline fun <reified T : Any> JsonElement.opt(key: String): T? = jsonObject[key]?.takeUnless { it is JsonNull }?.to()
    private fun shown(t: TestResult) = obj("result" to out(t), "text" to out(RpgRules.describe(t)))

    private fun JsonElement.grid() = MapGrid(at("map"))
    private fun JsonElement.spot(key: String) = Cell.parse(at(key))
    private fun JsonElement.spots(key: String) = opt<List<String>>(key).orEmpty().map(Cell::parse).toSet()
    private fun named(cells: List<Cell>) = out(cells.map { it.toString() })

    private fun camp(x: JsonElement) = com.aicoc.core.data.Campaign("c", memories = x.opt("campaign"))

    private fun cell(e: JsonElement): Any? = when {
        e is JsonObject -> SheetData.Merged
        e is JsonNull -> null
        e.jsonPrimitive.isString -> e.s
        else -> e.jsonPrimitive.doubleOrNull
    }

    private fun run(fn: String, x: JsonElement, r: Rng): JsonElement = when (fn) {
        "thinkingPlan" -> out(Thinking.plan(x.to()))
        "newer" -> JsonPrimitive(Updater.newer(x.at("a"), x.at("b")))
        "parseIdeas" -> out(com.aicoc.core.engine.Prompts.parseIdeas(x.s))
        "releaseNotes" -> JsonPrimitive(Updater.plainNotes(x.s))
        "parseRelease" -> out(Updater.parse(x.toString()))
        "rollDice" -> out(Dice.roll(x.s, r))
        "diceRange" -> out(Dice.range(x.s))
        "rollPercentile" -> out(Dice.percentile(x.jsonPrimitive.int, r))
        "judge" -> {
            val all = (1..100).map { Rules.judge(it, x.int("skill"), x.at("difficulty")) }
            obj("levels" to JsonPrimitive(all.joinToString("") { "${it.level.ordinal}" }), "success" to JsonPrimitive(all.joinToString("") { if (it.success) "1" else "0" }))
        }
        "check" -> {
            val c = Rules.check(x.int("skill"), x.at("difficulty"), x.int("bonus"), r)
            JsonObject(out(c).jsonObject + ("luckCost" to JsonPrimitive(Rules.luckCost(c))))
        }
        "opposed" -> {
            val (a, b) = listOf("a", "b").map { x.jsonObject.getValue(it) }
            JsonPrimitive(Rules.opposed(a.int("skill"), a.at("level"), b.int("skill"), b.at("level")))
        }
        "resolveMelee" -> JsonPrimitive(Rules.resolveMelee(x.at("attack"), x.at("defend"), x.at<String>("mode") == "dodge"))
        "damageBonus" -> Rules.damageBonus(x.int("str"), x.int("siz")).let { (db, build) -> obj("db" to JsonPrimitive(db), "build" to JsonPrimitive(build)) }
        "derive" -> out(Rules.derive(x.at("attrs"), x.int("age")))
        "ageRule" -> out(Rules.ageRule(x.jsonPrimitive.int))
        "applyAge" -> out(Rules.applyAge(x.at("attrs"), x.int("age"), x.at("split"), r))
        "parseSanLoss" -> out(Rules.parseSanLoss(x.s))
        "sanCheck" -> out(Rules.sanCheck(x.int("san"), x.int("dayStartSan"), x.int("lostToday"), x.at("loss"), x.int("bonus"), r))
        "applyDamage" -> out(Rules.applyDamage(x.int("hp"), x.int("hpMax"), x.at("majorWound"), x.int("damage"), x.int("armor")))
        "improveSkill" -> out(Rules.improveSkill(x.jsonPrimitive.int, r))
        "enemyInjury" -> out(Rules.enemyInjury(x.int("hp"), x.int("hpMax")))
        "cocDamage" -> out(Rules.cocDamage(x.at("expr"), x.at("db"), x.at("extreme"), x.at("impale"), r))
        "cocFirearm" -> out(Rules.cocFirearm(x.int("skill"), x.at("difficulty"), x.int("bonus"), x.int("malfunction"), x.at("mode"), x.int("shots"), r))
        "rollMadness" -> out(Rules.rollMadness(r))
        "tickConditions" -> out(Rules.tickConditions(x.at("conditions"), x.opt("rounds")))

        "normalizeSkill" -> {
            val name = Skills.normalize(x.s)
            val a = Attrs(STR = 50, CON = 60, SIZ = 65, DEX = 55, APP = 45, INT = 70, POW = 60, EDU = 70)
            obj("name" to JsonPrimitive(name), "known" to JsonPrimitive(Skills.isKnown(name)), "base" to JsonPrimitive(Skills.base(name, a)))
        }
        "cleanLabel" -> JsonPrimitive(Skills.cleanLabel(x.s))

        "derivedOf" -> out(x.to<Character>().derived)
        "initialStatus" -> out(Status.initial(x.to()))
        "resolveValue" -> out(Sheet.resolve(x.at("character"), x.at("name")))
        "weaponDamage" -> JsonPrimitive(Sheet.weaponDamage(x.at("character"), x.at("damage")))
        "settle" -> out(Sheet.settle(x.at("character"), x.at("status"), r, x.opt("latest"), x.opt("game") ?: ""))

        "settleState" -> out(Sheet.settled(x.at("character"), x.at("status"), x.opt("latest"), x.opt("game") ?: ""))

        "bagParse" -> Backpack.parse(x.s).let { (n, c) -> obj("name" to out(n), "count" to out(c)) }
        "bagOf" -> out(Backpack.of(x.at("items"), x.opt("bag")))
        "bagWrite" -> Backpack.write(x.to()).let { (i, b) -> obj("items" to out(i), "bag" to out(b)) }
        "bagAdd" -> out(Backpack.add(x.at("bag"), x.at("add")))
        "bagRemove" -> Backpack.remove(x.at("bag"), x.at("remove")).let { (l, r) -> obj("list" to out(l), "removed" to out(r)) }
        "bagMove" -> Backpack.take(x.at("from"), x.at("id"), x.opt("count")).let { (from, taken) -> obj("from" to out(from), "to" to out(Backpack.put(x.at("to"), taken))) }
        "bagStore" -> out(Backpack.store(x.at("system"), x.at("bag"), x.at("id"), x.opt("box"), x.opt("count")))
        "bagKnown" -> out(Backpack.known(x.at("system"), x.at("name")))
        "bagLoad" -> x.to<Character>().let { out(Backpack.load(it, it.held)) }
        "bagDescribe" -> JsonPrimitive(Backpack.describe(x.to()))
        "bagMerge" -> out(Backpack.merge(x.at("latest"), x.at("before"), x.at("now")))
        "bagPatch" -> out(x.at<StatusPatch>("set").applyTo(x.at("status")))

        "mapCell" -> Cell.parse(x.s).let { obj("x" to out(it.x), "y" to out(it.y), "name" to out(it.toString())) }
        "mapDistance" -> out(MapGrid.distance(x.spot("a"), x.spot("b"), x.int("sizeA", 1), x.int("sizeB", 1)))
        "mapPath" -> x.grid().path(x.spot("from"), x.spot("to"), x.int("size", 1), x.spots("blocked"), x.spots("occupied"))?.let { obj("cost" to out(it.cost), "cells" to named(it.cells)) } ?: JsonNull
        "mapReach" -> named(x.grid().reach(x.spot("from"), x.int("budget"), x.int("size", 1), x.spots("blocked"), x.spots("occupied")))
        "mapSees" -> out(x.grid().sees(x.spot("a"), x.spot("b")))
        "mapView" -> named(x.grid().view(x.spot("at"), x.int("size", 1), x.opt("range")))
        "mapArea" -> named(x.grid().area(x.at("shape"), x.spot("origin"), x.int("length"), x.opt<String>("toward")?.let(Cell::parse)))
        "mapPlan" -> out(x.to<MapPlan>().build())

        "deskTable" -> RandomTable.parse(x.at("text"), x.at("deck")).let { obj("dice" to out(it.dice), "rows" to out(it.rows), "text" to out(it.toText())) }
        "deskDraw" -> RandomTable.parse(x.at("text"), x.at("deck")).draw(x.at("drawn"), r).let { obj("text" to out(it.text), "left" to out(it.left), "shuffled" to out(it.shuffled), "total" to out(it.roll?.total)) }
        "deskMeet" -> Desk.meet(x.at("a"), x.at("b"))?.let { out(it) } ?: JsonNull
        "deskState" -> GameLog.replay(emptyList(), logForDevice(x.at("log"), x.at("viewer"))).let { s ->
            obj(
                "clocks" to out(s.clocks.map { "${it.clock.title} ${it.clock.filled}/${it.clock.size}${if (it.vis == Visibility.Kp) " kp" else ""}" }),
                "pins" to out(s.pins.map { it.pin!!.id }), "links" to out(s.links.map { it.link!!.id }), "paused" to out(s.paused), "vote" to out(s.vote?.voteId),
            )
        }
        "deskKept" -> out(Desk.kept(x.at("log"), x.int("from")).map { it.seq })
        "deskDrawn" -> out(Desk.drawn(x.at("log"), x.at("table")))
        "deskLimits" -> out(Desk.limits(x.at("lines"), x.at("veils")))

        "journeyClock" -> x.int("hours").let { out("${Journey.clock(it)}，${Journey.span(it)}") }
        "journeyWay" -> out(Journey.way(x.at("routes"), x.at("from"), x.at("to"))?.map { (r, to) -> "${r.id}→$to" })
        "journeyHeal" -> Journey.heal(x.at("character"), x.at("status"), x.int("days"), r).let { (set, note) -> obj("set" to out(set), "note" to out(note)) }
        "journeyState" -> {
            val s = GameLog.replay(x.at("seats"), x.at("log"))
            val c = x.at<com.aicoc.core.data.Campaign>("campaign")
            val saved = Ledger.save(c, s)
            obj(
                "hours" to out(s.hours), "here" to out(s.here), "places" to out(s.places.map { it.item.name }),
                "projects" to out(s.projects.map { "${it.name} ${it.done}/${it.need}" }), "free" to out(listOf(com.aicoc.core.engine.Actions.freeDays(s, "p1"))),
                "recall" to out(Ledger.recall(s, c)), "time" to out(saved.time),
                "saved" to out(saved.places.orEmpty().map { it.id } + saved.projects.orEmpty().map { "${it.id} ${it.done}" }),
            )
        }
        "speechOf" -> out(Speech.of(x.at("event"), x.at("seats")))
        "speechClean" -> out(Speech.clean(x.s))
        "speechSplit" -> out(Speech.split(x.at("text"), x.int("max", 120)))
        "speechPitch" -> out(Speech.pitch(x.s))

        "banterAliases" -> out(Banter.aliases(x.s))
        "banterCalled" -> out(Banter.called(x.at<List<List<String>>>("mates").map { it[0] to it[1] }, x.at("said")))
        "banterWaiting" -> out(Banter.waiting(x.at("mates"), x.at("speakers"), x.int("count")))
        "banterSilent" -> out(Banter.silent(x.s))
        "banterQuiet" -> out(Banter.quiet(x.at("speakers"), x.at("players")))
        "paceForKp" -> out(x.to<Pace>().forKp())

        "memoryRecall" -> out(Memories.recall(GameLog.replay(x.at("seats"), x.at("log")), camp(x)).map { obj("id" to out(it.memory.id), "vis" to out(it.vis)) })
        "memoryMerge" -> out(Memories.merge(camp(x).memories, GameLog.replay(x.at("seats"), x.at("log"))).map(Memories::line))
        "mapLook" -> {
            val map = x.at<BattleMap>("map")
            val s = MapState(map, x.at("tokens"), CellSet.encode(map.width, map.height) { false }).look()
            val all = (0 until map.width * map.height).map { Cell(it % map.width, it / map.width) }
            obj("visible" to named(all.filter(s::isVisible)), "text" to out(MapRules.describe(s, true)), "public" to out(MapRules.describe(s.public(), false)))
        }
        "boost" -> out(GameLog.replay(x.at("seats"), x.at("log")).boosts.values.map { b -> b.text(x.at("system")) { it } })
        "ledgerState" -> GameLog.replay(x.at("seats"), x.at("log")).copy(branchOf = x.opt("story")).let { s ->
            val camp = camp(x).copy(consequences = x.opt("consequences"), standings = x.opt("standings"))
            val saved = Ledger.save(camp, s)
            obj(
                "due" to out(s.consequences.filter { Ledger.due(s, it.item) }.map { it.item.id }), "lines" to out(s.standings.map { Ledger.line(it.item) } + s.consequences.map { Ledger.line(it.item) }),
                "recall" to out(Ledger.recall(s, camp).map { obj("id" to out(Ledger.idOf(it)), "vis" to out(it.vis)) }),
                "saved" to out(saved.consequences.orEmpty().map { "${it.id}${if (it.done) " done" else ""}" } + saved.standings.orEmpty().map { "${it.id} ${it.level}" }),
            )
        }
        "persona" -> out(x.to<Persona>().describe())
        "splitScope" -> out(Party.scoped(GameLog.replay(x.at("seats"), x.at("log")), x.at("event"), x.at("by")).vis)
        "splitState" -> GameLog.replay(x.at("seats"), logForDevice(x.at("log"), x.at("viewer"))).let { s ->
            obj(
                "focus" to out(s.focusGroup?.title), "scene" to out(s.scene?.title), "now" to out(s.sceneNow?.title), "together" to out(s.together("p1", "p2")),
                "stayed" to out(Party.stayed(s.events)), "seqs" to out(s.events.map { it.seq }),
            )
        }
        "rulingState" -> GameLog.replay(emptyList(), logForDevice(x.at("log"), x.at("viewer"))).let { s ->
            obj(
                "rulings" to out(s.rulings.map { it.rulingId }), "notes" to out(s.rulingNotes.keys.toList()), "rules" to out(s.houseRules.map { it.text }),
                "text" to out(s.events.map { Prompts.eventText(it, emptyList()) }),
            )
        }

        "rollAttrs" -> out(Chargen.rollAttrs(r))
        "rollLuck" -> JsonPrimitive(Chargen.rollLuck(x.jsonPrimitive.int, r))
        "checkPointBuy" -> out(Chargen.checkPointBuy(x.to()))
        "autoAgeSplit" -> Chargen.autoAgeSplit(x.at("attrs"), x.int("age"))?.let { out(it) } ?: JsonNull
        "occupationInfo" -> x.occ().let { o ->
            val a = x.at<Attrs>("attrs")
            obj("points" to JsonPrimitive(Chargen.occupationPoints(o, a)), "interest" to JsonPrimitive(Chargen.interestPoints(a)), "text" to JsonPrimitive(Chargen.describe(o)))
        }
        "checkAllocation" -> out(Chargen.check(x.at("attrs"), x.occ(), x.at("allocation")))
        "fitAllocation" -> {
            val a = x.at<Attrs>("attrs")
            val f = Chargen.fit(a, x.occ(), x.at("allocation"))
            JsonObject(out(f).jsonObject + ("values" to out(Chargen.skillValues(a, f))))
        }
        "unmatchedSkills" -> out(Chargen.unmatchedSkills(x.occ(), x.at<List<String>>("skills")))

        "splitChunks" -> out(Retrieval.splitChunks(x.s))
        "estimateTokens" -> JsonPrimitive(Retrieval.estimateTokens(x.s))
        "tokenize" -> out(Retrieval.tokenize(x.s))
        "search" -> JsonArray(Bm25(Retrieval.splitChunks(x.at("text"))).search(x.at("query"), x.int("limit")).map { obj("id" to JsonPrimitive(it.chunk.id), "score" to JsonPrimitive(it.score)) })

        "parseTextCard" -> TextCard.parse(x.s).let { d -> obj("draft" to out(d), "review" to out(Drafts.review(d)), "character" to out(Drafts.toCharacter(d))) }
        "parseSheets" -> out(XlsxCard.parse(x.jsonArray.map { s -> SheetData(s.at("name"), s.jsonObject.getValue("rows").jsonArray.map { row -> row.jsonArray.map(::cell) }) }))
        "parseLorebook" -> out(Lorebook.parse(x))
        "triggerLore" -> out(Lorebook.trigger(Lorebook.parse(x.jsonObject.getValue("book")), x.at("text")).map { it.content })
        "parseTavernCard" -> out(Tavern.parse(x))
        "joinPdfLines" -> JsonPrimitive(Documents.joinPdfLines(x.s))
        "tidy" -> JsonPrimitive(Documents.tidy(x.s))

        "rpgSuggest" -> out(RpgChargen.suggest(x.at("system"), x.at("class"), x.jsonObject["origin"]?.s.orEmpty(), x.int("level")))
        "rpgCheck" -> out(RpgChargen.check(x.to()))
        "rpgFit" -> out(RpgChargen.fit(x.to()))
        "rpgBuild" -> RpgChargen.build(x.to()).let { c ->
            obj(
                "card" to out(c), "summary" to out(RpgRules.summary(c)), "sheet" to out(Prompts.characterSheet(c)), "status" to out(Status.initial(c)),
                "weapons" to JsonArray(c.weapons.map { obj("hit" to out(RpgRules.weaponHit(c, it)), "damage" to out(RpgRules.weaponDamage(c, it))) }),
            )
        }
        "rpgLevelUp" -> RpgChargen.levelUp(x.to()).let { (c, note) -> obj("hpMax" to out(c.hpMax), "rpg" to out(c.rpg), "note" to out(note)) }
        "rpgPointCost" -> RpgChargen.pointCost(x.to<List<Int>>())?.let { out(it) } ?: JsonNull
        "rpgRollScores" -> out(RpgChargen.rollScores(r))
        "rpgCanonical" -> out(RpgRules.canonical(x.at("system"), x.at("name")))
        "rpgResolve" -> out(RpgRules.resolve(x.at("character"), x.at("name"), x.opt("status")))
        "rpgWeapon" -> obj("hit" to out(RpgRules.weaponHit(x.at("character"), x.at("weapon"))), "damage" to out(RpgRules.weaponDamage(x.at("character"), x.at("weapon"))))
        "rpgDoubleDice" -> out(RpgRules.doubleDice(x.s))
        "rpgD20" -> shown(RpgRules.d20(x.int("modifier"), "加值", x.opt("target"), x.int("mode"), x.at("attack"), r))
        "rpgD10" -> shown(RpgRules.d10(x.int("modifier"), "加值", x.opt("target"), r))
        "rpgFree" -> shown(RpgRules.free(x.at("dice"), x.int("value"), "数值", x.int("modifier"), x.opt("target"), x.at("low"), r))
        "rpgHurt" -> out(RpgRules.hurt(x.at("character"), x.at("status"), x.int("amount"), x.at("options")))
        "rpgHeal" -> out(RpgRules.heal(x.at("character"), x.at("status"), x.int("amount")))
        "rpgDeathSave" -> RpgRules.deathSave(x.at("character"), x.at("status"), r).let { (t, c) -> obj("result" to shown(t), "change" to out(c)) }
        "rpgRest" -> out(RpgRules.rest(x.at("character"), x.at("status"), x.at("kind"), x.int("hitDice"), r))
        "rpgInitiative" -> shown(RpgRules.initiative(x.at("character"), null, r))
        "rpgText" -> out(RpgText.parse(x.at("system"), x.at("text")))

        "ruleSheet" -> x.at<RuleSheet>("sheet").checked().let { obj("sheet" to out(it), "text" to out(it.toText()), "card" to out(it.newCard("新人")), "filled" to out(it.fill(x.at("character")))) }
        "ruleMap" -> out(RuleSheet.parseMap(x.s))
        "ruleResources" -> RuleSheet.parseResources(x.s).let { obj("list" to out(it), "text" to out(RuleSheet.resourceText(it))) }
        "rulePack" -> {
            if (!RulePack.matches(x)) throw CocException("不是规则包")
            val b = RulePack.read(x, "文件名").copy(createdAt = 0)
            obj("book" to out(b), "written" to json.parseToJsonElement(RulePack.write(b)))
        }
        "ruleExcerpt" -> out(RuleLibrary.excerpt(Book("b", text = x.at("text")), x.at("topics"), x.int("tokens")))
        "ruleSearch" -> Library(null, x.at("books")).let { l ->
            obj("found" to out(l.searchRules(x.at("query"), 3)), "lore" to out(l.searchLore(x.at("query"), 3)), "outlines" to out(l.rules.map { it.outline }), "dice" to out(l.check?.dice))
        }

        "replay" -> out(GameLog.replay(x.at("seats"), GameLog.visible(x.at("log"), x.at("viewer"))))
        "visibleSeqs" -> out(GameLog.visible(x.at("log"), x.at("viewer")).map { it.seq })
        "logFor" -> out(logForDevice(x.at("log"), x.at("viewer"), x.int("after")))
        else -> error("没有对应的实现")
    }

    private fun matches(file: String) {
        val cases = json.parseToJsonElement(File(System.getProperty("spec.dir"), "$file.json").readText()).jsonArray
        assertTrue("没有用例", cases.isNotEmpty())
        val failures = cases.mapNotNull { c ->
            val fn = c.at<String>("fn")
            runCase(c.jsonObject, fn)?.let { "$fn ${c.jsonObject["in"].toString().take(160)}\n    $it" }
        }
        if (failures.isNotEmpty()) fail("${failures.size}/${cases.size} 条不一致：\n${failures.take(12).joinToString("\n")}")
    }

    private val ids = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

    private fun runCase(c: JsonObject, fn: String): String? {
        val rolls = c["rolls"]?.to<List<List<Int>>>().orEmpty()
        var used = 0
        val rng: Rng = { sides ->
            val (s, v) = rolls.getOrNull(used++) ?: error("掷骰次数比标准多")
            check(s == sides) { "第 $used 次应掷 D$s，实际 D$sides" }
            v
        }
        var error: String? = null
        var got: JsonElement = JsonNull
        try {
            got = json.parseToJsonElement(run(fn, c.getValue("in"), rng).toString().replace(ids, "<id>"))
        } catch (e: CocException) {
            error = e.message
        } catch (e: Exception) {
            return "异常 $e"
        }
        if (used != rolls.size) return "掷了 $used 次，应为 ${rolls.size} 次"
        val want = c["error"]?.s
        if (want != null) return if (error == want) null else "应报错“$want”，实际“${error ?: "未报错"}”"
        return if (error != null) "意外报错：$error" else diff(c["out"], got, "$")
    }

    private fun missing(e: JsonElement?) = e == null || e is JsonNull

    /** 返回第一处差异。缺少的字段与 null 视为相同。 */
    private fun diff(want: JsonElement?, got: JsonElement?, path: String): String? {
        val wrong = "$path: 应为 ${want.toString().take(200)}，实际 ${got.toString().take(200)}"
        if (missing(want) && missing(got)) return null
        if (missing(want) || missing(got)) return wrong
        return when {
            want is JsonObject && got is JsonObject -> (want.keys + got.keys).firstNotNullOfOrNull { diff(want[it], got[it], "$path.$it") }
            want is JsonArray && got is JsonArray -> if (want.size != got.size) wrong else want.indices.firstNotNullOfOrNull { diff(want[it], got[it], "$path[$it]") }
            want is JsonPrimitive && got is JsonPrimitive && want.isString == got.isString -> {
                val x = want.doubleOrNull
                val y = got.doubleOrNull
                if (want.content == got.content || (!want.isString && x != null && y != null && (x == y || (x % 1 != 0.0 && abs(x - y) < 1e-6)))) null else wrong
            }
            else -> wrong
        }
    }

    @Test fun dice() = matches("dice")
    @Test fun rules() = matches("rules")
    @Test fun skills() = matches("skills")
    @Test fun character() = matches("character")
    @Test fun chargen() = matches("chargen")
    @Test fun retrieval() = matches("retrieval")
    @Test fun importing() = matches("import")
    @Test fun events() = matches("events")
    @Test fun thinking() = matches("thinking")
    @Test fun rpg() = matches("rpg")
    @Test fun bag() = matches("bag")
    @Test fun map() = matches("map")
    @Test fun desk() = matches("desk")
    @Test fun banter() = matches("banter")
    @Test fun rulings() = matches("rulings")
    @Test fun split() = matches("split")
    @Test fun memories() = matches("memories")
    @Test fun world() = matches("world")
    @Test fun scene() = matches("scene")
    @Test fun update() = matches("update")
    @Test fun ideas() = matches("ideas")
    @Test fun journey() = matches("journey")
    @Test fun speech() = matches("speech")
}
