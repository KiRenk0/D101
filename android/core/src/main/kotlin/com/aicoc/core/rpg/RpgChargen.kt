package com.aicoc.core

object RpgChargen {
    private val buyCost = listOf(0, 1, 2, 3, 4, 5, 7, 9)

    // ---------- D&D ----------

    /** D&D 购点花费；超出 8–15 时返回 null */
    fun pointCost(scores: Iterable<Int>): Int? = scores.sumOf { if (it in 8..15) buyCost[it - 8] else return null }

    /** 4D6 去掉最低的一颗，共六项，从高到低 */
    fun rollScores(rng: Rng = Dice.crypto): List<Int> = List(6) { List(4) { rng(6) }.let { it.sum() - it.min() } }.sortedDescending()

    /** 种族另给的技能不占职业名额，这里是玩家可选的总数 */
    fun skillPicks(x: RpgSpec): Int = RpgSystem.of(x.system).let { (it.job(x.job)?.pick ?: 0) + (it.origin(x.origin)?.freeSkills ?: 0) }

    // ---------- 赛博朋克 ----------

    /** “语言:日语”归到语言 */
    private fun group(skill: String) = skill.substringBefore(':')

    fun skillCost(s: RuleSystem, skills: Map<String, Int>): Int = RpgSystem.of(s).let { def -> skills.entries.sumOf { it.value * (def.skills[group(it.key)]?.cost ?: 1) } }

    // ---------- 共用 ----------

    private fun jobOf(def: RpgSystem, name: String) = def.job(name) ?: throw CocException("没有“$name”这个${def.className}")
    private fun topLevel(s: RuleSystem) = if (s == RuleSystem.Dnd5e) 20 else 10
    private fun statRange(s: RuleSystem, def: RpgSystem) = if (s == RuleSystem.Dnd5e) 3..18 else def.statMin..def.statMax

    /** 按职业给出一套完整且合规的默认选择，手动车卡从它开始改。 */
    fun suggest(s: RuleSystem, job: String, origin: String = "", level: Int = 0, scores: List<Int>? = null): RpgSpec {
        val def = RpgSystem.of(s)
        val c = jobOf(def, job)
        val values = scores ?: def.scores
        return fit(
            RpgSpec(
                s, job = c.name, origin = def.origin(origin)?.name ?: def.origins[0].name, level = if (level > 0) level else if (s == RuleSystem.Cpred) 4 else 1,
                stats = c.order.zip(values).toMap(), weapons = c.weapons, armor = c.armor, shield = c.shield,
            ),
        )
    }

    fun check(x: RpgSpec): List<String> {
        val def = RpgSystem.of(x.system)
        val c = def.job(x.job) ?: return listOf("没有“${x.job}”这个${def.className}，可选：${def.classes.joinToString("、") { it.name }}")
        val o = def.origin(x.origin) ?: return listOf("没有“${x.origin}”这个${def.originName}，可选：${def.origins.joinToString("、") { it.name }}")
        val dnd = x.system == RuleSystem.Dnd5e
        val errors = mutableListOf<String>()
        val top = topLevel(x.system)
        if (x.level !in 1..top) errors += "${def.levelName}须在 1–$top 之间"
        val range = statRange(x.system, def)
        for (k in def.stats) (x.stats[k] ?: 0).let { if (it !in range) errors += "${k}须在 ${range.first}–${range.last} 之间，当前 $it" }
        for (w in x.weapons) if (def.weapons.none { it.name == w }) errors += "没有“$w”这件武器，可选：${def.weapons.joinToString("、") { it.name }}"
        if (def.armors.none { it.name == x.armor }) errors += "没有“${x.armor}”这种护甲，可选：${def.armors.joinToString("、") { it.name }}"
        if (dnd) {
            val own = x.skills.filterValues { it > 0 }.keys
            val bad = own.filter { it !in def.skills }
            if (bad.isNotEmpty()) errors += "没有这些技能：${bad.joinToString("、")}"
            if (own.count { it in def.skills && it !in c.skills } > o.freeSkills)
                errors += "${c.name}的技能只能从这些里选：${c.skills.joinToString("、")}${if (o.freeSkills > 0) "（另有 ${o.freeSkills} 项不限）" else ""}"
            val picks = skillPicks(x)
            if (own.size != picks) errors += "需要选 $picks 项技能，当前 ${own.size} 项"
            for (k in o.skills) if (k in own) errors += "${o.name}自带$k，不用再选"
            return errors
        }
        val sum = def.stats.sumOf { x.stats[it] ?: 0 }
        if (sum != def.statPoints) errors += "属性合计须为 ${def.statPoints}，当前 $sum"
        for ((k, v) in x.skills) {
            if (group(k) !in def.skills) errors += "没有“$k”这个技能"
            if (v < 0 || v > def.skillMax) errors += "${k}须在 0–${def.skillMax} 之间"
        }
        val low = def.required.filter { best(x.skills, it) < 2 }
        if (low.isNotEmpty()) errors += "这些基础技能至少为 2：${low.joinToString("、")}"
        val cost = skillCost(x.system, x.skills)
        if (cost != def.skillPoints) errors += "技能点须正好用完 ${def.skillPoints} 点，当前 $cost 点（标 ×2 的技能花费加倍）"
        return errors
    }

