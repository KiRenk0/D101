package com.aicoc.core.importer

import com.aicoc.core.CardSource
import com.aicoc.core.CocException
import com.aicoc.core.GameData
import com.aicoc.core.S
import com.aicoc.core.Skills
import com.aicoc.core.Weapon
import org.xml.sax.Attributes
import org.xml.sax.SAXException
import java.io.IOException
import java.math.BigDecimal
import kotlin.math.floor

/** 单元格为 String、Double、null（空），或 [Merged]（合并区域中非左上角的格子，查找时跳过）。 */
data class SheetData(val name: String, val rows: List<List<Any?>>) {
    object Merged

    fun toText(): String = "# $name\n" + rows.map { r -> r.filter { it != null && it !== Merged }.joinToString(" ", transform = XlsxCard::show) }.filter { it.isNotEmpty() }.joinToString("\n")
}

object XlsxCard {
    private const val MAX_ROWS = 400
    private const val MAX_COLS = 120

    // ---------- 读取文件 ----------

    private val numeric = Regex("$S*-?[0-9]+(\\.[0-9]+)?$S*")
    private val ref = Regex("([A-Z]{1,3})([0-9]{1,7})")

    fun read(data: ByteArray): List<SheetData> = try {
        val files = Office.unzip(data) { it == "xl/workbook.xml" || it == "xl/_rels/workbook.xml.rels" || it == "xl/sharedStrings.xml" || (it.startsWith("xl/") && "sheet" in it && it.endsWith(".xml")) }
        fun need(path: String) = files[path] ?: throw IOException("缺少 $path")
        val sheets = Office.parse(need("xl/workbook.xml"), object : Office.Handler() {
            val list = mutableListOf<Pair<String, String>>()
            override fun start(name: String, a: Attributes) {
                if (name != "sheet") return
                // r:id 带命名空间，sheetId 不带
                val id = (0 until a.length).firstOrNull { a.getLocalName(it) == "id" && a.getURI(it).isNotEmpty() } ?: return
                list += a.getValue("name").orEmpty() to a.getValue(id)
            }
        }).list
        val targets = Office.parse(need("xl/_rels/workbook.xml.rels"), object : Office.Handler() {
            val map = mutableMapOf<String, String>()
            override fun start(name: String, a: Attributes) {
                if (name == "Relationship") map[a.getValue("Id").orEmpty()] = a.getValue("Target").orEmpty()
            }
        }).map
        val shared = files["xl/sharedStrings.xml"]?.let { Office.parse(it, SharedStrings()).list }.orEmpty()
        sheets.mapNotNull { (name, id) ->
            val target = targets[id] ?: return@mapNotNull null
            val path = if (target.startsWith('/')) target.drop(1) else "xl/$target"
            files[path]?.let { SheetData(name, Office.parse(it, SheetReader(shared)).rows()) }
        }
    } catch (e: Exception) {
        if (e is IOException || e is SAXException || e is IllegalArgumentException) throw CocException("无法读取这个表格。请确认它是 .xlsx 文件；旧版 .xls 请先用 Excel 或 WPS 另存为 .xlsx")
        throw e
    }

    /** 拼接富文本，跳过注音。 */
    private class SharedStrings : Office.Handler() {
        val list = mutableListOf<String>()
        private val item = StringBuilder()
        private var phonetic = false
        override fun start(name: String, a: Attributes) {
            when (name) {
                "si" -> item.clear()
                "rPh" -> phonetic = true
                "t" -> text.clear()
            }
        }

        override fun end(name: String) {
            when (name) {
                "si" -> list += item.toString()
                "rPh" -> phonetic = false
                "t" -> if (!phonetic) item.append(text)
            }
        }
    }

    private class SheetReader(private val shared: List<String>) : Office.Handler() {
        private val cells = HashMap<Int, Any?>()
        private var maxRow = 0
        private var maxCol = 0
        private var at: Pair<Int, Int>? = null
        private var type = ""
        private var value: String? = null
        private val inline = StringBuilder()
        private var phonetic = false

        private fun address(s: String?): Pair<Int, Int>? {
            val (col, row) = ref.matchEntire(s.orEmpty())?.destructured ?: return null
            return row.toInt() to col.fold(0) { n, c -> n * 26 + (c - 'A' + 1) }
        }

        private fun put(r: Int, c: Int, v: Any?) {
            if (r > MAX_ROWS || c > MAX_COLS) return
            cells[r * 1000 + c] = v
            maxRow = maxOf(maxRow, r)
            maxCol = maxOf(maxCol, c)
        }

        override fun start(name: String, a: Attributes) {
            when (name) {
                "c" -> {
                    at = address(a.getValue("r"))
                    type = a.getValue("t").orEmpty()
                    value = null
                    inline.clear()
                }
                "rPh" -> phonetic = true
                "v", "t" -> text.clear()
                "mergeCell" -> {
                    val (from, to) = a.getValue("ref").orEmpty().split(':').map(::address).takeIf { it.size == 2 } ?: return
                    if (from == null || to == null) return
                    for (r in from.first..minOf(to.first, MAX_ROWS)) for (c in from.second..minOf(to.second, MAX_COLS)) if (r to c != from) put(r, c, SheetData.Merged)
                }
            }
        }

