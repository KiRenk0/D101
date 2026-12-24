package com.aicoc.core.importer

import com.aicoc.core.Attr
import com.aicoc.core.Attrs
import com.aicoc.core.CardSource
import com.aicoc.core.Character
import com.aicoc.core.GameData
import com.aicoc.core.Rules
import com.aicoc.core.Skills
import com.aicoc.core.Weapon
import com.aicoc.core.cut
import kotlinx.serialization.Serializable

/** 导入结果的草稿。先给用户核对，确认后才变成角色卡。 */
@Serializable
data class CardDraft(
    var source: CardSource,
    var name: String? = null,
    var playerName: String? = null,
    var occupation: String? = null,
    var age: Int? = null,
    var gender: String? = null,
    var residence: String? = null,
    var birthplace: String? = null,
    val attrs: MutableMap<Attr, Int> = linkedMapOf(),
    var luck: Int? = null,
    var hp: Int? = null,
    var hpMax: Int? = null,
    var mp: Int? = null,
    var mpMax: Int? = null,
    var san: Int? = null,
    val skills: MutableMap<String, Int> = linkedMapOf(),
    var weapons: List<Weapon> = emptyList(),
    var items: List<String> = emptyList(),
    var cash: String? = null,
    var backstory: String = "",
    var avatar: String? = null,
    /** 需要用户重点核对的事项 */
    val warnings: MutableList<String> = mutableListOf(),
)

/**
 * @param key 属性代码，或 hp、mp、san、luck、age
 * @param attr 为空表示是状态值
 * @param loose 灵感、知识等派生写法，不覆盖明确写出的属性
 */
internal data class Slot(val key: String, val attr: Attr?, val loose: Boolean)

object Drafts {
    private val t get() = GameData.rules
    private val looseName = Regex("灵感|知识|idea|know", RegexOption.IGNORE_CASE)

    fun missingAttrs(d: CardDraft): List<Attr> = Attr.entries.filter { it !in d.attrs }

    internal fun textField(label: String): String? = t.textFields[label.uppercase()] ?: t.textFields[label]

    /** 已有内容时不覆盖。 */
    internal fun setText(d: CardDraft, field: String, value: String) {
        when (field) {
            "name" -> d.name = d.name ?: value
            "playerName" -> d.playerName = d.playerName ?: value
            "occupation" -> d.occupation = d.occupation ?: value
            "gender" -> d.gender = d.gender ?: value
            "residence" -> d.residence = d.residence ?: value
            "birthplace" -> d.birthplace = d.birthplace ?: value
        }
    }

    internal fun slotOf(label: String): Slot? {
        val s = Skills.cleanLabel(label)
        t.vitals[s.uppercase()]?.let { return Slot(it, null, false) }
        return when (val a = Skills.attrOf(s)) {
            null -> null
            "LUCK" -> Slot("luck", null, false)
            "SAN" -> Slot("san", null, false)
            else -> Slot(a, Attr.valueOf(a), looseName.matches(s))
        }
    }

    /** 写入一个“名称 + 数值”。返回 false 表示不认识这个名称。 */
    fun put(d: CardDraft, label: String, value: Int, acceptUnknown: Boolean = false): Boolean {
        val slot = slotOf(label)
        if (slot?.attr != null) {
            if (!slot.loose || slot.attr !in d.attrs) d.attrs[slot.attr] = value
            return true
        }
        when (slot?.key) {
            "hp" -> d.hp = value
            "mp" -> d.mp = value
            "san" -> d.san = value
            "luck" -> d.luck = value
            "age" -> d.age = value
            else -> {
                val name = Skills.normalize(Skills.cleanLabel(label))
                if (!Skills.isKnown(name) && !acceptUnknown) return false
                d.skills[name] = value
            }
        }
        return true
    }

    fun toCharacter(d: CardDraft): Character {
        fun clamp(n: Int) = n.coerceIn(0, 999)
        val attrs = Attrs.of { clamp(d.attrs[it] ?: 50) }
        val skills = d.skills.mapValues { clamp(it.value) }.filter { (k, v) -> v != Skills.base(k, attrs) }
        val age = d.age?.takeIf { it >= 1 }?.let(::clamp) ?: 25
        val c = Character.create(d.name?.trim().orEmpty().ifEmpty { "未命名调查员" }.take(60), attrs, age, skills)
        val hpMax = d.hpMax?.let(::clamp)
        val mpMax = d.mpMax?.let(::clamp)
        return c.copy(
            source = d.source,
            playerName = cut(d.playerName, 60),
            occupation = cut(d.occupation, 60),
            gender = cut(d.gender, 20),
            residence = cut(d.residence, 100),
            birthplace = cut(d.birthplace, 100),
            weapons = d.weapons.take(30),
            items = d.items.take(100).map { it.take(200) },
            cash = cut(d.cash, 200),
            backstory = d.backstory.take(20000),
            avatar = d.avatar?.ifEmpty { null },
            luck = clamp(d.luck ?: c.luck),
            hpMax = hpMax,
            mpMax = mpMax,
            hp = clamp(d.hp ?: hpMax ?: c.hp),
            mp = clamp(d.mp ?: mpMax ?: c.mp),
            san = clamp(d.san ?: c.san),
        )
    }

    /** 汇总草稿中的疑点，供预览页显示。 */
    fun review(d: CardDraft): List<String> = buildList {
        addAll(d.warnings)
        val missing = missingAttrs(d)
        if (missing.isNotEmpty()) add("未识别到属性：${missing.joinToString("、") { Rules.name(it) }}（暂按 50 处理）")
        if (d.luck == null) add("未识别到幸运（暂按 50 处理）")
        if (d.name.isNullOrEmpty()) add("未识别到姓名")
        for (a in Attr.entries) {
            val v = d.attrs[a] ?: continue
            if (v in 1..18) add("${Rules.name(a)}为 $v，可能是第六版数值（第七版需 ×5）") else if (v > 99) add("${Rules.name(a)}为 $v，超出常人范围")
        }
        if (d.skills.isEmpty()) add("未识别到技能")
    }
}
