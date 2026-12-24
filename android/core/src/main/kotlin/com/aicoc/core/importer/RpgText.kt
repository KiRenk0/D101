package com.aicoc.core.importer

import com.aicoc.core.*

/**
 * @param warnings 需要用户核对的事项
 * @param needsAi 识别不足，建议用 AI 整理
 */
@kotlinx.serialization.Serializable
data class RpgImport(val character: Character, val warnings: List<String>, val needsAi: Boolean)

/** 从文字里读出 COC 以外规则的角色卡，如“力量 16（+3）”“察觉 +5”“生命 12/12”。 */
object RpgText {
    private const val WORD = "(?:[A-Za-z]+(?: [A-Za-z]+)+|[A-Za-z\\u4e00-\\u9fff][A-Za-z\\u4e00-\\u9fff:]*)"
    private val field = Regex("(姓名|名字|角色名|种族|文化背景|出身|职业|性别|年龄|玩家)$S*[:=]$S*([^$WS,;|，；、。]+)")
    private val pair = Regex("($WORD)$S*[:=]?$S*([+\\-]?[0-9]{1,4})(?![0-9dD])(?:$S*/$S*([0-9]{1,4}))?")
    private val diceExpr = Regex("[0-9]*$S*[dD]$S*[0-9]+(?:$S*[+\\-]$S*[0-9]+)?")
    private val jobLevel = Regex("(.+?)([0-9]{1,2})级?")

    private fun vital(name: String): String? = when (name.uppercase()) {
        "HP", "生命", "生命值", "体力" -> "hp"
        "AC", "护甲等级", "防御等级", "SP", "护甲", "护甲值", "躯干护甲" -> "armor"
        "头部护甲", "头盔" -> "head"
        "等级", "LV", "LEVEL", "职业等级" -> "level"
        "年龄" -> "age"
        "人性" -> "humanity"
        else -> null
    }

    // 前后不能再有文字，等同于 \b 但不受平台差异影响
    private fun word(s: String) = "(?<![\\p{L}\\p{N}_])$s(?![\\p{L}\\p{N}_])"
    private fun either(chinese: String, vararg codes: String) = Regex("$chinese|${codes.joinToString("|", transform = ::word)}", RegexOption.IGNORE_CASE)
    private val empathy = either("共情", "EMP")
    private val reflex = either("反应", "REF")
    private val wisdom = either("感知", "WIS")
    private val charisma = either("魅力", "CHA")
    private val cocOnly = either("体型|教育", "SIZ", "EDU")

    /** 按出现的属性名猜测是哪套规则，拿不准时当作 COC。 */
    fun guess(text: String): RuleSystem = when {
        empathy in text && reflex in text -> RuleSystem.Cpred
        wisdom in text && charisma in text && cocOnly !in text -> RuleSystem.Dnd5e
        else -> RuleSystem.Coc7
    }

