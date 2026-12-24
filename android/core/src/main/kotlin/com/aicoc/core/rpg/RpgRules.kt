package com.aicoc.core

import kotlinx.serialization.Serializable

/** @param parts 加值的来源，供界面显示 */
@Serializable
data class RpgValue(val name: String, val modifier: Int, val parts: String)

/**
 * @param halfArmor 赛博朋克近战武器：护甲值减半
 * @param critical D&D 重击倒地目标记两次死亡豁免失败；赛博朋克重创额外 5 点
 * @param reduce 通用规则中直接减去的护甲
 */
@Serializable
data class HurtOptions(val head: Boolean = false, val ignoreArmor: Boolean = false, val halfArmor: Boolean = false, val critical: Boolean = false, val reduce: Int = 0)

/** @param taken 最终扣除的生命（含临时生命） */
@Serializable
data class RpgChange(val set: StatusPatch, val note: String, val taken: Int = 0)

object RpgRules {
    const val HIT_DICE = "生命骰"
    const val HUMANITY = "人性"

    private val spaces = Regex("$S+")
    private val tail = Regex("(?:检定|鉴定)$")
    private val weaponSkill = Regex("^(.*?)([+\\-][0-9]+)?$")
    private val dicePart = Regex("([0-9]*)[dD]([0-9]+)")

    fun signed(n: Int): String = if (n >= 0) "+$n" else "$n"

    /** D&D 属性调整值 */
    fun mod(score: Int): Int = Math.floorDiv(score - 10, 2)
    fun proficiency(level: Int): Int = 2 + (level.coerceIn(1, 20) - 1) / 4

    private fun compact(s: String) = spaces.replace(Dice.halfWidth(s), "")
    private fun data(c: Character) = c.rpg ?: throw CocException("${c.name}的角色卡没有这套规则的数据")

    fun canonical(s: RuleSystem, raw: String): String {
        val n = tail.replace(compact(raw.trim()), "")
        return if (s == RuleSystem.Custom) n else RpgSystem.of(s).aliases[n.uppercase()] ?: n
    }

    /** 重伤 -2，濒死 -4，只用于赛博朋克。 */
    fun woundPenalty(c: Character, s: Status?): Int = if (c.system != RuleSystem.Cpred || s == null) 0 else if (s.life == LifeState.Dying) -4 else if (s.majorWound) -2 else 0

    /** 把“察觉”“敏捷豁免”“先攻”等名称解析为检定加值。 */
    fun resolve(c: Character, raw: String, status: Status? = null): RpgValue {
        val r = data(c)
        val name = canonical(c.system, raw)
        if (c.system == RuleSystem.Custom) {
            val v = r.skills[name] ?: r.stats[name]
            return RpgValue(name, v ?: 0, if (v == null) "卡上没有这一项，按 0 计算" else "$name$v")
        }
        val def = RpgSystem.of(c.system)
        var skill = def.skills[name]
        if (c.system == RuleSystem.Dnd5e) {
            val prof = proficiency(r.level)
            fun of(stat: String) = mod(r.stats[stat] ?: 10)
            if (name == "先攻") return RpgValue(name, of("敏捷"), "敏捷${signed(of("敏捷"))}")
            if (name.endsWith("豁免")) {
                val stat = canonical(c.system, name.dropLast(2))
                if (stat !in def.stats) throw CocException("豁免要写明属性，如“敏捷豁免”，收到：$raw")
                val trained = stat in r.saves
                return RpgValue("${stat}豁免", of(stat) + if (trained) prof else 0, "$stat${signed(of(stat))}${if (trained) " 熟练+$prof" else ""}")
            }
            if (name in def.stats) return RpgValue(name, of(name), "$name${signed(of(name))}")
            val mult = r.skills[name] ?: 0
            val extra = if (mult > 0) "${if (mult > 1) "专精" else "熟练"}+${prof * mult}" else ""
            if (skill != null) return RpgValue(name, of(skill.stat) + prof * mult, "${skill.stat}${signed(of(skill.stat))}${if (extra.isEmpty()) "" else " $extra"}")
            // 卡上另外写的熟练项，如工具
            if (name in r.skills) return RpgValue(name, prof * mult, extra)
        } else {
            val wound = woundPenalty(c, status)
            val end = if (wound < 0) " 伤势$wound" else ""
            if (name in def.stats) return RpgValue(name, (r.stats[name] ?: 0) + wound, "$name${r.stats[name] ?: 0}$end")
            // “语言:日语”这样的专精按大类找属性
            skill = skill ?: def.skills[name.substringBefore(':')]
            if (skill != null || name in r.skills) {
                val stat = skill?.let { r.stats[it.stat] } ?: 0
                val level = r.skills[name] ?: 0
                return RpgValue(name, stat + level + wound, "${if (skill == null) "" else "${skill.stat}$stat "}$name$level$end")
            }
        }
        throw CocException("没有“$raw”这一项。属性有：${def.stats.joinToString("、")}；技能有：${def.skills.keys.joinToString("、")}")
    }

