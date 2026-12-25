package com.aicoc.core

import com.aicoc.core.data.Row
import com.aicoc.core.data.Sql
import com.aicoc.core.data.Store
import com.aicoc.core.llm.LlmClient
import com.aicoc.core.llm.SecretStore
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import java.sql.DriverManager
import java.util.Collections

class JdbcSql(path: String = ":memory:") : Sql {
    private val c = DriverManager.getConnection("jdbc:sqlite:$path")
    override fun exec(sql: String, vararg args: Any): Int = c.prepareStatement(sql).use { s ->
        args.forEachIndexed { i, a -> s.setObject(i + 1, a) }
        s.execute()
        s.updateCount
    }

    override fun <T> query(sql: String, vararg args: Any, map: (Row) -> T): List<T> = c.prepareStatement(sql).use { s ->
        args.forEachIndexed { i, a -> s.setObject(i + 1, a) }
        s.executeQuery().use { r ->
            val row = object : Row {
                override fun string(i: Int) = r.getString(i + 1)
                override fun long(i: Int) = r.getLong(i + 1)
            }
            buildList { while (r.next()) add(map(row)) }
        }
    }

    override fun close() = c.close()
}

fun memoryStore() = Store(JdbcSql())

class MemorySecrets : SecretStore {
    private val d = mutableMapOf<String, String>()
    override fun set(id: String, value: String) {
        d[id] = value
    }

    override fun delete(id: String) {
        d -= id
    }

    override fun get(id: String) = d[id]
}

fun args(s: String): JsonObject = json.parseToJsonElement(s).jsonObject

data class Reply(
    val text: String = "", val calls: List<Pair<String, String>> = emptyList(), val thinking: String? = null, val status: Int = 200,
    val midError: Boolean = false, val delayMs: Long = 0, val raw: String? = null,
)

class Seen(val url: String, val headers: String, val body: String) {
    val json: JsonObject get() = args(body)
    val lastRole: String get() = json.getValue("messages").jsonArray.last().jsonObject.getValue("role").jsonPrimitive.content
}

/** 模拟三类接口。每次只吐 7 个字节，确保汉字和 SSE 行被切断时也能正确解析。 */
class MockLlm(private val script: (Seen, Int) -> Reply) : Interceptor {
    val requests: MutableList<Seen> = Collections.synchronizedList(mutableListOf())
    val http: OkHttpClient = OkHttpClient.Builder().addInterceptor(this).build()
    fun client(secrets: SecretStore = MemorySecrets()) = LlmClient(http, secrets, retryDelayMs = 1)

    override fun intercept(chain: Interceptor.Chain): Response {
        val req = chain.request()
        val body = Buffer().also { req.body?.writeTo(it) }.readUtf8()
        val seen = Seen(req.url.toString(), req.headers.joinToString("\n") { "${it.first}: ${it.second}" }, body)
        requests += seen
        val r = script(seen, requests.size)
        val text = r.raw ?: if (r.status >= 400) """{"error":{"message":"mock ${r.status} key-abcdefghijklmnop"}}""" else sse(seen.url, r)
        val source = object : ForwardingSource(Buffer().writeUtf8(text)) {
            override fun read(sink: Buffer, byteCount: Long): Long {
                if (r.delayMs > 0) Thread.sleep(r.delayMs)
                return super.read(sink, minOf(7, byteCount))
            }
        }
        return Response.Builder().request(req).protocol(Protocol.HTTP_1_1).code(r.status).message("mock").body(source.buffer().asResponseBody()).build()
    }

    private fun o(vararg p: Pair<String, Any?>): JsonObject = JsonObject(p.filter { it.second != null }.associate { (k, v) -> k to el(v!!) })
    private fun el(v: Any): JsonElement = when (v) {
        is JsonElement -> v
        is Number -> JsonPrimitive(v)
        is Boolean -> JsonPrimitive(v)
        is List<*> -> JsonArray(v.map { el(it!!) })
        else -> JsonPrimitive(v.toString())
    }

    private fun sse(url: String, r: Reply) = buildString {
        fun send(d: JsonObject) = append("data: ").append(d).append("\r\n\r\n")
        val pieces = r.text.chunked(4)
        if ("/messages" in url) {
            var i = 0
            send(o("type" to "message_start"))
            if (r.thinking != null) {
                send(o("type" to "content_block_start", "index" to i, "content_block" to o("type" to "thinking", "thinking" to "", "signature" to "")))
                send(o("type" to "content_block_delta", "index" to i, "delta" to o("type" to "thinking_delta", "thinking" to r.thinking)))
                send(o("type" to "content_block_delta", "index" to i++, "delta" to o("type" to "signature_delta", "signature" to "SIG")))
            }
            send(o("type" to "content_block_start", "index" to i, "content_block" to o("type" to "text", "text" to "")))
            for (p in pieces) send(o("type" to "content_block_delta", "index" to i, "delta" to o("type" to "text_delta", "text" to p)))
            if (r.midError) send(o("type" to "error", "error" to o("type" to "overloaded_error", "message" to "忙")))
            for ((name, a) in r.calls) {
                send(o("type" to "content_block_start", "index" to ++i, "content_block" to o("type" to "tool_use", "id" to "c$i", "name" to name, "input" to o())))
                for (p in listOf("", a.take(5), a.drop(5))) send(o("type" to "content_block_delta", "index" to i, "delta" to o("type" to "input_json_delta", "partial_json" to p)))
            }
            send(o("type" to "message_delta", "delta" to o("stop_reason" to if (r.calls.isEmpty()) "end_turn" else "tool_use")))
        } else if ("streamGenerateContent" in url) {
            fun parts(p: List<JsonObject>, finish: String? = null) = send(o("candidates" to listOf(o("content" to o("role" to "model", "parts" to p), "finishReason" to finish))))
            if (r.thinking != null) parts(listOf(o("text" to r.thinking, "thought" to true)))
            for (p in pieces) parts(listOf(o("text" to p)))
            if (r.midError) send(o("error" to o("status" to "UNAVAILABLE", "message" to "忙")))
            parts(r.calls.map { (name, a) -> o("functionCall" to o("name" to name, "args" to args(a)), "thoughtSignature" to "SIG") }, "STOP")
        } else {
            fun delta(d: JsonObject, finish: String? = null) = send(o("choices" to listOf(o("index" to 0, "delta" to d, "finish_reason" to finish))))
            if (r.thinking != null) delta(o("reasoning_content" to r.thinking))
            for (p in pieces) delta(o("content" to p))
            if (r.midError) send(o("error" to o("type" to "server_error", "message" to "忙")))
            r.calls.forEachIndexed { i, (name, a) ->
                delta(o("tool_calls" to listOf(o("index" to i, "id" to "c$i", "function" to o("name" to name, "arguments" to a.take(5))))))
                delta(o("tool_calls" to listOf(o("index" to i, "function" to o("arguments" to a.drop(5))))))
            }
            delta(o(), if (r.calls.isEmpty()) "stop" else "tool_calls")
            append("data: [DONE]\n\n")
        }
    }
}
