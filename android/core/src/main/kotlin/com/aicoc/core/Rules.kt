package com.aicoc.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlin.math.ceil

@Serializable
enum class Attr { STR, CON, SIZ, DEX, APP, INT, POW, EDU }

@Serializable
enum class Difficulty(val divisor: Int) {
    @SerialName("regular") Regular(1),
    @SerialName("hard") Hard(2),
    @SerialName("extreme") Extreme(5),
}

/** 顺序即优劣，比较时直接用大小关系。 */
@Serializable
enum class Level {
    @SerialName("fumble") Fumble,
    @SerialName("fail") Fail,
    @SerialName("regular") Regular,
    @SerialName("hard") Hard,
    @SerialName("extreme") Extreme,
    @SerialName("critical") Critical,
}

@Serializable
enum class LifeState {
    @SerialName("ok") Ok,
    @SerialName("unconscious") Unconscious,
    @SerialName("dying") Dying,
    @SerialName("dead") Dead,
}

@Suppress("PropertyName")
@Serializable
data class Attrs(
    val STR: Int = 50, val CON: Int = 50, val SIZ: Int = 50, val DEX: Int = 50,
    val APP: Int = 50, val INT: Int = 50, val POW: Int = 50, val EDU: Int = 50,
) {
    operator fun get(a: Attr): Int = when (a) {
        Attr.STR -> STR
        Attr.CON -> CON
        Attr.SIZ -> SIZ
        Attr.DEX -> DEX
        Attr.APP -> APP
        Attr.INT -> INT
        Attr.POW -> POW
        Attr.EDU -> EDU
    }

    fun with(a: Attr, v: Int): Attrs = when (a) {
        Attr.STR -> copy(STR = v)
        Attr.CON -> copy(CON = v)
        Attr.SIZ -> copy(SIZ = v)
        Attr.DEX -> copy(DEX = v)
        Attr.APP -> copy(APP = v)
        Attr.INT -> copy(INT = v)
        Attr.POW -> copy(POW = v)
        Attr.EDU -> copy(EDU = v)
    }

    companion object {
        fun of(value: (Attr) -> Int): Attrs = Attr.entries.fold(Attrs()) { r, a -> r.with(a, value(a)) }
    }
}

data class Judgement(val level: Level, val success: Boolean)

@Serializable
data class CheckResult(val roll: PercentileRoll, val skill: Int, val difficulty: Difficulty, val target: Int, val level: Level, val success: Boolean)

@Serializable
data class Derived(val hpMax: Int, val mpMax: Int, val sanStart: Int, val mov: Int, val build: Int, val db: String, val sanMax: Int? = null)

/**
 * @param eduChecks 教育成长检定次数
 * @param deduct 需要玩家自行分摊扣减的总点数
 * @param luckTwice 幸运掷两次取高
 */
@Serializable
data class AgeRule(val eduChecks: Int, val eduPenalty: Int, val appPenalty: Int, val deduct: Int, val deductFrom: List<Attr>, val luckTwice: Boolean)

@Serializable
data class EduRoll(val roll: Int, val gain: Int)

@Serializable
data class AgedAttrs(val attrs: Attrs, val eduRolls: List<EduRoll>)

@Serializable
data class SanLoss(val success: String, val fail: String)

/**
 * @param needsIntCheck 单次损失 ≥5，需要智力检定；检定成功则陷入临时疯狂
 * @param indefinite 当日累计损失达到当日起始理智的五分之一
 */
@Serializable
data class SanResult(
    val roll: PercentileRoll, val success: Boolean, val fumble: Boolean, val loss: Int, val lossRoll: DiceResult? = null,
    val before: Int, val after: Int, val needsIntCheck: Boolean, val indefinite: Boolean, val permanent: Boolean,
)

/** @param needsConCheck 新受重伤且仍清醒，需要体质检定，失败则昏迷 */
@Serializable
data class DamageResult(val damage: Int, val hp: Int, val hpMax: Int, val majorWound: Boolean, val life: LifeState, val newMajorWound: Boolean, val needsConCheck: Boolean)

@Serializable
data class Improvement(val roll: Int, val gain: Int, val value: Int, val sanGain: Int)

@Serializable
data class CocDamageResult(val total: Int, val maxPart: Int, val roll: DiceResult? = null, val impaled: Boolean, val maxed: Boolean)

@Serializable
data class VolleyResult(val check: CheckResult, val bullets: Int, val normalHits: Int, val impaleHits: Int, val malfunctioned: Boolean, val impossible: Boolean)

