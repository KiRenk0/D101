package com.aicoc.core.llm

import com.aicoc.core.importer.get
import com.aicoc.core.importer.str
import com.aicoc.core.importer.string
import com.aicoc.core.importer.truthy
import com.aicoc.core.json
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.ProducerScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit

data class ProfileTest(val tools: Boolean, val text: String)

/** @param retries 首个字出现之前的自动重试次数 */
class LlmClient(private val http: OkHttpClient, private val secrets: SecretStore, private val retries: Int = 2, private val retryDelayMs: Long = 1500) {
    companion object {
        /** 不跟随跳转，避免把密钥带到别的网站。思考型模型可能很久才出第一个字，读取超时放宽。 */
        fun defaultHttp(): OkHttpClient = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(true)
            .connectTimeout(30, TimeUnit.SECONDS).readTimeout(5, TimeUnit.MINUTES).writeTimeout(1, TimeUnit.MINUTES).build()

        private val keyLike = Regex("\\b(sk|key|AIza)[-\\w]{12,}")
        private val html = Regex("<html|<!doctype", RegexOption.IGNORE_CASE)
        private val serverType = Regex("overload|unavailable|server|internal|api_error|\\A5[0-9][0-9]", RegexOption.IGNORE_CASE)
        private val rateType = Regex("rate|exhausted|429", RegexOption.IGNORE_CASE)
        private val jsonType = "application/json; charset=utf-8".toMediaType()
    }

    private fun key(p: LlmProfile): String? =
        if (!p.hasKey) null else secrets.get(p.secretId) ?: throw LlmException(LlmErrorKind.Auth, "未找到已保存的 API 密钥，请在设置中重新填写")

    // ---------- 错误 ----------

    private fun mask(s: String) = s.replace(keyLike, "$1***")

    private fun errorText(raw: String): String {
        val d = try {
            json.parseToJsonElement(raw).let { if (it is JsonArray) it.firstOrNull() else it }
        } catch (_: IllegalArgumentException) {
            null
        }
        val e = d.get("error") ?: d
        val m = e.string() ?: e.get("message").str()
        if (m.isNotEmpty()) return mask(m).take(400)
        return if (html.containsMatchIn(raw)) "返回了网页而不是接口数据，请检查接口地址" else mask(raw).take(200)
    }

    private fun httpError(status: Int, raw: String, tuned: Boolean = false): LlmException {
        val detail = errorText(raw)
        val tail = if (detail.isEmpty()) "" else "：$detail"
        return when {
            status < 400 -> LlmException(LlmErrorKind.NotFound, "接口地址发生了跳转（$status），请填写最终地址")
            status == 401 || status == 403 -> LlmException(LlmErrorKind.Auth, "密钥无效或没有权限（$status）$tail")
            status == 402 -> LlmException(LlmErrorKind.Auth, "账户余额不足（402）$tail")
            status == 404 -> LlmException(LlmErrorKind.NotFound, "接口地址或模型名不存在（404）$tail")
            status == 429 -> LlmException(LlmErrorKind.Rate, "请求过于频繁或额度已用完（429）$tail")
            status >= 500 -> LlmException(LlmErrorKind.Server, "模型服务暂时不可用（$status）$tail")
            else -> LlmException(LlmErrorKind.Request, "接口拒绝了请求（$status）$tail" + if (tuned) "\n这个接口设置了思考开关或强度，模型可能不支持，可以改回“跟随模型”和“默认”再试。" else "")
        }
    }

    // ---------- 传输 ----------

    private class Piece(val status: Int, val text: String)

    /** 逐块读取响应。网络在后台线程，收集方仍在自己的线程上处理。 */
    private fun send(url: String, headers: Map<String, String>, body: String?): Flow<Piece> = channelFlow {
        val request = try {
            Request.Builder().url(url).apply {
                for ((k, v) in headers) header(k, v)
                if (body != null) post(body.toRequestBody(jsonType))
            }.build()
        } catch (_: IllegalArgumentException) {
            val web = url.startsWith("http://", true) || url.startsWith("https://", true)
            throw LlmException(LlmErrorKind.Request, if (web) "接口地址或 API 密钥含有无法识别的字符，请检查" else "接口地址必须以 http:// 或 https:// 开头")
        }
        val call = http.newCall(request)
        // 取消时立刻断开连接，而不是等到下一段数据
        val watcher = launch {
            try {
                awaitCancellation()
            } finally {
                call.cancel()
            }
        }
        try {
            call.execute().use { res -> read(res.code, res.body.charStream()) }
        } catch (e: IOException) {
            ensureActive()
            throw if (e is SocketTimeoutException && e.message?.contains("connect", true) != true) LlmException(LlmErrorKind.Network, "模型长时间没有响应")
            else LlmException(LlmErrorKind.Network, "无法连接模型接口：${e.message ?: e.javaClass.simpleName}")
        }
        watcher.cancel()
    }.flowOn(Dispatchers.IO)

    private suspend fun ProducerScope<Piece>.read(status: Int, reader: java.io.Reader) {
        send(Piece(status, ""))
        val buf = CharArray(4096)
        while (true) {
            val n = reader.read(buf)
            if (n < 0) break
            if (n > 0) send(Piece(status, String(buf, 0, n)))
        }
    }

    // ---------- 对话 ----------

