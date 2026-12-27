package com.aicoc.core.net

import com.aicoc.core.BagItem
import com.aicoc.core.Channel
import com.aicoc.core.Character
import com.aicoc.core.GameEvent
import com.aicoc.core.MemoryKind
import com.aicoc.core.PinKind
import com.aicoc.core.RuleSystem
import com.aicoc.core.RulingChoice
import com.aicoc.core.SafetyKind
import com.aicoc.core.Seat
import com.aicoc.core.engine.Draft
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonClassDiscriminator
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.net.URI
import java.net.URISyntaxException
import java.net.URLDecoder

// 与 Windows 端通用的联机消息。改动这里要同时改 C# 版，并提高 PROTOCOL_VERSION。

const val PROTOCOL_VERSION = 14

@Serializable
@JsonClassDiscriminator("t")
sealed interface GuestMsg

@Serializable
@SerialName("join")
data class JoinMsg(val v: Int, val code: String, val name: String, val token: String? = null, val lastSeq: Int = 0) : GuestMsg

@Serializable
@SerialName("seat")
data class SitMsg(val seatId: String, val character: Character? = null) : GuestMsg

/** @param to 只说给这些座位听 */
@Serializable
@SerialName("say")
data class SayMsg(val channel: Channel, val text: String, val secret: Boolean = false, val to: List<String>? = null) : GuestMsg

/**
 * 玩家主动检定时的附加选择，COC 不用。
 * @param advantage D&D：1 优势，-1 劣势
 * @param luck 赛博朋克：花费的幸运点
 * @param dice 通用规则的检定骰
 * @param low 通用规则：掷低于数值为成功
 */
@Serializable
data class CheckExtra(val advantage: Int = 0, val luck: Int = 0, val dice: String? = null, val low: Boolean = false)

@Serializable
@SerialName("check")
data class CheckMsg(val skill: String, val extra: CheckExtra? = null) : GuestMsg

@Serializable
@SerialName("roll")
data class RollMsg(val expr: String) : GuestMsg

@Serializable
@SerialName("push")
data class PushMsg(val checkId: String, val how: String) : GuestMsg

@Serializable
@SerialName("gate")
data class AnswerMsg(val id: String, val ok: Boolean) : GuestMsg

@Serializable
@SerialName("advance")
data object AdvanceMsg : GuestMsg

@Serializable
@SerialName("spectate")
data object SpectateMsg : GuestMsg

/** 轮到大家说话时，各人的表态：说完了、这轮让过、还要补充。 */
@Serializable
enum class Stance {
    @SerialName("done") Done,
    @SerialName("pass") Pass,
    @SerialName("more") More,
}

/** @param stance 空表示收回表态 */
@Serializable
@SerialName("ready")
data class ReadyMsg(@SerialName("as") val stance: Stance? = null) : GuestMsg

/** 喊“等等”，或收回。 */
@Serializable
@SerialName("hold")
data class HoldMsg(val on: Boolean) : GuestMsg

/** 请主持人问问某人。不显示是谁提的。 */
@Serializable
@SerialName("invite")
data class InviteMsg(val seatId: String) : GuestMsg

/**
 * 回答主持人的裁定。
 * @param helper 想请谁帮忙，座位编号
 */
@Serializable
@SerialName("ruling")
data class RulingMsg(val rulingId: String, val choice: RulingChoice, val helper: String? = null) : GuestMsg

/** 把只有自己这边知道的一条内容告诉大家。 */
@Serializable
@SerialName("share")
data class ShareMsg(val eventId: String) : GuestMsg

/** 休整时找一名 AI 同伴聊天。 */
@Serializable
@SerialName("talk")
data class TalkMsg(val seatId: String, val text: String) : GuestMsg

/**
 * 核对共同回忆，含义同 remember 动作。只能动自己看得见的。
 * @param present 当时在场的座位
 */
