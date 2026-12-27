package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.aicoc.core.Character
import com.aicoc.core.Persona
import com.aicoc.core.CocException
import com.aicoc.core.RestKind
import com.aicoc.core.RpgChargen
import com.aicoc.core.RpgResource
import com.aicoc.core.RpgRules
import com.aicoc.core.RpgSheet
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.Weapon

interface CardEditor {
    val dirty: Boolean

    /** 检查并返回结果，不合要求时抛出 CocException。 */
    fun result(): Character
    fun saved(r: Character)
    fun LazyListScope.view()
}

fun cardEditor(app: AppModel, c: Character): CardEditor = if (c.rpg == null) CharacterEditor(app, c) else RpgEditor(app, c)

fun lines(text: String): List<String> = text.split('\n').map { it.trim() }.filter { it.isNotEmpty() }

/** D&D、赛博朋克和通用规则的角色卡编辑器。 */
class RpgEditor(private val app: AppModel, character: Character) : CardEditor {
    private val system = character.system
    private val def = RpgSystem.of(system)
    private val dnd = system == RuleSystem.Dnd5e
    private val cp = system == RuleSystem.Cpred
    private val free = system == RuleSystem.Custom
    private var saved by mutableStateOf(character)
    private var c by mutableStateOf(character)
    private var items by mutableStateOf(character.items.joinToString("\n"))
    private var filter by mutableStateOf("")
    private var statName by mutableStateOf("")
    private var skillName by mutableStateOf("")

    /** 学过的在前，手动添加的插到最前；编辑时顺序不变 */
    private var names by mutableStateOf(character.rpg!!.skills.let { mine -> (def.skills.keys + mine.keys).distinct().sortedByDescending { mine[it] ?: 0 } })

    private val r: RpgSheet get() = c.rpg!!
    private fun sheet(change: (RpgSheet) -> RpgSheet) {
        c = c.copy(rpg = change(r))
    }

    override val dirty get() = c != saved || items != saved.items.joinToString("\n")

    override fun result(): Character {
        val name = c.name.trim().ifEmpty { throw CocException("请填写姓名") }
        if (c.hp > c.derived.hpMax) throw CocException("当前生命不能超过上限")
        return c.copy(name = name).withItems(lines(items)).validated()
    }

    override fun saved(r: Character) {
        c = r
        saved = r
        items = r.items.joinToString("\n")
    }

    override fun LazyListScope.view() {
        item("basics") { Basics() }
        if (free) item("stats") { Pairs("属性", "属性名", r.stats, statName, { statName = it }) { m -> sheet { it.copy(stats = m) } } }
        else item("stats") { Stats() }
        item("state") { State() }
        if (free) item("skills") { Pairs("技能", "技能名", r.skills, skillName, { skillName = it }) { m -> sheet { it.copy(skills = m) } } }
        else {
            item("skill-head") { SkillHead() }
            items(names.filter { filter.trim() in it }, { "skill-$it" }) { Skill(it) }
        }
        item("weapons") {
            when {
                dnd -> WeaponList(c.weapons, Weapon("新武器", "力量", "1D8"), "攻击属性", "技能栏写攻击所用的属性：力量、敏捷，或“灵巧”取较高的一项；魔法武器写“力量+1”。伤害只写骰子，属性加值会自动加上。") { c = c.copy(weapons = it) }
                cp -> WeaponList(c.weapons, Weapon("新武器", "手枪", "3D6"), "技能", "技能栏写攻击所用的技能，精良武器可以写“手枪+1”。") { c = c.copy(weapons = it) }
                else -> WeaponList(c.weapons, Weapon("新武器", "", "1D6"), "技能或属性", "伤害写成骰子，如 1D8+2。") { c = c.copy(weapons = it) }
            }
        }
        item("resources") { Resources() }
        item("story") {
            StoryPanel(c, items, { items = it }, { c = it }) {
                Field(if (dnd) "能力、专长与法术" else if (cp) "义体、装备与人脉" else "能力与特性", r.features, hint = "AI 主持时会读到这里，写清效果会更准确。", max = 20000, lines = 4, story = true) { v -> sheet { it.copy(features = v) } }
            }
        }
    }

    @Composable
    private fun Basics() = Panel("基本信息", right = if (!dnd) null else ({
        Btn("升一级") {
            val (next, note) = RpgChargen.levelUp(c)
            c = next
            app.say(note)
        }
    })) {
        Muted("规则：${RpgSystem.label(system)}")
        FacePick(app, c) { c = c.copy(avatar = it) }
        Field("姓名", c.name, max = 60) { c = c.copy(name = it) }
        Field(def.className, c.occupation, max = 60) { c = c.copy(occupation = it) }
        Field(def.originName, r.origin, max = 60) { v -> sheet { it.copy(origin = v) } }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(def.levelName)
            NumBox(def.levelName, r.level, Modifier.width(72.dp), 0..99) { v -> sheet { it.copy(level = v) } }
            Text("年龄")
            NumBox("年龄", c.age, Modifier.width(72.dp), 1..999) { c = c.copy(age = it) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Field("性别", c.gender, Modifier.weight(1f), max = 20) { c = c.copy(gender = it) }
            Field("玩家", c.playerName, Modifier.weight(1f), max = 60) { c = c.copy(playerName = it) }
        }
    }

