package com.aicoc.core.importer

import com.aicoc.core.CardSource
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookKind
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.RulePack
import com.aicoc.core.json
import com.aicoc.core.newId
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement

/**
 * @param text 提取到的原文，可交给 AI 整理
 * @param needsAi 识别不足，建议用 AI 整理
 * @param direct 由本软件导出的单张角色卡，直接进入核对页
 */
data class CardImport(val draft: CardDraft, val text: String, val lore: List<LoreEntry>, val needsAi: Boolean, val direct: Character? = null)

/** 逐页提取 PDF 文字。由各平台提供；有密码或已损坏时抛出 CocException。 */
fun interface PdfReader {
    fun read(data: ByteArray, onProgress: (page: Int, total: Int) -> Unit): List<String>
}

/** 按扩展名和内容选择读取方式。 */
class Importer(private val pdf: PdfReader) {
    companion object {
        const val MAX_FILE = 60 * 1024 * 1024
        private val old = mapOf("xls" to ".xlsx", "et" to ".xlsx", "doc" to ".docx", "wps" to ".docx")
        private val pretty = Json(json) { prettyPrint = true }
    }

    private fun ext(name: String) = name.substringAfterLast('.', "").lowercase()

    private fun guard(name: String, data: ByteArray) {
        old[ext(name)]?.let { throw CocException("不支持旧格式 .${ext(name)}，请先用 Office 或 WPS 另存为 $it") }
        if (data.size > MAX_FILE) throw CocException("文件超过 60 MB，请先拆分")
        if (data.isEmpty()) throw CocException("文件是空的")
    }

    private fun documentText(name: String, data: ByteArray, onProgress: (Int, Int) -> Unit = { _, _ -> }): String = when (ext(name)) {
        "pdf" -> pdfText(pdf.read(data, onProgress))
        "docx" -> Documents.readDocx(data)
        else -> Documents.tidy(Documents.decode(data))
    }.ifEmpty { throw CocException("文件里没有可用的文字") }

    private fun pdfText(pages: List<String>): String {
        val text = Documents.joinPdfLines(pages.joinToString("\n\n"))
        if (text.count { !it.isWhitespace() } < pages.size * 15) throw CocException("这个 PDF 几乎没有可提取的文字，可能是扫描图片。目前不支持图片识字，请先用其他工具转成文字版")
        return text
    }

    private fun readJson(data: ByteArray): JsonElement = try {
        json.parseToJsonElement(Documents.decode(data))
    } catch (_: IllegalArgumentException) {
        throw CocException("JSON 文件格式不正确")
    }

    fun card(name: String, data: ByteArray): CardImport {
        guard(name, data)
        if (ext(name) == "xlsx" || ext(name) == "xlsm") {
            val sheets = XlsxCard.read(data)
            val d = XlsxCard.parse(sheets)
            return CardImport(d, sheets.joinToString("\n\n") { it.toText() }, emptyList(), d.attrs.size < 8)
        }
        if (Tavern.isPng(data) || ext(name) == "json") {
            val raw = if (Tavern.isPng(data)) Tavern.readPng(data) else readJson(data)
            if (!Tavern.isPng(data) && CardPack.matches(raw)) {
                val c = CardPack.read(raw)
                return CardImport(CardDraft(name = c.name, source = c.source), "姓名：${c.name}\n${c.backstory}", emptyList(), false, c)
            }
            val t = Tavern.parse(raw)
            return CardImport(t.draft, "姓名：${t.draft.name}\n${t.draft.backstory}", t.lore, true)
        }
        val text = documentText(name, data)
        val d = TextCard.parse(text)
        if (ext(name) == "pdf" || ext(name) == "docx") d.source = CardSource.Document
        return CardImport(d, text, emptyList(), d.attrs.size < 8)
    }

    fun book(name: String, data: ByteArray, role: BookRole, onProgress: (Int, Int) -> Unit = { _, _ -> }): Book {
        guard(name, data)
        val book = Book(newId(), role, title = name.substringBeforeLast('.').take(100), createdAt = System.currentTimeMillis())
        val png = Tavern.isPng(data)
        if (!png && ext(name) != "json") return book.copy(text = documentText(name, data, onProgress))
        val v = if (png) Tavern.readPng(data) else readJson(data)
        // 规则包自带用途标记，从哪个入口导入都算规则书
        if (RulePack.matches(v)) return RulePack.read(v, book.title)
        if (Lorebook.isLorebook(v)) return book.copy(kind = BookKind.Lorebook, entries = Lorebook.parse(v), title = v.get("name").str().take(100).ifEmpty { book.title })
        if (!Tavern.isCard(v)) return book.copy(text = pretty.encodeToString(v))
        val lore = Tavern.parse(v).lore.ifEmpty { throw CocException("这是酒馆角色卡，且没有内嵌世界书；请到角色卡页面导入") }
        return book.copy(kind = BookKind.Lorebook, entries = lore)
    }
}
