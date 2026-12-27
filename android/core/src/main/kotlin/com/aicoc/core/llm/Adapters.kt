package com.aicoc.core.llm

import com.aicoc.core.importer.get
import com.aicoc.core.importer.num
import com.aicoc.core.importer.str
import com.aicoc.core.importer.string
import com.aicoc.core.importer.truthy
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.net.URLEncoder
import java.util.TreeMap

internal class WireRequest(val url: String, val headers: Map<String, String>, val body: JsonObject)

internal interface StreamReader {
    fun event(e: JsonElement)
    fun finish(): ChatResult
}

private const val BLANK = "（无内容）"

internal sealed class Adapter {
    /** @param key 没有密钥时为 null，此时不发送鉴权头 */
    abstract fun build(p: LlmProfile, key: String?, r: ChatRequest): WireRequest
    abstract fun reader(p: LlmProfile, onText: (String) -> Unit, onThinking: () -> Unit = {}): StreamReader

    protected fun reuse(n: NativeContent?, p: LlmProfile): JsonElement? = n?.takeIf { it.kind == p.kind && it.model == p.model }?.data

    /** 相邻同角色消息合并：并行工具的结果必须放在同一条 user 消息里。 */
    protected fun merge(items: List<Pair<String, List<JsonElement>>>, key: String): JsonArray {
        val out = mutableListOf<Pair<String, List<JsonElement>>>()
        for ((role, parts) in items) {
            if (out.lastOrNull()?.first == role) out[out.size - 1] = role to out.last().second + parts else out += role to parts
        }
        return JsonArray(out.map { (role, parts) ->
            buildJsonObject {
                put("role", role)
                put(key, JsonArray(parts))
            }
        })
    }

    companion object {
        fun of(kind: ProviderKind): Adapter = when (kind) {
            ProviderKind.Openai -> OpenAiAdapter
            ProviderKind.Anthropic -> AnthropicAdapter
            ProviderKind.Gemini -> GeminiAdapter
        }
    }
}

// ---------- OpenAI 兼容 ----------

internal object OpenAiAdapter : Adapter() {
    override fun build(p: LlmProfile, key: String?, r: ChatRequest): WireRequest {
        val raw = p.baseUrl.trim().trimEnd('/')
        val url = if (raw.endsWith("/chat/completions")) raw else joinBase(raw, "v1", "/chat/completions")
        val messages = buildJsonArray {
            fun say(role: String, content: String) = add(buildJsonObject {
                put("role", role)
                put("content", content)
            })
            if (r.system.isNotEmpty()) say("system", r.system)
            for (m in r.messages) when (m) {
                // 没有图片时仍发纯文字，有些兼容接口不认识数组写法
                is UserMessage -> if (m.pictures.isEmpty()) say("user", m.content) else add(buildJsonObject {
                    put("role", "user")
                    put("content", buildJsonArray {
                        for ((mime, data) in m.pictures) add(buildJsonObject {
                            put("type", "image_url")
                            put("image_url", buildJsonObject { put("url", "data:$mime;base64,$data") })
                        })
                        add(buildJsonObject {
                            put("type", "text")
                            put("text", m.content)
                        })
                    })
                })
                is ToolMessage -> add(buildJsonObject {
                    put("role", "tool")
                    put("tool_call_id", m.callId)
                    put("content", m.content)
                })
                is AssistantMessage -> add(buildJsonObject {
                    put("role", "assistant")
                    put("content", m.content)
                    if (m.toolCalls.isNotEmpty()) put("tool_calls", JsonArray(m.toolCalls.map { c ->
                        buildJsonObject {
                            put("id", c.id)
                            put("type", "function")
                            put("function", buildJsonObject {
                                put("name", c.name)
                                put("arguments", c.args.toString())
                            })
                        }
                    }))
                    // DeepSeek 等思考模型在工具往返中要求带回 reasoning_content
                    (reuse(m.native, p) as? JsonObject)?.forEach { (k, v) -> put(k, v) }
                })
            }
        }
        val body = buildJsonObject {
            put("model", p.model)
            put("messages", messages)
            put("stream", true)
            put("stream_options", buildJsonObject { put("include_usage", true) })
            put(if (url.startsWith("https://api.openai.com", ignoreCase = true)) "max_completion_tokens" else "max_tokens", p.maxTokens)
            p.temperature?.let { put("temperature", it) }
            Thinking.plan(p).fields.forEach { (k, v) -> put(k, v) }
            if (r.tools.isNotEmpty()) put("tools", JsonArray(r.tools.map { t ->
                buildJsonObject {
                    put("type", "function")
                    put("function", buildJsonObject {
                        put("name", t.name)
                        put("description", t.description)
                        put("parameters", t.parameters)
                    })
                }
            }))
        }
        return WireRequest(url, if (key == null) emptyMap() else mapOf("Authorization" to "Bearer $key"), body)
    }

