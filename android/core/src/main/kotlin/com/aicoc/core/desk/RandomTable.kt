package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.Serializable

/** 随机表的一行或牌堆里的一种牌。牌堆里 from–to 的个数就是张数。 */
@Serializable
data class TableRow(val from: Int, val to: Int, val text: String)

/**
 * 随机表或牌堆，存在资料库里。内容只给房主和 KP 看，玩家只看到抽出的结果。
 * @param deck 牌堆：抽出的不放回，抽完再洗
 * @param dice 掷什么骰子，牌堆不用
 */
@Serializable
data class RandomTable(
    val id: String,
    val title: String = "",
    @EncodeDefault(EncodeDefault.Mode.NEVER) val deck: Boolean = false,
    val dice: String = "",
    val rows: List<TableRow> = emptyList(),
    val createdAt: Long = 0,
) {
    /** 检查长度与取值。来自文件或备份的必须先过这里。 */
    fun checked(): RandomTable {
        if (rows.size !in 1..MAX_ROWS || rows.any { it.text.trim().length !in 1..500 || it.to < it.from }) throw CocException("每行应为 1–500 字")
        for (i in 1 until rows.size) if (rows[i].from != rows[i - 1].to + 1) throw CocException("第 ${i + 1} 行的编号接不上前一行")
        val first = rows.first().from
        val last = rows.last().to
        if (last - first >= MAX_ROWS) throw CocException("总数不能超过 $MAX_ROWS")
        if (deck) return this
        val range = Dice.range(dice)
        return if (range.min == first && range.max == last) this else throw CocException("$dice 会掷出 ${range.min}–${range.max}，编号却是 $first–$last")
    }

    /** 写回可以编辑的文字。 */
    fun toText(): String {
        if (deck) return rows.joinToString("\n") { if (it.to > it.from) "${it.text}×${it.to - it.from + 1}" else it.text }
        val first = rows.first().from
        val last = rows.last().to
        val plain = first > 0 && last % first == 0 && dice == "${first}D${last / first}"
        return (if (plain) "" else "骰子：$dice\n") + rows.joinToString("\n") { if (it.to > it.from) "${it.from}-${it.to}：${it.text}" else "${it.from}：${it.text}" }
    }

    val cards: Int get() = rows.last().to - rows.first().from + 1

    /** 牌堆里还没抽出的牌。drawn 为上次洗牌后抽出的；改过牌堆后，已经没有的牌不影响其余。 */
    fun left(drawn: List<String>): List<String> {
        val all = rows.flatMapTo(ArrayList()) { r -> List(r.to - r.from + 1) { r.text } }
        for (d in drawn) all.remove(d)
        return all
    }

    /** 抽一次。结果只由骰子决定。 */
    fun draw(drawn: List<String>, rng: Rng): DrawEvent {
        if (!deck) {
            val roll = Dice.roll(dice, rng)
            return DrawEvent(id, title, rows.first { roll.total in it.from..it.to }.text, roll)
        }
        val now = left(drawn)
        val from = now.ifEmpty { left(emptyList()) }
        return DrawEvent(id, title, from[rng(from.size) - 1], left = from.size - 1, shuffled = now.isEmpty())
    }

    companion object {
        const val MAX_ROWS = 1000
        private val numbered = Regex("([0-9]{1,3})(?:$S*[-–—~～至]$S*([0-9]{1,3}))?($S*[:：.、,，|)）]$S*|$S+)([^$WS].*)")
        private val copies = Regex("([^$WS].*?)$S*[×xX*]$S*([0-9]{1,3})")
        private val header = Regex("(?:骰子|dice)$S*[:：]$S*(.+)", RegexOption.IGNORE_CASE)

        /**
         * 从文字读出各行。写了编号（“1-3：雨”）时按编号，否则逐行依次编号，行尾“×3”表示占三份。
         * 第一行可以写“骰子：2D6”。编号不连续或与骰子对不上时抛出。
         */
        fun parse(text: String, deck: Boolean, id: String = "", title: String = ""): RandomTable {
            var lines = text.replace("\r\n", "\n").split('\n').map { it.trim() }.filter { it.isNotEmpty() }
            var dice = ""
            lines.firstOrNull()?.let(header::matchEntire)?.let {
                dice = Dice.normalize(it.groupValues[1])
                lines = lines.drop(1)
            }
            if (lines.isEmpty()) throw CocException("还没有内容，每行写一条")
            if (lines.size > MAX_ROWS) throw CocException("最多 $MAX_ROWS 行")
            val hits = lines.map(numbered::matchEntire)
            var rows = if (hits.any { it == null }) emptyList() else hits.map { m ->
                val g = m!!.groupValues
                TableRow(number(g[1]), number(g[2].ifEmpty { g[1] }), unquote(g[4]))
            }
            val gap = rows.indices.firstOrNull { i -> rows[i].to < rows[i].from || (i > 0 && rows[i].from != rows[i - 1].to + 1) }
            // 只用空格隔开时，“3 个哥布林”也会被当成编号，编号不连续就按普通文字处理
            if (gap != null) if (hits.any { it!!.groupValues[3].isBlank() }) rows = emptyList() else throw CocException("第 ${gap + 1} 行的编号接不上前一行")
            if (rows.isEmpty()) {
                var next = 1
                rows = lines.map { l ->
                    val m = copies.matchEntire(l)
                    val n = m?.groupValues?.get(2)?.toInt()?.coerceAtLeast(1) ?: 1
                    TableRow(next, next + n - 1, unquote(m?.groupValues?.get(1) ?: l)).also { next += n }
                }
            }
            if (deck) dice = "" else if (dice.isEmpty()) dice = guess(rows.first().from, rows.last().to)
            return RandomTable(id, title, deck, dice, rows).checked()
        }

        /** 随程序附带的牌堆和随机表。 */
        fun samples(): List<RandomTable> = json.decodeFromString<List<RandomTable>>(GameData.text("tables.json")).map { it.checked() }

        /** 百分骰的 00 是 100。 */
        private fun number(s: String) = if (s == "00") 100 else s.toInt()
        private fun unquote(s: String) = if (s.length > 1 && s.first() == '"' && s.last() == '"') s.substring(1, s.length - 1).replace("\"\"", "\"") else s

        /** 1–20 是 1D20，2–12 是 2D6。 */
        private fun guess(from: Int, to: Int) = if (from > 0 && to % from == 0) "${from}D${to / from}" else throw CocException("编号从 $from 到 $to，看不出用什么骰子。请在第一行写明，例如“骰子：2D6”")
    }
}