@Serializable
data class FirearmResult(val volleys: List<VolleyResult>, val normalHits: Int, val impaleHits: Int, val ammoUsed: Int, val malfunctioned: Boolean)

@Serializable
data class MadnessResult(val symptomRoll: Int, val symptom: String, val description: String, val rounds: Int)

@Serializable
data class TickResult(val conditions: List<String>, val rounds: Map<String, Int>? = null, val expired: List<String>)

object Rules {
    fun name(a: Attr): String = GameData.rules.attrNames.getValue(a)
    fun name(l: Level): String = GameData.rules.levelNames.getValue(l)
    fun name(d: Difficulty): String = GameData.rules.difficultyNames.getValue(d)

    // ---------- 检定 ----------

    fun targetFor(skill: Int, d: Difficulty): Int = skill / d.divisor

    /** 大失败看“本次需要掷出的目标值”：低于 50 时 96–100，否则仅 100。 */
    fun judge(roll: Int, skill: Int, difficulty: Difficulty = Difficulty.Regular): Judgement {
        val target = targetFor(skill, difficulty)
        if (roll == 1) return Judgement(Level.Critical, true)
        if (roll == 100 || (roll >= 96 && target < 50)) return Judgement(Level.Fumble, false)
        val level = when {
            roll <= targetFor(skill, Difficulty.Extreme) -> Level.Extreme
            roll <= targetFor(skill, Difficulty.Hard) -> Level.Hard
            roll <= skill -> Level.Regular
            else -> Level.Fail
        }
        return Judgement(level, roll <= target)
    }

    fun check(skill: Int, difficulty: Difficulty = Difficulty.Regular, bonus: Int = 0, rng: Rng = Dice.crypto): CheckResult {
        val roll = Dice.percentile(bonus, rng)
        val j = judge(roll.value, skill, difficulty)
        return CheckResult(roll, skill, difficulty, targetFor(skill, difficulty), j.level, j.success)
    }

    /** 花费幸运所需点数；大失败和已成功时不可用，返回 null。 */
    fun luckCost(r: CheckResult): Int? = if (r.success || r.level == Level.Fumble) null else r.roll.value - r.target

    /** 失败且非大失败才可以孤注一掷。 */
    fun canPush(r: CheckResult): Boolean = !r.success && r.level != Level.Fumble

    private fun rank(l: Level) = maxOf(1, l.ordinal)

    /** 对抗检定：先比成功等级，同级比技能值。返回 a、b 或 tie。 */
    fun opposed(skillA: Int, a: Level, skillB: Int, b: Level): String {
        val ra = rank(a)
        val rb = rank(b)
        return when {
            ra != rb -> if (ra > rb) "a" else "b"
            ra == 1 || skillA == skillB -> "tie"
            else -> if (skillA > skillB) "a" else "b"
        }
    }

    /** 近战：同级时，闪避则防守方胜，反击则攻击方胜；双方失败则无人受伤。 */
    fun resolveMelee(attack: Level, defend: Level, dodge: Boolean): String {
        val a = rank(attack)
        val d = rank(defend)
        return when {
            a == 1 && d == 1 -> "none"
            a != d -> if (a > d) "attacker" else "defender"
            else -> if (dodge) "defender" else "attacker"
        }
    }

    // ---------- 衍生值与年龄 ----------

    fun damageBonus(str: Int, siz: Int): Pair<String, Int> {
        val t = str + siz
        return when {
            t <= 64 -> "-2" to -2
            t <= 84 -> "-1" to -1
            t <= 124 -> "0" to 0
            t <= 164 -> "1D4" to 1
            else -> maxOf(1, ceil((t - 204) / 80.0).toInt() + 1).let { "${it}D6" to it + 1 }
        }
    }

    fun derive(a: Attrs, age: Int): Derived {
        var mov = if (a.STR < a.SIZ && a.DEX < a.SIZ) 7 else if (a.STR > a.SIZ && a.DEX > a.SIZ) 9 else 8
        if (age >= 40) mov -= minOf(5, age / 10 - 3)
        val (db, build) = damageBonus(a.STR, a.SIZ)
        return Derived((a.CON + a.SIZ) / 10, a.POW / 5, a.POW, mov, build, db)
    }

    fun ageRule(age: Int): AgeRule {
        fun row(checks: Int, deduct: Int, app: Int) = AgeRule(checks, 0, app, deduct, if (deduct > 0) listOf(Attr.STR, Attr.CON, Attr.DEX) else emptyList(), false)
        return when {
            age < 15 || age > 89 -> throw CocException("调查员年龄须在 15–89 岁之间")
            age < 20 -> AgeRule(0, 5, 0, 5, listOf(Attr.STR, Attr.SIZ), true)
            age < 40 -> row(1, 0, 0)
            age < 50 -> row(2, 5, 5)
            age < 60 -> row(3, 10, 10)
            age < 70 -> row(4, 20, 15)
            age < 80 -> row(4, 40, 20)
            else -> row(4, 80, 25)
        }
    }