    @Composable
    private fun Stats() = Panel("属性") {
        Grid(def.stats, 76.dp) { k ->
            val v = r.stats[k] ?: 0
            StatBox(k, if (dnd) RpgRules.signed(RpgRules.mod(v)) else null) { NumBox(k, v, Modifier.fillMaxWidth(), 0..if (dnd) 30 else 20) { n -> sheet { it.copy(stats = it.stats + (k to n)) } } }
        }
        if (dnd) {
            Strong("熟练的豁免")
            Buttons {
                for (k in def.stats) {
                    val on = k in r.saves
                    FilterChip(on, { sheet { it.copy(saves = if (on) it.saves - k else it.saves + k) } }, { Text("${k}豁免") })
                }
            }
        }
    }

    private class Cell(val label: String, val value: Int, val min: Int = 0, val set: (Int) -> Unit)

    @Composable
    private fun State() = Panel("状态") {
        val cells = listOfNotNull(
            Cell("当前生命", c.hp) { c = c.copy(hp = it) },
            Cell("生命上限", c.derived.hpMax, 1) { c = c.copy(hpMax = it) },
            Cell(if (dnd) "护甲等级" else if (cp) "躯干护甲" else "护甲", r.armor) { v -> sheet { it.copy(armor = v) } },
            if (cp) Cell("头部护甲", r.headArmor) { v -> sheet { it.copy(headArmor = v) } } else null,
            if (cp) Cell("当前幸运", c.luck) { c = c.copy(luck = it) } else null,
        )
        Grid(cells, 92.dp) { x -> StatBox(x.label) { NumBox(x.label, x.value, Modifier.fillMaxWidth(), x.min..999) { x.set(it) } } }
        val more = RpgRules.summary(c)
        if (more.isNotEmpty()) Muted(more.joinToString("　"))
    }

    /** 通用规则的属性与技能：名称和数值都可以自己定。 */
    @Composable
    private fun Pairs(title: String, label: String, all: Map<String, Int>, name: String, onName: (String) -> Unit, set: (Map<String, Int>) -> Unit) = Panel(title) {
        if (all.isEmpty()) Muted("还没有$title。")
        for ((k, v) in all) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(k, Modifier.weight(1f))
            NumBox(k, v, Modifier.width(80.dp), -999..999) { set(all + (k to it)) }
            IconBtn(Icons.Delete, "删除$k") { set(all - k) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Field(label, name, Modifier.weight(1f), max = 40, onChange = onName)
            PlainBtn("添加$title", enabled = name.isNotBlank()) {
                val n = RpgRules.canonical(system, name)
                if (n.isNotEmpty() && n !in all) set(all + (n to 0))
                onName("")
            }
        }
    }

    // ---------- 技能 ----------

    private fun skill(k: String, v: Int) = sheet { it.copy(skills = if (v == 0 && k in def.skills) it.skills - k else it.skills + (k to v)) }

