package com.aicoc.core

object Skills {
    const val CREDIT = "信用评级"
    const val MYTHOS = "克苏鲁神话"
    const val BRAWL = "格斗:斗殴"

    private val t get() = GameData.rules
    val all: List<String> by lazy { t.skills.keys.toList() }

    private val spaces = Regex("$S+")
    private val marks = Regex("[★☆●○*Ω]")
    private val bracket = Regex("[（(【\\[]([^）)】\\]]*)[）)】\\]]?\\z")
    private val zhEn = Regex("([一-鿿]+)[(/]?([A-Za-z]{2,4})\\)?")
    private val enZh = Regex("([A-Za-z]{2,4})[(/]?([一-鿿]+)\\)?")

    /** 统一技能名写法：全半角、括号专精、常见别名。 */
    fun normalize(raw: String): String {
        var s = Dice.halfWidth(raw.trim()).replace(spaces, "").replace(marks, "")
        bracket.find(s)?.let { m -> s = s.substring(0, m.range.first) + if (m.groupValues[1].isEmpty()) "" else ":${m.groupValues[1]}" }
        s = s.trimEnd(':')
        if (s.equals("cm", ignoreCase = true)) s = "CM"
        t.aliases[s]?.let { return it }
        val i = s.indexOf(':')
        if (i < 0) return s
        val group = s.substring(0, i)
        val full = "${t.groupAliases[group] ?: group}:${s.substring(i + 1)}"
        return t.aliases[full] ?: full
    }

    fun base(name: String, attrs: Attrs): Int {
        t.skills[name]?.let { b ->
            return if (!b.isString) b.content.toInt() else if (b.content == "EDU") attrs.EDU else attrs.DEX / 2
        }
        return t.specialBase[name] ?: t.skillGroups[name.substringBefore(':')] ?: 0
    }

    fun isKnown(name: String): Boolean = name in t.skills || name in t.specialBase || (':' in name && name.substringBefore(':') in t.skillGroups)

    /** 返回属性代码、LUCK、SAN，或 null。 */
    fun attrOf(name: String): String? = t.attrAliases[name.trim().uppercase()]

    /** 去掉空白、冒号和中英并列写法，返回标签本身，如“力量 STR：”→“力量”。 */
    fun cleanLabel(raw: String): String {
        val s = Dice.halfWidth(raw).replace(spaces, "").trimEnd(':', '=')
        val (zh, en) = zhEn.matchEntire(s)?.destructured?.let { (a, b) -> a to b }
            ?: enZh.matchEntire(s)?.destructured?.let { (a, b) -> b to a }
            ?: return s
        attrOf(zh)?.let { if (it == attrOf(en)) return zh }
        return if (t.vitals[zh] != null && t.vitals[zh] == t.vitals[en.uppercase()]) zh else s
    }
}
