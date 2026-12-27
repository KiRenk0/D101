package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/**
 * 主持人对一个打算的说明，等玩家决定。
 * @param goal 玩家想达到什么
 * @param check 检定的说明；空表示不用掷骰，只有代价
 * @param risk 角色能预见的代价
 */
@Serializable
@SerialName("ruling")
data class RulingEvent(
    val rulingId: String, val seatId: String, val goal: String, val check: String = "", val risk: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/**
 * 同一次裁定里只有 KP 知道的部分，可见范围由 stamp 强制。
 * @param roll 照做时交给 request_check 的参数；空表示不用掷骰
 * @param fail 失败时会怎样
 */
@Serializable
@SerialName("rulingNote")
data class RulingNoteEvent(
    val rulingId: String, val roll: JsonObject? = null, val fail: String = "",
    override val vis: Visibility = Visibility.Kp, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
enum class RulingChoice {
    @SerialName("do") Do,
    @SerialName("help") Help,
    @SerialName("drop") Drop,
}

/**
 * 玩家的决定。改口不用单独回答，重新写一条行动就算。
 * @param helper 想请谁帮忙，座位编号
 */
@Serializable
@SerialName("rulingAnswer")
data class RulingAnswerEvent(
    val rulingId: String, val seatId: String, val choice: RulingChoice, val helper: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 本桌的一条规矩，所有人可见。撤回剧情时保留。 */
@Serializable
@SerialName("houseRule")
data class HouseRuleEvent(
    val ruleId: String, val text: String, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

object Rulings {
    fun text(e: RulingAnswerEvent, who: (String) -> String): String = when (e.choice) {
        RulingChoice.Do -> "决定照做"
        RulingChoice.Help -> "想请${who(e.helper.orEmpty())}帮忙"
        RulingChoice.Drop -> "决定不这样做"
    }
}
