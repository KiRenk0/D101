package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class CardSource {
    @SerialName("manual") Manual,
    @SerialName("ai") Ai,
    @SerialName("xlsx") Xlsx,
    @SerialName("text") Text,
    @SerialName("tavern") Tavern,
    @SerialName("document") Document,
    @SerialName("sample") Sample,
}

@Serializable
enum class Sanity {
    @SerialName("ok") Ok,
    @SerialName("temporary") Temporary,
    @SerialName("indefinite") Indefinite,
    @SerialName("permanent") Permanent,
}

@Serializable
data class Weapon(
    val name: String = "",
    val skill: String = Skills.BRAWL,
    /** 伤害表达式，可写 DB，例如 1D3+DB */
    val damage: String = "",
    val range: String = "",
    val attacks: String = "1",
    val ammo: String = "",
    val malfunction: String = "",
)

@Serializable
data class Character(
    val id: String,
    val name: String,
    val playerName: String = "",
    val occupation: String = "",
    val age: Int = 25,
    val gender: String = "",
    val residence: String = "",
    val birthplace: String = "",
    val era: String = "1920s",
    val attrs: Attrs,
    val luck: Int = 50,
    /** 当前值；上限由属性推出，hpMax/mpMax 仅在卡上写明不同数值时覆盖 */
    val hp: Int = 0,
    val mp: Int = 0,
    val san: Int = 0,
    val hpMax: Int? = null,
    val mpMax: Int? = null,
    /** 只存与初始值不同的技能 */
    val skills: Map<String, Int> = emptyMap(),
    val weapons: List<Weapon> = emptyList(),
    val items: List<String> = emptyList(),
    val cash: String = "",
    val backstory: String = "",
    /** data: URL，限制体积以免拖慢联机 */
    val avatar: String? = null,
    val source: CardSource = CardSource.Manual,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val system: RuleSystem = RuleSystem.Coc7,
    /** COC 以外的规则必有；此时 attrs、mp、san 不使用 */
    val rpg: RpgSheet? = null,
) {
    val sanMax: Int get() = maxOf(0, 99 - (skills[Skills.MYTHOS] ?: 0))
    val derived: Derived
        get() = Rules.derive(attrs, age).let { it.copy(hpMax = hpMax ?: it.hpMax, mpMax = mpMax ?: it.mpMax, sanMax = sanMax) }

    /** 检查长度与取值。来自文件或网络的卡必须先过这里。 */
    fun validated(): Character {
        fun need(ok: Boolean, what: String) {
            if (!ok) throw CocException("角色卡的${what}不合要求")
        }
        fun score(v: Int?) = v == null || v in 0..999
        need(id.length in 1..100, "编号")
        need(name.length in 1..60, "姓名")
        need(playerName.length <= 60 && occupation.length <= 60 && gender.length <= 20 && residence.length <= 100 && birthplace.length <= 100 && era.length <= 30, "基本信息")
        need(age in 1..999, "年龄")
        need(Attr.entries.all { score(attrs[it]) }, "属性")
        need(score(luck) && score(hp) && score(mp) && score(san) && score(hpMax) && score(mpMax), "当前状态")
        need(skills.size <= 300 && skills.all { it.key.length in 1..60 && score(it.value) }, "技能")
        need(
            weapons.size <= 30 && weapons.all {
                it.name.length <= 60 && it.skill.length <= 40 && it.damage.length <= 60 && it.range.length <= 30 && it.attacks.length <= 20 && it.ammo.length <= 20 && it.malfunction.length <= 10
            },
            "武器",
        )
        need(items.size <= 100 && items.all { it.length <= 200 } && cash.length <= 200, "物品")
        need(backstory.length <= 20000, "背景")
        need(if (system == RuleSystem.Coc7) rpg == null else rpg != null && (hpMax ?: 0) > 0 && rpg.valid(), "规则数据")
        need((avatar?.length ?: 0) <= 400_000, "头像")
        return this
    }

    companion object {
        /** 按属性填好生命、魔法和理智的新卡。 */
        fun create(name: String, attrs: Attrs = Attrs(), age: Int = 25, skills: Map<String, Int> = emptyMap()): Character {
            val d = Rules.derive(attrs, age)
            val c = Character(id = newId(), name = name, attrs = attrs, age = age, skills = skills, hp = d.hpMax, mp = d.mpMax)
            return c.copy(san = minOf(d.sanStart, c.sanMax))
        }
    }
}

