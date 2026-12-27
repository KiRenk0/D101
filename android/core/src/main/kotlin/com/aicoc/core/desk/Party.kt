package com.aicoc.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** 分头行动时的一组人。名字所有人都看得到。 */
@Serializable
data class PartyGroup(val id: String, val title: String, val seats: List<String>)

/** 队伍怎样分组、镜头在哪一组。groups 为空表示会合。 */
@Serializable
@SerialName("split")
data class SplitEvent(
    val groups: List<PartyGroup>, val focus: String, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 分头行动时谁能看到什么。所有写入都经过这里，不靠主持人自己记得保密。 */
object Party {
    /**
     * 公开的剧情内容收窄到发生地那一组；场外发言、投票、安全牌等不变。
     * @param by 写入者；KP 写的算在镜头所在的那组
     */
    fun scoped(s: GameState, e: GameEvent, by: String): GameEvent {
        if (s.split == null || e.vis != Visibility.Public) return e
        val seat = when (e) {
            is MessageEvent -> if (e.channel == Channel.Ooc) null else by
            is CheckEvent -> e.seatId ?: by
            is TestEvent -> e.seatId ?: by
            is SanEvent -> e.seatId
            is StatusEvent -> e.seatId
            is RulingEvent -> e.seatId
            is RulingAnswerEvent -> e.seatId
            is BoostEvent -> e.seatId
            is DowntimeEvent -> e.seatId
            is RollEvent, is DrawEvent, is ClueEvent, is HandoutEvent, is SceneEvent, is CombatEvent, is StandingEvent, is PropEvent -> by
            else -> null
        } ?: return e
        val seats = (if (seat == Seat.KP) s.focusGroup?.seats else s.groupOf(seat)?.seats ?: listOf(seat)) ?: return e
        return seenBy(e, Visibility.Seats(seats))
    }

    /** 只换可见范围，其余照旧。 */
    fun seenBy(e: GameEvent, vis: Visibility): GameEvent = e.stamped(e.id, e.seq, e.ts, e.by, vis)

    /** 镜头切到现在这组之后，主持人已经讲了几轮。 */
    fun stayed(live: List<GameEvent>): Int {
        var turns = 0
        var last = ""
        for (e in live) {
            if (e is SplitEvent) {
                turns = 0
                last = ""
            }
            if (e !is MessageEvent || e.channel == Channel.Ooc) continue
            if (e.by == Seat.KP && last != Seat.KP) turns++
            last = e.by
        }
        return turns
    }

    fun describe(e: SplitEvent, who: (String) -> String): String = e.groups.joinToString("；") { "${it.title}（${it.seats.joinToString("、", transform = who)}）" }
}
