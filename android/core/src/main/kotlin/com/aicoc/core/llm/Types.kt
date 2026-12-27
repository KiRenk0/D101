package com.aicoc.core.llm

import com.aicoc.core.CocException
import com.aicoc.core.GameData
import com.aicoc.core.json
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

@Serializable
enum class ProviderKind {
    @SerialName("openai") Openai,
    @SerialName("anthropic") Anthropic,
    @SerialName("gemini") Gemini,
}

/** Native：接口原生工具调用；Json：在正文里用代码块表达，供不支持工具的模型使用 */
@Serializable
enum class ToolMode {
    @SerialName("native") Native,
    @SerialName("json") Json,
}

@Serializable
data class LlmProfile(
    val id: String,
    val name: String = "",
    val kind: ProviderKind = ProviderKind.Openai,
    val baseUrl: String = "",
    val model: String = "",
    /** 留空则不发送；部分新模型不接受此参数 */
    val temperature: Double? = null,
    val maxTokens: Int = 8000,
    val contextTokens: Int = 64000,
    val toolMode: ToolMode = ToolMode.Native,
    val thinking: ThinkingMode = ThinkingMode.Auto,
    val effort: Effort = Effort.Auto,
    /** 计费单价（每百万 token），留空表示不估算费用 */
    val priceInput: Double? = null,
    val priceCache: Double? = null,
    val priceOutput: Double? = null,
    val priceUnit: String = "¥",
    /** 密钥本身只存在系统安全存储里 */
    val hasKey: Boolean = false,
) {
    val secretId: String get() = "llm-$id"

    /** 按用户填写的单价估算一次或累计的费用；未填任何单价时返回 null。 */
    fun estimateCost(u: TokenUsage): Double? {
        if (priceInput == null && priceOutput == null && priceCache == null) return null
        val normalInput = maxOf(0, u.input - u.cacheRead)
        val cost = normalInput * (priceInput ?: 0.0) + u.cacheRead * (priceCache ?: priceInput ?: 0.0) + u.output * (priceOutput ?: 0.0)
        return cost / 1_000_000.0
    }
}

@Serializable
data class TokenUsage(val input: Int = 0, val output: Int = 0, val cacheRead: Int = 0, val cacheWrite: Int = 0) {
    val empty: Boolean get() = input == 0 && output == 0 && cacheRead == 0 && cacheWrite == 0
    fun add(other: TokenUsage?): TokenUsage = if (other == null) this else TokenUsage(input + other.input, output + other.output, cacheRead + other.cacheRead, cacheWrite + other.cacheWrite)

    companion object {
        val Zero = TokenUsage()
    }
}

@Serializable
data class Preset(val label: String, val kind: ProviderKind, val baseUrl: String, val local: Boolean = false) {
    companion object {
        val all: List<Preset> by lazy { json.decodeFromString(GameData.text("presets.json")) }
    }
}

interface SecretStore {
    fun set(id: String, value: String)
    fun delete(id: String)

    /** 没有保存过时返回 null */
    fun get(id: String): String?
}

@Serializable
data class ToolDef(val name: String, val description: String, val parameters: JsonObject)

/** @param error 参数不是合法 JSON 对象时的说明，回传给模型让它重试 */
data class ToolCall(val id: String, val name: String, val args: JsonObject, val error: String? = null)

sealed interface ChatMessage

/** @param images data: URL 形式的图片，排在文字前面 */
data class UserMessage(val content: String, val images: List<String> = emptyList()) : ChatMessage {
    /** 拆成类型和 base64；写法不对的忽略。 */
    internal val pictures: List<Pair<String, String>>
        get() = images.filter { it.startsWith("data:image/") && ";base64," in it }.map { it.substring(5, it.indexOf(";base64,")) to it.substringAfter(";base64,") }
}

data class AssistantMessage(val content: String, val toolCalls: List<ToolCall> = emptyList(), val native: NativeContent? = null) : ChatMessage
data class ToolMessage(val callId: String, val name: String, val content: String, val isError: Boolean = false) : ChatMessage

/** 接口要求原样带回的内容（思考块、签名等），仅对同一接口同一模型有效。 */
data class NativeContent(val kind: ProviderKind, val model: String, val data: JsonElement)

data class ChatRequest(val system: String, val messages: List<ChatMessage>, val tools: List<ToolDef> = emptyList())

enum class StopReason { End, Tool, Length, Refusal }
data class ChatResult(val text: String, val toolCalls: List<ToolCall> = emptyList(), val stop: StopReason = StopReason.End, val native: NativeContent? = null, val usage: TokenUsage? = null)

enum class LlmErrorKind { Auth, Rate, Network, Server, Request, NotFound, Aborted, Protocol }

class LlmException(val kind: LlmErrorKind, message: String) : CocException(message) {
    companion object {
        fun aborted() = LlmException(LlmErrorKind.Aborted, "已停止生成")
    }
}

private val hostOnly = Regex("https?://[^/]+", RegexOption.IGNORE_CASE)

internal fun parseArgs(raw: String): Pair<JsonObject, String?> {
    if (raw.isBlank()) return JsonObject(emptyMap()) to null
    val o = try {
        json.parseToJsonElement(raw) as? JsonObject
    } catch (_: IllegalArgumentException) {
        null
    }
    return if (o != null) o to null else JsonObject(emptyMap()) to "工具参数不是合法的 JSON 对象"
}

/** 去掉末尾斜杠；只填了域名时补上版本路径。 */
internal fun joinBase(baseUrl: String, version: String, path: String): String {
    val b = baseUrl.trim().trimEnd('/')
    return (if (hostOnly.matches(b)) "$b/$version" else b) + path
}
