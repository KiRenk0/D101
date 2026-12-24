package com.aicoc.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Coc7 用原有的角色卡字段；其余规则用 Character.rpg */
@Serializable
enum class RuleSystem {
    @SerialName("coc7") Coc7,
    @SerialName("dnd5e") Dnd5e,
    @SerialName("cpred") Cpred,
    @SerialName("custom") Custom,
}

@Serializable
enum class RestKind {
    @SerialName("none") None,
    @SerialName("short") Short,
    @SerialName("long") Long,
}

/** 法术位、职业资源、人性等有上限的数值 */
@Serializable
data class RpgResource(val name: String, val cur: Int = 0, val max: Int = 0, val rest: RestKind = RestKind.None)

/** 非 COC 规则的角色数据。属性与技能直接以中文名为键。 */
@Serializable
data class RpgSheet(
    val origin: String = "",
    val level: Int = 1,
    val stats: Map<String, Int> = emptyMap(),
    /** D&D：1 熟练、2 专精；赛博朋克：技能等级；通用：数值 */
    val skills: Map<String, Int> = emptyMap(),
    /** D&D 熟练的豁免 */
    val saves: List<String> = emptyList(),
    /** D&D：护甲等级；赛博朋克：躯干护甲值 */
    val armor: Int = 0,
    val headArmor: Int = 0,
    val resources: List<RpgResource> = emptyList(),
    /** 法术、专长、义体、职业能力等自由文字 */
    val features: String = "",
) {
    internal fun valid(): Boolean {
        fun num(v: Int) = v in -999..999
        fun map(m: Map<String, Int>) = m.size <= 300 && m.all { it.key.length in 1..60 && num(it.value) }
        return origin.length <= 60 && level in 0..99 && map(stats) && map(skills) && saves.size <= 30 && saves.all { it.length <= 30 } && num(armor) && num(headArmor) &&
            resources.size <= 50 && resources.all { it.name.length in 1..40 && it.cur in 0..9999 && it.max in 0..9999 } && features.length <= 20000
    }
}

/** 局内状态中 COC 没有的部分 */
@Serializable
data class RpgState(
    val resources: Map<String, Int> = emptyMap(),
    val tempHp: Int = 0,
    /** D&D 为死亡豁免失败次数；赛博朋克为死亡豁免累计减值 */
    val deathFails: Int = 0,
    val deathSuccesses: Int = 0,
    /** 赛博朋克护甲被打掉的点数 */
    val armorLost: Int = 0,
    val headArmorLost: Int = 0,
)

@Serializable
enum class Compare {
    @SerialName("ge") Ge,
    @SerialName("gt") Gt,
    @SerialName("le") Le,
    @SerialName("lt") Lt,
}

@Serializable
enum class Outcome {
    @SerialName("none") None,
    @SerialName("fumble") Fumble,
    @SerialName("fail") Fail,
    @SerialName("success") Success,
    @SerialName("critical") Critical,
}

/**
 * @param dice 检定骰，如 1D20
 * @param rolls 依次掷出的点数。优势劣势为两颗；赛博朋克掷出 10 或 1 时有第二颗
 * @param kept 计入总值的骰点
 * @param parts 加值的来源，如“敏捷+3 熟练+2”
 * @param mode 1 优势，-1 劣势
 */
@Serializable
data class TestResult(
    val dice: String, val rolls: List<Int>, val kept: Int, val modifier: Int, val parts: String, val total: Int,
    val target: Int? = null, val compare: Compare = Compare.Ge, val outcome: Outcome = Outcome.None, val mode: Int = 0,
) {
    val success: Boolean get() = outcome == Outcome.Success || outcome == Outcome.Critical
}

// ---------- 规则表 ----------

@Serializable
data class RpgSkill(val stat: String, val cost: Int = 1)

/**
 * @param steps [等级, 数量]，取不超过当前等级的最后一项
 * @param stat 数量等于该属性的调整值，至少 1
 */