    private class Call {
        var id = ""
        var name = ""
        val args = StringBuilder()
    }

    override fun reader(p: LlmProfile, onText: (String) -> Unit, onThinking: () -> Unit) = object : StreamReader {
        val text = StringBuilder()
        val reasoning = StringBuilder()
        val calls = TreeMap<Int, Call>()
        val details = mutableListOf<JsonObject>()
        var finish = ""
        var inTokens = 0
        var outTokens = 0
        var cacheRead = 0
        var thought = false

        fun signalThinking() {
            if (thought) return
            thought = true
            onThinking()
        }

        /** OpenRouter 的思考明细分段送达，同一段拼回一条，下一轮原样带回 */
        fun detail(d: JsonObject) {
            val last = details.lastOrNull()
            val type = d.get("type").str()
            if (last == null || (type != "reasoning.text" && type != "reasoning.summary") || last["type"] != d["type"] || last["index"] != d["index"]) {
                details += d
                return
            }
            val merged = LinkedHashMap<String, JsonElement>(last)
            for ((k, v) in d) if (v != JsonNull) merged[k] = if (k == "text" || k == "summary") JsonPrimitive(last.get(k).string().orEmpty() + v.str()) else v
            details[details.size - 1] = JsonObject(merged)
        }

        override fun event(e: JsonElement) {
            (e.get("usage") as? JsonObject)?.let { u ->
                u.get("prompt_tokens").num()?.let { inTokens = it.toInt() }
                u.get("completion_tokens").num()?.let { outTokens = it.toInt() }
                (u.get("prompt_tokens_details")?.get("cached_tokens").num() ?: u.get("prompt_cache_hit_tokens").num())?.let { cacheRead = it.toInt() }
            }
            val c = (e.get("choices") as? JsonArray)?.firstOrNull() ?: return
            c.get("finish_reason").str().ifEmpty { null }?.let { finish = it }
            val d = c.get("delta", "message") ?: return
            d.get("reasoning_content").string()?.ifEmpty { null }?.let {
                reasoning.append(it)
                signalThinking()
            }
            (d.get("reasoning_details") as? JsonArray)?.takeIf { it.isNotEmpty() }?.let { arr ->
                arr.forEach { if (it is JsonObject) detail(it) }
                signalThinking()
            }
            d.get("content").string()?.ifEmpty { null }?.let {
                text.append(it)
                onText(it)
            }
            (d.get("tool_calls") as? JsonArray)?.forEachIndexed { i, x ->
                val call = calls.getOrPut(x.get("index").num()?.toInt() ?: i) { Call() }
                x.get("id").str().ifEmpty { null }?.let { call.id = it }
                val fn = x.get("function")
                fn.get("name").str().ifEmpty { null }?.let { call.name = it }
                call.args.append(fn.get("arguments").str())
            }
        }

        override fun finish(): ChatResult {
            val list = calls.map { (i, c) ->
                val (args, error) = parseArgs(c.args.toString())
                ToolCall(c.id.ifEmpty { "call_$i" }, c.name, args, error)
            }
            val stop = when (finish) {
                "length" -> StopReason.Length
                "content_filter" -> StopReason.Refusal
                else -> if (list.isNotEmpty()) StopReason.Tool else StopReason.End
            }
            val extra = buildJsonObject {
                if (reasoning.isNotEmpty()) put("reasoning_content", reasoning.toString())
                if (details.isNotEmpty()) put("reasoning_details", JsonArray(details))
            }
            val native = if (extra.isEmpty()) null else NativeContent(p.kind, p.model, extra)
            val usage = TokenUsage(inTokens, outTokens, cacheRead)
            return ChatResult(text.toString(), list, stop, native, if (usage.empty) null else usage)
        }
    }
}

