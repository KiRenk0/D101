package com.aicoc.core

import kotlinx.serialization.Serializable
import java.security.SecureRandom
import kotlin.math.abs

/** 返回 1..sides 的整数。测试时可注入固定序列。 */
typealias Rng = (sides: Int) -> Int

@Serializable
data class DiceGroup(val count: Int, val sides: Int, val rolls: List<Int>)

@Serializable
data class DiceResult(val expr: String, val total: Int, val groups: List<DiceGroup>)

@Serializable
data class DiceRange(val min: Int, val max: Int)

/**
 * @param value 1..100
 * @param tens 全部十位骰（0..9），第一个是基础骰
 * @param bonus 正数为奖励骰，负数为惩罚骰
 */
@Serializable
data class PercentileRoll(val value: Int, val units: Int, val tens: List<Int>, val bonus: Int)

object Dice {
    private const val MAX_DICE = 100
    private const val MAX_SIDES = 1000
    private val random = SecureRandom()

    val crypto: Rng = { sides -> random.nextInt(sides) + 1 }

    private sealed interface Node
    private data class Num(val v: Int) : Node
    private data class Throw(val count: Int, val sides: Int) : Node
    private data class Neg(val a: Node) : Node
    private data class Bin(val op: Char, val a: Node, val b: Node) : Node

    private val times = Regex("[×xX]")
    private val minus = Regex("[－—–−]")
    private val spaces = Regex("$S+")

    /** 全角符号转半角。 */
    fun halfWidth(s: String): String = buildString(s.length) { for (c in s) append(if (c in '！'..'～') c - 0xfee0 else c) }

    /** 中文键盘输入网址时，冒号、斜杠和点常是全角或句号。 */
    fun address(s: String): String = halfWidth(s).replace('。', '.').trim()

    fun normalize(expr: String): String = halfWidth(expr).replace(times, "*").replace(minus, "-").replace(spaces, "").uppercase()

    private fun bad(expr: String) = CocException("无法识别的骰子表达式：$expr")

    private class Parser(private val source: String) {
        private val s = normalize(source)
        private var i = 0
        private var dice = 0
        private val cur get() = s.getOrElse(i) { '\u0000' }

        fun parse(): Node {
            if (s.isEmpty() || s.length > 100) throw bad(source)
            val root = sum()
            return if (i == s.length) root else throw bad(source)
        }

        private fun int(): Int? {
            val start = i
            while (i - start < 6 && cur in '0'..'9') i++
            return if (i == start) null else s.substring(start, i).toInt()
        }

        private fun factor(): Node {
            when (cur) {
                '-' -> {
                    i++
                    return Neg(factor())
                }
                '+' -> {
                    i++
                    return factor()
                }
                '(' -> {
                    i++
                    val inner = sum()
                    if (cur != ')') throw bad(source)
                    i++
                    return inner
                }
            }
            val n = int()
            if (cur != 'D') return Num(n ?: throw bad(source))
            i++
            val count = n ?: 1
            val sides = int() ?: 100
            dice += count
            if (count < 1 || sides < 1 || sides > MAX_SIDES || dice > MAX_DICE) throw bad(source)
            return Throw(count, sides)
        }

        private fun product(): Node {
            var a = factor()
            while (cur == '*') {
                i++
                a = Bin('*', a, factor())
            }
            return a
        }

        private fun sum(): Node {
            var a = product()
            while (cur == '+' || cur == '-') {
                val op = s[i++]
                a = Bin(op, a, product())
            }
            return a
        }
    }

    private fun apply(op: Char, a: Int, b: Int): Int = when (op) {
        '+' -> Math.addExact(a, b)
        '-' -> Math.subtractExact(a, b)
        else -> Math.multiplyExact(a, b)
    }

    private inline fun <T> guarded(expr: String, run: () -> T): T = try {
        run()
    } catch (_: ArithmeticException) {
        throw bad(expr)
    }

    fun roll(expr: String, rng: Rng = crypto): DiceResult {
        val groups = mutableListOf<DiceGroup>()
        fun eval(n: Node): Int = when (n) {
            is Num -> n.v
            is Neg -> -eval(n.a)
            is Bin -> {
                val a = eval(n.a)
                apply(n.op, a, eval(n.b))
            }
            is Throw -> {
                val rolls = List(n.count) { rng(n.sides) }
                groups += DiceGroup(n.count, n.sides, rolls)
                rolls.sum()
            }
        }
        val root = Parser(expr).parse()
        return guarded(expr) { DiceResult(normalize(expr), eval(root), groups) }
    }

    /** 表达式可能的最小值和最大值。 */
    fun range(expr: String): DiceRange {
        fun eval(n: Node): DiceRange = when (n) {
            is Num -> DiceRange(n.v, n.v)
            is Throw -> DiceRange(n.count, n.count * n.sides)
            is Neg -> eval(n.a).let { DiceRange(-it.max, -it.min) }
            is Bin -> {
                val (a, b) = eval(n.a)
                val (c, d) = eval(n.b)
                when (n.op) {
                    '+' -> DiceRange(Math.addExact(a, c), Math.addExact(b, d))
                    '-' -> DiceRange(Math.subtractExact(a, d), Math.subtractExact(b, c))
                    else -> listOf(Math.multiplyExact(a, c), Math.multiplyExact(a, d), Math.multiplyExact(b, c), Math.multiplyExact(b, d)).let { DiceRange(it.min(), it.max()) }
                }
            }
        }
        val root = Parser(expr).parse()
        return guarded(expr) { eval(root) }
    }

    /** 百分骰。奖励骰取最低结果，惩罚骰取最高结果；00 与 0 组合为 100。 */
    fun percentile(bonus: Int = 0, rng: Rng = crypto): PercentileRoll {
        val n = bonus.coerceIn(-3, 3)
        val units = rng(10) % 10
        val tens = List(1 + abs(n)) { rng(10) % 10 }
        val values = tens.map { (it * 10 + units).let { v -> if (v == 0) 100 else v } }
        return PercentileRoll(if (n > 0) values.min() else values.max(), units, tens, n)
    }
}
