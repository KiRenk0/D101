package com.aicoc.core

import kotlinx.serialization.Serializable
import kotlin.math.floor

/** 在初始值之上投入的点数。 */
@Serializable
data class Allocation(val occupation: Map<String, Int> = emptyMap(), val interest: Map<String, Int> = emptyMap())

/** @param errors 违规说明；为空即合规 */
@Serializable
data class AllocationCheck(val errors: List<String>, val occupationLeft: Int, val interestLeft: Int)

object Chargen {
    const val SKILL_CAP = 90
    private val t get() = GameData.rules

    fun find(name: String): Occupation? = t.occupations.find { it.name == name.trim() }
    fun occupationPoints(o: Occupation, a: Attrs): Int = a.EDU * o.edu + (o.plus?.maxOf { a[it] * 2 } ?: 0)
    fun interestPoints(a: Attrs): Int = a.INT * 2

    // ---------- 属性 ----------

    fun rollAttrs(rng: Rng = Dice.crypto): Attrs = Attrs.of { Dice.roll(t.attrDice.getValue(it.name), rng).total }

    fun rollLuck(age: Int, rng: Rng = Dice.crypto): Int {
        fun once() = Dice.roll(t.attrDice.getValue("LUCK"), rng).total
        return if (Rules.ageRule(age).luckTwice) maxOf(once(), once()) else once()
    }

    fun checkPointBuy(a: Attrs): List<String> {
        val r = t.pointBuy
        val sum = Attr.entries.sumOf { a[it] }
        return Attr.entries.filter { a[it] < r.min || a[it] > r.max }.map { "${Rules.name(it)}须在 ${r.min}–${r.max} 之间" } +
            if (sum != r.total) listOf("属性合计须为 ${r.total}，当前 $sum") else emptyList()
    }

    /** 自动分摊年龄扣点：每次从最高的属性扣。扣不出来时返回 null。 */
    fun autoAgeSplit(a: Attrs, age: Int): Map<Attr, Int>? {
        val rule = Rules.ageRule(age)
        val split = linkedMapOf<Attr, Int>()
        fun left(k: Attr) = a[k] - (split[k] ?: 0)
        repeat(rule.deduct) {
            val top = rule.deductFrom.reduce { x, y -> if (left(y) > left(x)) y else x }
            if (left(top) <= 1) return null
            split[top] = (split[top] ?: 0) + 1
        }
        return split
    }

    // ---------- 技能分配 ----------

    private fun matches(pattern: String, skill: String) = pattern == "*" || if (pattern.endsWith(":*")) skill.startsWith(pattern.dropLast(1)) else pattern == skill

    private fun slotsOf(o: Occupation): List<List<String>> =
        o.skills.map { listOf(it) } + o.choices.orEmpty().flatMap { c -> List(c.pick) { c.from } } + List(o.free) { listOf("*") }

    /** 返回放不进本职技能栏位的技能（二分图匹配，栏位可互相调剂）。 */
    fun unmatchedSkills(o: Occupation, skills: Collection<String>): List<String> {
        val slots = slotsOf(o)
        val owner = arrayOfNulls<String>(slots.size)
        fun place(skill: String, tried: MutableSet<Int>): Boolean {
            for (i in slots.indices) {
                if (i in tried || slots[i].none { matches(it, skill) }) continue
                tried += i
                val old = owner[i]
                if (old == null || place(old, tried)) {
                    owner[i] = skill
                    return true
                }
            }
            return false
        }
        return skills.filterNot { place(it, mutableSetOf()) }
    }

    fun describe(o: Occupation): String {
        fun show(s: String) = s.replace(":*", "（任一专精）")
        return (
            o.skills.map(::show) + o.choices.orEmpty().map { c -> "从[${c.from.joinToString("、", transform = ::show)}]选 ${c.pick} 项" } +
                if (o.free > 0) listOf("任意自选 ${o.free} 项") else emptyList()
            ).joinToString("；")
    }