    @Composable
    private fun SkillHead() = Panel("技能") {
        Field("查找技能", filter, max = 40) { filter = it }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Field(if (dnd) "添加其他熟练项" else "添加专精", skillName, Modifier.weight(1f), placeholder = if (dnd) "如 盗贼工具" else "如 语言:日语", max = 40) { skillName = it }
            PlainBtn("添加", enabled = skillName.isNotBlank()) {
                val k = RpgRules.canonical(system, skillName)
                if (k.isNotEmpty() && k !in names) {
                    skill(k, 1)
                    names = listOf(k) + names
                }
                skillName = ""
            }
        }
    }

    @Composable
    private fun Skill(k: String) = Tile(color = MaterialTheme.colorScheme.surfaceContainerLow) {
        val stat = def.skills[k.substringBefore(':')]?.stat.orEmpty()
        val v = r.skills[k] ?: 0
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(k, Modifier.weight(1f), fontWeight = if (v > 0) FontWeight.SemiBold else null)
            Muted(stat)
            if (dnd) ChipPick(k, listOf("0" to "未熟练", "1" to "熟练", "2" to "专精"), "${v.coerceIn(0, 2)}") { skill(k, it.toInt()) }
            else NumBox(k, v, Modifier.width(60.dp), 0..20) { skill(k, it) }
            val total = if (stat.isEmpty() && k !in r.skills) "" else RpgRules.resolve(c, k).modifier.let { if (dnd) RpgRules.signed(it) else "$it" }
            Text(total, Modifier.width(32.dp), fontWeight = FontWeight.SemiBold, textAlign = TextAlign.End)
        }
    }

    // ---------- 资源 ----------

    @Composable
    private fun Resources() = Panel("资源", right = {
        PlainBtn("添加资源", icon = Icons.Add, enabled = r.resources.size < 50) {
            val name = generateSequence(1) { it + 1 }.map { if (it == 1) "新资源" else "新资源 $it" }.first { n -> r.resources.none { it.name == n } }
            sheet { it.copy(resources = it.resources + RpgResource(name, 1, 1, RestKind.Long)) }
        }
    }) {
        if (r.resources.isEmpty()) Muted("没有资源。法术位、法力、人性等都可以记在这里。")
        r.resources.forEachIndexed { i, x ->
            fun edit(n: RpgResource) = sheet { it.copy(resources = it.resources.mapIndexed { j, old -> if (i == j) n else old }) }
            Tile {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Field("名称", x.name, Modifier.weight(1f), max = 40) { edit(x.copy(name = it)) }
                    IconBtn(Icons.Delete, "删除${x.name}") { sheet { it.copy(resources = it.resources.filterIndexed { j, _ -> j != i }) } }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    NumBox("${x.name}当前", x.cur, Modifier.width(68.dp), 0..9999) { edit(x.copy(cur = it)) }
                    Text("/")
                    NumBox("${x.name}上限", x.max, Modifier.width(68.dp), 0..9999) { edit(x.copy(max = it)) }
                    ChipPick("${x.name}恢复方式", listOf(RestKind.None.name to "不自动恢复", RestKind.Short.name to "短休恢复", RestKind.Long.name to "长休恢复"), x.rest.name) { edit(x.copy(rest = RestKind.valueOf(it))) }
                }
            }
        }
    }
}

// ---------- 两种编辑器共用 ----------

@Composable
fun FacePick(app: AppModel, c: Character, onChange: (String?) -> Unit) = Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
    Avatar(c, 72.dp)
    Buttons {
        Btn("更换头像") { app.pickFiles(mime = "image/*").firstOrNull()?.let { f -> onChange(io { makeAvatar(f.data) }) } }
        if (c.avatar != null) PlainBtn("移除", Look.Text) { onChange(null) }
    }
}

@Composable
fun WeaponList(all: List<Weapon>, fresh: Weapon, skill: String, hint: String, set: (List<Weapon>) -> Unit) =
    Panel("武器", right = { PlainBtn("添加武器", icon = Icons.Add, enabled = all.size < 30) { set(all + fresh) } }) {
        all.forEachIndexed { i, w ->
            fun edit(n: Weapon) = set(all.mapIndexed { j, x -> if (i == j) n else x })
            Tile {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Field("名称", w.name, Modifier.weight(1f), max = 60) { edit(w.copy(name = it)) }
                    IconBtn(Icons.Delete, "删除${w.name}") { set(all.filterIndexed { j, _ -> j != i }) }
                }
                Field(skill, w.skill, max = 40) { edit(w.copy(skill = it)) }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Field("伤害", w.damage, Modifier.weight(1f), max = 60) { edit(w.copy(damage = it)) }
                    Field("射程", w.range, Modifier.weight(1f), max = 30) { edit(w.copy(range = it)) }
                }
            }
        }
        Muted(hint)
    }

@Composable
fun StoryPanel(c: Character, items: String, onItems: (String) -> Unit, set: (Character) -> Unit, first: @Composable () -> Unit = {}) = Panel("物品与背景") {
    first()
    Field("随身物品", items, hint = "每行一件，数量写作“绷带×3”。分类、重量和容器在“背包”里整理。", max = 20000, lines = 3, onChange = onItems)
    Field("现金与资产", c.cash) { set(c.copy(cash = it)) }
    Field("背景故事", c.backstory, max = 20000, lines = 6, story = true) { set(c.copy(backstory = it)) }
    Strong("立场")
    Muted("可以不填，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。")
    val p = c.persona ?: Persona()
    fun put(next: Persona) = set(c.copy(persona = next.takeIf { !it.empty }))
    Field("在意的事", p.cares, placeholder = "例如：失踪的妹妹", max = Persona.MAX) { put(p.copy(cares = it)) }
    Field("底线", p.line, placeholder = "例如：不伤害病人", max = Persona.MAX) { put(p.copy(line = it)) }
    Field("说话习惯", p.voice, placeholder = "例如：紧张时会讲冷笑话", max = Persona.MAX) { put(p.copy(voice = it)) }
    Field("心事", p.want, placeholder = "例如：想找回父亲的怀表", max = Persona.MAX) { put(p.copy(want = it)) }
}