    fun parse(system: RuleSystem, input: String, source: CardSource = CardSource.Text): RpgImport {
        val def = RpgSystem.of(system)
        val dnd = system == RuleSystem.Dnd5e
        val cp = system == RuleSystem.Cpred
        val text = Dice.halfWidth(input).replace("\r\n", "\n").replace('\r', '\n')
        val fields = field.findAll(text).toList()
        fun get(vararg keys: String) = fields.firstOrNull { it.groupValues[1] in keys }?.groupValues?.get(2).orEmpty()
        val name = get("姓名", "名字", "角色名")
        var job = get("职业").ifEmpty { def.classes.firstOrNull { it.name in text }?.name.orEmpty() }
        // “战士3”这样的写法
        var level = 0
        jobLevel.matchEntire(job)?.let {
            job = it.groupValues[1]
            level = it.groupValues[2].toInt()
        }

        val stats = linkedMapOf<String, Int>()
        val raw = mutableListOf<Triple<String, Int, Boolean>>()
        val vitals = mutableMapOf<String, Int>()
        var max: Int? = null
        for (m in pair.findAll(diceExpr.replace(text, " "))) {
            val (label, number, top) = m.destructured
            val v = number.toInt()
            val kind = vital(label.trim())
            if (kind != null) {
                vitals[kind] = v
                if (kind == "hp" && top.isNotEmpty()) max = top.toInt()
                continue
            }
            val key = RpgRules.canonical(system, label.trim())
            if (key !in def.stats) raw += Triple(key, v, number[0] == '+' || number[0] == '-') else if (key !in stats) stats[key] = v
        }
        vitals["level"]?.let { level = it }
        level = (if (level == 0) (if (cp) 4 else 1) else level).coerceIn(1, 99)

        val skills = linkedMapOf<String, Int>()
        val saves = linkedSetOf<String>()
        fun add(k: String, v: Int) {
            if (k !in skills) skills[k] = v
        }
        for ((k, v, signed) in raw) {
            if (system == RuleSystem.Custom) add(k.take(60), v.coerceIn(-999, 999))
            else if (cp) {
                // 超过 10 的是“属性 + 等级”的总值
                def.skills[k.substringBefore(':')]?.let { add(k.take(60), (if (v > 10) v - (stats[it.stat] ?: 5) else v).coerceIn(0, 10)) }
            } else {
                // 卡上写的是最终加值，倒推是否熟练
                val save = k.endsWith("豁免")
                val stat = if (save) RpgRules.canonical(system, k.dropLast(2)) else def.skills[k]?.stat
                if (stat == null || stat !in def.stats || !signed) continue
                val over = v - RpgRules.mod(stats[stat] ?: 10)
                val prof = RpgRules.proficiency(level)
                if (over < prof) continue
                if (save) saves += stat else skills[k] = if (over >= prof * 2) 2 else 1
            }
        }

        val missing = def.stats.filter { it !in stats }
        val warnings = buildList {
            if (missing.isNotEmpty()) add("未识别到属性：${missing.joinToString("、")}（暂按 ${if (dnd) 10 else 5} 处理）")
            if ("hp" !in vitals) add("未识别到生命值")
            if (name.isEmpty()) add("未识别到姓名")
            if (skills.isEmpty()) add("未识别到技能")
            for ((k, v) in stats) if (v !in if (dnd) 1..30 else 0..20) add("${k}为 $v，超出常见范围")
        }

        val blank = RpgChargen.blank(system)
        val all = blank.rpg!!.stats + stats.mapValues { it.value.coerceIn(-999, 999) }
        val hp = vitals["hp"]
        val hpMax = (max ?: hp ?: if (cp) 10 + 5 * ((all.getValue("体格") + all.getValue("意志") + 1) / 2) else 10).coerceIn(1, 999)
        val cls = def.job(job)
        val resources = when {
            dnd && cls != null -> RpgChargen.classResources(def, cls, minOf(level, 20), all)
            cp -> (all.getValue("共情") * 10).coerceIn(0, 999).let { listOf(RpgResource(RpgRules.HUMANITY, (vitals["humanity"] ?: it).coerceIn(0, it), it)) }
            else -> emptyList()
        }
        val armor = vitals["armor"]
        val card = blank.copy(
            source = source, backstory = input.trim().take(20000), name = name.take(60).ifEmpty { blank.name }, occupation = job.take(60), gender = get("性别").take(20), playerName = get("玩家").take(60),
            age = (vitals["age"] ?: 25).coerceIn(1, 999), hpMax = hpMax, hp = (hp ?: hpMax).coerceIn(0, hpMax), luck = if (cp) all.getValue("幸运").coerceIn(0, 999) else 0,
            rpg = blank.rpg.copy(
                origin = get("种族", "文化背景", "出身").take(60), level = level, stats = all, skills = skills, saves = saves.toList(), resources = resources,
                armor = (armor ?: blank.rpg.armor).coerceIn(0, 999), headArmor = (vitals["head"] ?: if (cp) armor ?: 0 else 0).coerceIn(0, 999),
            ),
        )
        return RpgImport(card, warnings, if (system == RuleSystem.Custom) skills.isEmpty() else missing.isNotEmpty())
    }

    /** 读取任意支持的文件。酒馆卡保留名字、头像与背景。 */
    fun from(system: RuleSystem, file: CardImport): RpgImport {
        val x = parse(system, file.text, file.draft.source)
        if (file.draft.source != CardSource.Tavern) return x
        val c = x.character
        return x.copy(character = c.copy(name = file.draft.name.orEmpty().trim().take(60).ifEmpty { c.name }, avatar = file.draft.avatar?.ifEmpty { null }, backstory = file.draft.backstory.take(20000)), needsAi = true)
    }
}
