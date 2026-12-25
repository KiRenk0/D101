package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.aicoc.core.Character
import com.aicoc.core.RpgChargen
import com.aicoc.core.RpgClass
import com.aicoc.core.RpgOrigin
import com.aicoc.core.RpgRules
import com.aicoc.core.RpgSpec
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem

// ---------- 多规则共用 ----------

fun systemOptions(of: Iterable<RuleSystem> = RuleSystem.entries): List<Option> = of.map { it.name to RpgSystem.shortLabel(it) }

/** 选择规则，并记住作为下次的默认值。 */
@Composable
fun SystemPick(app: AppModel, value: RuleSystem, onChange: (RuleSystem) -> Unit) = Segments(systemOptions(), value.name) {
    val s = RuleSystem.valueOf(it)
    app.lastSystem = s
    onChange(s)
}

fun subtitle(c: Character): String {
    val r = c.rpg ?: return listOf(c.occupation, "${c.age} 岁", "理智 ${c.san}").filter { it.isNotEmpty() }.joinToString(" · ")
    val level = when {
        c.system == RuleSystem.Cpred -> "职业等级 ${r.level}"
        c.system == RuleSystem.Custom && r.level <= 1 -> ""
        else -> "${r.level} 级"
    }
    return listOf(r.origin, c.occupation, level, "生命 ${c.derived.hpMax}").filter { it.isNotEmpty() }.joinToString(" · ")
}

/** 通用规则没有固定的车卡步骤，直接编辑空白卡。 */
fun createScreen(app: AppModel, s: RuleSystem): Screen = when (s) {
    RuleSystem.Coc7 -> CreateScreen(app)
    RuleSystem.Custom -> ReviewScreen(app, RpgChargen.blank(s), listOf("通用规则没有固定的车卡步骤，请按你们的规则填写属性、技能和生命"), null, true)
    else -> RpgCreateScreen(app, s)
}

class SamplesScreen(app: AppModel) : Screen(app) {
    override val title = "载入示例"

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item("hint") { Muted("点击载入示例模组、长篇模组或规则书，不会覆盖已有内容。") }
        item("long-coc") {
            Panel("克苏鲁的呼唤（长篇）") {
                Text("《青潮公馆》：1926 年江南运河古镇，可玩满一晚的原创调查模组（3–4 小时，同时补齐示例卡）。")
                Btn("载入长篇示例", Look.Primary) {
                    io { store.installLongSample() }
                    app.lastSystem = RuleSystem.Coc7
                    app.say("已载入长篇示例模组《青潮公馆》和示例角色卡")
                    app.close(this@SamplesScreen)
                }
            }
        }
        items(
            listOf(
                RuleSystem.Coc7 to "《雾钟》：1925 年的海岛与一口不该停下的钟。",
                RuleSystem.Dnd5e to "《磨坊下的灯》：1 级冒险，小镇磨坊底下有什么醒了。",
                RuleSystem.Cpred to "《静默频道》：天亮之前，让一家电台重新开口。",
                RuleSystem.Custom to "《灯火轻规则》：一本两页长的规则书，演示怎样用自己的规则。",
            ),
        ) { (s, text) ->
            Panel(RpgSystem.label(s)) {
                Text(text)
                Btn("载入 ${RpgSystem.shortLabel(s)} 示例", Look.Primary) {
                    io { store.installSamples(s) }
                    app.lastSystem = s
                    app.say(if (s == RuleSystem.Custom) "已载入示例规则书，开局时选“通用规则”即可使用" else "已载入一份短模组和两张示例卡")
                    app.close(this@SamplesScreen)
                }
            }
        }
    }
}

// ---------- 手动车卡 ----------

/** D&D 与赛博朋克的手动车卡，从推荐配置开始改，所有选项在一页里完成。 */
class RpgCreateScreen(app: AppModel, private val system: RuleSystem) : Screen(app) {
    private val def = RpgSystem.of(system)
    private val dnd = system == RuleSystem.Dnd5e
    private var method by mutableStateOf("array")
    private var pool by mutableStateOf(def.scores)
    private var x by mutableStateOf(RpgChargen.suggest(system, if (dnd) "战士" else def.classes[0].name))
    private var story by mutableStateOf("")
    private var search by mutableStateOf("")
    private val start = x
    private var saved = false

    /** 按推荐程度排列，编辑时顺序不变 */
    private var skillNames by mutableStateOf(sorted())

