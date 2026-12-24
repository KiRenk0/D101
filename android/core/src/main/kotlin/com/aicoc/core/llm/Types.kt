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
    /** 密钥本身只存在系统安全存储里 */
    val hasKey: Boolean = false,
) {
    val secretId: String get() = "llm-$id"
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
data class UserMessage(val content: String) : ChatMessage
data class AssistantMessage(val content: String, val toolCalls: List<ToolCall> = emptyList(), val native: NativeContent? = null) : ChatMessage
data class ToolMessage(val callId: String, val name: String, val content: String, val isError: Boolean = false) : ChatMessage

/** 接口要求原样带回的内容（思考块、签名等），仅对同一接口同一模型有效。 */
data class NativeContent(val kind: ProviderKind, val model: String, val data: JsonElement)

data class ChatRequest(val system: String, val messages: List<ChatMessage>, val tools: List<ToolDef> = emptyList())

enum class StopReason { End, Tool, Length, Refusal }
data class ChatResult(val text: String, val toolCalls: List<ToolCall> = emptyList(), val stop: StopReason = StopReason.End, val native: NativeContent? = null)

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
