package com.aicoc.core.net

import com.aicoc.core.CombatEvent
import com.aicoc.core.GameEvent
import com.aicoc.core.GameLog
import com.aicoc.core.MapFogTracker
import com.aicoc.core.RpgSheet
import com.aicoc.core.Seat
import com.aicoc.core.SeatEvent
import com.aicoc.core.StatusEvent

/** 队友只能看到公开信息；自己的卡完整保留。 */
fun Seat.publicFor(viewer: String): Seat = if (id == viewer || character == null) this else copy(
    character = character.copy(playerName = "", residence = "", birthplace = "", skills = emptyMap(), weapons = emptyList(), items = emptyList(), bag = null, carryMax = null, cash = "", backstory = "", persona = null, settled = null,
        rpg = character.rpg?.let { RpgSheet(it.origin, it.level, armor = it.armor, headArmor = it.headArmor) }),
)

private fun sanitize(e: GameEvent, viewer: String): GameEvent = when {
    e is SeatEvent -> e.copy(seat = e.seat.publicFor(viewer))
    e is CombatEvent && e.combat != null -> e.copy(combat = e.combat.publicFor(viewer))
    e is StatusEvent && e.seatId != viewer -> e.copy(set = e.set.copy(ticked = null, skills = null, items = null, bag = null, ammo = null, rpg = e.set.rpg?.copy(resources = emptyMap())))
    else -> e
}

/** 发往其他设备的日志只能由这里产生。 */
fun logForDevice(log: List<GameEvent>, viewer: String, after: Int = 0): List<GameEvent> =
    GameLog.withMaps(log, viewer, after).map { sanitize(it, viewer) }

/** 复用增量 MapFogTracker 与二分定位生成发往其他设备的日志。 */
fun logForDevice(log: List<GameEvent>, viewer: String, after: Int, tracker: MapFogTracker): List<GameEvent> {
    if (viewer == Seat.KP) return logForDevice(log, viewer, after)
    tracker.feed(log)
    val start = GameLog.firstAfter(log, after)
    val seen = ArrayList<GameEvent>()
    for (i in start until log.size) {
        val e = log[i]
        if (GameLog.isVisible(e, viewer)) seen += sanitize(e, viewer)
    }
    val maps = tracker.after(after)
    if (maps.isEmpty()) return seen
    seen.addAll(maps)
    seen.sortBy { it.seq }
    return seen
}