    /** @param split 对各属性的扣减分配，合计必须等于该年龄段要求的点数 */
    fun applyAge(start: Attrs, age: Int, split: Map<Attr, Int>, rng: Rng = Dice.crypto): AgedAttrs {
        val rule = ageRule(age)
        var attrs = start
        var used = 0
        for (k in Attr.entries) {
            val v = split[k] ?: 0
            if (v == 0) continue
            if (v < 0 || k !in rule.deductFrom) throw CocException("该年龄段不能从${name(k)}扣点")
            if (attrs[k] - v < 1) throw CocException("${name(k)}扣减后不能低于 1")
            attrs = attrs.with(k, attrs[k] - v)
            used += v
        }
        if (used != rule.deduct) throw CocException("该年龄段共需扣减 ${rule.deduct} 点，当前分配了 $used 点")
        attrs = attrs.copy(APP = maxOf(1, attrs.APP - rule.appPenalty), EDU = maxOf(1, attrs.EDU - rule.eduPenalty))
        val rolls = List(rule.eduChecks) {
            val roll = rng(100)
            val before = attrs.EDU
            if (roll > before) attrs = attrs.copy(EDU = minOf(99, before + rng(10)))
            EduRoll(roll, attrs.EDU - before)
        }
        return AgedAttrs(attrs, rolls)
    }

    // ---------- 理智 ----------

    private val sanLossPattern = Regex("$S*([^/／]+)[/／]([^/／]+)$S*")

    fun parseSanLoss(expr: String): SanLoss {
        val m = sanLossPattern.matchEntire(expr) ?: throw CocException("理智损失格式应为“成功/失败”，例如 1/1D6，收到：$expr")
        val (a, b) = m.destructured
        Dice.range(a)
        Dice.range(b)
        return SanLoss(a.trim(), b.trim())
    }

    fun sanCheck(san: Int, dayStartSan: Int, lostToday: Int, loss: String, bonus: Int = 0, rng: Rng = Dice.crypto): SanResult {
        val parsed = parseSanLoss(loss)
        val roll = Dice.percentile(bonus, rng)
        val j = judge(roll.value, san)
        val fumble = j.level == Level.Fumble
        val lossRoll = if (fumble) null else Dice.roll(if (j.success) parsed.success else parsed.fail, rng)
        val amount = minOf(san, maxOf(0, lossRoll?.total ?: Dice.range(parsed.fail).max))
        val after = san - amount
        return SanResult(
            roll, j.success, fumble, amount, lossRoll, san, after,
            needsIntCheck = amount >= 5 && after > 0,
            indefinite = amount > 0 && after > 0 && lostToday + amount >= maxOf(1, dayStartSan / 5),
            permanent = after == 0,
        )
    }

    // ---------- 伤害与成长 ----------

    fun applyDamage(hp: Int, hpMax: Int, majorWound: Boolean, damage: Int, armor: Int = 0): DamageResult {
        val dmg = maxOf(0, damage - maxOf(0, armor))
        val fresh = dmg > 0 && dmg * 2 >= hpMax
        val major = majorWound || fresh
        val left = maxOf(0, hp - dmg)
        val life = if (dmg > hpMax) LifeState.Dead else if (left > 0) LifeState.Ok else if (major) LifeState.Dying else LifeState.Unconscious
        return DamageResult(dmg, left, hpMax, major, life, fresh, fresh && life == LifeState.Ok)
    }

    /** 技能成长：掷骰大于技能值或大于 95 时提升 1D10。首次达到 90 时恢复 2D6 理智。 */
    fun improveSkill(value: Int, rng: Rng = Dice.crypto): Improvement {
        val roll = rng(100)
        val gain = if (roll > value || roll > 95) rng(10) else 0
        val next = value + gain
        return Improvement(roll, gain, next, if (value < 90 && next >= 90) rng(6) + rng(6) else 0)
    }

    // ---------- 战斗、枪械、疯狂与限时状态 ----------

