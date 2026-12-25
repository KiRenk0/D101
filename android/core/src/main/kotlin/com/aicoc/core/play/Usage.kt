package com.aicoc.core.play

import com.aicoc.core.llm.TokenUsage
import kotlinx.serialization.Serializable
import java.util.Locale

/** 单轮（或一次模型切换）累计的 token 用量与估算费用。 */
@Serializable
data class TurnUsage(
    val ts: Long,
    val role: String,
    val profileName: String,
    val model: String,
    val tokens: TokenUsage,
    val cost: Double? = null,
    val currency: String = "¥",
)

/** 一局游戏的累计用量，保存在 settings 的 usage:<gameId> 中。 */
@Serializable
data class GameUsage(
    val turns: List<TurnUsage> = emptyList(),
    val archived: TokenUsage = TokenUsage.Zero,
    val archivedCosts: Map<String, Double> = emptyMap(),
) {
    val totalTokens: TokenUsage get() = turns.fold(archived) { acc, t -> acc.add(t.tokens) }

    val totalCosts: Map<String, Double>
        get() {
            val result = LinkedHashMap(archivedCosts)
            for (t in turns) {
                val c = t.cost ?: continue
                val cur = t.currency.ifEmpty { "¥" }
                result[cur] = (result[cur] ?: 0.0) + c
            }
            return result
        }

    val lastTurn: TurnUsage? get() = turns.lastOrNull()

    fun add(turn: TurnUsage): GameUsage {
        if (turn.tokens.empty) return this
        val list = turns.toMutableList()
        list += turn
        var arch = archived
        val archCosts = LinkedHashMap(archivedCosts)
        while (list.size > MAX_TURNS) {
            val old = list.removeAt(0)
            arch = arch.add(old.tokens)
            val c = old.cost
            if (c != null) {
                val cur = old.currency.ifEmpty { "¥" }
                archCosts[cur] = (archCosts[cur] ?: 0.0) + c
            }
        }
        return GameUsage(list, arch, archCosts)
    }

    companion object {
        const val MAX_TURNS = 500
        fun formatCost(cost: Double, currency: String = "¥"): String =
            "$currency${String.format(Locale.US, if (cost < 0.01) "%.4f" else "%.2f", cost)}"
        fun formatCosts(costs: Map<String, Double>): String =
            if (costs.isEmpty()) "未设置单价" else costs.entries.joinToString(" + ") { formatCost(it.value, it.key) }
    }
}
