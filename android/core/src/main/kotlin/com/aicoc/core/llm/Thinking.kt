package com.aicoc.core.llm

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.net.URI

/** Auto：不发送任何参数，由模型自己决定 */
@Serializable
enum class ThinkingMode {
    @SerialName("auto") Auto,
    @SerialName("on") On,
    @SerialName("off") Off,
}

/** Auto：用模型默认强度。关闭思考时强度不起作用 */
@Serializable
enum class Effort(val label: String) {
    @SerialName("auto") Auto("默认"),
    @SerialName("low") Low("低"),
    @SerialName("medium") Medium("中"),
    @SerialName("high") High("高"),
    @SerialName("max") Max("最高"),
    ;

    internal val word get() = name.lowercase()
}

/**
 * @param fields 要并入请求的字段；Gemini 并入 generationConfig，其余并入最外层
 * @param note 设置无法原样生效时，给用户的说明
 */
@Serializable
data class ThinkingPlan(val fields: JsonObject, val note: String? = null)

/** 把思考开关和强度换成各家接口的写法。各家参数互不相同，按接口地址和模型名区分。 */
object Thinking {
    private const val ALWAYS_ON = "这个模型始终会思考，无法关闭。"
    private const val SWITCH_ONLY = "这个模型只能开关思考，强度不会生效。"
    private const val NONE = "这个模型没有思考功能，这里的设置不会生效。"
    private const val UNSURE = "按 OpenAI 的通用写法发送，能否生效取决于服务商。"

    private fun rx(s: String) = Regex(s, RegexOption.IGNORE_CASE)
    private val claude = rx("claude-(?:[a-z]+-)?(\\d{1,2})(?:[-.](\\d{1,2}))?(?!\\d)")
    private val gemini = rx("gemini-(\\d+)(?:\\.(\\d+))?")
    private val glm = rx("glm-(\\d+)(?:\\.(\\d+))?")
    private val qwen = rx("qwen(\\d+)(?:\\.(\\d+))?")

    fun plan(p: LlmProfile): ThinkingPlan {
        val effort = if (p.thinking == ThinkingMode.Off) Effort.Auto else p.effort
        if (p.thinking == ThinkingMode.Auto && effort == Effort.Auto) return ThinkingPlan(JsonObject(emptyMap()))
        return when (p.kind) {
            ProviderKind.Anthropic -> forClaude(p, effort)
            ProviderKind.Gemini -> forGemini(p, effort)
            ProviderKind.Openai -> forOpenAi(p, effort)
        }
    }

    /** 主版本 × 100 + 次版本；认不出时返回 null */
    private fun version(r: Regex, model: String): Int? = r.find(model)?.let { m -> m.groupValues[1].toInt() * 100 + (m.groupValues[2].toIntOrNull() ?: 0) }

    /** 用思考长度表示强度的接口。思考计入最大输出，至少给正文留四分之一。 */
    private fun budget(p: LlmProfile, e: Effort): Int {
        val want = when (e) {
            Effort.Low -> 1024
            Effort.High -> 16384
            Effort.Max -> 24576
            else -> 4096
        }
        return maxOf(1024, minOf(want, p.maxTokens * 3 / 4))
    }

    private fun obj(key: String, value: JsonElement) = JsonObject(mapOf(key to value))
    private fun obj(key: String, value: String) = obj(key, JsonPrimitive(value))
    private fun type(on: Boolean) = obj("type", if (on) "enabled" else "disabled")

    private fun forClaude(p: LlmProfile, e: Effort): ThinkingPlan {
        val version = version(claude, p.model)
        if (version != null && version < 307) return ThinkingPlan(JsonObject(emptyMap()), NONE)
        if (p.thinking == ThinkingMode.Off) return ThinkingPlan(obj("thinking", type(false)))
        // 4.6 起改为自适应思考，不再接受思考长度
        if (if (version != null) version >= 406 else p.model.contains("claude", true)) return ThinkingPlan(JsonObject(buildMap {
            if (p.thinking == ThinkingMode.On) put("thinking", obj("type", "adaptive"))
            if (e != Effort.Auto) put("output_config", obj("effort", e.word))
        }))
        return ThinkingPlan(JsonObject(buildMap {
            put("thinking", JsonObject(type(true) + ("budget_tokens" to JsonPrimitive(budget(p, e)))))
            // 思考长度必须小于最大输出
            if (p.maxTokens < 2048) put("max_tokens", JsonPrimitive(2048))
        }))
    }