@Serializable
@SerialName("memory")
data class MemoryMsg(val action: String, val id: String? = null, val kind: MemoryKind? = null, val text: String? = null, val present: List<String>? = null, val due: String? = null, val dueDays: Int? = null) : GuestMsg {
    /** 换成 remember 动作的参数。 */
    internal fun toArgs(seatId: String): JsonObject = buildJsonObject {
        put("seat", seatId)
        put("action", action)
        id?.let { put("id", it) }
        kind?.let { put("kind", it.name) }
        text?.let { put("text", it) }
        due?.let { put("due", it) }
        dueDays?.let { put("due_days", it) }
        present?.let { put("present", JsonArray(it.map(::JsonPrimitive))) }
    }
}

/** 在据点存取物品，座位由房主按连接身份填写。 */
@Serializable
@SerialName("base")
data class BaseMsg(val action: String, val base: String, val item: String, val count: Int? = null) : GuestMsg {
    internal fun toArgs(seatId: String) = buildJsonObject {
        put("character", seatId)
        put("action", action)
        put("name", base)
        put("item", item)
        count?.let { put("count", it) }
    }
}

/** 请房主代为想几条行动灵感；off 为不用想了。 */
@Serializable
@SerialName("ponder")
data class PonderMsg(val off: Boolean = false) : GuestMsg

/** 移动自己的棋子，由房主检查路线和移动力。 */
@Serializable
@SerialName("token")
data class TokenMsg(val to: String) : GuestMsg

/** 在地图上指一下某个格子。 */
@Serializable
@SerialName("point")
data class PointMsg(val at: String) : GuestMsg

/**
 * 改动线索墙，含义同 wall 动作。只能动自己看得见的卡。
 * @param ref 线索或手书的编号
 */
@Serializable
@SerialName("wall")
data class WallMsg(
    val action: String, val id: String? = null, val kind: PinKind? = null, val ref: String? = null, val title: String? = null, val text: String? = null,
    val x: Int? = null, val y: Int? = null, val from: String? = null, val to: String? = null, val secret: Boolean = false,
) : GuestMsg {
    /** 换成 wall 动作的参数。 */
    internal fun toArgs(seatId: String): JsonObject = buildJsonObject {
        put("seat", seatId)
        put("action", action)
        put("secret", secret)
        for ((key, value) in listOf("id" to id, "kind" to kind?.name, "ref" to ref, "title" to title, "text" to text, "from" to from, "to" to to)) if (value != null) put(key, value)
        x?.let { put("x", it) }
        y?.let { put("y", it) }
    }
}

/** 按安全牌。旁观者也可以；房主不记录是谁。 */
@Serializable
@SerialName("safety")
data class SafetyMsg(val kind: SafetyKind) : GuestMsg

/** 投票，结束前可以改投。 */
@Serializable
@SerialName("ballot")
data class BallotMsg(val voteId: String, val option: Int) : GuestMsg

/**
 * 整理自己的物品。含义同 move_item 动作，但不能凭空增加物品或改动名称和数量。
 * @param item 物品编号或名称
 * @param to 转交对象的座位编号
 * @param container 放进哪个容器；空表示取出来
 * @param detail edit 时的新内容，只取分类、说明、重量和容器设置
 */
@Serializable
@SerialName("item")
data class ItemMsg(
    val action: String, val item: String, val count: Int? = null, val to: String? = null, val container: String? = null, val secret: Boolean = false, val detail: BagItem? = null,
) : GuestMsg {
    /** 换成 move_item 动作的参数。 */
    internal fun toArgs(seatId: String): JsonObject = buildJsonObject {
        put("character", seatId)
        put("action", action)
        put("item", item)
        put("secret", secret)
        count?.let { put("count", it) }
        to?.let { put("to", it) }
        container?.let { put("container", it) }
        detail?.let { d ->
            put("name", d.name)
            put("count", d.count)
            put("kind", d.kind.name)
            put("note", d.note.orEmpty())
            d.weight?.let { put("weight", it) } ?: put("weight", "")
            d.capacity?.let { put("capacity", it) } ?: put("capacity", "")
            put("is_container", d.container)
        }
    }

    companion object {
        val allowed = setOf("use", "drop", "give", "stash", "take", "equip", "unequip", "store", "edit")
    }
}

@Serializable
enum class GateKind {
    @SerialName("roll") Roll,
    @SerialName("luck") Luck,
}