    private val problems by derivedStateOf {
        RpgChargen.check(x) + if (!dnd || method != "buy") emptyList() else when (val cost = cost()) {
            null -> listOf("购点时每项属性须在 8–15 之间")
            in 0..27 -> emptyList()
            else -> listOf("购点共 27 点，当前花费 $cost 点")
        }
    }
    private val preview by derivedStateOf { if (problems.isEmpty()) RpgChargen.build(x) else null }

    override val title = "手动车卡：${def.short}"
    override suspend fun canLeave() = saved || (x == start && story.isEmpty()) || app.confirm("放弃这张卡？", "还没有保存。", "放弃", true)

    private fun cost() = RpgChargen.pointCost(def.stats.map { x.stats[it] ?: 0 })
    private fun sorted() = def.job(x.job)!!.skills.let { mine -> (def.skills.keys + x.skills.keys).distinct().sortedWith(compareBy({ it !in mine }, { it !in def.required })) }

    private fun fresh(job: String = x.job, origin: String = x.origin): RpgSpec = RpgChargen.suggest(system, job, origin, x.level, pool.takeIf { dnd }).copy(name = x.name)

    private fun reset(n: RpgSpec) {
        x = n
        skillNames = sorted()
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val job = def.job(x.job)!!
        val origin = def.origin(x.origin)!!
        Body(pad, 10.dp) {
            item("system") { SystemPick(app, system) { app.replace(createScreen(app, it)) } }
            item("person") { Person(job, origin) }
            item("stats") { if (dnd) DndStats() else CpStats() }
            if (dnd) item("skills") { DndSkills(job, origin) } else cpSkills(job)
            item("gear") { Gear() }
            item("story") {
                Panel("背景故事") {
                    Field("背景故事", story, max = 20000, lines = 4, story = true) { story = it }
                    Muted("法术、专长、义体等，保存后可以在角色卡里填写。")
                }
            }
            item("save") {
                Column {
                    for (p in problems) Text(p, color = LocalCoc.current.danger)
                    Btn("保存角色卡", Look.Primary, Icons.Save, Modifier.fillMaxWidth(), enabled = problems.isEmpty() && x.name.isNotBlank()) {
                        val c = RpgChargen.build(x).copy(backstory = story).validated()
                        io { store.save(c) }
                        saved = true
                        app.replace(CharacterScreen(app, c))
                    }
                    PlainBtn("恢复推荐配置", Look.Text, Modifier.fillMaxWidth()) { reset(fresh()) }
                }
            }
        }
    }

    @Composable
    private fun Column(content: @Composable () -> Unit) = androidx.compose.foundation.layout.Column(verticalArrangement = Arrangement.spacedBy(8.dp)) { content() }

