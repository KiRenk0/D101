package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.Transient
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonClassDiscriminator
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive

/** 公开、仅 KP，或指定座位（KP 始终可见）。 */
@Serializable(with = VisibilitySerializer::class)
sealed interface Visibility {
    data object Public : Visibility
    data object Kp : Visibility
    data class Seats(val seats: List<String>) : Visibility

    fun canSee(viewer: String): Boolean = viewer == Seat.KP || this is Public || (this is Seats && viewer in seats)
}

object VisibilitySerializer : KSerializer<Visibility> {
    private val inner = JsonElement.serializer()
    override val descriptor: SerialDescriptor = SerialDescriptor("Visibility", inner.descriptor)

    override fun serialize(encoder: Encoder, value: Visibility) = encoder.encodeSerializableValue(
        inner,
        when (value) {
            Visibility.Public -> JsonPrimitive("public")
            Visibility.Kp -> JsonPrimitive("kp")
            is Visibility.Seats -> JsonObject(mapOf("seats" to JsonArray(value.seats.map(::JsonPrimitive))))
        },
    )

    override fun deserialize(decoder: Decoder): Visibility {
        val e = decoder.decodeSerializableValue(inner)
        if (e is JsonPrimitive && e.isString) when (e.content) {
            "public" -> return Visibility.Public
            "kp" -> return Visibility.Kp
        }
        val seats = (e as? JsonObject)?.get("seats") as? JsonArray ?: throw SerializationException("未知的可见范围")
        return Visibility.Seats(seats.map { (it as? JsonPrimitive ?: throw SerializationException("未知的可见范围")).jsonPrimitive.content })
    }
}

@Serializable
enum class Control {
    @SerialName("local") Local,
    @SerialName("remote") Remote,
    @SerialName("ai") Ai,
}

@Serializable
enum class Channel {
    @SerialName("narration") Narration,
    @SerialName("npc") Npc,
    @SerialName("say") Say,
    @SerialName("action") Action,
    @SerialName("ooc") Ooc,
}

@Serializable
data class Seat(
    val id: String,
    val name: String,
    val control: Control = Control.Local,
    /** 调查员座位在入座后必有；KP 座位没有 */
    val character: Character? = null,
) {
    val displayName: String get() = character?.name ?: name

    companion object {
        const val KP = "kp"
        const val SPECTATOR = "spectator"
    }
}

@Serializable
data class Combatant(
    val id: String,
    val name: String,
    val dex: Int,
    val seatId: String? = null,
    val hp: Int? = null,
    val hpMax: Int? = null,
    val armor: Int? = null,
    val headArmor: Int? = null,
    val injury: String? = null,
    val conditions: List<String>? = null,
    val conditionRounds: Map<String, Int>? = null,
) {
    /** 非 KP 视角下隐藏敌人的精确生命与护甲，仅保留伤势等级。 */
    fun publicFor(viewer: String): Combatant {
        if (viewer == Seat.KP || seatId != null) return this
        if (hp == null && hpMax == null && armor == null && headArmor == null) return this
        val nextInjury = if (hp != null && hpMax != null && hpMax > 0) Rules.enemyInjury(hp, hpMax) else injury
        return copy(hp = null, hpMax = null, armor = null, headArmor = null, injury = nextInjury)
    }
}

@Serializable
data class Combat(val round: Int, val turn: Int, val order: List<Combatant>) {
    fun publicFor(viewer: String): Combat = if (viewer == Seat.KP) this else copy(order = order.map { it.publicFor(viewer) })
}

@Serializable
data class Scene(val title: String, val description: String, val time: String? = null)

@Serializable
data class Summary(val upToSeq: Int, val text: String)

/** 状态变化，只含有改动的字段。 */
@Serializable
data class StatusPatch(
    val hp: Int? = null,
    val mp: Int? = null,
    val san: Int? = null,
    val luck: Int? = null,
    val majorWound: Boolean? = null,
    val life: LifeState? = null,
    val sanity: Sanity? = null,
    val dayStartSan: Int? = null,
    val sanLostToday: Int? = null,
    val conditions: List<String>? = null,
    val conditionRounds: Map<String, Int>? = null,
    val ammo: Map<String, Int>? = null,
    val skills: Map<String, Int>? = null,
    val ticked: List<String>? = null,
    val items: List<String>? = null,
    val rpg: RpgState? = null,
    /** 空列表表示物品细节已清空，以 items 为准 */
    val bag: List<BagItem>? = null,
) {
    fun applyTo(s: Status) = Status(
        hp ?: s.hp, mp ?: s.mp, san ?: s.san, luck ?: s.luck, majorWound ?: s.majorWound, life ?: s.life, sanity ?: s.sanity,
        dayStartSan ?: s.dayStartSan, sanLostToday ?: s.sanLostToday, conditions ?: s.conditions,
        if (conditionRounds == null) s.conditionRounds else conditionRounds.ifEmpty { null },
        if (ammo == null) s.ammo else ammo.ifEmpty { null },
        skills ?: s.skills, ticked ?: s.ticked, items ?: s.items, rpg ?: s.rpg,
        // 只有文字的旧事件：沿用原有细节，再按文字对齐
        when {
            !bag.isNullOrEmpty() -> bag
            bag != null || s.bag == null -> null
            items == null -> s.bag
            else -> Backpack.write(Backpack.of(items, s.bag)).second
        },
    )

    /** 写入新的物品清单。 */
    fun carrying(s: Status, list: List<BagItem>): StatusPatch {
        val (items, bag) = Backpack.write(list)
        return copy(items = items, bag = bag ?: if (s.bag == null) null else emptyList())
    }
}