        override fun end(name: String) {
            when (name) {
                "v" -> value = text.toString()
                "rPh" -> phonetic = false
                "t" -> if (!phonetic) inline.append(text)
                "c" -> at?.let { (r, c) -> put(r, c, cell()) }
            }
        }

        /** 公式取缓存值；错误值、布尔值视为空。 */
        private fun cell(): Any? = when (type) {
            "s" -> value?.trim()?.toIntOrNull()?.let(shared::getOrNull)?.let(::plain)
            "inlineStr" -> plain(inline.toString())
            "str" -> plain(value.orEmpty())
            "b", "e", "d" -> null
            else -> value?.trim()?.toDoubleOrNull()
        }

        fun rows(): List<List<Any?>> = (1..maxRow).map { r -> (1..maxCol).map { c -> cells[r * 1000 + c] } }
    }

    private fun plain(s: String): Any? = if (numeric.matches(s)) s.trim().toDouble() else s.trim().ifEmpty { null }

    internal fun show(c: Any?): String = when (c) {
        is Double -> if (c % 1 == 0.0) c.toLong().toString() else BigDecimal.valueOf(c).toPlainString()
        is String -> c
        else -> ""
    }

    // ---------- 识别角色卡 ----------

    private val nameHead = Regex("技能|技能名|技能名称|名称")
    private val totalHead = Regex("成功率|总值|总计|合计|成功|普通|技能值|数值|常规")
    private val partHead = Regex("初始|初始值|基础|基础值|成长|职业|职业点|职业点数|兴趣|兴趣点|兴趣点数")
    private val groupTail = Regex("[①-⑳0-9:]+\\z")
    private val onlyMark = Regex("[☆★○●√✓]")
    private val onlyDigits = Regex("[0-9]+")
    private val weaponHead = Regex("武器|武器名|武器名称")
    private val damageHead = Regex("伤害|武器伤害")
    private val weaponCols = listOf(Regex("技能|使用技能|类型|武器类型"), Regex("射程|基础射程"), Regex("次数|每轮|攻击次数|每回合"), Regex("装弹量|弹药|装弹"), Regex("故障|故障值"))

    private fun label(c: Any?) = if (c is String) Skills.cleanLabel(c) else ""
    private fun round(v: Double) = floor(v + 0.5).toInt()

    private class Found(val value: Any, val col: Int)

    /** 右侧第一个有内容的格子，跳过空白和合并格。 */
    private fun right(row: List<Any?>, c: Int, reach: Int): Found? {
        var blanks = 0
        var i = c + 1
        while (i < row.size && blanks < reach) {
            val v = row[i]
            if (v == null) blanks++ else if (v !== SheetData.Merged) return Found(v, i)
            i++
        }
        return null
    }

    private fun numberNear(rows: List<List<Any?>>, r: Int, c: Int, same: (String) -> Boolean): Double? {
        // 右侧：允许先经过同一属性的另一种写法（力量 | STR | 50）
        var at = right(rows[r], c, 4)
        (at?.value as? String)?.let { if (same(it)) at = right(rows[r], at.col, 4) }
        (at?.value as? Double)?.let { return it }
        for (i in r + 1 until minOf(rows.size, r + 4)) {
            when (val v = rows[i].getOrNull(c)) {
                is Double -> return v
                is String -> {
                    if (!same(v)) return null
                    (right(rows[i], c, 4)?.value as? Double)?.let { return it }
                }
            }
        }
        return null
    }

    private fun groupOf(s: String): String? = Skills.normalize(s.replace(groupTail, "") + ":x").substringBefore(':').takeIf { it in GameData.rules.skillGroups }

    private fun readSkillTables(rows: List<List<Any?>>, d: CardDraft): Boolean {
        var found = false
        rows.forEachIndexed { r, row ->
            val starts = row.indices.filter { nameHead.matches(label(row[it])) }
            starts.forEachIndexed table@{ k, start ->
                val end = starts.getOrElse(k + 1) { row.size }
                var total = -1
                val parts = mutableListOf<Int>()
                for (c in start + 1 until end) {
                    // 表头常占两行
                    val h = listOf(label(row[c]), label(rows.getOrNull(r + 1)?.getOrNull(c)))
                    if (total < 0 && h.any(totalHead::matches)) total = c
                    if (h.any(partHead::matches)) parts += c
                }
                if (total < 0 && parts.isEmpty()) return@table
                val firstNumber = (parts + if (total < 0) Int.MAX_VALUE else total).min()
                var blank = 0
                var i = r + 1
                while (i < rows.size && blank < 6) {
                    val line = rows[i++]
                    val texts = line.subList(minOf(start, line.size), minOf(firstNumber, line.size)).filterIsInstance<String>()
                    if (texts.isEmpty()) {
                        blank++
                        continue
                    }
                    val raw = Skills.cleanLabel(texts[0])
                    if (nameHead.matches(raw)) break
                    blank = 0
                    var value = line.getOrNull(total) as? Double ?: parts.mapNotNull { line.getOrNull(it) as? Double }.takeIf { it.isNotEmpty() }?.sum() ?: continue
                    if (value !in 0.0..200.0) continue
                    if (value > 0 && value < 1) value *= 100
                    val spec = texts.getOrNull(1)?.takeUnless(onlyMark::matches)?.let(Skills::cleanLabel).orEmpty()
                    val group = groupOf(raw)
                    val name = Skills.normalize(if (group == null || '(' in raw) raw else if (spec.isNotEmpty()) "$group:$spec" else if (group == "格斗") Skills.BRAWL else "")
                    if (name.isEmpty() || (!Skills.isKnown(name) && total < 0)) continue
                    d.skills[name] = round(value)
                    found = true
                }
            }
        }
        return found
    }