    // ---------- 检定 ----------

    private fun judge(total: Int, target: Int?, how: Compare): Outcome {
        if (target == null) return Outcome.None
        val ok = when (how) {
            Compare.Ge -> total >= target
            Compare.Gt -> total > target
            Compare.Le -> total <= target
            Compare.Lt -> total < target
        }
        return if (ok) Outcome.Success else Outcome.Fail
    }

    /** @param attack 攻击检定：20 必中并重击，1 必失 */
    fun d20(modifier: Int, parts: String, target: Int?, mode: Int = 0, attack: Boolean = false, rng: Rng = Dice.crypto): TestResult {
        val rolls = List(if (mode == 0) 1 else 2) { rng(20) }
        val kept = if (mode < 0) rolls.min() else rolls.max()
        val outcome = if (attack && kept == 20) Outcome.Critical else if (attack && kept == 1) Outcome.Fumble else judge(kept + modifier, target, Compare.Ge)
        return TestResult("1D20", rolls, kept, modifier, parts, kept + modifier, target, Compare.Ge, outcome, mode.coerceIn(-1, 1))
    }

    /** 赛博朋克检定：掷出 10 再加一颗，掷出 1 再减一颗，只追加一次。平手算失败。 */
    fun d10(modifier: Int, parts: String, target: Int?, rng: Rng = Dice.crypto): TestResult {
        val first = rng(10)
        val rolls = if (first == 10 || first == 1) listOf(first, rng(10)) else listOf(first)
        val kept = when (first) {
            10 -> first + rolls[1]
            1 -> first - rolls[1]
            else -> first
        }
        return TestResult("1D10", rolls, kept, modifier, parts, kept + modifier, target, Compare.Gt, judge(kept + modifier, target, Compare.Gt))
    }

    /** @param low true 为“骰子不大于数值”，此时数值就是目标 */
    fun free(dice: String, value: Int, parts: String, modifier: Int, target: Int?, low: Boolean, rng: Rng = Dice.crypto): TestResult {
        val r = Dice.roll(dice, rng)
        val rolls = r.groups.flatMap { it.rolls }
        val sum = value + modifier
        val text = if (modifier != 0) "$parts 调整${signed(modifier)}" else parts
        return if (low) TestResult(r.expr, rolls, r.total, sum, text, r.total, sum, Compare.Le, judge(r.total, sum, Compare.Le))
        else TestResult(r.expr, rolls, r.total, sum, text, r.total + sum, target, Compare.Ge, judge(r.total + sum, target, Compare.Ge))
    }

    fun name(o: Outcome): String = when (o) {
        Outcome.Critical -> "重击"
        Outcome.Fumble -> "失手"
        Outcome.Success -> "成功"
        Outcome.Fail -> "失败"
        Outcome.None -> ""
    }

    /** 算式，如“1D20（14、7 取高）+5 = 19” */
    fun formula(r: TestResult): String {
        val dice = when {
            r.rolls.size < 2 -> "${r.kept}"
            r.mode != 0 -> "${r.rolls.joinToString("、")} 取${if (r.mode > 0) "高" else "低"}"
            r.dice == "1D10" && r.compare == Compare.Gt -> "${r.rolls[0]}${if (r.rolls[0] == 10) "+" else "-"}${r.rolls[1]}"
            else -> r.rolls.joinToString("+")
        }
        return if (r.compare == Compare.Le || r.compare == Compare.Lt) "${r.dice}（$dice）= ${r.total}" else "${r.dice}（$dice）${signed(r.modifier)} = ${r.total}"
    }

    fun goal(r: TestResult): String = if (r.target == null) "" else when (r.compare) {
        Compare.Ge -> "目标 ${r.target}"
        Compare.Gt -> "须高于 ${r.target}"
        Compare.Le -> "须不高于 ${r.target}"
        Compare.Lt -> "须低于 ${r.target}"
    }

    fun describe(r: TestResult): String = listOf(goal(r), "掷出 ${formula(r)}", name(r.outcome)).filter { it.isNotEmpty() }.joinToString("，")