    /** “语言:日语”也算作语言 */
    private fun best(skills: Map<String, Int>, name: String): Int = skills.entries.filter { group(it.key) == name }.maxOfOrNull { it.value } ?: 0

    /** 把不合规的选择修成合规，尽量保留原意。职业必须有效。 */
    fun fit(spec: RpgSpec): RpgSpec {
        val def = RpgSystem.of(spec.system)
        val c = jobOf(def, spec.job)
        val o = def.origin(spec.origin) ?: def.origins[0]
        val range = statRange(spec.system, def)
        val fallback = c.order.zip(def.scores).toMap()
        val stats = def.stats.associateWithTo(LinkedHashMap()) { (spec.stats[it] ?: fallback.getValue(it)).coerceIn(range) }
        val x = spec.copy(
            origin = o.name, level = spec.level.coerceIn(1, topLevel(spec.system)), weapons = spec.weapons.filter { w -> def.weapons.any { it.name == w } }.ifEmpty { c.weapons },
            armor = if (def.armors.any { it.name == spec.armor }) spec.armor else c.armor,
        )
        if (x.system == RuleSystem.Dnd5e) {
            val picks = skillPicks(x)
            var free = o.freeSkills
            val chosen = linkedSetOf<String>()
            for (k in x.skills.filterValues { it > 0 }.keys + c.skills + def.skills.keys) {
                if (chosen.size >= picks || k in chosen || k !in def.skills || k in o.skills) continue
                if (k !in c.skills && free-- <= 0) continue
                chosen += k
            }
            return x.copy(stats = stats, skills = chosen.associateWith { 1 })
        }
        // 属性：多则从高的减，少则按优先顺序加
        repeat(stats.values.sum() - def.statPoints) {
            val k = c.order.asReversed().maxBy { stats.getValue(it) }
            stats[k] = stats.getValue(k) - 1
        }
        repeat(def.statPoints - stats.values.sum()) {
            val k = c.order.first { stats.getValue(it) < range.last }
            stats[k] = stats.getValue(k) + 1
        }

        fun cost(k: String) = def.skills.getValue(group(k)).cost
        val skills = x.skills.filter { group(it.key) in def.skills && it.value > 0 }.mapValuesTo(LinkedHashMap()) { minOf(it.value, def.skillMax) }
        for (k in def.required) if (best(skills, k) < 2) skills[skills.keys.firstOrNull { group(it) == k } ?: k] = 2
        var left = def.skillPoints - skillCost(x.system, skills)
        while (left < 0) {
            // 先从不是必备的低等级技能里扣
            val (k, v) = skills.entries.filter { it.value > if (group(it.key) in def.required) 2 else 0 }.minWith(compareBy({ it.value }, { it.key }))
            left += cost(k)
            if (v == 1) skills -= k else skills[k] = v - 1
        }
        val order = skills.entries.sortedWith(compareBy({ -it.value }, { it.key })).filter { it.value > 2 }.map { it.key } + c.skills + def.required + def.skills.keys
        for (k in order) while (left >= cost(k) && (skills[k] ?: 0) < def.skillMax) {
            skills[k] = (skills[k] ?: 0) + 1
            left -= cost(k)
        }
        return x.copy(stats = stats, skills = skills)
    }

    internal fun classResources(def: RpgSystem, c: RpgClass, level: Int, stats: Map<String, Int>): List<RpgResource> = buildList {
        add(RpgResource(RpgRules.HIT_DICE, level, level, RestKind.Long))
        for (x in c.resources) {
            val n = when {
                x.steps != null -> x.steps.lastOrNull { it[0] <= level }?.get(1) ?: 0
                x.stat != null -> maxOf(1, RpgRules.mod(stats[x.stat] ?: 10))
                else -> if (level >= x.from) level * x.perLevel else 0
            }
            if (n > 0) add(RpgResource(x.name, n, n, x.rest))
        }
        if (c.caster == "pact") {
            val n = if (level == 1) 1 else if (level <= 10) 2 else if (level <= 16) 3 else 4
            add(RpgResource("${minOf(5, (level + 1) / 2)}环法术位", n, n, RestKind.Short))
        } else if (c.caster != null) {
            val at = if (c.caster != "half") level else if (level < 2) 0 else (level + 1) / 2
            if (at > 0) def.slots[at - 1].forEachIndexed { i, n -> add(RpgResource("${i + 1}环法术位", n, n, RestKind.Long)) }
        }
    }