    /** 没有标准表头时的退路：已知技能名右侧连续数字取最大（总值总是最大）。 */
    private fun guessSkills(rows: List<List<Any?>>, d: CardDraft) {
        for (row in rows) for (i in row.indices) {
            val label = label(row[i])
            val name = Skills.normalize(label)
            if (name.isEmpty() || !Skills.isKnown(name) || Drafts.slotOf(label) != null) continue
            val max = generateSequence(right(row, i, 3)) { right(row, it.col, 1) }.map { it.value as? Double }.takeWhile { it != null }.maxOfOrNull { it!! } ?: continue
            if (max in 0.0..200.0) d.skills[name] = round(max)
        }
    }

    private fun readWeapons(rows: List<List<Any?>>, d: CardDraft) {
        rows.forEachIndexed { r, row ->
            val nameCol = row.indexOfFirst { weaponHead.matches(label(it)) }
            if (nameCol < 0) return@forEachIndexed
            fun col(re: Regex) = row.indices.firstOrNull { it != nameCol && re.matches(label(row[it])) } ?: -1
            val dmg = col(damageHead)
            if (dmg < 0) return@forEachIndexed
            val cols = weaponCols.map(::col)
            for (i in r + 1 until minOf(rows.size, r + 12)) {
                fun text(c: Int, max: Int) = show(rows[i].getOrNull(c)).take(max)
                val name = text(nameCol, 60)
                val damage = text(dmg, 60)
                if (name.isEmpty() || damage.isEmpty() || onlyDigits.matches(name)) continue
                d.weapons += Weapon(name, Skills.normalize(text(cols[0], 40)).ifEmpty { Skills.BRAWL }, damage, text(cols[1], 30), text(cols[2], 20).ifEmpty { "1" }, text(cols[3], 20), text(cols[4], 10))
            }
        }
    }

    fun parse(sheets: List<SheetData>): CardDraft {
        // 半自动卡常带说明页和职业表，只用识别到最多属性的那一页取主数据
        val drafts = sheets.map { parseSheet(it.rows) }.sortedBy { Drafts.missingAttrs(it).size }
        val best = drafts.firstOrNull() ?: CardDraft(CardSource.Xlsx)
        val missing = Drafts.missingAttrs(best).size
        if (missing > 4) {
            val d = if (missing == 8) CardDraft(CardSource.Xlsx) else best
            d.warnings += "表格里没有找到 COC 角色卡的属性栏，请确认文件是否正确，或改用 AI 整理"
            return d
        }
        for (x in drafts.drop(1).filter { Drafts.missingAttrs(it).size > 4 }) {
            if (best.backstory.isEmpty()) best.backstory = x.backstory
            if (best.weapons.isEmpty()) best.weapons = x.weapons
        }
        return best
    }

    private fun parseSheet(rows: List<List<Any?>>): CardDraft {
        val d = CardDraft(CardSource.Xlsx)
        val seen = mutableSetOf<Slot>()
        val story = mutableListOf<String>()
        val titles = GameData.rules.storyFields
        rows.forEachIndexed { r, row ->
            row.forEachIndexed cell@{ c, cell ->
                val s = label(cell)
                if (s.isEmpty()) return@cell
                val slot = Drafts.slotOf(s)
                if (slot != null) {
                    if (slot in seen) return@cell
                    val n = numberNear(rows, r, c) { Drafts.slotOf(it)?.key == slot.key }
                    if (n != null && n > 0 && n < 1000) {
                        seen += slot
                        Drafts.put(d, s, round(n))
                    }
                    return@cell
                }
                val field = Drafts.textField(s)
                if (field != null) {
                    val v = right(row, c, 3)?.value
                    if (v is String && Drafts.slotOf(v) == null && Skills.cleanLabel(v) !in GameData.rules.textFields) Drafts.setText(d, field, v)
                    return@cell
                }
                if (s !in titles) return@cell
                val body = right(row, c, 3)?.value ?: rows.getOrNull(r + 1)?.getOrNull(c)
                if (body is String && Skills.cleanLabel(body) !in titles) story += "【$s】$body"
            }
        }
        d.backstory = story.joinToString("\n")
        if (!readSkillTables(rows, d)) {
            guessSkills(rows, d)
            if (d.skills.isNotEmpty()) d.warnings += "没有找到标准的技能表头，技能值是按位置推测的，请逐项核对"
        }
        readWeapons(rows, d)
        return d
    }
}