/** 等待某位真人玩家确认掷骰或花费幸运。 */
@Serializable
data class GateInfo(val id: String, val seatId: String, val kind: GateKind, val text: String, val cost: Int? = null)

@Serializable
data class SeatCard(val name: String, val occupation: String)

/** @param character 房主已指定角色时才有；没有则由加入者自带 */
@Serializable
data class OpenSeat(val id: String, val name: String, val character: SeatCard? = null)

@Serializable
@JsonClassDiscriminator("t")
sealed interface HostMsg

@Serializable
@SerialName("wait")
data object WaitMsg : HostMsg

@Serializable
@SerialName("denied")
data class DeniedMsg(val reason: String) : HostMsg

@Serializable
@SerialName("lobby")
data class LobbyMsg(val title: String, val seats: List<OpenSeat>, val system: RuleSystem = RuleSystem.Coc7) : HostMsg

@Serializable
@SerialName("welcome")
data class WelcomeMsg(
    val title: String, val seatId: String, val token: String, val seats: List<Seat>, val from: Int, val events: List<GameEvent>, val busy: Boolean, val system: RuleSystem = RuleSystem.Coc7,
    /** 规则书给出的检定骰；没有时为空 */
    val check: CheckExtra? = null,
    /** 各座位的表态 */
    val ready: Map<String, Stance>? = null,
) : HostMsg

@Serializable
@SerialName("events")
data class EventsMsg(val events: List<GameEvent>) : HostMsg

@Serializable
@SerialName("draft")
data class DraftMsg(val draft: Draft? = null) : HostMsg

@Serializable
@SerialName("busy")
data class BusyMsg(val busy: Boolean) : HostMsg

@Serializable
@SerialName("gate")
data class GateMsg(val gate: GateInfo) : HostMsg

@Serializable
@SerialName("gateDone")
data class GateDoneMsg(val id: String) : HostMsg

/** 各座位的表态；没有表态的不列出。 */
@Serializable
@SerialName("ready")
data class ReadyStateMsg(val ready: Map<String, Stance>) : HostMsg

/**
 * 只发给本人的行动灵感。
 * @param left 这次开桌还能请求几次，0 表示不能用
 */
@Serializable
@SerialName("ideas")
data class IdeasMsg(val items: List<String>, val pondering: Boolean, val left: Int) : HostMsg

/** 谁喊了“等等”；空表示没有。 */
@Serializable
@SerialName("held")
data class HeldMsg(val seatId: String? = null) : HostMsg

/** 有人在地图上指了某个格子，只显示几秒。 */
@Serializable
@SerialName("point")
data class PointedMsg(val name: String, val at: String) : HostMsg

/** 现实时间的倒计时。发剩余秒数而不是时刻，各设备的钟不必一致。0 表示停止。 */
@Serializable
@SerialName("timer")
data class TimerMsg(val title: String, val seconds: Int) : HostMsg

/** 正在进行的投票已有几人投过，共几人。 */
@Serializable
@SerialName("ballots")
data class BallotsMsg(val voteId: String, val count: Int, val total: Int) : HostMsg

@Serializable
@SerialName("error")
data class ErrorMsg(val text: String) : HostMsg

/** 二维码里的房间链接，扫码后直接打开加入页。 */
data class RoomLink(val host: String, val port: Int, val code: String) {
    override fun toString(): String =
        "aicoc://join?host=${java.net.URLEncoder.encode(host, "UTF-8")}&port=$port&code=${java.net.URLEncoder.encode(code, "UTF-8")}"

    companion object {
        private val hostName = Regex("[A-Za-z0-9_.-]+")

        fun parse(s: String): RoomLink? {
            val u = try {
                URI(s.trim())
            } catch (_: URISyntaxException) {
                return null
            }
            if (u.scheme != "aicoc" || u.host != "join") return null
            val q = u.rawQuery.orEmpty().split('&').filter { '=' in it }.associate { it.substringBefore('=') to URLDecoder.decode(it.substringAfter('='), "UTF-8") }
            val host = q["host"]?.takeIf(hostName::matches) ?: return null
            val port = q["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            return RoomLink(host, port, q["code"].orEmpty())
        }
    }
}