// ---------- Anthropic ----------

internal object AnthropicAdapter : Adapter() {
    private fun text(s: String) = buildJsonObject {
        put("type", "text")
        put("text", s)
    }

    override fun build(p: LlmProfile, key: String?, r: ChatRequest): WireRequest {
        val converted = r.messages.map { m ->
            when (m) {
                is UserMessage -> "user" to m.pictures.map { (mime, data) ->
                    buildJsonObject {
                        put("type", "image")
                        put("source", buildJsonObject {
                            put("type", "base64")
                            put("media_type", mime)
                            put("data", data)
                        })
                    }
                } + text(m.content.ifEmpty { BLANK })
                is ToolMessage -> "user" to listOf(buildJsonObject {
                    put("type", "tool_result")
                    put("tool_use_id", m.callId)
                    put("content", m.content)
                    if (m.isError) put("is_error", true)
                })
                is AssistantMessage -> "assistant" to ((reuse(m.native, p) as? JsonArray)?.toList() ?: buildList {
                    if (m.content.isNotBlank()) add(text(m.content.trimEnd()))
                    for (c in m.toolCalls) add(buildJsonObject {
                        put("type", "tool_use")
                        put("id", c.id)
                        put("name", c.name)
                        put("input", c.args)
                    })
                    if (isEmpty()) add(text(BLANK))
                })
            }
        }
        val rawMessages = merge(if (converted.firstOrNull()?.first == "user") converted else listOf("user" to listOf(text("（继续）"))) + converted, "content")
        // 给历史倒数第二条加上缓存断点，跳过思考块
        val messages = if (rawMessages.size < 2) rawMessages else {
            val idx = rawMessages.size - 2
            val prev = rawMessages[idx] as? JsonObject
            val content = prev?.get("content") as? JsonArray
            val targetBlock = content?.indexOfLast { b ->
                b is JsonObject && b.get("type").str() !in listOf("thinking", "redacted_thinking")
            } ?: -1
            if (prev != null && content != null && targetBlock >= 0) {
                val newContent = JsonArray(content.mapIndexed { i, b ->
                    if (i != targetBlock) b else JsonObject((b as JsonObject) + ("cache_control" to buildJsonObject { put("type", "ephemeral") }))
                })
                val newPrev = JsonObject(prev + ("content" to newContent))
                JsonArray(rawMessages.mapIndexed { i, m -> if (i == idx) newPrev else m })
            } else rawMessages
        }
        val body = buildJsonObject {
            put("model", p.model)
            put("max_tokens", p.maxTokens)
            put("stream", true)
            put("messages", messages)
            if (r.system.isNotEmpty()) {
                fun cached(s: String) = buildJsonObject {
                    put("type", "text")
                    put("text", s)
                    put("cache_control", buildJsonObject { put("type", "ephemeral") })
                }
                val marker = "\n\n<模组_仅KP可见>"
                val cut = r.system.indexOf(marker)
                put("system", if (cut > 0) buildJsonArray { add(cached(r.system.substring(0, cut))); add(cached(r.system.substring(cut + 2))) } else buildJsonArray { add(cached(r.system)) })
            }
            val think = Thinking.plan(p).fields
            think.forEach { (k, v) -> put(k, v) }
            // Claude 思考时不接受温度
            if (think.get("thinking").get("type").str().let { it.isEmpty() || it == "disabled" }) p.temperature?.let { put("temperature", it) }
            if (r.tools.isNotEmpty()) put("tools", JsonArray(r.tools.map { t ->
                buildJsonObject {
                    put("name", t.name)
                    put("description", t.description)
                    put("input_schema", t.parameters)
                }
            }))
        }
        return WireRequest(joinBase(p.baseUrl, "v1", "/messages"), buildMap {
            put("anthropic-version", "2023-06-01")
            if (key != null) put("x-api-key", key)
        }, body)
    }

    private class Block(val start: JsonObject) {
        val type = start.get("type").str()
        val text = StringBuilder(start.get("text").str())
        val thinking = StringBuilder(start.get("thinking").str())
        val input = StringBuilder()
        var signature: String? = null
    }

