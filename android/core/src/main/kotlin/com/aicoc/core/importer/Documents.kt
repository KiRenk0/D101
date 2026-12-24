package com.aicoc.core.importer

import com.aicoc.core.CocException
import com.aicoc.core.WS
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.SAXException
import org.xml.sax.helpers.DefaultHandler
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.StringReader
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.util.zip.ZipInputStream
import javax.xml.parsers.SAXParserFactory

/** Office 文件其实是 ZIP 加 XML，两者的读取集中在这里。 */
internal object Office {
    private const val MAX_ENTRY = 64 * 1024 * 1024

    /** 解出需要的文件；不是 ZIP 时返回空表。 */
    fun unzip(data: ByteArray, wanted: (String) -> Boolean): Map<String, ByteArray> {
        val out = mutableMapOf<String, ByteArray>()
        ZipInputStream(ByteArrayInputStream(data)).use { zip ->
            while (true) {
                val e = zip.nextEntry ?: break
                if (!wanted(e.name)) continue
                val buf = ByteArrayOutputStream()
                val chunk = ByteArray(16384)
                while (true) {
                    val n = zip.read(chunk)
                    if (n < 0) break
                    buf.write(chunk, 0, n)
                    // 防止压缩炸弹
                    if (buf.size() > MAX_ENTRY) throw IOException("文件过大")
                }
                out[e.name] = buf.toByteArray()
            }
        }
        return out
    }

    abstract class Handler : DefaultHandler() {
        val text = StringBuilder()
        open fun start(name: String, a: Attributes) {}
        open fun end(name: String) {}
        final override fun startElement(uri: String?, localName: String, qName: String?, a: Attributes) = start(localName, a)
        final override fun endElement(uri: String?, localName: String, qName: String?) = end(localName)
        override fun characters(ch: CharArray, start: Int, length: Int) {
            text.append(ch, start, length)
        }

        /** 不读取任何外部实体。 */
        override fun resolveEntity(publicId: String?, systemId: String?) = InputSource(StringReader(""))
    }

    fun <T : Handler> parse(xml: ByteArray, handler: T): T {
        // Office 文件不含 DTD，出现即视为异常文件；各平台解析器的安全开关不一致，这里直接检查
        if (xml.decodeToString(0, minOf(xml.size, 2048)).contains("<!DOCTYPE", ignoreCase = true)) throw SAXException("不允许 DTD")
        SAXParserFactory.newInstance().apply { isNamespaceAware = true }.newSAXParser().parse(ByteArrayInputStream(xml), handler)
        return handler
    }
}

object Documents {
    /** 解码文本文件：BOM → UTF-8 → GB18030（国内旧 txt 常见）。 */
    fun decode(b: ByteArray): String {
        fun at(i: Int) = b.getOrElse(i) { 0 }.toInt() and 0xff
        if (at(0) == 0xff && at(1) == 0xfe) return String(b, 2, b.size - 2, Charsets.UTF_16LE)
        if (at(0) == 0xfe && at(1) == 0xff) return String(b, 2, b.size - 2, Charsets.UTF_16BE)
        val skip = if (at(0) == 0xef && at(1) == 0xbb && at(2) == 0xbf) 3 else 0
        return try {
            Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(b, skip, b.size - skip)).toString()
        } catch (_: CharacterCodingException) {
            String(b, Charset.forName("GB18030"))
        }
    }

    fun readDocx(data: ByteArray): String {
        val out = StringBuilder()
        try {
            val xml = Office.unzip(data) { it == "word/document.xml" }["word/document.xml"] ?: throw IOException("缺少正文")
            Office.parse(xml, object : Office.Handler() {
                /** 兼容内容与正文重复；删除的修订不算正文；属性里的 tab 是制表位定义 */
                private val skip = setOf("Fallback", "del", "pPr", "rPr")
                private var skipping = 0
                override fun start(name: String, a: Attributes) {
                    if (name in skip) skipping++
                    if (skipping > 0) return
                    when (name) {
                        "t" -> text.clear()
                        "tab" -> out.append('\t')
                        "br", "cr" -> out.append('\n')
                    }
                }

                override fun end(name: String) {
                    if (name in skip) skipping--
                    if (skipping > 0) return
                    when (name) {
                        "t" -> out.append(text)
                        "p" -> out.append("\n\n")
                    }
                }
            })
        } catch (e: Exception) {
            if (e is IOException || e is SAXException || e is IllegalArgumentException) throw CocException("无法读取这个 Word 文件。请确认它是 .docx；旧版 .doc 请先另存为 .docx")
            throw e
        }
        return tidy(out.toString())
    }

    private val control = Regex("[\\u0000-\\u0008\\u000b\\u000c\\u000e-\\u001f]")
    private val lineTail = Regex("[ \\t]+\\n")
    private val manyLines = Regex("\\n{3,}")

    fun tidy(s: String): String = s.replace("\r\n", "\n").replace('\r', '\n').replace(control, "").replace(lineTail, "\n").replace(manyLines, "\n\n").trim()

    private val ended = Regex("[。！？；：…”」』）.!?:]\\z")
    private val newBlock = Regex("\\A[${WS}第【#●·\\-0-9]")
    private val englishEnd = Regex("[A-Za-z,]\\z")
    private val englishStart = Regex("\\A[A-Za-z]")

    /** PDF 按版面断行，把句中的硬换行接回去，保留段落和标题。 */
    fun joinPdfLines(s: String): String {
        val lines = tidy(s).split('\n')
        val widths = lines.map { it.length }.filter { it > 8 }.sorted()
        val full = if (widths.isEmpty()) 0.0 else widths[(widths.size * 0.7).toInt()] * 0.8
        return buildString {
            lines.forEachIndexed { i, l ->
                append(l)
                val next = lines.getOrNull(i + 1) ?: return@forEachIndexed
                val wrapped = l.length > 8 && l.length >= full && next.isNotEmpty() && !ended.containsMatchIn(l) && !newBlock.containsMatchIn(next)
                if (!wrapped) append('\n') else if (englishEnd.containsMatchIn(l) && englishStart.containsMatchIn(next)) append(' ')
            }
        }
    }
}