    private val halfDbPattern = Regex("([+\\-])?$S*(?:1/2|½|半)$S*(?:DB|伤害加值)", RegexOption.IGNORE_CASE)
    private val fullDbPattern = Regex("([+\\-])?$S*(?:DB|伤害加值)", RegexOption.IGNORE_CASE)
    private val leadingIntPattern = Regex("^$S*(\\d+)")
    private val condColonPattern = Regex("^(.+?)$S*[:：]$S*(\\d+)$S*$")
    private val condParenPattern = Regex("^(.+?)$S*[（(]$S*(?:剩$S*)?(\\d+)$S*轮$S*[）)]$S*$")
    private val impaleWordPattern = Regex("枪|炮|弓|弩|箭|刀|匕首|剑|矛|斧|刺|叉|钉|锯")
    private val simpleDicePattern = Regex("^(\\d+)D(\\d+)$", RegexOption.IGNORE_CASE)

    fun enemyInjury(hp: Int, hpMax: Int): String = when {
        hp <= 0 -> "已倒下"
        hpMax <= 0 || hp >= hpMax -> "未受伤"
        hp * 2 > hpMax -> "轻伤"
        hp * 4 > hpMax -> "重伤"
        else -> "濒死"
    }

    /** COC7 半伤害加值（如投掷武器）。 */
    fun halfDb(db: String): String {
        val s = Dice.normalize(db)
        if (s == "-2" || s == "-1") return "-1"
        if (s == "0") return "0"
        if (s == "1D4") return "1D2"
        if (s == "1D6") return "1D3"
        val m = simpleDicePattern.matchEntire(s)
        if (m != null && m.groupValues[2] == "6") {
            val n = m.groupValues[1].toInt()
            return if (n % 2 == 0) "${n / 2}D6" else "${n}D3"
        }
        return s
    }

    fun parseWeaponInt(raw: String?, fallback: Int = 0): Int =
        if (raw.isNullOrBlank()) fallback else leadingIntPattern.find(raw)?.groupValues?.get(1)?.toIntOrNull() ?: fallback

    fun isImpaling(w: Weapon): Boolean {
        if (w.skill.startsWith("射击:") || w.skill == "格斗:剑" || w.skill == "格斗:斧" || w.skill == "格斗:矛" || w.skill == "格斗:链锯") return true
        if (w.skill == "格斗:斗殴" || w.skill == "格斗:鞭" || w.skill == "格斗:连枷" || w.skill == "格斗:绞索") return false
        return impaleWordPattern.containsMatchIn(w.name)
    }

    fun replaceDb(expr: String, db: String): String {
        val half = halfDb(db)
        val s1 = halfDbPattern.replace(expr) { if (half == "0") "" else "${it.groupValues[1]}($half)" }
        val s2 = fullDbPattern.replace(s1) { if (db == "0") "" else "${it.groupValues[1]}($db)" }.trim()
        return s2.ifEmpty { "0" }
    }

    private fun stripDb(expr: String): String {
        var s = fullDbPattern.replace(halfDbPattern.replace(expr, ""), "").trim()
        if (s.endsWith('+') || s.endsWith('-')) s = s.dropLast(1).trim()
        return s.ifEmpty { "0" }
    }

    /** COC7 伤害计算：支持普通、钝器极难满伤与贯穿极难（满伤 + 最大 DB + 再掷武器基础伤害）。 */
    fun cocDamage(expr: String, db: String, extreme: Boolean, impale: Boolean, rng: Rng = Dice.crypto): CocDamageResult {
        val fullExpr = replaceDb(expr, db)
        if (!extreme) {
            val r = Dice.roll(fullExpr, rng)
            return CocDamageResult(maxOf(0, r.total), 0, r, impaled = false, maxed = false)
        }
        val maxPart = maxOf(0, Dice.range(fullExpr).max)
        if (!impale) return CocDamageResult(maxPart, maxPart, null, impaled = false, maxed = true)
        val extra = Dice.roll(stripDb(expr), rng)
        return CocDamageResult(maxOf(0, maxPart + extra.total), maxPart, extra, impaled = true, maxed = true)
    }