    override fun reader(p: LlmProfile, onText: (String) -> Unit, onThinking: () -> Unit) = object : StreamReader {
        val blocks = TreeMap<Int, Block>()
        var stop = ""
        var inTokens = 0
        var outTokens = 0
        var cacheRead = 0
        var cacheWrite = 0
        var thought = false

        fun signalThinking() {
            if (thought) return
            thought = true
            onThinking()
        }

        fun readUsage(u: JsonElement?) {
            val obj = u as? JsonObject ?: return
            obj.get("input_tokens").num()?.let { inTokens = it.toInt() }
            obj.get("output_tokens").num()?.let { outTokens = it.toInt() }
            obj.get("cache_read_input_tokens").num()?.let { cacheRead = it.toInt() }
            obj.get("cache_creation_input_tokens").num()?.let { cacheWrite = it.toInt() }
        }

        override fun event(e: JsonElement) {
            val index = e.get("index").num()?.toInt() ?: 0
            when (e.get("type").str()) {
                "message_start" -> readUsage(e.get("message")?.get("usage"))
                "content_block_start" -> (e.get("content_block") as? JsonObject)?.let {
                    val b = Block(it)
                    blocks[index] = b
                    if (b.type == "thinking") signalThinking()
                    if (b.type == "text" && b.text.isNotEmpty()) onText(b.text.toString())
                }
                "content_block_delta" -> blocks[index]?.let { b ->
                    val d = e.get("delta")
                    when (d.get("type").str()) {
                        "text_delta" -> d.get("text").str().ifEmpty { null }?.let {
                            b.text.append(it)
                            onText(it)
                        }
                        "input_json_delta" -> b.input.append(d.get("partial_json").str())
                        "thinking_delta" -> {
                            b.thinking.append(d.get("thinking").str())
                            signalThinking()
                        }
                        "signature_delta" -> b.signature = d.get("signature").str()
                    }
                }
                "message_delta" -> {
                    readUsage(e.get("usage"))
                    e.get("delta").get("stop_reason").str().ifEmpty { null }?.let { stop = it }
                }
            }
        }

        override fun finish(): ChatResult {
            val calls = mutableListOf<ToolCall>()
            val all = StringBuilder()
            val data = mutableListOf<JsonElement>()
            for (b in blocks.values) {
                val o = LinkedHashMap<String, JsonElement>(b.start)
                when (b.type) {
                    "tool_use" -> {
                        val (args, error) = if (b.input.isNotEmpty()) parseArgs(b.input.toString()) else (b.start["input"] as? JsonObject ?: JsonObject(emptyMap())) to null
                        o["input"] = args
                        calls += ToolCall(b.start.get("id").str(), b.start.get("name").str(), args, error)
                    }
                    "text" -> {
                        // 空文本块带回去会被接口拒绝
                        if (b.text.isEmpty()) continue
                        o["text"] = JsonPrimitive(b.text.toString())
                        all.append(b.text)
                    }
                    "thinking" -> {
                        o["thinking"] = JsonPrimitive(b.thinking.toString())
                        b.signature?.let { o["signature"] = JsonPrimitive(it) }
                    }
                }
                data += JsonObject(o)
            }
            val reason = when (stop) {
                "max_tokens", "model_context_window_exceeded" -> StopReason.Length
                "refusal" -> StopReason.Refusal
                else -> if (calls.isNotEmpty()) StopReason.Tool else StopReason.End
            }
            val usage = TokenUsage(inTokens + cacheRead + cacheWrite, outTokens, cacheRead, cacheWrite)
            return ChatResult(all.toString(), calls, reason, if (data.isEmpty()) null else NativeContent(p.kind, p.model, JsonArray(data)), if (usage.empty) null else usage)
        }
    }
}

// ---------- Gemini ----------

internal object GeminiAdapter : Adapter() {
    private fun text(s: String) = buildJsonObject { put("text", s) }

    /** Gemini 的参数格式不接受这两个字段。 */
    private fun schema(e: JsonElement): JsonElement = when (e) {
        is JsonArray -> JsonArray(e.map(::schema))
        is JsonObject -> JsonObject(e.filterKeys { it != "additionalProperties" && it != "\$schema" }.mapValues { schema(it.value) })
        else -> e
    }

