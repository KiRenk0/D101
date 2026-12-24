package com.aicoc.core.importer

import com.aicoc.core.CardSource
import com.aicoc.core.CocException
import com.aicoc.core.json
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import java.nio.ByteBuffer
import java.util.Base64

@Serializable
data class TavernCard(val draft: CardDraft, val lore: List<LoreEntry>)

/** 酒馆（SillyTavern）角色卡：PNG 内嵌数据或 JSON。 */
object Tavern {
    private val char = Regex("\\{\\{char\\}\\}|<BOT>", RegexOption.IGNORE_CASE)
    private val user = Regex("\\{\\{user\\}\\}|<USER>", RegexOption.IGNORE_CASE)

    fun isPng(b: ByteArray): Boolean = b.size > 8 && b[0] == 0x89.toByte() && b[1] == 0x50.toByte() && b[2] == 0x4e.toByte() && b[3] == 0x47.toByte()

    /** 读出 PNG 里的 chara / ccv3 文本块，优先较新的 ccv3。 */
    fun readPng(data: ByteArray): JsonElement {
        if (!isPng(data)) throw CocException("这不是 PNG 图片")
        val found = mutableMapOf<String, String>()
        val view = ByteBuffer.wrap(data)
        var p = 8L
        while (p + 12 <= data.size) {
            val at = p.toInt()
            val len = view.getInt(at).toLong() and 0xffffffffL
            if (p + 12 + len > data.size) break
            val type = String(data, at + 4, 4, Charsets.ISO_8859_1)
            val body = String(data, at + 8, len.toInt(), Charsets.ISO_8859_1)
            if (type == "tEXt" || type == "iTXt") {
                val key = body.substringBefore('\u0000').lowercase()
                if ('\u0000' in body && (key == "chara" || key == "ccv3")) {
                    var value = body.substringAfter('\u0000')
                    // iTXt：压缩标志、压缩方式、语言\0、译名\0
                    if (type == "iTXt" && value.length > 2) {
                        if (value[0] == '\u0001') throw CocException("这张角色卡使用了压缩数据，暂不支持；请在酒馆里导出为 JSON")
                        value = value.drop(2).substringAfter('\u0000').substringAfter('\u0000')
                    }
                    found[key] = value
                }
            }
            if (type == "IEND") break
            p += 12 + len
        }
        val raw = found["ccv3"] ?: found["chara"] ?: throw CocException("这张图片里没有角色卡数据")
        return try {
            json.parseToJsonElement(Base64.getDecoder().decode(raw.trim()).decodeToString())
        } catch (_: IllegalArgumentException) {
            // SerializationException 也是它的子类
            throw CocException("图片里的角色卡数据已损坏")
        }
    }

    private fun body(v: JsonElement) = v.get("data") ?: v

    fun isCard(v: JsonElement): Boolean {
        val c = body(v) as? JsonObject ?: return false
        return c.get("name").string() != null && listOf("description", "personality", "first_mes").any { it in c }
    }

    fun parse(v: JsonElement): TavernCard {
        if (!isCard(v)) throw CocException("JSON 不是可识别的酒馆角色卡")
        val c = body(v)
        val name = c.get("name").str().trim()
        fun text(key: String) = c.get(key).string().orEmpty().trim().replace(char) { name }.replace(user, "调查员")
        val d = CardDraft(CardSource.Tavern, name = name)
        d.backstory = listOf("" to "description", "【性格】" to "personality", "【处境】" to "scenario")
            .mapNotNull { (title, key) -> text(key).ifEmpty { null }?.let { title + it } }.joinToString("\n\n")
        d.warnings += "酒馆卡只有人设，没有 COC 数值；可以用“AI 补全数值”或手动填写"
        // 内嵌世界书为空或格式不对时，不影响导入人设
        val lore = c.get("character_book")?.takeIf(Lorebook::isLorebook)?.let(Lorebook::parse).orEmpty()
        return TavernCard(d, lore)
    }
}
