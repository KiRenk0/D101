package com.aicoc.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive

/** 可以直接显示给用户的错误。 */
open class CocException(message: String) : Exception(message)

/** 与 Windows 端的存档和联机格式一致：写出默认值，省略 null。 */
val json = Json {
    encodeDefaults = true
    explicitNulls = false
    ignoreUnknownKeys = true
}

@Serializable
data class SkillChoice(val pick: Int, val from: List<String>)

@Serializable
data class Occupation(
    val name: String,
    val credit: List<Int>,
    /** 职业点 = 教育×edu + plus 中最高属性×2 */
    val edu: Int,
    val plus: List<Attr>? = null,
    /** 固定本职技能；“技艺:*”表示任一专精 */
    val skills: List<String>,
    val choices: List<SkillChoice>? = null,
    val free: Int,
)

@Serializable
data class PointBuyRule(val total: Int, val min: Int, val max: Int)

@Serializable
data class MadnessSymptom(val name: String, val desc: String)

@Serializable
data class RuleTables(
    val attrNames: Map<Attr, String>,
    val attrDice: Map<String, String>,
    val levelNames: Map<Level, String>,
    val difficultyNames: Map<Difficulty, String>,
    /** 值为数字，或 "DEX/2"、"EDU" */
    val skills: Map<String, JsonPrimitive>,
    val skillGroups: Map<String, Int>,
    val specialBase: Map<String, Int>,
    val aliases: Map<String, String>,
    val groupAliases: Map<String, String>,
    val attrAliases: Map<String, String>,
    val occupations: List<Occupation>,
    val pointBuy: PointBuyRule,
    val quickArray: List<Int>,
    val textFields: Map<String, String>,
    val storyFields: List<String>,
    val vitals: Map<String, String>,
    val madnessSymptoms: List<MadnessSymptom> = emptyList(),
)

/** 随程序内嵌的规则表。来源是 shared/data，两端共用。 */
object GameData {
    val rules: RuleTables by lazy { json.decodeFromString(text("rules.json")) }

    fun text(name: String): String =
        (GameData::class.java.getResourceAsStream("/aicoc/$name") ?: error("缺少内嵌数据 $name")).use { it.readBytes().decodeToString() }
}

/** 正则里的空白。JVM 的 \s 不含全角空格，而 Android 的包含，这里写明以保持一致。 */
internal const val WS = "\\s\\u00a0\\u3000\\ufeff"
internal const val S = "[$WS]"

internal fun cut(s: String?, max: Int): String = s.orEmpty().take(max)
fun newId(): String = java.util.UUID.randomUUID().toString()
