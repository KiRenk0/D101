package com.aicoc.core

import kotlinx.serialization.Serializable
import kotlin.math.ceil
import kotlin.math.ln

/** @param heading 所在标题 */
@Serializable
data class Chunk(val id: Int, val heading: String, val text: String)

data class Hit(val chunk: Chunk, val score: Double)

/** 长文切块与检索：中文二元分词 + BM25，全部在本地完成。 */
object Retrieval {
    private val heading = Regex(
        "#{1,6}$S+.+|第[一二三四五六七八九十百0-9]+[章节幕部回].{0,30}|【[^】]{1,30}】|[一二三四五六七八九十]+、.{1,30}|[0-9]+(\\.[0-9]+)*[.、$WS]$S*[^$WS。，]{1,25}",
    )
    private val hashes = Regex("\\A#+$S*")
    private val sentences = Regex("[^。！？!?]+[。！？!?”」]*")
    private val words = Regex("[a-z0-9]+|[㐀-鿿]+")

    fun splitChunks(text: String, size: Int = 700): List<Chunk> {
        val out = mutableListOf<Chunk>()
        var title = ""
        val buf = StringBuilder()
        fun flush() {
            val s = buf.trim().toString()
            if (s.isNotEmpty()) out += Chunk(out.size, title, s)
            buf.clear()
        }
        for (line in text.split('\n')) {
            val t = line.trim()
            if (t.isNotEmpty() && heading.matches(t)) {
                flush()
                title = t.replace(hashes, "")
                continue
            }
            // 过长的段落按句切开
            val pieces = if (t.length > size) sentences.findAll(t).map { it.value }.toList().ifEmpty { listOf(t) } else listOf(t)
            for (piece in pieces) {
                var i = 0
                do {
                    val s = piece.substring(i, minOf(piece.length, i + size))
                    if (buf.length + s.length > size) flush()
                    buf.append(s)
                    i += size
                } while (i < piece.length)
            }
            buf.append('\n')
        }
        flush()
        return out
    }

    fun tokenize(s: String): List<String> = words.findAll(s.lowercase()).flatMap { m ->
        val w = m.value
        if (w[0] < '\u0080' || w.length == 1) sequenceOf(w) else w.windowedSequence(2)
    }.toList()

    /** 粗略估算 token 数，宁多勿少。 */
    fun estimateTokens(s: String): Int {
        var cjk = 0
        var i = 0
        while (i < s.length) {
            if (s[i] >= '⺀') cjk++
            i += if (s[i].isHighSurrogate() && i + 1 < s.length && s[i + 1].isLowSurrogate()) 2 else 1
        }
        return ceil(cjk * 1.1 + (s.length - cjk) / 3.2).toInt()
    }
}

class Bm25(private val chunks: List<Chunk>) {
    private val tf: List<Map<String, Int>>
    private val len: List<Int>
    private val df = HashMap<String, Int>()
    private val avg: Double

    init {
        // 标题计两次，提高命中权重
        val tokens = chunks.map { Retrieval.tokenize("${it.heading} ${it.heading} ${it.text}") }
        tf = tokens.map { it.groupingBy { t -> t }.eachCount() }
        len = tokens.map { it.size }
        for (m in tf) for (t in m.keys) df[t] = (df[t] ?: 0) + 1
        avg = len.average().takeIf { it > 0 } ?: 1.0
    }

    fun search(query: String, limit: Int = 5): List<Hit> {
        val terms = Retrieval.tokenize(query).distinct()
        val n = chunks.size
        return chunks.mapIndexed { i, chunk ->
            Hit(chunk, terms.sumOf { t ->
                val f = tf[i][t] ?: return@sumOf 0.0
                val d = df.getValue(t)
                ln(1 + (n - d + 0.5) / (d + 0.5)) * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * len[i] / avg))
            })
        }.filter { it.score > 0 }.sortedByDescending { it.score }.take(limit)
    }
}