    /** 据选择算出角色卡。调用前应先通过 check。 */
    fun build(x: RpgSpec): Character {
        val def = RpgSystem.of(x.system)
        val c = def.job(x.job)!!
        val o = def.origin(x.origin)!!
        val armor = def.armors.first { it.name == x.armor }
        val stats = LinkedHashMap(x.stats)
        val card = Character(
            id = newId(), name = x.name.trim().ifEmpty { "未命名角色" }, system = x.system, occupation = c.name, attrs = Attrs(), era = "", luck = 0,
            weapons = x.weapons.map { w -> def.weapons.first { it.name == w } }.map { Weapon(it.name, it.skill, it.damage, it.range) },
            items = listOfNotNull(armor.name.takeIf { it != "无甲" }, "盾牌".takeIf { x.shield && x.system == RuleSystem.Dnd5e }),
        )
        if (x.system == RuleSystem.Cpred) {
            val hp = 10 + 5 * ((stats.getValue("体格") + stats.getValue("意志") + 1) / 2)
            val humanity = stats.getValue("共情") * 10
            return card.copy(
                hp = hp, hpMax = hp, luck = stats.getValue("幸运"),
                rpg = RpgSheet(
                    o.name, x.level, stats, x.skills.filterValues { it > 0 }, armor = armor.value, headArmor = armor.value,
                    resources = listOf(RpgResource(RpgRules.HUMANITY, humanity, humanity)), features = "${c.ability}：${c.note}",
                ),
            )
        }
        fun raise(k: String, by: Int) {
            stats[k] = stats.getValue(k) + by
        }
        for ((k, v) in o.bonus) raise(k, v)
        // 自选加值与等级提升都给优先属性，上限 20
        for (k in c.order.filter { it !in o.bonus }.take(o.free)) raise(k, 1)
        var points = c.asi.count { it <= x.level } * 2
        for (k in c.order) while (points > 0 && stats.getValue(k) < 20) {
            raise(k, 1)
            points--
        }

        fun mod(k: String) = RpgRules.mod(stats.getValue(k))
        var ac = armor.value + minOf(mod("敏捷"), armor.cap ?: 99) + if (x.shield) 2 else 0
        if (armor.name == "无甲" && c.unarmored != null && !(x.shield && c.unarmored == "感知")) ac += mod(c.unarmored)
        val con = mod("体质")
        val hp = maxOf(x.level, c.hd + con + (x.level - 1) * (c.hd / 2 + 1 + con) + x.level * o.hpPerLevel)
        return card.copy(
            hp = hp, hpMax = hp,
            rpg = RpgSheet(
                o.name, x.level, stats, (x.skills.filterValues { it > 0 }.keys + o.skills).associateWith { 1 }, c.saves, ac,
                resources = classResources(def, c, x.level, stats), features = o.note,
            ),
        )
    }

    /** D&D 升一级：增加生命、生命骰、职业资源与法术位。属性提升和新能力由玩家自己填。 */
    fun levelUp(card: Character): Pair<Character, String> {
        val r = card.rpg
        if (card.system != RuleSystem.Dnd5e || r == null) throw CocException("只有 D&D 角色可以自动升级")
        if (r.level >= 20) throw CocException("已经是最高等级")
        val def = RpgSystem.of(card.system)
        val c = def.job(card.occupation) ?: throw CocException("“${card.occupation}”不在内置职业里，请手动修改等级和生命")
        val level = r.level + 1
        val gain = maxOf(1, c.hd / 2 + 1 + RpgRules.mod(r.stats["体质"] ?: 10) + (def.origin(r.origin)?.hpPerLevel ?: 0))
        val fresh = classResources(def, c, level, r.stats)
        // 契约法术位升环后，旧的一档要去掉；自己添加的资源保留
        val builtIn = (classResources(def, c, r.level, r.stats) + fresh).map { it.name }.toSet()
        val next = card.copy(hp = card.hp + gain, hpMax = card.derived.hpMax + gain, rpg = r.copy(level = level, resources = fresh + r.resources.filter { it.name !in builtIn }))
        return next to "升到 $level 级，生命上限 +$gain${if (level in c.asi) "。这一级可以提升属性：把 2 点加到属性上" else ""}"
    }

    /** 空白卡，用于通用规则和导入。 */
    fun blank(s: RuleSystem, name: String = "未命名角色"): Character {
        val base = if (s == RuleSystem.Dnd5e) 10 else 5
        return Character(
            id = newId(), name = name, system = s, attrs = Attrs(), era = "", hp = 10, hpMax = 10, luck = 0,
            rpg = RpgSheet(stats = RpgSystem.of(s).stats.associateWith { base }, armor = if (s == RuleSystem.Dnd5e) 10 else 0),
        )
    }
}