    // ---------- 武器 ----------

    /** 重击：每组骰子数量翻倍 */
    fun doubleDice(expr: String): String = dicePart.replace(expr) { m -> "${(m.groupValues[1].toIntOrNull() ?: 1) * 2}D${m.groupValues[2]}" }

    /** 武器命中加值。技能栏写属性名（D&D）或技能名（赛博朋克），可带“+1”这样的加值。 */
    fun weaponHit(c: Character, w: Weapon, status: Status? = null): RpgValue {
        val m = weaponSkill.find(compact(w.skill))!!
        val bonus = m.groupValues[2].toIntOrNull() ?: 0
        val of = m.groupValues[1]
        val v = if (c.system == RuleSystem.Dnd5e) {
            val r = data(c)
            val stat = if (of == "灵巧" || of.isEmpty()) (if (mod(r.stats["敏捷"] ?: 10) >= mod(r.stats["力量"] ?: 10)) "敏捷" else "力量") else of
            val prof = proficiency(r.level)
            resolve(c, stat).let { it.copy(modifier = it.modifier + prof, parts = "${it.parts} 熟练+$prof") }
        } else resolve(c, of.ifEmpty { "斗殴" }, status)
        return RpgValue(w.name, v.modifier + bonus, if (bonus == 0) v.parts else "${v.parts} 武器${signed(bonus)}")
    }

    /** 实际伤害骰。D&D 自动加上攻击所用的属性，写成“1D8+力量”时以写明的为准；武器加值也计入伤害。 */
    fun weaponDamage(c: Character, w: Weapon): String {
        var expr = compact(w.damage)
        if (expr.isEmpty()) return "0"
        if (c.system != RuleSystem.Dnd5e) return expr
        var named = false
        for (stat in RpgSystem.of(c.system).stats) expr = Regex("\\+?$stat").replace(expr) {
            named = true
            val n = resolve(c, stat).modifier
            if (n == 0) "" else signed(n)
        }
        if (named) return expr
        val add = weaponHit(c, w).modifier - proficiency(data(c).level)
        return if (add == 0) expr else expr + signed(add)
    }

    // ---------- 伤害与恢复 ----------

    private fun stateOf(c: Character, s: Status): RpgState = s.rpg ?: Status.initial(c).rpg ?: RpgState()
    private fun seriously(hp: Int, max: Int) = hp > 0 && hp * 2 < max

    /** 赛博朋克：伤害骰有两枚以上 6 即为重创 */
    fun isCriticalInjury(r: DiceResult): Boolean = r.groups.filter { it.sides == 6 }.sumOf { g -> g.rolls.count { it == 6 } } >= 2

    fun armorOf(c: Character, s: Status, head: Boolean = false): Int {
        val r = data(c)
        val st = stateOf(c, s)
        return maxOf(0, if (head) r.headArmor - st.headArmorLost else r.armor - st.armorLost)
    }