    /** COC7 枪械射击：single 单发 / multi 速射 / auto 全自动连发。 */
    fun cocFirearm(skill: Int, difficulty: Difficulty, bonus: Int, malfunction: Int, mode: String, shots: Int, rng: Rng = Dice.crypto): FirearmResult {
        val malThreshold = if (malfunction > 0) malfunction else 100
        val count = maxOf(1, shots)
        val volleys = mutableListOf<VolleyResult>()
        var normalTotal = 0
        var impaleTotal = 0
        var ammoUsed = 0
        var mal = false

        fun rollOne(diff: Difficulty, effBonus: Int): Pair<CheckResult, Boolean> {
            val clamped = effBonus.coerceIn(-2, 2)
            val roll = Dice.percentile(clamped, rng)
            val j = judge(roll.value, skill, diff)
            val hitMal = roll.value >= malThreshold
            val level = if (hitMal) (if (j.level == Level.Fumble) Level.Fumble else Level.Fail) else j.level
            return CheckResult(roll, skill, diff, targetFor(skill, diff), level, !hitMal && j.success) to hitMal
        }

        if (mode == "multi") {
            for (i in 0 until count) {
                val (c, hitMal) = rollOne(difficulty, bonus - 1)
                ammoUsed++
                val imp = if (c.success && (c.level == Level.Extreme || c.level == Level.Critical)) 1 else 0
                val nor = if (c.success && imp == 0) 1 else 0
                normalTotal += nor
                impaleTotal += imp
                volleys += VolleyResult(c, 1, nor, imp, hitMal, false)
                if (hitMal) { mal = true; break }
            }
            return FirearmResult(volleys, normalTotal, impaleTotal, ammoUsed, mal)
        }

        if (mode == "auto") {
            val volleySize = maxOf(3, skill / 10)
            var left = count
            var i = 0
            while (left > 0) {
                val bullets = minOf(volleySize, left)
                left -= bullets
                ammoUsed += bullets
                val eff = bonus - i++
                val diffSteps = if (eff < -2) -2 - eff else 0
                val targetDiffIdx = difficulty.ordinal + diffSteps
                if (targetDiffIdx > Difficulty.Extreme.ordinal) {
                    val impossibleCheck = CheckResult(PercentileRoll(0, 0, emptyList(), 0), skill, Difficulty.Extreme, targetFor(skill, Difficulty.Extreme), Level.Fail, false)
                    volleys += VolleyResult(impossibleCheck, bullets, 0, 0, false, true)
                    continue
                }
                val effDiff = Difficulty.entries[targetDiffIdx]
                val effBonus = if (eff < -2) -2 else eff
                val (c, hitMal) = rollOne(effDiff, effBonus)
                val half = maxOf(1, bullets / 2)
                var imp = 0
                var nor = 0
                if (c.success) {
                    if (c.level == Level.Extreme || c.level == Level.Critical) {
                        imp = half
                        nor = bullets - half
                    } else {
                        nor = half
                    }
                }
                normalTotal += nor
                impaleTotal += imp
                volleys += VolleyResult(c, bullets, nor, imp, hitMal, false)
                if (hitMal) { mal = true; break }
            }
            return FirearmResult(volleys, normalTotal, impaleTotal, ammoUsed, mal)
        }

        val (c, hitMal) = rollOne(difficulty, bonus)
        val imp = if (c.success && (c.level == Level.Extreme || c.level == Level.Critical)) 1 else 0
        val nor = if (c.success && imp == 0) 1 else 0
        volleys += VolleyResult(c, 1, nor, imp, hitMal, false)
        return FirearmResult(volleys, nor, imp, 1, hitMal)
    }

    fun rollMadness(rng: Rng = Dice.crypto): MadnessResult {
        val table = GameData.rules.madnessSymptoms
        val sRoll = rng(maxOf(1, table.size))
        val sym = if (table.isNotEmpty()) table[(sRoll - 1).coerceIn(0, table.lastIndex)] else MadnessSymptom("失控", "陷入短暂的疯狂状态。")
        val rounds = rng(10)
        return MadnessResult(sRoll, sym.name, sym.desc, rounds)
    }

    fun tickConditions(conditions: List<String>, rounds: Map<String, Int>?): TickResult {
        if (rounds.isNullOrEmpty()) return TickResult(conditions.toList(), null, emptyList())
        val nextRounds = LinkedHashMap<String, Int>()
        val expired = mutableListOf<String>()
        val expiredSet = HashSet<String>()
        for ((k, v) in rounds) {
            if (v <= 1) {
                expired += k
                expiredSet += k
            } else {
                nextRounds[k] = v - 1
            }
        }
        val nextCond = conditions.filter { it !in expiredSet }
        return TickResult(nextCond, nextRounds.ifEmpty { null }, expired)
    }

    fun parseCondition(raw: String): Pair<String, Int?> {
        val s = raw.trim()
        condColonPattern.matchEntire(s)?.let { m ->
            val r = m.groupValues[2].toIntOrNull()
            if (r != null && r > 0) return m.groupValues[1].trim() to r
        }
        condParenPattern.matchEntire(s)?.let { m ->
            val r = m.groupValues[2].toIntOrNull()
            if (r != null && r > 0) return m.groupValues[1].trim() to r
        }
        return s to null
    }
}
