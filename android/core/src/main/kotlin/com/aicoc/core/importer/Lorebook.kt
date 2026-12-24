package com.aicoc.core.importer

import com.aicoc.core.CocException
import com.aicoc.core.newId
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import java.util.Collections
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import kotlin.concurrent.thread

@Serializable
enum class LoreLogic {
    @SerialName("any") Any,
    @SerialName("all") All,
    @SerialName("notAny") NotAny,
    @SerialName("notAll") NotAll,
}

@Serializable
data class LoreEntry(
    val id: String,
    val title: String = "",
    val keys: List<String> = emptyList(),
    /** 次要关键词，与 logic 配合；为空则不限制 */
    val secondary: List<String> = emptyList(),
    val logic: LoreLogic = LoreLogic.Any,
    val content: String = "",
    /** 常驻：无需关键词 */
    val constant: Boolean = false,
    val enabled: Boolean = true,
    val order: Double = 100.0,
    val caseSensitive: Boolean = false,
)

// 宽松读取外来 JSON 的小工具，规则与 JavaScript 的 ?? 和真值判断一致。

/** 依次尝试多个字段，取第一个存在且不为 null 的。 */
internal fun JsonElement?.get(vararg keys: String): JsonElement? = (this as? JsonObject)?.let { o -> keys.firstNotNullOfOrNull { k -> o[k].takeUnless { it is JsonNull } } }

internal fun JsonElement?.truthy(): Boolean = when (this) {
    null, JsonNull -> false
    is JsonPrimitive -> if (isString) content.isNotEmpty() else booleanOrNull ?: (content.toDoubleOrNull() != 0.0)
    else -> true
}

internal fun JsonElement?.str(): String = when (this) {
    null -> ""
    is JsonPrimitive -> content
    else -> toString()
}

internal fun JsonElement?.string(): String? = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
internal fun JsonElement?.num(): Double? = if (this == null) null else (this as? JsonPrimitive)?.content?.toDoubleOrNull() ?: 0.0

object Lorebook {
    // 与 SillyTavern 的 selectiveLogic 编号一致
    private val logicCodes = listOf(LoreLogic.Any, LoreLogic.NotAll, LoreLogic.NotAny, LoreLogic.All)
    private val regexKey = Regex("/(.{1,200})/([a-z]*)", RegexOption.DOT_MATCHES_ALL)

    private fun entries(v: JsonElement): List<JsonElement> = when (val e = v.get("entries")) {
        is JsonArray -> e
        // 数字键按数值排序，与 JavaScript 的对象遍历顺序相同
        is JsonObject -> e.entries.sortedBy { it.key.toUIntOrNull()?.toLong() ?: Long.MAX_VALUE }.map { it.value }
        else -> emptyList()
    }

    fun isLorebook(v: JsonElement): Boolean = entries(v).let { all -> all.isNotEmpty() && all.all { it is JsonObject && "content" in it } }

    private fun words(e: JsonElement?): List<String> = when {
        e is JsonArray -> e.map { it.str() }
        e.string() != null -> e.string()!!.split(',', '，')
        else -> emptyList()
    }.map { it.trim() }.filter { it.isNotEmpty() }

    fun parse(v: JsonElement): List<LoreEntry> {
        if (!isLorebook(v)) throw CocException("JSON 不是可识别的世界书")
        return entries(v).mapIndexed { i, e ->
            val keys = words(e.get("key", "keys"))
            val logic = (e.get("selectiveLogic") ?: e.get("extensions").get("selectiveLogic")).num() ?: 0.0
            val selective = (e.get("selective") as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
            LoreEntry(
                id = newId(),
                title = (listOf("comment", "name").map { e.get(it) }.firstOrNull { it.truthy() }?.str() ?: keys.firstOrNull() ?: "词条 ${i + 1}").take(100),
                keys = keys,
                secondary = if (selective == false) emptyList() else words(e.get("keysecondary", "secondary_keys")),
                logic = if (logic % 1 == 0.0) logicCodes.getOrElse(logic.toInt()) { LoreLogic.Any } else LoreLogic.Any,
                content = e.get("content").str(),
                constant = e.get("constant").truthy(),
                enabled = if ("enabled" in (e as JsonObject)) e.get("enabled").truthy() else !e.get("disable").truthy(),
                order = e.get("order", "insertion_order").num() ?: 100.0,
                caseSensitive = e.get("caseSensitive", "case_sensitive").truthy(),
            )
        }
    }

    /** 太慢的外来正则，只试一次。 */
    private val slow: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())

    private fun regexHit(key: String, pattern: String, flags: String, text: String): Boolean {
        if (key in slow) return false
        val result = CompletableFuture<Boolean>()
        // 外来的正则可能写得很慢，放到单独线程并限时，以免卡住界面
        thread(isDaemon = true) {
            try {
                val o = buildSet {
                    if ('i' in flags) add(RegexOption.IGNORE_CASE)
                    if ('m' in flags) add(RegexOption.MULTILINE)
                    if ('s' in flags) add(RegexOption.DOT_MATCHES_ALL)
                }
                result.complete(Regex(pattern, o).containsMatchIn(text))
            } catch (e: Throwable) {
                result.completeExceptionally(e)
            }
        }
        return try {
            result.get(300, TimeUnit.MILLISECONDS)
        } catch (_: TimeoutException) {
            slow += key
            false
        } catch (_: ExecutionException) {
            slow += key
            false
        }
    }

    private fun hit(key: String, text: String, caseSensitive: Boolean): Boolean {
        val m = regexKey.matchEntire(key) ?: return text.contains(key, ignoreCase = !caseSensitive)
        return regexHit(key, m.groupValues[1], m.groupValues[2], text)
    }

    /** 返回被最近对话触发的词条，按 order 从高到低。 */
    fun trigger(entries: List<LoreEntry>, text: String): List<LoreEntry> = entries.filter { e ->
        if (!e.enabled || e.content.isBlank()) return@filter false
        if (e.constant) return@filter true
        if (e.keys.none { hit(it, text, e.caseSensitive) }) return@filter false
        if (e.secondary.isEmpty()) return@filter true
        val n = e.secondary.count { hit(it, text, e.caseSensitive) }
        when (e.logic) {
            LoreLogic.Any -> n > 0
            LoreLogic.All -> n == e.secondary.size
            LoreLogic.NotAny -> n == 0
            LoreLogic.NotAll -> n < e.secondary.size
        }
    }.sortedByDescending { it.order }
}
