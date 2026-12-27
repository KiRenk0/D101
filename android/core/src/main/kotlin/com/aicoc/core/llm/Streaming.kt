package com.aicoc.core.llm

import com.aicoc.core.importer.get
import com.aicoc.core.importer.string
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** 增量解析 SSE，只关心 data 字段。分块可能断在任何位置。 */
class SseParser(private val onData: (String) -> Unit) {
    private val line = StringBuilder()
    private val data = mutableListOf<String>()
    private var afterCr = false

    fun push(chunk: String) {
        var i = 0
        val len = chunk.length
        while (i < len) {
            if (afterCr && chunk[i] == '\n') {
                afterCr = false
                i++
                continue
            }
            afterCr = false
            var next = -1
            for (k in i until len) {
                val c = chunk[k]
                if (c == '\r' || c == '\n') { next = k; break }
            }
            if (next < 0) {
                line.append(chunk, i, len)
                return
            }
            if (next > i) line.append(chunk, i, next)
            afterCr = chunk[next] == '\r'
            i = next + 1
            endLine()
        }
    }

    fun end() {
        if (line.isNotEmpty()) endLine()
        endLine()
    }

    private fun endLine() {
        val s = line.toString()
        line.clear()
        if (s.isEmpty()) {
            if (data.isNotEmpty()) onData(data.joinToString("\n"))
            data.clear()
        } else if (s.startsWith("data:")) data += s.substring(5).removePrefix(" ")
    }
}

/** 不支持原生工具的模型：把工具写进提示词，调用用 ```tool 代码块表达。 */
object JsonTools {
    internal const val OPEN = "```tool"
    private val block = Regex("```tool[ \\t\\r]*\\n([\\s\\S]*?)(?:```|\\z)")

    fun convert(r: ChatRequest): ChatRequest {
        if (r.tools.isEmpty()) return r
        val list = r.tools.joinToString("\n") { "- ${it.name}：${it.description}\n  参数：${it.parameters}" }
        val system = "${r.system}\n\n# 工具\n需要使用工具时，在回复末尾为每次调用单独输出一个代码块，格式如下：\n$OPEN\n{\"name\": \"工具名\", \"arguments\": {}}\n```\n输出后立即停止，等待系统返回结果。不要编造工具结果。\n可用工具：\n$list"
        return ChatRequest(system, r.messages.map { m ->
            when {
                m is ToolMessage -> UserMessage("[工具结果 ${m.name}]${if (m.isError) "（出错）" else ""}\n${m.content}")
                m is AssistantMessage && m.toolCalls.isNotEmpty() -> AssistantMessage((listOf(m.content) + m.toolCalls.map(::show)).filter { it.isNotEmpty() }.joinToString("\n"))
                else -> m
            }
        })
    }

    private fun show(c: ToolCall) = "$OPEN\n${JsonObject(mapOf("name" to JsonPrimitive(c.name), "arguments" to c.args))}\n```"

    fun extract(text: String): Pair<String, List<ToolCall>> {
        val calls = mutableListOf<ToolCall>()
        val rest = block.replace(text) { m ->
            val id = "json_${calls.size}"
            val (v, error) = parseArgs(m.groupValues[1])
            val name = v.get("name").string().orEmpty()
            val args = v["arguments"]
            calls += if (error != null || name.isEmpty() || (args != null && args !is JsonObject && args !is JsonNull))
                ToolCall(id, name.ifEmpty { "unknown" }, JsonObject(emptyMap()), error ?: "工具调用格式应为 {\"name\": \"...\", \"arguments\": {...}}")
            else ToolCall(id, name, args as? JsonObject ?: JsonObject(emptyMap()))
            ""
        }
        return rest.trim() to calls
    }
}

/** 流式显示时隐藏工具代码块；可能是块开头的半截文本先扣住。 */
class ToolBlockFilter(private val output: (String) -> Unit) {
    private var buf = ""
    private var inside = false

    fun push(t: String) {
        if (t.isEmpty()) return
        if (!inside && buf.isEmpty() && '`' !in t) {
            output(t)
            return
        }
        buf = if (buf.isEmpty()) t else buf + t
        while (true) {
            if (inside) {
                val end = buf.indexOf("```")
                if (end < 0) {
                    buf = buf.takeLast(2)
                    return
                }
                buf = buf.substring(end + 3)
                inside = false
            }
            val start = buf.indexOf(JsonTools.OPEN)
            if (start >= 0) {
                emit(buf.substring(0, start))
                buf = buf.substring(start + JsonTools.OPEN.length)
                inside = true
                continue
            }
            var keep = minOf(JsonTools.OPEN.length - 1, buf.length)
            while (keep > 0 && !JsonTools.OPEN.startsWith(buf.takeLast(keep))) keep--
            emit(buf.dropLast(keep))
            buf = buf.takeLast(keep)
            return
        }
    }

    fun end() {
        if (!inside) emit(buf)
        buf = ""
    }

    private fun emit(t: String) {
        if (t.isNotEmpty()) output(t)
    }
}
