package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * 进度钟：共 size 格，已填 filled 格。
 * @param eachRound 战斗每过一轮自动推进几格
 * @param eachScene 每换一次场景自动推进几格，用于没人去管的事
 */
@Serializable
data class GameClock(val id: String, val title: String, val size: Int, val filled: Int, @EncodeDefault(EncodeDefault.Mode.NEVER) val eachRound: Int = 0, @EncodeDefault(EncodeDefault.Mode.NEVER) val eachScene: Int = 0, @EncodeDefault(EncodeDefault.Mode.NEVER) val eachDay: Int = 0) {
    val full: Boolean get() = filled >= size
    fun add(by: Int): GameClock = copy(filled = (filled + by).coerceIn(0, size))
}

/** 进度钟的最新样子。只给 KP 的用 vis 区分。 */
@Serializable
@SerialName("clock")
data class ClockEvent(
    val clock: GameClock, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/**
 * 从随机表或牌堆抽出的结果。
 * @param text 为空表示只洗牌
 * @param roll 随机表的骰子；牌堆没有
 * @param left 牌堆还剩几张
 * @param shuffled 这次抽之前洗过牌
 */
@Serializable
@SerialName("draw")
data class DrawEvent(
    val tableId: String, val title: String, val text: String = "", val roll: DiceResult? = null, val left: Int? = null, @EncodeDefault(EncodeDefault.Mode.NEVER) val shuffled: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
enum class PinKind {
    @SerialName("clue") Clue,
    @SerialName("handout") Handout,
    @SerialName("person") Person,
    @SerialName("place") Place,
    @SerialName("note") Note,
}

/**
 * 钉在线索墙上的一张卡。线索和手书只记编号，内容从原处取。
 * @param ref 线索或手书的编号
 */
@Serializable
data class WallPin(val id: String, val kind: PinKind, val title: String, val x: Int, val y: Int, val ref: String? = null, val text: String = "")

/** 两张卡之间的连线。text 为玩家写的推理。 */
@Serializable
data class WallLink(val id: String, val from: String, val to: String, val text: String = "")

/**
 * 线索墙的一处变化。
 * @param removed 拿掉的卡或连线的编号；拿掉卡时，连着它的线一并消失
 */
@Serializable
@SerialName("wall")
data class WallEvent(
    val pin: WallPin? = null, val link: WallLink? = null, val removed: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
enum class SafetyKind {
    @SerialName("pause") Pause,
    @SerialName("resume") Resume,
    @SerialName("skip") Skip,
    @SerialName("soften") Soften,
}

/** 安全牌。不记是谁按的：发起者一律写成 Desk.ANYONE。 */
@Serializable
@SerialName("safety")
data class SafetyEvent(
    val kind: SafetyKind,
    override val vis: Visibility = Visibility.Public, override val by: String = Desk.ANYONE, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/**
 * 投票的开始与结束。每个人投了什么只在房主的内存里，这里只有总数。
 * @param counts 各选项的票数；为空表示还在投
 */
@Serializable
@SerialName("vote")
data class VoteEvent(
    val voteId: String, val title: String, val options: List<String>, val counts: List<Int>? = null, @EncodeDefault(EncodeDefault.Mode.NEVER) val cancelled: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    val open: Boolean get() = counts == null && !cancelled
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 桌面工具的共用计算。 */
object Desk {
    /** 安全牌事件的发起者，不对应任何座位 */
    const val ANYONE = "table"
    const val MAX_PINS = 200
    const val WALL_WIDTH = 4000
    const val WALL_HEIGHT = 3000

    /** 不影响剧情的事件：撤回时保留，“换个说法”时跳过。 */
    fun aside(e: GameEvent): Boolean = e is WallEvent || e is VoteEvent || e is SafetyEvent || e is HouseRuleEvent || e is MemoryEvent

    /** 上次洗牌之后抽出的牌。 */
    fun drawn(live: List<GameEvent>, tableId: String): List<String> {
        val out = ArrayList<String>()
        for (e in live) if (e is DrawEvent && e.tableId == tableId) {
            if (e.shuffled) out.clear()
            if (e.text.isNotEmpty()) out += e.text
        }
        return out
    }

    /** 两者都能看到的范围；没有共同的玩家时为空。 */
    fun meet(a: Visibility, b: Visibility): Visibility? = when {
        a is Visibility.Public -> b
        b is Visibility.Public -> a
        a is Visibility.Seats && b is Visibility.Seats -> a.seats.filter { it in b.seats }.takeIf { it.isNotEmpty() }?.let { Visibility.Seats(it) }
        else -> Visibility.Kp
    }

    /** 撤回 from 及之后的事件时要保留的：线索墙、投票、安全牌和桌规。线索被撤回后，钉着它的卡不再保留。 */
    fun kept(live: List<GameEvent>, from: Int): List<GameEvent> {
        val sources = live.filter { it.seq < from }.mapNotNullTo(HashSet()) { (it as? ClueEvent)?.clueId ?: (it as? HandoutEvent)?.handoutId }
        // 回忆随剧情撤回，但真人删掉的不能因此又冒出来
        return live.filter { e -> e.seq >= from && aside(e) && !(e is MemoryEvent && !e.removed) && ((e as? WallEvent)?.pin?.ref?.let { it in sources } ?: true) }
    }

    fun name(k: SafetyKind): String = when (k) {
        SafetyKind.Pause -> "暂停"
        SafetyKind.Resume -> "继续"
        SafetyKind.Skip -> "跳过"
        SafetyKind.Soften -> "淡化"
    }

    /** 写给模型的说明。只要求换方向，不提是谁。 */
    fun forKp(k: SafetyKind): String = when (k) {
        SafetyKind.Pause -> "有人需要暂停，先停下来"
        SafetyKind.Resume -> "可以继续了。不要提起或追问刚才为什么暂停"
        SafetyKind.Skip -> "跳过当前这段内容：立刻换到之后的场景，不再描述它，也不要提起或追问原因"
        SafetyKind.Soften -> "淡化当前这段内容：一两句话带过，不写细节，之后也照此处理，不要提起或追问原因"
    }

    fun text(v: VoteEvent): String = when {
        v.cancelled -> "投票“${v.title}”已取消"
        v.counts == null -> "开始投票“${v.title}”：${v.options.joinToString("、")}"
        else -> "投票“${v.title}”结果：${v.options.mapIndexed { i, o -> "$o ${v.counts.getOrElse(i) { 0 }} 票" }.joinToString("、")}"
    }

    fun text(d: DrawEvent): String = if (d.text.isEmpty()) "“${d.title}”重新洗牌"
    else "${d.title}：${d.text}${d.roll?.let { "（${it.expr} = ${it.total}）" }.orEmpty()}${if (d.shuffled) "（抽完后重新洗牌）" else ""}"

    /** 墙上的推理。结果只含这个视角看得见的。 */
    fun notes(s: GameState): String? {
        fun title(id: String) = s.pins.find { it.pin!!.id == id }?.pin?.title.orEmpty()
        val notes = s.pins.map { it.pin!! }.filter { it.kind == PinKind.Note && it.text.isNotEmpty() }.map { "- ${if (it.title.isEmpty()) "" else "${it.title}："}${it.text}" }
        val links = s.links.map { it.link!! }.filter { it.text.isNotEmpty() }.map { "- ${title(it.from)} — ${title(it.to)}：${it.text}" }
        return (notes + links).takeLast(20).joinToString("\n").ifEmpty { null }
    }

    private val separators = Regex("[\n、，,;；]")

    /** 本局的安全边界，写进主持人和 AI 队友的提示词。 */
    fun limits(lines: String, veils: String): String {
        fun one(s: String) = s.split(separators).map { it.trim() }.filter { it.isNotEmpty() }.joinToString("、")
        val l = one(lines)
        val v = one(veils)
        if (l.isEmpty() && v.isEmpty()) return ""
        return "# 安全边界\n这是玩家事先约定的，优先于模组和其他要求，不要在故事里提起这些约定。${if (l.isEmpty()) "" else "\n- 绝不出现，也不要暗示：$l"}${if (v.isEmpty()) "" else "\n- 只能淡化处理，一笔带过、不写细节：$v"}"
    }
}
