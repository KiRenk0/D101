package com.aicoc.core.net

import com.aicoc.core.CombatEvent
import com.aicoc.core.GameEvent
import com.aicoc.core.GameLog
import com.aicoc.core.RpgSheet
import com.aicoc.core.Seat
import com.aicoc.core.SeatEvent
import com.aicoc.core.StatusEvent

/** 队友只能看到公开信息；自己的卡完整保留。 */
fun Seat.publicFor(viewer: String): Seat = if (id == viewer || character == null) this else copy(
    character = character.copy(playerName = "", residence = "", birthplace = "", skills = emptyMap(), weapons = emptyList(), items = emptyList(), bag = null, carryMax = null, cash = "", backstory = "", settled = null,
        rpg = character.rpg?.let { RpgSheet(it.origin, it.level, armor = it.armor, headArmor = it.headArmor) }),
)

/** 发往其他设备的日志只能由这里产生。手机目前不做房主，但规则须与 Windows 端一致。 */
fun logForDevice(log: List<GameEvent>, viewer: String, after: Int = 0): List<GameEvent> = GameLog.visible(log, viewer).filter { it.seq > after }.map { e ->
    when {
        e is SeatEvent -> e.copy(seat = e.seat.publicFor(viewer))
        e is CombatEvent && e.combat != null -> e.copy(combat = e.combat.publicFor(viewer))
        e is StatusEvent && e.seatId != viewer -> e.copy(set = e.set.copy(ticked = null, skills = null, items = null, bag = null, ammo = null, rpg = e.set.rpg?.copy(resources = emptyMap())))
        else -> e
    }
}