    private fun forGemini(p: LlmProfile, e: Effort): ThinkingPlan {
        val version = version(gemini, p.model)
        if (version != null && version < 205) return ThinkingPlan(JsonObject(emptyMap()), NONE)
        val pro = p.model.contains("pro", true)
        val off = p.thinking == ThinkingMode.Off
        // 2.5 用思考长度，3 起用档位，两者不能同时发送
        val config = if (version == 205) obj("thinkingBudget", JsonPrimitive(if (off) (if (pro) 128 else 0) else if (e == Effort.Auto) -1 else budget(p, e)))
        else obj("thinkingLevel", if (off) (if (pro) "low" else "minimal") else if (e == Effort.Low || e == Effort.Medium) e.word else "high")
        return ThinkingPlan(obj("thinkingConfig", config), when {
            off && pro -> "这个模型不能完全关闭思考，会用最低强度。"
            version != 205 && e == Effort.Max -> "没有“最高”这一档，会按“高”发送。"
            else -> null
        })
    }

    private fun forOpenAi(p: LlmProfile, e: Effort): ThinkingPlan {
        val uri = try {
            URI(p.baseUrl.trim())
        } catch (_: java.net.URISyntaxException) {
            null
        }
        val host = uri?.host?.lowercase().orEmpty()
        val model = p.model.lowercase()
        val on = p.thinking == ThinkingMode.On
        val off = p.thinking == ThinkingMode.Off
        val fields = LinkedHashMap<String, JsonElement>()
        var note: String? = null

        // 服务商没有的档位取上一档，最高的一档之上则取最高档
        fun level(vararg has: Effort) {
            if (e == Effort.Auto) return
            val use = has.firstOrNull { it >= e } ?: has.last()
            fields["reasoning_effort"] = JsonPrimitive(use.word)
            if (use != e) note = "没有“${e.label}”这一档，会按“${use.label}”发送。"
        }

        fun length() {
            if (e != Effort.Auto) fields["thinking_budget"] = JsonPrimitive(budget(p, e))
        }

        fun typed() {
            if (on || off) fields["thinking"] = type(on)
        }

        fun enabled() {
            if (on || off) fields["enable_thinking"] = JsonPrimitive(on)
        }

        when {
            host.endsWith("deepseek.com") -> {
                typed()
                level(Effort.Low, Effort.High, Effort.Max)
            }
            "dashscope" in host || host.endsWith("aliyuncs.com") -> {
                enabled()
                // 千问 3.8 起改用档位
                if (model.startsWith("qw") && (version(qwen, model) ?: 0) < 308) length() else level(Effort.Low, Effort.Medium, Effort.High, Effort.Max)
            }
            "moonshot" in host || "kimi" in host -> {
                val k3 = "k3" in model
                val always = k3 || "thinking" in model || "k2.7-code" in model
                if (!always) typed() else if (off) note = ALWAYS_ON
                if (k3) level(Effort.Low, Effort.High, Effort.Max) else if (e != Effort.Auto) note = SWITCH_ONLY
            }
            host.endsWith("bigmodel.cn") || host.endsWith("z.ai") -> {
                val version = version(glm, model) ?: 0
                if (off && version >= 503) note = ALWAYS_ON else typed()
                if (version >= 502) level(Effort.Low, Effort.Medium, Effort.High, Effort.Max) else if (e != Effort.Auto) note = SWITCH_ONLY
            }
            "siliconflow" in host -> {
                enabled()
                if ("deepseek-v4" in model || "glm-5" in model) level(Effort.High, Effort.Max) else length()
            }
            host.endsWith("volces.com") -> {
                typed()
                level(Effort.Low, Effort.Medium, Effort.High)
            }
            host.endsWith("openrouter.ai") ->
                fields["reasoning"] = if (off) obj("effort", "none") else if (e == Effort.Auto) obj("enabled", JsonPrimitive(true)) else obj("effort", e.word)
            else -> {
                val openai = host.endsWith("openai.com")
                fields["reasoning_effort"] = JsonPrimitive(if (off) "none" else if (e == Effort.Auto) "medium" else if (e == Effort.Max && openai) "xhigh" else e.word)
                // Ollama 与 LM Studio 的默认端口，两者都支持这种写法
                if (!openai && uri?.port != 11434 && uri?.port != 1234) note = UNSURE
            }
        }
        return ThinkingPlan(JsonObject(fields), note)
    }
}