@Serializable
data class ClassResource(val name: String, val rest: RestKind = RestKind.None, val steps: List<List<Int>>? = null, val from: Int = 1, val perLevel: Int = 0, val stat: String? = null)

@Serializable
data class RpgClass(
    val name: String,
    /** 赛博朋克的职业能力名 */
    val ability: String = "",
    val note: String = "",
    val hd: Int = 8,
    val saves: List<String> = emptyList(),
    /** 属性的推荐优先顺序 */
    val order: List<String> = emptyList(),
    val pick: Int = 0,
    val skills: List<String> = emptyList(),
    val weapons: List<String> = emptyList(),
    val armor: String = "无甲",
    val shield: Boolean = false,
    /** full、half 或 pact */
    val caster: String? = null,
    val castStat: String? = null,
    val unarmored: String? = null,
    val resources: List<ClassResource> = emptyList(),
    val asi: List<Int> = listOf(4, 8, 12, 16, 19),
)

/** @param free 另有几项属性各 +1，由程序加在优先属性上 */
@Serializable
data class RpgOrigin(
    val name: String, val bonus: Map<String, Int> = emptyMap(), val free: Int = 0, val freeSkills: Int = 0,
    val skills: List<String> = emptyList(), val speed: Int = 0, val hpPerLevel: Int = 0, val note: String = "",
)

@Serializable
data class RpgWeapon(val name: String, val skill: String, val damage: String, val range: String = "")

/** @param cap 敏捷加值上限；为空表示不限 */
@Serializable
data class RpgArmor(val name: String, val value: Int, val cap: Int? = null)

@Serializable
data class RpgSystem(
    val name: String,
    val short: String,
    val gm: String,
    val pc: String,
    val levelName: String,
    val className: String,
    val originName: String,
    val stats: List<String>,
    val skills: Map<String, RpgSkill>,
    val aliases: Map<String, String>,
    val classes: List<RpgClass>,
    val origins: List<RpgOrigin>,
    val weapons: List<RpgWeapon>,
    val armors: List<RpgArmor>,
    val scores: List<Int> = emptyList(),
    val slots: List<List<Int>> = emptyList(),
    val required: List<String> = emptyList(),
    val statPoints: Int = 0,
    val statMin: Int = 0,
    val statMax: Int = 0,
    val skillPoints: Int = 0,
    val skillMax: Int = 0,
) {
    fun job(name: String): RpgClass? = name.trim().let { n -> classes.find { it.name == n } }
    fun origin(name: String): RpgOrigin? = origins.find { it.name == name }

    companion object {
        private val all: Map<RuleSystem, RpgSystem> by lazy { json.decodeFromString(GameData.text("systems.json")) }

        /** COC 不在此表，规则见 Rules */
        fun of(s: RuleSystem): RpgSystem = all.getValue(s)
        fun label(s: RuleSystem): String = if (s == RuleSystem.Coc7) "克苏鲁的呼唤 第七版" else of(s).name
        fun shortLabel(s: RuleSystem): String = if (s == RuleSystem.Coc7) "COC7" else of(s).short
        fun pc(s: RuleSystem): String = if (s == RuleSystem.Coc7) "调查员" else of(s).pc
    }
}

/** 车卡时的选择。程序据此算出完整的角色卡。 */
@Serializable
data class RpgSpec(
    val system: RuleSystem = RuleSystem.Coc7,
    val name: String = "",
    @SerialName("class") val job: String = "",
    val origin: String = "",
    val level: Int = 1,
    /** D&D 为种族加值之前的数值 */
    val stats: Map<String, Int> = emptyMap(),
    /** D&D：选中的技能（值为 1）；赛博朋克：技能等级 */
    val skills: Map<String, Int> = emptyMap(),
    val weapons: List<String> = emptyList(),
    val armor: String = "",
    val shield: Boolean = false,
)
