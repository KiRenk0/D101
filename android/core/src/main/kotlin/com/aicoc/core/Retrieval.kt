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

    fun tokenize(s: String): List<String> {
        val result = ArrayList<String>(s.length / 2)
        var i = 0
        val len = s.length
        while (i < len) {
            val c = s[i]
            if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9') {
                val start = i
                var hasUpper = c in 'A'..'Z'
                i++
                while (i < len) {
                    val ch = s[i]
                    if (ch in 'a'..'z' || ch in '0'..'9') i++
                    else if (ch in 'A'..'Z') { hasUpper = true; i++ }
                    else break
                }
                if (!hasUpper) result += s.substring(start, i)
                else {
                    val chars = CharArray(i - start) { k ->
                        val ch = s[start + k]
                        if (ch in 'A'..'Z') (ch.code + 32).toChar() else ch
                    }
                    result += String(chars)
                }
            } else if (c in '㐀'..'鿿') {
                val start = i
                i++
                while (i < len && s[i] in '㐀'..'鿿') i++
                if (i - start == 1) result += s.substring(start, i)
                else for (k in start until i - 1) result += s.substring(k, k + 2)
            } else i++
        }
        return result
    }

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
    private class Posting(val doc: Int, val tf: Int)
    private class Entry(val idf: Double, val list: ArrayList<Posting>)

    private val index = HashMap<String, Entry>()
    private val docNorm: DoubleArray

    init {
        val n = chunks.size
        val docLen = IntArray(n)
        var totalLen = 0L
        val counts = HashMap<String, Int>()
        val rawPostings = HashMap<String, ArrayList<Posting>>()
        for (i in 0 until n) {
            val c = chunks[i]
            counts.clear()
            // 标题计两次，提高命中权重
            val len = countTokens(c.heading, 2, counts) + countTokens(c.text, 1, counts)
            docLen[i] = len
            totalLen += len
            for ((term, tf) in counts) {
                var list = rawPostings[term]
                if (list == null) {
                    list = ArrayList(4)
                    rawPostings[term] = list
                }
                list += Posting(i, tf)
            }
        }
        val avg = if (n > 0 && totalLen > 0) totalLen.toDouble() / n else 1.0
        docNorm = DoubleArray(n) { i -> 1.2 * (0.25 + 0.75 * docLen[i] / avg) }
        for ((term, list) in rawPostings) {
            val df = list.size
            val idf = ln(1.0 + (n - df + 0.5) / (df + 0.5))
            index[term] = Entry(idf, list)
        }
    }

    private fun countTokens(s: String, weight: Int, counts: HashMap<String, Int>): Int {
        if (s.isEmpty()) return 0
        val tokens = Retrieval.tokenize(s)
        for (i in tokens.indices) {
            val t = tokens[i]
            counts[t] = (counts[t] ?: 0) + weight
        }
        return tokens.size * weight
    }

    fun search(query: String, limit: Int = 5): List<Hit> {
        val n = chunks.size
        if (n == 0 || limit <= 0 || query.isEmpty()) return emptyList()
        val rawTerms = Retrieval.tokenize(query)
        if (rawTerms.isEmpty()) return emptyList()
        val seen = HashSet<String>(rawTerms.size * 2)
        val scores = DoubleArray(n)
        val touched = ArrayList<Int>()
        for (i in rawTerms.indices) {
            val t = rawTerms[i]
            if (!seen.add(t)) continue
            val entry = index[t] ?: continue
            val idf = entry.idf
            val list = entry.list
            for (j in list.indices) {
                val p = list[j]
                if (scores[p.doc] == 0.0) touched += p.doc
                scores[p.doc] += idf * p.tf * 2.2 / (p.tf + docNorm[p.doc])
            }
        }
        if (touched.isEmpty()) return emptyList()
        touched.sortWith { a, b ->
            val cmp = scores[b].compareTo(scores[a])
            if (cmp != 0) cmp else a.compareTo(b)
        }
        val take = minOf(limit, touched.size)
        return ArrayList<Hit>(take).apply {
            for (i in 0 until take) {
                val doc = touched[i]
                add(Hit(chunks[doc], scores[doc]))
            }
        }
    }
}