    fun hurt(c: Character, s: Status, damage: Int, o: HurtOptions = HurtOptions()): RpgChange {
        if (s.life == LifeState.Dead) throw CocException("${c.name}已经死亡")
        var st = stateOf(c, s)
        val max = c.derived.hpMax
        val notes = mutableListOf<String>()
        val amount = maxOf(0, damage - maxOf(0, o.reduce))
        if (c.system == RuleSystem.Cpred) {
            var sp = if (o.ignoreArmor) 0 else armorOf(c, s, o.head)
            if (o.halfArmor) sp = (sp + 1) / 2
            var through = maxOf(0, amount - sp)
            if (through > 0 && sp > 0) {
                st = if (o.head) st.copy(headArmorLost = st.headArmorLost + 1) else st.copy(armorLost = st.armorLost + 1)
                notes += "${if (o.head) "头部" else ""}护甲挡下 $sp 点并磨损 1 点"
            } else if (amount > 0 && through == 0) notes += "被护甲完全挡住"
            if (o.head) through *= 2
            if (o.critical) notes += "造成重创，额外 5 点"
            val total = through + if (o.critical) 5 else 0
            val left = maxOf(0, s.hp - total)
            if (total > 0 && s.hp == 0) st = st.copy(deathFails = st.deathFails + 1)
            notes.add(0, "受到 $total 点伤害，生命 ${s.hp} → $left")
            if (left == 0) notes += if (s.hp == 0) "濒死中再次受伤，死亡豁免更难" else "濒死，每回合需要死亡豁免"
            else if (seriously(left, max) && !s.majorWound) notes += "重伤，所有检定 -2"
            return RpgChange(StatusPatch(hp = left, life = if (left == 0) LifeState.Dying else LifeState.Ok, majorWound = seriously(left, max), rpg = st), notes.joinToString("，"), total)
        }
        val temp = minOf(st.tempHp, amount)
        val rest = amount - temp
        val hp = maxOf(0, s.hp - rest)
        notes += "受到 $amount 点伤害${if (temp > 0) "（临时生命抵消 $temp 点）" else ""}，生命 ${s.hp} → $hp"
        st = st.copy(tempHp = st.tempHp - temp)
        var life = s.life
        if (c.system == RuleSystem.Custom) {
            if (hp == 0) life = LifeState.Unconscious
            if (life != s.life) notes += "倒下，失去行动能力"
        } else if (rest > 0 && hp == 0) {
            life = LifeState.Dying
            // 溢出的伤害达到生命上限时当场死亡
            if (rest - s.hp >= max) life = LifeState.Dead
            else if (s.hp == 0) {
                st = st.copy(deathFails = minOf(3, st.deathFails + if (o.critical) 2 else 1))
                notes += "死亡豁免失败累计 ${st.deathFails} 次"
                if (st.deathFails >= 3) life = LifeState.Dead
            } else st = st.copy(deathFails = 0, deathSuccesses = 0)
            notes += if (life == LifeState.Dead) "当场死亡" else "倒地濒死，每回合需要死亡豁免"
        }
        return RpgChange(StatusPatch(hp = hp, life = life, rpg = st), notes.joinToString("，"), amount)
    }

    fun heal(c: Character, s: Status, amount: Int): RpgChange {
        if (s.life == LifeState.Dead) throw CocException("${c.name}已经死亡")
        val max = c.derived.hpMax
        val hp = minOf(max, s.hp + maxOf(0, amount))
        return RpgChange(
            StatusPatch(
                hp = hp, life = if (hp > 0) LifeState.Ok else s.life, majorWound = c.system == RuleSystem.Cpred && seriously(hp, max),
                rpg = if (hp > 0) stateOf(c, s).copy(deathFails = 0, deathSuccesses = 0) else null,
            ),
            "生命 ${s.hp} → $hp${if (s.life != LifeState.Ok && hp > 0) "，恢复清醒" else ""}",
        )
    }

    fun deathSave(c: Character, s: Status, rng: Rng = Dice.crypto): Pair<TestResult, RpgChange> {
        if (s.life != LifeState.Dying) throw CocException("${c.name}现在不需要死亡豁免")
        var st = stateOf(c, s)
        if (c.system == RuleSystem.Cpred) {
            val body = data(c).stats["体格"] ?: 0
            val roll = rng(10)
            val ok = roll != 10 && roll + st.deathFails < body
            val r = TestResult(
                "1D10", listOf(roll), roll, st.deathFails, if (st.deathFails > 0) "累计减值${signed(st.deathFails)}" else "", roll + st.deathFails,
                body, Compare.Lt, if (ok) Outcome.Success else Outcome.Fail,
            )
            return r to RpgChange(StatusPatch(life = if (ok) LifeState.Dying else LifeState.Dead, rpg = st.copy(deathFails = st.deathFails + 1)), if (ok) "撑过了这一回合，仍然濒死" else "没能撑住，死亡")
        }
        if (c.system != RuleSystem.Dnd5e) throw CocException("这套规则没有死亡豁免")
        val t = d20(0, "", 10, 0, true, rng)
        val clean = st.copy(deathFails = 0, deathSuccesses = 0)
        if (t.kept == 20) return t to RpgChange(StatusPatch(hp = 1, life = LifeState.Ok, rpg = clean), "掷出 20，恢复 1 点生命并醒来")
        // 1 记两次失败；其余按 10 判定
        st = if (t.success) st.copy(deathSuccesses = st.deathSuccesses + 1) else st.copy(deathFails = minOf(3, st.deathFails + if (t.kept == 1) 2 else 1))
        if (st.deathFails >= 3) return t to RpgChange(StatusPatch(life = LifeState.Dead, rpg = st), "第三次失败，死亡")
        if (st.deathSuccesses >= 3) return t to RpgChange(StatusPatch(life = LifeState.Unconscious, rpg = clean), "第三次成功，伤势稳定但仍昏迷")
        return t to RpgChange(StatusPatch(rpg = st), "死亡豁免 成功 ${st.deathSuccesses}/3，失败 ${st.deathFails}/3")
    }

