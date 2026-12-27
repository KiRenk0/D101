package com.aicoc.core

import com.aicoc.core.data.Campaign
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** 随战役带到下一局的条目。game 为它出自哪个故事，同一存档的各个分支相同。 */
interface Carried {
    val id: String
    val game: String?
}

@Serializable
enum class ConsequenceWhen {
    @SerialName("later") Later,
    @SerialName("scene") Scene,
    @SerialName("nextGame") NextGame,
    @SerialName("day") Day,
}

/**
 * 一件事之后会带来什么。只有 KP 看得到。
 * @param cause 玩家做了什么
 * @param effect 之后会怎样
 * @param knows 谁知道这件事
 * @param whenever 什么时候兑现，JSON 里叫 when
 * @param at whenever 为 Scene 时的地点
 */
@Serializable
data class Consequence(
    override val id: String, val cause: String, val effect: String, val knows: String = "",
    @SerialName("when") @EncodeDefault(EncodeDefault.Mode.NEVER) val whenever: ConsequenceWhen = ConsequenceWhen.Later,
    val at: String? = null, @EncodeDefault(EncodeDefault.Mode.NEVER) val done: Boolean = false, override val game: String? = null, val day: Int? = null,
) : Carried

@Serializable
@SerialName("consequence")
data class ConsequenceEvent(
    val item: Consequence, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Kp, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/**
 * 某个人物或势力对主角们的态度，-3 到 3。
 * @param reasons 最近几次改变的原因
 * @param shown 玩家看得出来
 */
@Serializable
data class Standing(
    override val id: String, val name: String, val level: Int, val place: String = "", val reasons: List<String> = emptyList(),
    @EncodeDefault(EncodeDefault.Mode.NEVER) val shown: Boolean = false, override val game: String? = null,
) : Carried

@Serializable
@SerialName("standing")
data class StandingEvent(
    val item: Standing, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 后果、口碑，以及它们和共同回忆怎样在各局之间延续。 */
object Ledger {
    const val MAX_COUNT = 100
    const val KEEP_REASONS = 5
    private val levels = listOf("势不两立", "敌视", "戒备", "中立", "友善", "信赖", "生死之交")
    fun attitude(level: Int): String = levels[level.coerceIn(-3, 3) + 3]

    /** 眼下就可以兑现的后果。 */
    fun due(s: GameState, c: Consequence): Boolean = !c.done && when (c.whenever) {
        ConsequenceWhen.Scene -> {
            val now = s.sceneNow?.title.orEmpty()
            val at = c.at.orEmpty()
            now.isNotEmpty() && at.isNotEmpty() && (at in now || now in at)
        }
        ConsequenceWhen.Day -> c.day != null && Journey.day(s.hours) >= c.day
        ConsequenceWhen.NextGame -> c.game != s.story
        ConsequenceWhen.Later -> false
    }

    /** 战役里有、这一局还没有的。同一故事的另一条分支写进去的不算，免得两条分支互相影响。 */
    fun <T : Carried> missing(campaign: List<T>?, s: GameState, idOf: (GameEvent) -> String?): List<T> {
        val known = s.events.mapNotNullTo(HashSet(), idOf)
        return campaign.orEmpty().filter { it.id !in known && (it.game == null || it.game != s.story) }
    }

    /**
     * 存回战役：以战役原有的为底，改过的替换，删掉的去掉。
     * 同一故事的另一条分支留下的也去掉，所以战役以最后保存的那条分支为准。
     * @param now 这一局现在有的
     * @param idOf 事件涉及的条目编号；不相干的事件为空
     */
    fun <T : Carried> merge(old: List<T>?, now: List<T>, s: GameState, idOf: (GameEvent) -> String?): List<T> {
        val here = now.toMutableList()
        val seen = s.events.mapNotNullTo(HashSet(), idOf)
        val kept = mutableListOf<T>()
        for (x in old.orEmpty()) {
            val next = here.find { it.id == x.id }
            if (next != null) {
                kept += next
                here -= next
            }
            // 这一局见过却不在了，是被删掉的
            else if (x.id !in seen && (x.game == null || x.game != s.story)) kept += x
        }
        return kept + here
    }

    fun idOf(e: GameEvent): String? = when (e) {
        is ConsequenceEvent -> e.item.id
        is StandingEvent -> e.item.id
        is PlaceEvent -> e.item.id
        is RouteEvent -> e.item.id
        is BaseEvent -> e.item.id
        is DowntimeEvent -> e.item?.id
        else -> null
    }

    /** 战役里的后果和口碑写进这一局时的样子。已经兑现的不用再带。 */
    fun recall(s: GameState, c: Campaign?): List<GameEvent> =
        missing(c?.consequences, s, ::idOf).filter { !it.done }.map { ConsequenceEvent(it) } +
            missing(c?.standings, s, ::idOf).map { StandingEvent(it, vis = if (it.shown) Visibility.Public else Visibility.Kp) } +
            missing(c?.places, s, ::idOf).map { PlaceEvent(it, vis = if (it.hidden) Visibility.Kp else Visibility.Public) } +
            missing(c?.routes, s, ::idOf).map { RouteEvent(it, vis = if (it.hidden) Visibility.Kp else Visibility.Public) } +
            missing(c?.bases, s, ::idOf).map { BaseEvent(it) } +
            missing(c?.projects, s, ::idOf).filterNot { it.finished }.mapNotNull { p ->
                s.seats.find { it.character?.id == p.who }?.let { DowntimeEvent(it.id, s.spent[it.id] ?: 0, p) }
            } + recallTime(s, c?.time)

    /** 上一局的空闲不能再用。只接一次，把这一局已经过去的时数加在后面。 */
    private fun recallTime(s: GameState, time: CampaignTime?): List<GameEvent> {
        if (time == null || time.hours <= 0 || time.game == s.story || s.events.any { it is TimeEvent && it.continued }) return emptyList()
        val now = time.hours + s.hours
        return listOf(TimeEvent(now, continued = true, note = "现在是${Journey.clock(now)}")) +
            s.seats.filter { it.character != null }.map { DowntimeEvent(it.id, time.hours + (s.spent[it.id] ?: 0)) }
    }

    /** 结团时把这一局的回忆、后果和口碑存回战役。 */
    fun save(c: Campaign, s: GameState): Campaign = c.copy(
        places = merge(c.places, s.places.map { it.item }, s, ::idOf).ifEmpty { null },
        routes = merge(c.routes, s.routes.map { it.item }, s, ::idOf).ifEmpty { null },
        bases = merge(c.bases, s.bases.map { it.item }, s, ::idOf).ifEmpty { null },
        projects = merge(c.projects, s.projects, s, ::idOf).ifEmpty { null },
        time = if (s.hours > 0) CampaignTime(s.hours, s.story) else c.time,
        memories = Memories.merge(c.memories, s).ifEmpty { null },
        consequences = merge(c.consequences, s.consequences.map { it.item }, s, ::idOf).ifEmpty { null },
        standings = merge(c.standings, s.standings.map { it.item }, s, ::idOf).ifEmpty { null },
    )

    fun line(x: Standing): String = "${x.name}${if (x.place.isEmpty()) "" else "（${x.place}）"}：${attitude(x.level)}${if (x.reasons.isEmpty()) "" else "，因为${x.reasons.joinToString("；")}"}"
    fun line(x: Consequence): String {
        val time = when (x.whenever) {
            ConsequenceWhen.Scene -> "（到${x.at.orEmpty()}时）"
            ConsequenceWhen.NextGame -> "（下一局）"
            ConsequenceWhen.Day -> "（第 ${x.day} 天）"
            ConsequenceWhen.Later -> ""
        }
        return "${x.cause} → ${x.effect}${if (x.knows.isEmpty()) "" else "（知情：${x.knows}）"}$time"
    }
}