    override fun build(p: LlmProfile, key: String?, r: ChatRequest): WireRequest {
        val contents = merge(r.messages.map { m ->
            when (m) {
                is UserMessage -> "user" to m.pictures.map { (mime, data) ->
                    buildJsonObject {
                        put("inlineData", buildJsonObject {
                            put("mimeType", mime)
                            put("data", data)
                        })
                    }
                } + text(m.content.ifEmpty { BLANK })
                is ToolMessage -> "user" to listOf(buildJsonObject {
                    put("functionResponse", buildJsonObject {
                        put("name", m.name)
                        put("response", buildJsonObject { put(if (m.isError) "error" else "result", m.content) })
                    })
                })
                is AssistantMessage -> "model" to ((reuse(m.native, p) as? JsonArray)?.toList() ?: buildList {
                    if (m.content.isNotEmpty()) add(text(m.content))
                    for (c in m.toolCalls) add(buildJsonObject {
                        put("functionCall", buildJsonObject {
                            put("name", c.name)
                            put("args", c.args)
                        })
                    })
                    if (isEmpty()) add(text(BLANK))
                })
            }
        }, "parts")
        val body = buildJsonObject {
            put("contents", contents)
            put("generationConfig", buildJsonObject {
                put("maxOutputTokens", p.maxTokens)
                p.temperature?.let { put("temperature", it) }
                Thinking.plan(p).fields.forEach { (k, v) -> put(k, v) }
            })
            if (r.system.isNotEmpty()) put("systemInstruction", buildJsonObject { put("parts", JsonArray(listOf(text(r.system)))) })
            if (r.tools.isNotEmpty()) put("tools", buildJsonArray {
                add(buildJsonObject {
                    put("functionDeclarations", JsonArray(r.tools.map { t ->
                        buildJsonObject {
                            put("name", t.name)
                            put("description", t.description)
                            put("parameters", schema(t.parameters))
                        }
                    }))
                })
            })
        }
        val model = URLEncoder.encode(p.model.removePrefix("models/"), "UTF-8").replace("+", "%20")
        return WireRequest(joinBase(p.baseUrl, "v1beta", "/models/$model:streamGenerateContent?alt=sse"), if (key == null) emptyMap() else mapOf("x-goog-api-key" to key), body)
    }

    override fun reader(p: LlmProfile, onText: (String) -> Unit, onThinking: () -> Unit) = object : StreamReader {
        val parts = mutableListOf<JsonElement>()
        val calls = mutableListOf<ToolCall>()
        val all = StringBuilder()
        var finish = ""
        var inTokens = 0
        var outTokens = 0
        var cacheRead = 0
        var thought = false

        override fun event(e: JsonElement) {
            (e.get("usageMetadata") as? JsonObject)?.let { u ->
                u.get("promptTokenCount").num()?.let { inTokens = it.toInt() }
                val cand = u.get("candidatesTokenCount").num()?.toInt() ?: 0
                val think = u.get("thoughtsTokenCount").num()?.toInt() ?: 0
                if (cand + think > 0) outTokens = cand + think
                u.get("cachedContentTokenCount").num()?.let { cacheRead = it.toInt() }
            }
            if (e.get("promptFeedback").get("blockReason").truthy()) finish = "SAFETY"
            val c = (e.get("candidates") as? JsonArray)?.firstOrNull() ?: return
            c.get("finishReason").str().ifEmpty { null }?.let { finish = it }
            for (x in c.get("content").get("parts") as? JsonArray ?: return) {
                parts += x
                if (x.get("thought").truthy() && !thought) {
                    thought = true
                    onThinking()
                }
                val call = x.get("functionCall")
                if (call != null) calls += ToolCall(call.get("id").str().ifEmpty { "call_${calls.size}" }, call.get("name").str(), call.get("args") as? JsonObject ?: JsonObject(emptyMap()))
                else if (!x.get("thought").truthy()) x.get("text").string()?.ifEmpty { null }?.let {
                    all.append(it)
                    onText(it)
                }
            }
        }

        override fun finish(): ChatResult {
            val stop = when (finish) {
                "MAX_TOKENS" -> StopReason.Length
                "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII" -> StopReason.Refusal
                else -> if (calls.isNotEmpty()) StopReason.Tool else StopReason.End
            }
            val usage = TokenUsage(inTokens, outTokens, cacheRead)
            return ChatResult(all.toString(), calls, stop, if (parts.isEmpty()) null else NativeContent(p.kind, p.model, JsonArray(parts)), if (usage.empty) null else usage)
        }
    }
}