    /** @param kind short、long、day 或 session */
    fun rest(c: Character, s: Status, kind: String, hitDice: Int = 0, rng: Rng = Dice.crypto): RpgChange {
        val r = data(c)
        val st = stateOf(c, s)
        val res = LinkedHashMap(st.resources)
        val max = c.derived.hpMax
        if (kind == "session") return (r.stats["幸运"] ?: 0).let { RpgChange(StatusPatch(luck = it), "幸运点恢复到 $it") }
        if (s.life == LifeState.Dead) return RpgChange(StatusPatch(), "已经死亡")
        if (kind == "day") return if (s.hp <= 0) RpgChange(StatusPatch(), "伤势尚未稳定，无法靠休养恢复") else heal(c, s, r.stats["体格"] ?: 0)
        if (kind == "short") {
            for (x in r.resources) if (x.rest == RestKind.Short) res[x.name] = x.max
            // 满血的同伴不用陪着花生命骰
            val n = if (s.hp in 1 until max) minOf(hitDice, res[HIT_DICE] ?: 0) else 0
            if (n <= 0) return RpgChange(StatusPatch(rpg = st.copy(resources = res)), "短休")
            val con = mod(r.stats["体质"] ?: 10)
            val roll = Dice.roll("${n}D${RpgSystem.of(c.system).job(c.occupation)?.hd ?: 8}", rng)
            res[HIT_DICE] = res.getValue(HIT_DICE) - n
            val hp = minOf(max, s.hp + maxOf(0, roll.total + con * n))
            return RpgChange(StatusPatch(hp = hp, rpg = st.copy(resources = res)), "短休，花费 $n 颗生命骰，生命 ${s.hp} → $hp")
        }
        // 长休时体力至少为 1 才能受益
        if (s.hp <= 0 && c.system == RuleSystem.Dnd5e) return RpgChange(StatusPatch(), "生命为 0，无法从长休中获益")
        for (x in r.resources) if (x.rest != RestKind.None || c.system == RuleSystem.Custom)
            res[x.name] = if (x.name == HIT_DICE && c.system == RuleSystem.Dnd5e) minOf(x.max, (res[x.name] ?: 0) + maxOf(1, x.max / 2)) else x.max
        return RpgChange(StatusPatch(hp = max, life = LifeState.Ok, rpg = st.copy(resources = res, tempHp = 0, deathFails = 0, deathSuccesses = 0)), "充分休息，生命 ${s.hp} → $max，资源恢复")
    }

    fun initiative(c: Character, s: Status? = null, rng: Rng = Dice.crypto): TestResult {
        if (c.system == RuleSystem.Cpred) {
            // 先攻不加骰也不减骰
            val v = resolve(c, "反应", s)
            val roll = rng(10)
            return TestResult("1D10", listOf(roll), roll, v.modifier, v.parts, roll + v.modifier)
        }
        val m = if (c.system == RuleSystem.Dnd5e) resolve(c, "先攻") else RpgValue("先攻", data(c).let { it.skills["先攻"] ?: it.stats["先攻"] ?: 0 }, "")
        return d20(m.modifier, m.parts, null, 0, false, rng)
    }

    /** 由属性推出的数值，供角色卡显示和写进提示词。 */
    fun summary(c: Character): List<String> {
        val r = data(c)
        val def = RpgSystem.of(c.system)
        val job = def.job(c.occupation)
        if (c.system == RuleSystem.Cpred) return listOfNotNull(
            "护甲 躯干${r.armor} 头部${r.headArmor}", "重伤线 ${(c.derived.hpMax + 1) / 2}", "死亡豁免 ${r.stats["体格"] ?: 0}", job?.let { "职业能力 ${it.ability} ${r.level}" },
        )
        if (c.system != RuleSystem.Dnd5e) return if (r.armor != 0) listOf("护甲 ${r.armor}") else emptyList()
        val prof = proficiency(r.level)
        return buildList {
            add("护甲等级 ${r.armor}")
            add("熟练加值 +$prof")
            add("先攻 ${signed(resolve(c, "先攻").modifier)}")
            add("被动察觉 ${10 + resolve(c, "察觉").modifier}")
            def.origin(r.origin)?.speed?.takeIf { it > 0 }?.let { add("速度 $it 尺") }
            job?.castStat?.let {
                val m = mod(r.stats[it] ?: 10)
                add("法术豁免 DC ${8 + prof + m}")
                add("法术攻击 ${signed(prof + m)}")
            }
        }
    }
}
