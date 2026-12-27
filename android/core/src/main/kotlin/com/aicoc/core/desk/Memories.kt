package com.aicoc.core

import com.aicoc.core.data.Campaign
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** 承诺、恩情、恩怨、共同的玩笑、同伴自己的心事，以及玩家知道的目标和传闻。 */
@Serializable
enum class MemoryKind {
    @SerialName("promise") Promise,
    @SerialName("favor") Favor,
    @SerialName("grudge") Grudge,
    @SerialName("joke") Joke,
    @SerialName("quest") Quest,
    @SerialName("goal") Goal,
    @SerialName("rumor") Rumor,
}

/**
 * 一条共同回忆。在场的人按角色卡编号记，换一局也认得出来。
 * @param who 当时在场的角色卡编号
 * @param names 在场者的名字，只用来显示
 * @param due 目标的期限，用故事里的时间写
 * @param closed 已经兑现、了结或办完
 * @param game 出自哪个故事
 * @param eventId 出自哪一条记录
 */
@Serializable
data class Memory(
    override val id: String, val kind: MemoryKind, val text: String, val who: List<String> = emptyList(), val names: List<String> = emptyList(), val due: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val closed: Boolean = false, override val game: String? = null, val eventId: String? = null, val dueAt: Int? = null,
) : Carried

/** 新增、修改或删除一条回忆。只有在场的人看得到。 */
@Serializable
@SerialName("memory")
data class MemoryEvent(
    val memory: Memory, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/**
 * 角色的立场，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。
 * @param cares 在意的事
 * @param line 不会退让的底线
 * @param voice 说话习惯
 * @param want 自己的心事，可以发展成个人委托
 */
@Serializable
data class Persona(val cares: String = "", val line: String = "", val voice: String = "", val want: String = "") {
    val empty: Boolean get() = cares.isEmpty() && line.isEmpty() && voice.isEmpty() && want.isEmpty()
    fun describe(): String = listOf("在意" to cares, "底线" to line, "说话习惯" to voice, "心事" to want).filter { it.second.isNotBlank() }.joinToString("；") { "${it.first}：${it.second.trim()}" }

    companion object {
        const val MAX = 300
    }
}

object Memories {
    const val MAX_TEXT = 200
    const val MAX_COUNT = 200

    fun name(k: MemoryKind): String = when (k) {
        MemoryKind.Promise -> "承诺"
        MemoryKind.Favor -> "恩情"
        MemoryKind.Grudge -> "恩怨"
        MemoryKind.Joke -> "玩笑"
        MemoryKind.Quest -> "心事"
        MemoryKind.Goal -> "目标"
        MemoryKind.Rumor -> "传闻"
    }

    /** 属于玩家的记事，而不是往事 */
    fun journal(k: MemoryKind): Boolean = k == MemoryKind.Goal || k == MemoryKind.Rumor

    fun late(m: Memory, hours: Int) = !m.closed && m.dueAt != null && hours > m.dueAt

    fun line(m: Memory): String = "[${name(m.kind)}${if (m.closed) "，已了结" else ""}] ${m.text}${if (m.due.isNullOrEmpty() || m.closed) "" else "（期限：${m.due}）"}"
    private fun idOf(e: GameEvent): String? = (e as? MemoryEvent)?.memory?.id

    internal fun seats(e: MemoryEvent): List<String> = (e.vis as? Visibility.Seats)?.seats.orEmpty()

    /** 写进记录时的样子，可见范围就是在场的人。 */
    fun stamp(s: GameState, m: Memory): MemoryEvent {
        val seats = s.seats.filter { it.character != null && it.character.id in m.who }.map { it.id }
        return MemoryEvent(m, vis = if (seats.isEmpty()) Visibility.Kp else Visibility.Seats(seats))
    }

    /** 战役里带来、还没写进这一局的回忆，以及换了座位的人应当重新看到的回忆。在这一局里删掉过的不会再出现。 */
    fun recall(s: GameState, campaign: Campaign?): List<MemoryEvent> {
        // 随剧情撤回的不算，下次再补上
        return Ledger.missing(campaign?.memories, s, ::idOf).map { stamp(s, it) } +
            s.memories.mapNotNull { old -> stamp(s, old.memory).takeIf { now -> seats(now).any { it !in seats(old) } } }
    }

    /** 结团时存回战役，见 Ledger.merge。 */
    fun merge(old: List<Memory>?, s: GameState): List<Memory> = Ledger.merge(old, s.memories.map { it.memory }, s, ::idOf)
}
