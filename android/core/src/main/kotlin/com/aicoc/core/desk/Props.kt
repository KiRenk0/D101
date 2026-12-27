package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** 物件挡不挡路。Move 挡路但看得过去，Sight 两样都挡。 */
@Serializable
enum class PropBlock {
    @SerialName("none") None,
    @SerialName("move") Move,
    @SerialName("sight") Sight,
}

/**
 * 地图上的棋子其实是一件东西，如推车、柜子、油灯。
 * @param state 现在的样子，如 翻倒、打开、已损坏
 */
@Serializable
data class MapProp(val block: PropBlock = PropBlock.None, val state: String = "")

/** 没有地图时记下的物件，属于某个场景。 */
@Serializable
data class SceneProp(val id: String, val name: String, val place: String, val state: String)

@Serializable
@SerialName("prop")
data class PropEvent(
    val prop: SceneProp, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 帮忙、引开注意、掩护。 */
@Serializable
enum class BoostKind {
    @SerialName("help") Help,
    @SerialName("distract") Distract,
    @SerialName("cover") Cover,
}

/**
 * 有人帮了 seatId 一把，用在接下来的一次检定（掩护则是接下来的一次攻击）上。
 * @param used 已经用掉
 */
@Serializable
@SerialName("boost")
data class BoostEvent(
    val seatId: String, val from: String, val kind: BoostKind, val how: String, @EncodeDefault(EncodeDefault.Mode.NEVER) val used: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)

    /** 掩护和其他配合用在不同的地方，可以同时有 */
    val key: String get() = keyOf(seatId, kind == BoostKind.Cover)

    fun text(system: RuleSystem, who: (String) -> String): String =
        if (used) "${who(seatId)}用上了${who(from)}的${name(kind)}" else "${who(from)}为${who(seatId)}${name(kind)}：$how（${effect(system, kind)}）"

    companion object {
        fun keyOf(seatId: String, cover: Boolean): String = if (cover) "$seatId/cover" else seatId

        fun name(k: BoostKind): String = when (k) {
            BoostKind.Help -> "帮忙"
            BoostKind.Distract -> "引开注意"
            BoostKind.Cover -> "掩护"
        }

        /** 各规则怎样算。通用规则没有统一算法，由主持人决定。 */
        fun effect(s: RuleSystem, k: BoostKind): String {
            val cover = k == BoostKind.Cover
            return when (s) {
                RuleSystem.Coc7 -> if (cover) "对其射击时给射手 1 颗惩罚骰" else "下一次检定奖励骰 +1"
                RuleSystem.Dnd5e -> if (cover) "下一次受到攻击时护甲等级 +2" else "下一次检定有优势"
                RuleSystem.Cpred -> if (cover) "攻击者要先打穿掩体或换个位置" else "下一次检定 +1"
                RuleSystem.Custom -> "请酌情给加值"
            }
        }
    }
}