    @Composable
    private fun Person(job: RpgClass, origin: RpgOrigin) = Panel("人物") {
        Field("姓名", x.name, max = 60) { x = x.copy(name = it) }
        Pick(def.className, def.classes.map { it.name to it.name }, x.job) { reset(fresh(job = it)) }
        if (job.note.isNotEmpty()) Muted(if (job.ability.isEmpty()) job.note else "${job.ability}：${job.note}")
        Pick(def.originName, def.origins.map { it.name to it.name }, x.origin) { reset(RpgChargen.fit(x.copy(origin = it))) }
        if (origin.note.isNotEmpty()) Muted(origin.note)
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(def.levelName)
            NumBox(def.levelName, x.level, Modifier.width(80.dp), 1..if (dnd) 20 else 10) { x = x.copy(level = it) }
        }
        val c = preview
        if (c == null) Muted("选择合规后，这里会显示生命、护甲等数值。")
        else {
            Terms(listOf("生命 ${c.derived.hpMax}") + RpgRules.summary(c) + if (dnd) emptyList() else listOf("幸运 ${c.luck}"))
            Muted(c.rpg!!.resources.joinToString("；") { "${it.name} ${it.max}" })
        }
    }

    @Composable
    private fun DndStats() = Panel("属性") {
        Segments(listOf("array" to "标准数列", "roll" to "掷骰", "buy" to "购点"), method) {
            method = it
            pool = if (it == "roll") RpgChargen.rollScores() else def.scores
            x = x.copy(stats = fresh().stats)
        }
        Muted(if (method == "buy") "共 27 点，8 分不花点数，15 分花 9 点。已花 ${cost() ?: "—"} 点。" else "把 ${pool.joinToString("、")} 分给六项属性，选一个值时会与原来持有它的属性对调。")
        val last = preview?.rpg?.stats
        Grid(def.stats, 92.dp) { k ->
            val v = x.stats.getValue(k)
            StatBox(k, last?.getValue(k)?.let { "最终 $it（${RpgRules.signed(RpgRules.mod(it))}）" } ?: " ") {
                if (method == "buy") NumBox(k, v, Modifier.fillMaxWidth(), 8..15) { x = x.copy(stats = x.stats + (k to it)) }
                else ChipPick(k, pool.distinct().map { "$it" to "$it" }, "$v") { s ->
                    val n = s.toInt()
                    if (n != v) x = x.copy(stats = x.stats + (def.stats.first { it != k && x.stats[it] == n } to v) + (k to n))
                }
            }
        }
        if (method == "roll") PlainBtn("重新掷骰", icon = Icons.Dice) {
            pool = RpgChargen.rollScores()
            x = x.copy(stats = fresh().stats)
        }
        Muted("最终值包含种族加值，以及等级带来的属性提升（自动加在职业的优先属性上，可在保存后调整）。")
    }

    @Composable
    private fun CpStats() = Panel("属性", right = { Strong("${x.stats.values.sum()} / ${def.statPoints}") }) {
        Muted("把 ${def.statPoints} 点分给十项属性，每项 ${def.statMin}–${def.statMax}。")
        Grid(def.stats, 76.dp) { k -> StatBox(k) { NumBox(k, x.stats.getValue(k), Modifier.fillMaxWidth(), 0..99) { x = x.copy(stats = x.stats + (k to it)) } } }
    }

    @Composable
    private fun DndSkills(job: RpgClass, origin: RpgOrigin) = Panel("熟练技能", right = { Strong("${x.skills.size} / ${RpgChargen.skillPicks(x)}") }) {
        Muted(
            "※ 为${job.name}可选的技能。${if (origin.freeSkills > 0) "${origin.name}另有 ${origin.freeSkills} 项不限。" else ""}" +
                if (origin.skills.isEmpty()) "" else "${origin.name}自带${origin.skills.joinToString("、")}。",
        )
        Buttons {
            for (k in def.skills.keys) if (k !in origin.skills && (origin.freeSkills > 0 || k in job.skills)) {
                val on = k in x.skills
                FilterChip(on, { x = x.copy(skills = if (on) x.skills - k else x.skills + (k to 1)) }, { Text(if (k in job.skills) "$k ※" else k) })
            }
        }
    }

    private fun LazyListScope.cpSkills(job: RpgClass) {
        // 滚动时始终能看到剩余点数
        stickyHeader("left") { Tile(color = MaterialTheme.colorScheme.secondaryContainer) { Strong("技能点 ${RpgChargen.skillCost(system, x.skills)} / ${def.skillPoints}") } }
        item("skill-hint") {
            Muted("正好用完 ${def.skillPoints} 点，每项最高 ${def.skillMax}，标 ×2 的花费加倍。※ 为职业常用技能。${def.required.joinToString("、")}至少为 2。右侧为加上属性后的数值。")
        }
        item("skill-find") { Field("查找技能", search, max = 40) { search = it } }
        items(skillNames.filter { search.trim() in it }, { "k-$it" }) { k ->
            val s = def.skills.getValue(k.substringBefore(':'))
            val level = x.skills[k] ?: 0
            Tile(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("$k${if (s.cost > 1) " ×2" else ""}${if (k in job.skills) " ※" else ""}", Modifier.weight(1f), fontWeight = if (k in job.skills) FontWeight.SemiBold else null)
                    Muted(s.stat)
                    NumBox(k, level, Modifier.width(60.dp), 0..def.skillMax) { x = x.copy(skills = if (it > 0) x.skills + (k to it) else x.skills - k) }
                    Text("${(x.stats[s.stat] ?: 0) + level}", Modifier.width(28.dp), fontWeight = FontWeight.SemiBold, textAlign = TextAlign.End)
                }
            }
        }
    }

    @Composable
    private fun Gear() = Panel("装备") {
        Buttons {
            for (w in def.weapons) {
                val on = w.name in x.weapons
                FilterChip(on, { x = x.copy(weapons = if (on) x.weapons - w.name else x.weapons + w.name) }, { Text("${w.name} ${w.damage}") })
            }
        }
        Pick("护甲", def.armors.map { it.name to if (it.value > 0) "${it.name}（${it.value}）" else it.name }, x.armor) { x = x.copy(armor = it) }
        if (dnd) CheckRow("盾牌（护甲等级 +2）", x.shield, Modifier.fillMaxWidth()) { x = x.copy(shield = it) }
    }
}