    fun check(a: Attrs, o: Occupation, x: Allocation, cap: Int = SKILL_CAP): AllocationCheck {
        val errors = linkedSetOf<String>()
        for ((k, v) in x.occupation.entries + x.interest.entries) {
            if (v < 0) errors += "${k}的点数须为非负整数"
            if (k == Skills.MYTHOS) errors += "车卡时不能给克苏鲁神话加点" else if (!Skills.isKnown(k)) errors += "没有“$k”这个技能"
        }
        val bad = unmatchedSkills(o, x.occupation.filter { it.key != Skills.CREDIT && it.value > 0 }.keys)
        if (bad.isNotEmpty()) errors += "职业点不能用于：${bad.joinToString("、")}（${o.name}的本职技能为：${describe(o)}）"
        val values = skillValues(a, x)
        for ((k, v) in values) if (k != Skills.CREDIT && v > maxOf(cap, Skills.base(k, a))) errors += "${k}为 $v，超过上限 $cap"
        val credit = values[Skills.CREDIT] ?: 0
        if (credit !in o.credit[0]..o.credit[1]) errors += "信用评级须在 ${o.credit[0]}–${o.credit[1]} 之间，当前 $credit"
        val op = occupationPoints(o, a)
        val ip = interestPoints(a)
        val ol = op - x.occupation.values.sum()
        val il = ip - x.interest.values.sum()
        if (ol < 0) errors += "职业点超支 ${-ol} 点（上限 $op）"
        if (il < 0) errors += "兴趣点超支 ${-il} 点（上限 $ip）"
        return AllocationCheck(errors.toList(), ol, il)
    }

    fun skillValues(a: Attrs, x: Allocation): Map<String, Int> {
        val values = linkedMapOf<String, Int>()
        for ((k, v) in x.occupation.entries + x.interest.entries) if (v != 0) values[k] = (values[k] ?: Skills.base(k, a)) + v
        return values
    }

    /** 把不合规的分配修成合规：去掉非法技能、按比例缩放、补足剩余点数。 */
    fun fit(a: Attrs, o: Occupation, x: Allocation, cap: Int = SKILL_CAP): Allocation {
        fun clean(r: Map<String, Int>) =
            r.filter { it.key != Skills.CREDIT && it.key != Skills.MYTHOS && Skills.isKnown(it.key) && it.value > 0 }.toList().sortedByDescending { it.second }

        val room = mutableMapOf<String, Int>()
        fun spread(want: List<Pair<String, Int>>, points: Int): MutableMap<String, Int> {
            var budget = points
            val result = linkedMapOf<String, Int>()
            fun give(k: String, n: Int) {
                val space = room.getOrPut(k) { maxOf(0, cap - Skills.base(k, a)) }
                val g = minOf(n, space, budget)
                if (g <= 0) return
                result[k] = (result[k] ?: 0) + g
                room[k] = space - g
                budget -= g
            }
            val scale = minOf(1.0, budget.toDouble() / maxOf(1L, want.sumOf { it.second.toLong() }))
            for ((k, v) in want) give(k, floor(v * scale).toInt())
            var moved = true
            while (budget > 0 && moved) {
                val before = budget
                for ((k, _) in want) give(k, 5)
                moved = budget < before
            }
            return result
        }

        val wanted = clean(x.occupation)
        val bad = unmatchedSkills(o, wanted.map { it.first }).toSet()
        // 没有可用技能时，至少给固定本职技能
        val occ = wanted.filter { it.first !in bad }.ifEmpty { o.skills.filterNot { it.endsWith(":*") }.map { it to 1 } }
        val credit = ((x.occupation[Skills.CREDIT] ?: 0) + (x.interest[Skills.CREDIT] ?: 0)).coerceIn(o.credit[0], o.credit[1])
        val occupation = spread(occ, occupationPoints(o, a) - credit)
        if (credit > 0) occupation[Skills.CREDIT] = credit
        val hobby = clean(x.interest).ifEmpty { listOf("聆听" to 1, "侦查" to 1, "闪避" to 1) }
        return Allocation(occupation, spread(hobby, interestPoints(a)))
    }
}