/** 局内状态。角色卡本身不在跑团中改动，结束时再由用户决定是否写回。 */
@Serializable
data class Status(
    val hp: Int,
    val mp: Int,
    val san: Int,
    val luck: Int,
    val majorWound: Boolean = false,
    val life: LifeState = LifeState.Ok,
    val sanity: Sanity = Sanity.Ok,
    val dayStartSan: Int = 0,
    val sanLostToday: Int = 0,
    val conditions: List<String> = emptyList(),
    /** 局内技能变化，如克苏鲁神话增长 */
    val skills: Map<String, Int> = emptyMap(),
    /** 本局成功使用过的技能，供幕后成长 */
    val ticked: List<String> = emptyList(),
    val items: List<String> = emptyList(),
    val rpg: RpgState? = null,
) {
    companion object {
        fun initial(c: Character) = Status(
            hp = c.hp, mp = c.mp, san = c.san, luck = c.luck, dayStartSan = c.san, items = c.items,
            majorWound = c.system == RuleSystem.Cpred && c.hp > 0 && c.hp * 2 < c.derived.hpMax,
            life = if (c.system != RuleSystem.Coc7 && c.hp == 0) LifeState.Unconscious else LifeState.Ok,
            rpg = c.rpg?.let { r -> RpgState(r.resources.associate { it.name to it.cur }) },
        )
    }
}

@Serializable
enum class ValueKind {
    @SerialName("attr") Attr,
    @SerialName("luck") Luck,
    @SerialName("san") San,
    @SerialName("skill") Skill,
}

@Serializable
data class Resolved(val name: String, val value: Int, val kind: ValueKind)

@Serializable
data class GrowthLine(val skill: String, val roll: Int, val before: Int, val after: Int)

@Serializable
data class Settlement(val character: Character, val lines: List<GrowthLine>, val sanGain: Int)

object Sheet {
    private val dbPattern = Regex("([+\\-])?$S*(?:DB|伤害加值)", RegexOption.IGNORE_CASE)

    /** 把“侦查”“力量”“幸运”等名称解析为当前数值。 */
    fun resolve(c: Character, raw: String, status: Status? = null): Resolved = when (val a = Skills.attrOf(raw)) {
        "LUCK" -> Resolved("幸运", status?.luck ?: c.luck, ValueKind.Luck)
        "SAN" -> Resolved("理智", status?.san ?: c.san, ValueKind.San)
        null -> Skills.normalize(raw).let { Resolved(it, status?.skills?.get(it) ?: c.skills[it] ?: Skills.base(it, c.attrs), ValueKind.Skill) }
        else -> Resolved(raw.trim(), c.attrs[Attr.valueOf(a)], ValueKind.Attr)
    }

    /** 把武器伤害中的 DB 换成实际加值。 */
    fun weaponDamage(c: Character, damage: String): String {
        val db = c.derived.db
        return dbPattern.replace(damage) { if (db == "0") "" else "${it.groupValues[1]}($db)" }.trim().ifEmpty { "0" }
    }

    /** 幕后成长：把局内状态写回角色卡，并对成功用过的技能做成长检定。 */
    fun settle(c: Character, s: Status, rng: Rng = Dice.crypto): Settlement {
        if (c.rpg != null) return Settlement(
            c.copy(
                hp = if (s.life == LifeState.Dead) 0 else minOf(c.derived.hpMax, maxOf(1, s.hp)), luck = if (c.system == RuleSystem.Cpred) c.rpg.stats["幸运"] ?: 0 else s.luck, items = s.items,
                rpg = c.rpg.copy(resources = c.rpg.resources.map { it.copy(cur = (s.rpg?.resources?.get(it.name) ?: it.cur).coerceIn(0, it.max)) }),
            ),
            emptyList(), 0,
        )
        val skills = LinkedHashMap(c.skills + s.skills)
        var sanGain = 0
        val lines = s.ticked.map { skill ->
            val before = resolve(c.copy(skills = skills), skill).value
            val r = Rules.improveSkill(before, rng)
            sanGain += r.sanGain
            if (r.gain > 0) skills[skill] = r.value
            GrowthLine(skill, r.roll, before, r.value)
        }
        val next = c.copy(skills = skills, items = s.items, luck = s.luck)
        val d = next.derived
        return Settlement(
            next.copy(
                hp = if (s.life == LifeState.Dead) 0 else minOf(d.hpMax, maxOf(1, s.hp)),
                mp = d.mpMax,
                san = minOf(next.sanMax, s.san + if (s.san > 0) sanGain else 0),
            ),
            lines, sanGain,
        )
    }
}