    suspend fun chat(profile: LlmProfile, request: ChatRequest, onThinking: () -> Unit = {}, onText: (String) -> Unit = {}): ChatResult {
        var attempt = 0
        while (true) {
            var emitted = false
            try {
                return once(profile, request, onThinking = onThinking) {
                    emitted = true
                    onText(it)
                }
            } catch (e: LlmException) {
                // 已经显示过文字就不能重来，否则会重复
                val again = e.kind == LlmErrorKind.Rate || e.kind == LlmErrorKind.Server || e.kind == LlmErrorKind.Network
                if (emitted || attempt >= retries || !again) throw e
            }
            delay(retryDelayMs shl attempt++)
        }
    }

    private suspend fun once(profile: LlmProfile, request: ChatRequest, onThinking: () -> Unit = {}, onText: (String) -> Unit = {}): ChatResult {
        val jsonMode = profile.toolMode == ToolMode.Json && request.tools.isNotEmpty()
        val filter = if (jsonMode) ToolBlockFilter(onText) else null
        val adapter = Adapter.of(profile.kind)
        val reader = adapter.reader(profile, { if (filter != null) filter.push(it) else onText(it) }, onThinking)
        val raw = StringBuilder()
        var events = 0
        var failure: LlmException? = null
        val sse = SseParser { data ->
            if (data == "[DONE]" || failure != null) return@SseParser
            val d: JsonElement = try {
                json.parseToJsonElement(data)
            } catch (_: IllegalArgumentException) {
                failure = LlmException(LlmErrorKind.Protocol, "模型接口返回了无法解析的数据")
                return@SseParser
            }
            events++
            if (d.get("error").truthy() || d.get("type").str() == "error") {
                val type = d.get("error").get("type", "status", "code").str()
                val kind = if (serverType.containsMatchIn(type)) LlmErrorKind.Server else if (rateType.containsMatchIn(type)) LlmErrorKind.Rate else LlmErrorKind.Request
                failure = LlmException(kind, "模型接口中途报错：${errorText(data)}")
            } else reader.event(d)
        }
        val wire = adapter.build(profile, key(profile), if (jsonMode) JsonTools.convert(request) else request)
        var status = 0
        send(wire.url, wire.headers, wire.body.toString()).collect {
            status = it.status
            if (raw.length < 20000) raw.append(it.text)
            if (it.status < 300) sse.push(it.text)
        }
        if (status >= 300) throw httpError(status, raw.toString(), profile.thinking != ThinkingMode.Auto || profile.effort != Effort.Auto)
        sse.end()
        failure?.let { throw it }
        if (events == 0) throw LlmException(LlmErrorKind.Protocol, "接口没有返回流式数据${if (raw.isEmpty()) "" else "：${errorText(raw.toString())}"}")
        filter?.end()
        val result = reader.finish()
        if (!jsonMode) return result
        val (text, calls) = JsonTools.extract(result.text)
        return result.copy(text = text, toolCalls = calls, stop = if (calls.isNotEmpty() && result.stop == StopReason.End) StopReason.Tool else result.stop)
    }

    // ---------- 设置页 ----------

    suspend fun listModels(p: LlmProfile): List<String> {
        val key = key(p)
        val headers = buildMap {
            if (p.kind == ProviderKind.Anthropic) put("anthropic-version", "2023-06-01")
            if (key != null) when (p.kind) {
                ProviderKind.Anthropic -> put("x-api-key", key)
                ProviderKind.Gemini -> put("x-goog-api-key", key)
                ProviderKind.Openai -> put("Authorization", "Bearer $key")
            }
        }
        val gemini = p.kind == ProviderKind.Gemini
        val query = if (gemini) "?pageSize=200" else if (p.kind == ProviderKind.Anthropic) "?limit=100" else ""
        val raw = StringBuilder()
        var status = 0
        send(joinBase(p.baseUrl.trim().trimEnd('/').removeSuffix("/chat/completions"), if (gemini) "v1beta" else "v1", "/models$query"), headers, null).collect {
            status = it.status
            raw.append(it.text)
        }
        if (status >= 300) throw httpError(status, raw.toString())
        val list = try {
            json.parseToJsonElement(raw.toString()).get(if (gemini) "models" else "data") as? JsonArray
        } catch (_: IllegalArgumentException) {
            null
        } ?: throw LlmException(LlmErrorKind.Protocol, "这个接口没有提供模型列表，请手动填写模型名")
        return list.filter { m -> !gemini || (m.get("supportedGenerationMethods") as? JsonArray)?.any { it.str() == "generateContent" } != false }
            .map { if (gemini) it.get("name").str().removePrefix("models/") else it.get("id").str() }.filter { it.isNotEmpty() }.sorted()
    }

    /** 实际请求一次，并看模型会不会用工具。 */
    suspend fun test(p: LlmProfile): ProfileTest {
        val schema = json.parseToJsonElement("""{"type":"object","properties":{"expr":{"type":"string","description":"如 1D6"}},"required":["expr"]}""") as JsonObject
        val r = once(p, ChatRequest("你在接受连接测试。", listOf(UserMessage("请调用 roll_dice 工具掷一次 1D6。")), listOf(ToolDef("roll_dice", "掷骰子", schema)))) {}
        return ProfileTest(r.toolCalls.any { it.name == "roll_dice" && it.error == null }, r.text)
    }
}
