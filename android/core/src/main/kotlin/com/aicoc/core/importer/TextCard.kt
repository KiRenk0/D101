package com.aicoc.core.importer

import com.aicoc.core.CardSource
import com.aicoc.core.Dice
import com.aicoc.core.GameData
import com.aicoc.core.S
import com.aicoc.core.WS

/** 解析“.st 力量50敏捷60”以及“力量：50”这类文字卡。 */
object TextCard {
    private const val NAME = "[A-Za-z一-鿿][A-Za-z一-鿿:()/·\\x26]*?"

    private val st = Regex("(?:\\A|\\n)$S*[.。/]$S*(?:st|dst|人物卡录入)$S*", RegexOption.IGNORE_CASE)
    private val named = Regex("(?:\\A|\\n)$S*([^\\n0-9]{1,20}?)--(?=[^$WS])")
    private val lineHead = Regex("\\A[$WS#*\\-【\\[]+")
    private val titleTail = Regex("\\A[$WS*】\\]:]+")
    private val data = Regex("$NAME$S*[:=]?$S*[0-9]{1,3}(?![0-9])")
    private val dataWord = Regex("力量|体质|敏捷|技能|STR|CON|DEX", RegexOption.IGNORE_CASE)
    private val heading = Regex("\\A$S*#")
    private val pair = Regex("([A-Za-z一-鿿]{2,5})$S*[:=]$S*([^$WS,;|，；、。]+)")
    private val digits = Regex("[0-9]+")
    private val diceExpr = Regex("[0-9]*$S*[dD]$S*[0-9]+")
    private val value = Regex("($NAME)$S*[:=]?$S*([0-9]{1,3})(?![0-9])")
    private val hpMax = Regex("(?:HP|生命值?|体力值?)$S*[:=]?$S*[0-9]+$S*/$S*([0-9]{1,6})", RegexOption.IGNORE_CASE)
    private val mpMax = Regex("(?:MP|魔法值?)$S*[:=]?$S*[0-9]+$S*/$S*([0-9]{1,6})", RegexOption.IGNORE_CASE)

    fun parse(input: String): CardDraft {
        val d = CardDraft(CardSource.Text)
        var text = Dice.halfWidth(input).replace("\r\n", "\n").replace('\r', '\n')

        // .st 名字--力量50…
        val command = st.find(text)
        if (command != null) {
            text = text.replaceRange(command.range, "\n")
            // 去掉的部分换成一个换行，后面的内容仍从行首开始
            named.find(text)?.let { m ->
                d.name = m.groupValues[1].trim()
                text = text.replaceRange(m.range, "\n")
            }
        }

        // 文字字段与背景段落
        val story = mutableListOf<String>()
        val rest = mutableListOf<String>()
        var inStory = false
        for (line in text.split('\n')) {
            val head = line.replace(lineHead, "")
            val title = GameData.rules.storyFields.find { head.startsWith(it) }
            if (title != null) {
                inStory = true
                story += "【$title】${head.substring(title.length).replace(titleTail, "").trim()}"
                continue
            }
            if (inStory) {
                if (!(data.containsMatchIn(line) && dataWord.containsMatchIn(line)) && !heading.containsMatchIn(line)) {
                    if (line.isNotBlank()) story += line.trim()
                    continue
                }
                inStory = false
            }
            var left = line
            for (m in pair.findAll(line)) {
                val v = m.groupValues[2]
                val field = Drafts.textField(m.groupValues[1])
                if (field == null || digits.matches(v)) continue
                Drafts.setText(d, field, v.trimEnd('*'))
                left = left.replaceFirst(m.value, " ")
            }
            rest += left
        }
        d.backstory = story.joinToString("\n")

        val unknown = linkedSetOf<String>()
        // 伤害表达式里的 D6、DB 不是技能
        val body = rest.joinToString("\n").replace(diceExpr, " ")
        for (m in value.findAll(body)) {
            val name = m.groupValues[1]
            if (!Drafts.put(d, name, m.groupValues[2].toInt(), command != null)) unknown += name
        }
        // “HP 11/12”：后一个数是上限
        hpMax.find(body)?.let { d.hpMax = it.groupValues[1].toInt() }
        mpMax.find(body)?.let { d.mpMax = it.groupValues[1].toInt() }
        if (unknown.isNotEmpty()) d.warnings += "有些名称不认识，已忽略：${unknown.take(12).joinToString("、")}"
        return d
    }
}
