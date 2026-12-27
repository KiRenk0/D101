package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class CampaignTime(val hours: Int, val game: String? = null)

@Serializable
data class RegionPlace(
    override val id: String, val name: String, val note: String = "",
    @EncodeDefault(EncodeDefault.Mode.NEVER) val hidden: Boolean = false, override val game: String? = null,
) : Carried

/** 两地之间的路，来回相同。 */
@Serializable
data class RegionRoute(
    override val id: String, val from: String, val to: String, val hours: Int, val risk: Int, val table: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val hidden: Boolean = false, override val game: String? = null,
) : Carried {
    fun touches(place: String) = from == place || to == place
}

/** 用角色卡编号认领项目，换一局也能接着做。 */
@Serializable
data class Project(
    override val id: String, val who: String, val name: String, val need: Int, val done: Int,
    val skill: String? = null, override val game: String? = null,
) : Carried {
    val finished: Boolean get() = done >= need
}

@Serializable
data class HomeBase(
    override val id: String, val name: String, val place: String = "", val note: String = "",
    val people: List<String> = emptyList(), val items: List<BagItem> = emptyList(), override val game: String? = null,
) : Carried

@Serializable
@SerialName("time")
data class TimeEvent(
    val hours: Int, @EncodeDefault(EncodeDefault.Mode.NEVER) val continued: Boolean = false, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("place")
data class PlaceEvent(
    val item: RegionPlace, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("route")
data class RouteEvent(
    val item: RegionRoute, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("travel")
data class TravelEvent(
    val placeId: String, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("downtime")
data class DowntimeEvent(
    val seatId: String, val until: Int, val item: Project? = null, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("base")
data class BaseEvent(
    val item: HomeBase, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

object Journey {
    const val DAY_HOURS = 24
    const val MAX_HOURS = DAY_HOURS * 3650
    private val parts = listOf("清晨", "上午", "下午", "傍晚", "夜里", "深夜")
    val encounters = listOf("赶路的人，可以搭话", "天气变了，影响行程", "听到一条消息", "路被挡住，要想办法", "遇见认识的人", "发现不寻常的东西", "有人在跟踪或观察", "危险就在前面")

    fun day(hours: Int) = hours / DAY_HOURS + 1
    fun clock(hours: Int) = "第 ${day(hours)} 天${parts[hours % DAY_HOURS / 4]}"
    fun span(hours: Int) = when {
        hours > 0 && hours % DAY_HOURS == 0 -> "${hours / DAY_HOURS} 天"
        hours > DAY_HOURS -> "${hours / DAY_HOURS} 天 ${hours % DAY_HOURS} 小时"
        else -> "$hours 小时"
    }
    fun risk(risk: Int) = listOf("安全", "有些风险", "危险", "非常危险")[risk.coerceIn(0, 3)]

    /** 先比时间，再比风险；相同代价按地点编号确定顺序。 */
    fun way(routes: List<RegionRoute>, from: String, to: String): List<Pair<RegionRoute, String>>? {
        val best = mutableMapOf(from to (0 to 0))
        val via = mutableMapOf<String, Pair<RegionRoute, String>>()
        val open = mutableSetOf(from)
        val order = compareBy<Pair<Int, Int>>({ it.first }, { it.second })
        while (open.isNotEmpty()) {
            val at = open.minWith(compareBy(order) { x: String -> best.getValue(x) }.thenBy { it })
            if (at == to) break
            open.remove(at)
            val (hours, risk) = best.getValue(at)
            for (r in routes) {
                if (!r.touches(at) || r.hours <= 0) continue
                val next = if (r.from == at) r.to else r.from
                val cost = hours + r.hours to risk + r.risk
                if (best[next]?.let { order.compare(it, cost) <= 0 } == true) continue
                best[next] = cost
                via[next] = r to at
                open += next
            }
        }
        if (to !in best) return null
        val path = mutableListOf<Pair<RegionRoute, String>>()
        var x = to
        while (x != from) {
            val (route, prev) = via.getValue(x)
            path += route to x
            x = prev
        }
        return path.asReversed()
    }

    /** COC7 养伤。重伤每满一周做一次体质检定。 */
    fun heal(c: Character, s: Status, days: Int, rng: Rng = Dice.crypto): Pair<StatusPatch, String> {
        if (s.life == LifeState.Dead) return StatusPatch() to "已经死亡"
        if (s.life == LifeState.Dying) return StatusPatch() to "伤势尚未稳定，无法靠休养恢复"
        val max = c.derived.hpMax
        var hp = s.hp
        var major = s.majorWound
        val rolls = mutableListOf<String>()
        if (!major) hp = minOf(max, hp + days)
        else {
            var left = days
            for (week in 1..days / 7) {
                val r = Rules.check(c.attrs.CON, rng = rng)
                val gain = if (!r.success) 0 else Dice.roll(if (r.level >= Level.Extreme) "2D3" else "1D3", rng).total
                hp = minOf(max, hp + gain)
                left -= 7
                rolls += "第 $week 周体质 ${r.roll.value}/${c.attrs.CON}，${if (gain > 0) "恢复 $gain" else "没有好转"}"
                if (r.success && (r.level >= Level.Extreme || hp * 2 >= max)) {
                    major = false
                    break
                }
            }
            // 重伤痊愈后，剩下的天数按轻伤每天恢复 1 点
            if (!major && left > 0) hp = minOf(max, hp + left)
        }
        val note = "休养 $days 天，生命 ${s.hp} → $hp" + when {
            s.majorWound && !major -> "，重伤痊愈"
            major && days < 7 -> "（重伤要满一周才有起色）"
            else -> ""
        } + if (rolls.isEmpty()) "" else "（${rolls.joinToString("；")}）"
        return StatusPatch(
            hp = hp.takeIf { it != s.hp }, majorWound = major.takeIf { it != s.majorWound },
            life = LifeState.Ok.takeIf { s.life == LifeState.Unconscious && hp > 0 }, mp = c.derived.mpMax.takeIf { s.mp < it },
        ) to note
    }
}
