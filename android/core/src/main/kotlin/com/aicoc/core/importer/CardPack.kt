package com.aicoc.core.importer

import com.aicoc.core.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive

/** 单张角色卡导出（JSON 规则包 & COC7 .st 文字）。 */
object CardPack {
    const val FORMAT = "aicoc-card"
    const val VERSION = 1

    private val pretty = Json(json) { prettyPrint = true }

    @Serializable
    private data class Payload(val format: String, val version: Int, val character: Character)

    fun matches(v: JsonElement): Boolean = (v as? JsonObject)?.get("format").let { it as? JsonPrimitive }?.takeIf { it.isString }?.content == FORMAT

    fun write(c: Character): ByteArray = pretty.encodeToString(Payload(FORMAT, VERSION, c.copy(settled = null))).toByteArray(Charsets.UTF_8)

    fun read(v: JsonElement): Character {
        if (!matches(v)) throw CocException("这不是单张角色卡文件")
        val obj = v as JsonObject
        val ver = (obj["version"] as? JsonPrimitive)?.intOrNull ?: throw CocException("不支持这个版本的角色卡文件")
        if (ver != VERSION) throw CocException("不支持这个版本的角色卡文件")
        val el = obj["character"] as? JsonObject ?: throw CocException("角色卡文件里缺少角色数据")
        return try {
            json.decodeFromString(Character.serializer(), el.toString()).copy(id = newId(), settled = null).validated()
        } catch (_: IllegalArgumentException) {
            throw CocException("角色卡数据已损坏")
        }
    }

    /** 导出为 COC7 常见的 .st 录入文字，可直接粘贴给骰娘或再次导入。 */
    fun toSt(c: Character): String {
        if (c.system != RuleSystem.Coc7) throw CocException("只有 COC7 角色卡支持导出 .st 文字")
        val sb = StringBuilder(".st ")
        if (c.name.length in 1..20 && c.name.none { it in '0'..'9' } && "--" !in c.name) {
            sb.append(c.name).append("--")
        }
        for (k in Attr.entries) sb.append(Rules.name(k)).append(c.attrs[k])
        sb.append("幸运").append(c.luck).append("生命").append(c.hp).append("魔法").append(c.mp).append("理智").append(c.san)
        for ((name, value) in c.skills.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })) {
            sb.append(name).append(value)
        }
        return sb.toString()
    }
}
