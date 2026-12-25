package com.aicoc.core.data

import com.aicoc.core.Channel
import com.aicoc.core.CheckEvent
import com.aicoc.core.CombatEvent
import com.aicoc.core.GameState
import com.aicoc.core.MessageEvent
import com.aicoc.core.Rules
import com.aicoc.core.SceneEvent
import com.aicoc.core.Seat
import com.aicoc.core.TestEvent
import kotlinx.serialization.Serializable

/** 某局游戏里玩家或 KP 手动维护的人物与地点备注（按存档存本地设置）。 */
@Serializable
data class WorldNotes(
    val npcs: Map<String, String> = emptyMap(),
    val places: Map<String, String> = emptyMap(),
)

/** @param kind "npc" 或 "place" */
data class WorldItem(
    val name: String,
    val kind: String,
    val firstSeq: Int,
    val lastSeq: Int,
    val count: Int,
    val summary: String,
    val note: String,
    val custom: Boolean,
)

/** 只从当前视角可见的 GameState 提取已登场人物与去过的地点，绝不剧透。 */
object WorldDirectory {
    private data class Seen(val first: Int, val last: Int, val count: Int, val summary: String)

    fun build(visibleState: GameState, notes: WorldNotes? = null): List<WorldItem> {
        val npcNotes = notes?.npcs.orEmpty()
        val placeNotes = notes?.places.orEmpty()
        val pcNames = visibleState.seats.filter { it.id != Seat.KP }.map { it.displayName.trim() }.filter { it.isNotEmpty() }.toSet()

        val places = linkedMapOf<String, Seen>()
        val npcs = linkedMapOf<String, Seen>()

        fun touch(map: MutableMap<String, Seen>, rawName: String, seq: Int, summary: String = "") {
            val name = rawName.trim()
            if (name.isEmpty()) return
            val cur = map[name]
            map[name] = if (cur != null) {
                Seen(minOf(cur.first, seq), maxOf(cur.last, seq), cur.count + 1, if (summary.isNotEmpty()) summary else cur.summary)
            } else {
                Seen(seq, seq, 1, summary)
            }
        }

        for (ev in visibleState.events) when (ev) {
            is SceneEvent -> {
                var sum = listOfNotNull(ev.time, ev.description).map { it.trim() }.filter { it.isNotEmpty() }.joinToString(" · ")
                if (sum.length > 80) sum = sum.take(80) + "…"
                touch(places, ev.title, ev.seq, sum)
            }
            is MessageEvent -> if (ev.channel == Channel.Npc && ev.speaker.trim() !in pcNames) {
                touch(npcs, ev.speaker, ev.seq, "曾在对话中出现")
            }
            is CheckEvent -> if (ev.seatId == null && ev.name.trim() !in pcNames) {
                touch(npcs, ev.name, ev.seq, "${ev.skillName}检定")
            }
            is TestEvent -> if (ev.seatId == null && ev.name.trim() !in pcNames) {
                touch(npcs, ev.name, ev.seq, "${ev.skillName}检定")
            }
            is CombatEvent -> ev.combat?.order?.forEach { x ->
                if (x.seatId == null && x.name.trim() !in pcNames) {
                    val inj = when {
                        !x.injury.isNullOrEmpty() -> x.injury
                        x.hp != null && x.hpMax != null && x.hpMax > 0 -> Rules.enemyInjury(x.hp, x.hpMax)
                        else -> "参与战斗"
                    }
                    touch(npcs, x.name, ev.seq, inj)
                }
            }
            else -> Unit
        }

        val out = mutableListOf<WorldItem>()
        for ((name, info) in npcs.entries.sortedByDescending { it.value.last }) {
            out += WorldItem(name, "npc", info.first, info.last, info.count, info.summary, npcNotes[name].orEmpty(), false)
        }
        for ((name, note) in npcNotes.entries.sortedBy { it.key }) {
            val trimmed = name.trim()
            if (trimmed.isNotEmpty() && trimmed !in npcs) out += WorldItem(trimmed, "npc", 0, 0, 0, "手动记录", note, true)
        }
        for ((name, info) in places.entries.sortedByDescending { it.value.last }) {
            out += WorldItem(name, "place", info.first, info.last, info.count, info.summary, placeNotes[name].orEmpty(), false)
        }
        for ((name, note) in placeNotes.entries.sortedBy { it.key }) {
            val trimmed = name.trim()
            if (trimmed.isNotEmpty() && trimmed !in places) out += WorldItem(trimmed, "place", 0, 0, 0, "手动记录", note, true)
        }
        return out
    }
}
