package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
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
import com.aicoc.core.Attr
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.Rules
import com.aicoc.core.Skills
import com.aicoc.core.Weapon
import java.text.Collator
import java.util.Locale

/** 角色卡编辑器，导入核对与日常修改共用。 */
class CharacterEditor(private val app: AppModel, character: Character) : CardEditor {
    private var saved by mutableStateOf(character)
    private var c by mutableStateOf(character)
    private var items by mutableStateOf(character.items.joinToString("\n"))
    private var filter by mutableStateOf("")
    private var extra by mutableStateOf("")

    /** 手动添加的排在最前，其余按拼音 */
    private var names by mutableStateOf((Skills.all + character.skills.keys).distinct().sortedWith(Collator.getInstance(Locale.CHINA)))

    override val dirty: Boolean get() = c != saved || items != saved.items.joinToString("\n")

    override fun result(): Character {
        val name = c.name.trim().ifEmpty { throw CocException("请填写姓名") }
        return c.copy(name = name).withItems(lines(items)).validated()
    }

    override fun saved(r: Character) {
        c = r
        saved = r
        items = r.items.joinToString("\n")
    }

    override fun LazyListScope.view() {
        item("basics") { Basics() }
        item("attrs") { Attributes() }
        item("skill-head") {
            Panel("技能") {
                Field("查找技能", filter, max = 40) { filter = it }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Field("添加专精", extra, Modifier.weight(1f), placeholder = "如 技艺:摄影", max = 40) { extra = it }
                    PlainBtn("添加", enabled = extra.isNotBlank()) {
                        val n = Skills.normalize(extra)
                        if (n !in names) {
                            c = c.copy(skills = c.skills + (n to skill(n)))
                            names = listOf(n) + names
                        }
                        extra = ""
                    }
                }
            }
        }
        items(names.filter { filter.trim() in it }.chunked(2), { "skill-${it[0]}" }) { pair ->
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
                if (windowWidth() < 600) androidx.compose.foundation.layout.Column(verticalArrangement = Arrangement.spacedBy(8.dp)) { for (n in pair) Skill(n, Modifier) }
                else {
                    for (n in pair) Skill(n, Modifier.weight(1f))
                    if (pair.size == 1) androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
                }
            }
        }
        item("weapons") { WeaponList(c.weapons, Weapon("新武器", damage = "1D3+DB"), "技能", "徒手格斗按 1D3+DB 计算，不用填写。") { c = c.copy(weapons = it) } }
        item("story") { StoryPanel(c, items, { items = it }, { c = it }) }
    }

    @Composable
    private fun Basics() = Panel("基本信息") {
        FacePick(app, c) { c = c.copy(avatar = it) }
        Field("姓名", c.name, max = 60) { c = c.copy(name = it) }
        Field("职业", c.occupation, max = 60) { c = c.copy(occupation = it) }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("年龄")
            NumBox("年龄", c.age, Modifier.width(80.dp), 1..999) { c = c.copy(age = it) }
            Field("性别", c.gender, Modifier.weight(1f), max = 20) { c = c.copy(gender = it) }
        }
        Fold("更多信息") {
            Field("住地", c.residence, max = 100) { c = c.copy(residence = it) }
            Field("故乡", c.birthplace, max = 100) { c = c.copy(birthplace = it) }
            Field("时代", c.era, max = 30) { c = c.copy(era = it) }
            Field("玩家", c.playerName, max = 60) { c = c.copy(playerName = it) }
        }
    }

    private class Cell(val label: String, val value: Int, val foot: String, val set: (Int) -> Unit)

    @Composable
    private fun Cells(cells: List<Cell>) = Grid(cells, 76.dp) { x -> StatBox(x.label, x.foot) { NumBox(x.label, x.value, Modifier.fillMaxWidth()) { x.set(it) } } }

    @Composable
    private fun Attributes() = Panel("属性") {
        val d = c.derived
        Cells(Attr.entries.map { a -> Cell(Rules.name(a), c.attrs[a], halfFifth(c.attrs[a])) { c = c.copy(attrs = c.attrs.with(a, it)) } } + Cell("幸运", c.luck, halfFifth(c.luck)) { c = c.copy(luck = it) })
        Strong("当前状态")
        Cells(
            listOf(
                Cell("生命", c.hp, "上限 ${d.hpMax}") { c = c.copy(hp = it) },
                Cell("理智", c.san, "上限 ${c.sanMax}") { c = c.copy(san = it) },
                Cell("魔法", c.mp, "上限 ${d.mpMax}") { c = c.copy(mp = it) },
            ),
        )
        Muted("移动 ${d.mov}　体格 ${d.build}　伤害加值 ${d.db}")
    }

    private fun skill(name: String) = c.skills[name] ?: Skills.base(name, c.attrs)

    private fun setSkill(name: String, value: Int) {
        if (skill(name) == value) return
        c = c.copy(skills = if (value == Skills.base(name, c.attrs) && name in Skills.all) c.skills - name else c.skills + (name to value))
    }

    @Composable
    private fun Skill(name: String, modifier: Modifier) = Tile(modifier, androidx.compose.material3.MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(name, Modifier.weight(1f), fontWeight = if (name in c.skills) FontWeight.SemiBold else null)
            NumBox(name, skill(name), Modifier.width(64.dp)) { setSkill(name, it) }
            Muted(halfFifth(skill(name)), Modifier.width(52.dp), TextAlign.End)
        }
    }
}
