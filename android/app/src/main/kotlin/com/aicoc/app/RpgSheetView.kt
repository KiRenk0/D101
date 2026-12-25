package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.aicoc.core.Character
import com.aicoc.core.Dice
import com.aicoc.core.LifeState
import com.aicoc.core.RpgRules
import com.aicoc.core.RpgState
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.Status
import com.aicoc.core.engine.Prompts
import com.aicoc.core.net.CheckExtra
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** COC 以外规则的角色栏内容，由 SheetPanel 调用。 */
class RpgSheetView(private val page: PlayScreen) {
    private var edge by mutableStateOf("0")
    private var luck by mutableIntStateOf(0)
    private var dice by mutableStateOf("1D20")
    private var low by mutableStateOf(false)

    /** 主动检定前的选择：D&D 选优势劣势，赛博朋克选花费幸运，通用规则选骰子。 */
    private fun ask(seat: Seat, name: String) = page.task {
        val system = seat.character!!.system
        val left = page.view.state.status.getValue(seat.id).luck
        edge = "0"
        luck = 0
        page.t.defaultCheck?.let {
            dice = it.dice ?: dice
            low = it.low
        }
        val ok = page.app.confirm("${name}检定", "通常由 KP 要求检定，主动检定的结果 KP 也会看到。", "发起检定") {
            when (system) {
                RuleSystem.Dnd5e -> Segments(listOf("0" to "普通", "1" to "优势", "-1" to "劣势"), edge) { edge = it }
                RuleSystem.Cpred -> if (left > 0) Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("花费幸运（剩余 $left）", Modifier.weight(1f))
                    NumBox("花费幸运", luck, range = 0..minOf(10, left)) { luck = it }
                }
                else -> {
                    Field("检定骰", dice, max = 40) { dice = it }
                    Segments(listOf("0" to "掷高", "1" to "掷低于数值"), if (low) "1" else "0") { low = it == "1" }
                }
            }
        }
        if (!ok) return@task
        val extra = when (system) {
            RuleSystem.Dnd5e -> CheckExtra(advantage = edge.toInt())
            RuleSystem.Cpred -> CheckExtra(luck = luck)
            else -> CheckExtra(dice = dice.also { Dice.range(it) }, low = low)
        }
        page.t.check(seat.id, name, extra)
    }

    private class Stat(val label: String, val value: String, val foot: String?, val roll: Boolean = false)

    fun top(list: LazyListScope, seat: Seat, c: Character, st: Status) = with(list) {
        val r = c.rpg!!
        val state = st.rpg ?: RpgState()
        item("stats") {
            val cells = buildList {
                add(Stat("生命", "${st.hp}", "/ ${c.derived.hpMax}${if (state.tempHp > 0) " +${state.tempHp}" else ""}"))
                when {
                    c.system == RuleSystem.Cpred -> {
                        add(Stat("躯干护甲", "${RpgRules.armorOf(c, st)}", "/ ${r.armor}"))
                        add(Stat("头部护甲", "${RpgRules.armorOf(c, st, true)}", "/ ${r.headArmor}"))
                    }
                    c.system == RuleSystem.Dnd5e -> add(Stat("护甲等级", "${r.armor}", " "))
                    r.armor != 0 -> add(Stat("护甲", "${r.armor}", " "))
                }
                for ((k, v) in r.stats) add(
                    when {
                        c.system == RuleSystem.Dnd5e -> Stat(k, "$v", RpgRules.signed(RpgRules.mod(v)), true)
                        // 幸运会花掉，显示剩余
                        c.system == RuleSystem.Cpred && k == "幸运" -> Stat(k, "${st.luck}", "/ $v")
                        else -> Stat(k, "$v", if (c.system == RuleSystem.Cpred) "检定" else null, true)
                    },
                )
            }
            Grid(cells, 72.dp) { x -> StatBox(x.label, x.foot, if (x.roll) ({ ask(seat, x.label) }) else null) { BigNum(x.value) } }
        }
        val more = listOf(RpgRules.summary(c).filterNot { it.startsWith("护甲") }.joinToString("　"), Prompts.flags(st).joinToString("、")).filter { it.isNotEmpty() }
        if (more.isNotEmpty()) item("derived") { Muted(more.joinToString("\n")) }
        if (r.resources.isNotEmpty()) item("resources") {
            Grid(r.resources, 140.dp) { x ->
                Tile {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(x.name, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                        Strong("${state.resources[x.name] ?: x.cur}/${x.max}")
                    }
                }
            }
        }
        val host = page.host
        if (st.life == LifeState.Dying && (c.system == RuleSystem.Dnd5e || c.system == RuleSystem.Cpred) && host != null && page.t.isKp)
            item("death") { Btn("死亡豁免", Look.Danger, busy = "等待掷骰…") { host.session.act("death_save", JsonObject(mapOf("character" to JsonPrimitive(seat.id)))) } }
    }

    fun bottom(list: LazyListScope, seat: Seat, c: Character, st: Status, q: String) = with(list) {
        val r = c.rpg!!
        val def = RpgSystem.of(c.system)
        val dnd = c.system == RuleSystem.Dnd5e
        val names = (r.skills.keys + (if (dnd || q.isNotEmpty()) def.skills.keys else emptySet()) + (if (dnd) def.stats.map { "${it}豁免" } else emptyList())).filter { q in it }
        val pins = page.t.pinnedSkills(c.id)
        items(names.map { RpgRules.resolve(c, it, st) }.sortedWith(compareBy({ it.name.endsWith("豁免") }, { -it.modifier })), { "s-${it.name}" }) { x ->
            val pinned = x.name in pins
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                Surface({ ask(seat, x.name) }, Modifier.weight(1f), shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceContainerLow) {
                    Row(Modifier.fillMaxWidth().padding(14.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                        Text(x.name, Modifier.weight(1f))
                        if (c.system != RuleSystem.Custom) Muted(x.parts)
                        Text(if (dnd) RpgRules.signed(x.modifier) else "${x.modifier}", fontWeight = FontWeight.SemiBold)
                    }
                }
                androidx.compose.material3.IconButton({ page.t.togglePin(c.id, x.name) }) {
                    androidx.compose.material3.Icon(Icons.Pin, if (pinned) "取消固定 ${x.name}" else "固定 ${x.name}", tint = if (pinned) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (q.isNotEmpty()) return@with
        item("note") { Muted(if (c.system == RuleSystem.Cpred) "点技能或属性可以检定。数值为属性加技能等级，没列出的技能等级为 0，可以搜索。" else "点技能或属性可以检定。") }
        if (c.weapons.isNotEmpty()) item("weapons") {
            Part("武器") {
                for (w in c.weapons) {
                    Text(w.name)
                    Muted(listOf(Prompts.weaponLine(c, w), w.range).filter { it.isNotEmpty() }.joinToString(" · "))
                }
            }
        }
        item("items") { Part("物品") { Text(st.items.joinToString("、").ifEmpty { "无" }) } }
        if (r.features.isNotEmpty()) item("features") { Part("能力与特性") { Story(r.features, style = MaterialTheme.typography.bodyMedium) } }
        if (c.backstory.isNotEmpty()) item("story") { Part("背景") { Story(c.backstory, style = MaterialTheme.typography.bodyMedium) } }
    }

    @Composable
    private fun Part(title: String, content: @Composable () -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Strong(title)
        content()
    }
}