/** 事件的公共部分。id、seq、ts 由存储在追加时填写。 */
@Serializable
@JsonClassDiscriminator("type")
sealed class GameEvent {
    abstract val id: String
    abstract val seq: Int
    abstract val ts: Long

    /** 发起者座位 */
    abstract val by: String
    abstract val vis: Visibility

    abstract fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility): GameEvent
}

private const val KP = Seat.KP

@Serializable
@SerialName("message")
data class MessageEvent(
    val channel: Channel, val speaker: String, val text: String,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("roll")
data class RollEvent(
    val label: String, val result: DiceResult,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("check")
data class CheckEvent(
    val checkId: String, val seatId: String? = null, val name: String, val skillName: String, val result: CheckResult,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val pushed: Boolean = false,
    /** 规则自动触发的检定，不能孤注一掷 */
    @EncodeDefault(EncodeDefault.Mode.NEVER) val final: Boolean = false,
    val luckSpent: Int? = null, val reason: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 非 COC 规则的检定 */
@Serializable
@SerialName("test")
data class TestEvent(
    val checkId: String, val seatId: String? = null, val name: String, val skillName: String, val result: TestResult,
    val luckSpent: Int? = null, val reason: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("san")
data class SanEvent(
    val seatId: String, val reason: String, val expr: String, val result: SanResult,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("status")
data class StatusEvent(
    val seatId: String, val set: StatusPatch, val note: String,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("clue")
data class ClueEvent(
    val clueId: String, val title: String, val text: String,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("handout")
data class HandoutEvent(
    val handoutId: String, val title: String, val caption: String = "", val image: String,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("scene")
data class SceneEvent(
    val title: String, val description: String, val time: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("combat")
data class CombatEvent(
    val combat: Combat? = null,
    val note: String? = null,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 全队公共物品的完整清单，所有人可见。 */
@Serializable
@SerialName("stash")
data class StashEvent(
    val items: List<BagItem>, val note: String = "",
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("summary")
data class SummaryEvent(
    val upToSeq: Int, val text: String,
    override val vis: Visibility = Visibility.Kp, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** @param role user 或 assistant */
@Serializable
@SerialName("assistant")
data class AssistantEvent(
    val role: String, val text: String,
    override val vis: Visibility = Visibility.Kp, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
@SerialName("seat")
data class SeatEvent(
    val seat: Seat, @EncodeDefault(EncodeDefault.Mode.NEVER) val removed: Boolean = false,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 作废从 fromSeq 起、到本事件之前的全部事件。日志只追加，联机端才能同步撤回。 */
@Serializable
@SerialName("retract")
data class RetractEvent(
    val fromSeq: Int,
    override val vis: Visibility = Visibility.Public, override val by: String = KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

@Serializable
data class GameState(
    val events: List<GameEvent>,
    val seats: List<Seat>,
    val status: Map<String, Status>,
    val scene: Scene?,
    val clues: List<GameEvent>,
    val combat: Combat?,
    val summary: Summary?,
    val lastSeq: Int,
    /** 这一局的全部地图，键为地图编号 */
    @Transient val maps: Map<String, MapState> = emptyMap(),
    /** 当前展开的地图；空串表示没有 */
    @Transient val activeMap: String = "",
    /** 进度钟的最新事件，是否公开看 vis */
    @Transient val clocks: List<ClockEvent> = emptyList(),
    /** 线索墙上的卡和连线，各自的最新事件 */
    @Transient val pins: List<WallEvent> = emptyList(),
    @Transient val links: List<WallEvent> = emptyList(),
    /** 有人按了“暂停” */
    @Transient val paused: Boolean = false,
    /** 正在进行的投票 */
    @Transient val vote: VoteEvent? = null,
) {
    val board: MapState? get() = maps[activeMap]
    /** 全队公共物品 */
    val stash: List<BagItem> get() = events.lastOrNull { it is StashEvent }?.let { (it as StashEvent).items }.orEmpty()
    val clueList: List<ClueEvent> get() = clues.filterIsInstance<ClueEvent>()
    val handoutList: List<HandoutEvent>
        get() {
            val out = mutableListOf<HandoutEvent>()
            for (e in events) if (e is HandoutEvent) {
                out.removeAll { it.handoutId == e.handoutId }
                out += e
            }
            return out
        }
    fun seat(id: String): Seat? = seats.find { it.id == id }
    val investigators: List<Seat> get() = seats.filter { it.id != Seat.KP && it.character != null }
}

/** 一局游戏就是一份只追加的事件日志，当前状态由日志推出。 */
object GameLog {
    /** 去掉已撤回的事件。 */
    fun live(log: Iterable<GameEvent>): List<GameEvent> {
        val out = ArrayList<GameEvent>()
        for (e in log) {
            if (e is RetractEvent) while (out.isNotEmpty() && out.last().seq >= e.fromSeq) out.removeAt(out.size - 1) else out += e
        }
        return out
    }

    private inline fun <T> put(list: MutableList<T>, item: T, same: (T) -> Boolean) {
        val i = list.indexOfFirst(same)
        if (i >= 0) list[i] = item else list += item
    }

    fun replay(base: List<Seat>, log: List<GameEvent>): GameState {
        val events = live(log)
        val seats = base.toMutableList()
        val status = linkedMapOf<String, Status>()
        var scene: Scene? = null
        val clues = mutableListOf<ClueEvent>()
        var combat: Combat? = null
        var summary: Summary? = null
        val maps = linkedMapOf<String, MapState>()
        var active = ""
        val clocks = ArrayList<ClockEvent>()
        val pins = ArrayList<WallEvent>()
        val links = ArrayList<WallEvent>()
        var paused = false
        var vote: VoteEvent? = null
        for (s in seats) s.character?.let { status[s.id] = Status.initial(it) }
        for (e in events) when (e) {
            is StatusEvent -> status[e.seatId]?.let { status[e.seatId] = e.set.applyTo(it) }
            is SceneEvent -> scene = Scene(e.title, e.description, e.time)
            is ClueEvent -> {
                clues.removeAll { it.clueId == e.clueId }
                clues += e
            }
            is CombatEvent -> combat = e.combat
            is MapEvent -> {
                if (e.mapId.isNotEmpty()) maps[e.mapId] = MapState.apply(maps[e.mapId], e)
                if (e.active || e.mapId.isEmpty()) active = e.mapId
            }
            is ClockEvent -> if (e.removed) clocks.removeAll { it.clock.id == e.clock.id } else put(clocks, e) { it.clock.id == e.clock.id }
            is WallEvent -> {
                e.pin?.let { p -> put(pins, e) { it.pin!!.id == p.id } }
                e.link?.let { l -> put(links, e) { it.link!!.id == l.id } }
                e.removed?.let { id ->
                    pins.removeAll { it.pin!!.id == id }
                    links.removeAll { it.link!!.id == id || it.link.from == id || it.link.to == id }
                }
            }
            is SafetyEvent -> if (e.kind == SafetyKind.Pause) paused = true else if (e.kind == SafetyKind.Resume) paused = false
            is VoteEvent -> if (e.open) vote = e else if (vote?.voteId == e.voteId) vote = null
            is SummaryEvent -> summary = Summary(e.upToSeq, e.text)
            is SeatEvent -> {
                val i = seats.indexOfFirst { it.id == e.seat.id }
                if (e.removed) {
                    if (i >= 0) seats.removeAt(i)
                } else {
                    val old = seats.getOrNull(i)
                    if (i >= 0) seats[i] = e.seat else seats += e.seat
                    e.seat.character?.let { if (old?.character?.id != it.id) status[e.seat.id] = Status.initial(it) }
                }
            }
            else -> Unit
        }
        return GameState(events, seats, status, scene, clues, combat, summary, log.lastOrNull()?.seq ?: 0, maps, active, clocks, pins, links, paused, vote)
    }

    /**
     * 某座位可以收到的日志。AI 队友的上下文和共用屏幕的玩家视图都必须经过这里。
     * 摘要和 AI 助理对话可能含模组内幕，不论标记为何，一律只给 KP。
     */
    fun visible(log: List<GameEvent>, viewer: String): List<GameEvent> =
        if (viewer == Seat.KP) log else log.filter { it !is SummaryEvent && it !is AssistantEvent && it.vis.canSee(viewer) }

    /** 某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到，已经被 visible 挡下。 */
    fun withMaps(log: List<GameEvent>, viewer: String, after: Int = 0): List<GameEvent> {
        val seen = visible(log, viewer).filter { it.seq > after }
        return if (viewer == Seat.KP) seen else (seen + MapFog.party(log, after)).sortedBy { it.seq }
    }

    /** 给事件编号。摘要、助理对话和地图强制为仅 KP 可见。 */
    fun stamp(lastSeq: Int, body: GameEvent, by: String, vis: Visibility = body.vis, ts: Long = System.currentTimeMillis(), id: String = newId()): GameEvent =
        body.stamped(id, lastSeq + 1, ts, by, if (body is SummaryEvent || body is AssistantEvent || body is MapEvent) Visibility.Kp else vis)
}
