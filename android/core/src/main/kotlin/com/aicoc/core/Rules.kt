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
}
