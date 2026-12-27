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

    companion object {
        /** 别人也看得到的那部分状态，会合时补发。技能、成长、物品等只属于本人，不在里面。 */
        fun shown(s: Status) = StatusPatch(
            hp = s.hp, mp = s.mp, san = s.san, luck = s.luck, majorWound = s.majorWound, life = s.life, sanity = s.sanity,
            dayStartSan = s.dayStartSan, sanLostToday = s.sanLostToday, conditions = s.conditions, conditionRounds = s.conditionRounds.orEmpty(), rpg = s.rpg,
        )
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
    /** 正在等玩家决定的裁定，每个座位最多一条 */
    @Transient val rulings: List<RulingEvent> = emptyList(),
    /** 键为裁定的编号 */
    @Transient val rulingNotes: Map<String, RulingNoteEvent> = emptyMap(),
    /** 本桌的规矩 */
    @Transient val houseRules: List<HouseRuleEvent> = emptyList(),
    /** 正在分头行动；没有时为空 */
    @Transient val split: SplitEvent? = null,
    /** 每个座位所在的场景。分头行动时各组不同 */
    @Transient val seatScenes: Map<String, Scene> = emptyMap(),
    /** 共同回忆 */
    @Transient val memories: List<MemoryEvent> = emptyList(),
    /** 还没兑现和已经兑现的后果，只有 KP 的状态里有 */
    @Transient val consequences: List<ConsequenceEvent> = emptyList(),
    @Transient val standings: List<StandingEvent> = emptyList(),
    /** 没有地图时记下的物件 */
    @Transient val props: List<PropEvent> = emptyList(),
    /** 还没用掉的配合，键见 BoostEvent.key */
    @Transient val boosts: Map<String, BoostEvent> = emptyMap(),
    /** 分支存档沿用的故事标记；没有时按第一条记录算 */
    @Transient val branchOf: String? = null,
    /** 最早一条记录被撤回也不改变故事编号。 */
    @Transient val first: String? = events.firstOrNull()?.id,
    @Transient val hours: Int = 0,
    @Transient val here: String? = null,
    @Transient val places: List<PlaceEvent> = emptyList(),
    @Transient val routes: List<RouteEvent> = emptyList(),
    @Transient val bases: List<BaseEvent> = emptyList(),
    @Transient val projects: List<Project> = emptyList(),
    @Transient val spent: Map<String, Int> = emptyMap(),
) {
    /** 这一局属于哪个故事：第一条记录的编号；分支沿用原来那局的 */
    val story: String? get() = branchOf ?: first
    val board: MapState? get() = maps[activeMap]
    fun groupOf(seatId: String): PartyGroup? = split?.groups?.find { seatId in it.seats }
    val focusGroup: PartyGroup? get() = split?.let { x -> x.groups.find { it.id == x.focus } }

    /** 两个人在同一处；没有分头行动时总是 */
    fun together(a: String, b: String): Boolean = split == null || groupOf(a)?.seats?.contains(b) == true

    /** 主持人镜头所在的场景 */
    val sceneNow: Scene? get() = focusGroup?.seats?.firstOrNull().let { if (it == null) scene else seatScenes[it] }
    /** 记在当前场景里的物件 */
    val propsHere: List<PropEvent> get() = sceneNow?.title.orEmpty().let { here -> props.filter { it.prop.place == here } }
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
        val rulings = ArrayList<RulingEvent>()
        val rulingNotes = HashMap<String, RulingNoteEvent>()
        val houseRules = ArrayList<HouseRuleEvent>()
        var split: SplitEvent? = null
        val seatScenes = HashMap<String, Scene>()
        var hours = 0
        var here: String? = null
        val places = ArrayList<PlaceEvent>()
        val routes = ArrayList<RouteEvent>()
        val bases = ArrayList<BaseEvent>()
        val projects = ArrayList<Project>()
        val spent = mutableMapOf<String, Int>()
        val memories = ArrayList<MemoryEvent>()
        val consequences = ArrayList<ConsequenceEvent>()
        val standings = ArrayList<StandingEvent>()
        val props = ArrayList<PropEvent>()
        val boosts = LinkedHashMap<String, BoostEvent>()
        for (s in seats) s.character?.let { status[s.id] = Status.initial(it) }
        for (e in events) when (e) {
            is StatusEvent -> status[e.seatId]?.let { status[e.seatId] = e.set.applyTo(it) }
            is SceneEvent -> {
                val now = Scene(e.title, e.description, e.time)
                scene = now
                val there = when (val v = e.vis) {
                    Visibility.Public -> seats.map { it.id }
                    Visibility.Kp -> emptyList()
                    is Visibility.Seats -> v.seats
                }
                for (id in there) {
                    seatScenes[id] = now
                    // 换了地方，之前的配合就不算了
                    boosts.remove(BoostEvent.keyOf(id, false))
                    boosts.remove(BoostEvent.keyOf(id, true))
                }
            }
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
            is RulingEvent -> put(rulings, e) { it.seatId == e.seatId }
            is RulingNoteEvent -> rulingNotes[e.rulingId] = e
            is RulingAnswerEvent -> rulings.removeAll { it.rulingId == e.rulingId }
            // 重新写了行动，就是改了主意
            is MessageEvent -> if (e.channel == Channel.Action) rulings.removeAll { it.seatId == e.by }
            is SplitEvent -> split = e.takeIf { it.groups.isNotEmpty() }
            is TimeEvent -> hours = e.hours
            is TravelEvent -> here = e.placeId
            is PlaceEvent -> if (e.removed) places.removeAll { it.item.id == e.item.id } else put(places, e) { it.item.id == e.item.id }
            is RouteEvent -> if (e.removed) routes.removeAll { it.item.id == e.item.id } else put(routes, e) { it.item.id == e.item.id }
            is BaseEvent -> if (e.removed) bases.removeAll { it.item.id == e.item.id } else put(bases, e) { it.item.id == e.item.id }
            is DowntimeEvent -> {
                spent[e.seatId] = e.until
                e.item?.let { p -> if (p.need == 0) projects.removeAll { it.id == p.id } else put(projects, p) { it.id == p.id } }
            }
            is MemoryEvent -> if (e.removed) memories.removeAll { it.memory.id == e.memory.id } else put(memories, e) { it.memory.id == e.memory.id }
            is ConsequenceEvent -> if (e.removed) consequences.removeAll { it.item.id == e.item.id } else put(consequences, e) { it.item.id == e.item.id }
            is StandingEvent -> if (e.removed) standings.removeAll { it.item.id == e.item.id } else put(standings, e) { it.item.id == e.item.id }
            is PropEvent -> if (e.removed) props.removeAll { it.prop.id == e.prop.id } else put(props, e) { it.prop.id == e.prop.id }
            is BoostEvent -> if (e.used) boosts.remove(e.key) else boosts[e.key] = e
            is HouseRuleEvent -> if (e.removed) houseRules.removeAll { it.ruleId == e.ruleId } else put(houseRules, e) { it.ruleId == e.ruleId }
            is SummaryEvent -> summary = Summary(e.upToSeq, e.text)
            is SeatEvent -> {
                val i = seats.indexOfFirst { it.id == e.seat.id }
                if (e.removed) {
                    if (i >= 0) seats.removeAt(i)
                    rulings.removeAll { it.seatId == e.seat.id }
                } else {
                    val old = seats.getOrNull(i)
                    if (i >= 0) seats[i] = e.seat else seats += e.seat
                    e.seat.character?.takeIf { old?.character?.id != it.id }?.let {
                        status[e.seat.id] = Status.initial(it)
                        spent[e.seat.id] = hours
                    }
                }
            }
            else -> Unit
        }
        return GameState(events, seats, status, scene, clues, combat, summary, log.lastOrNull()?.seq ?: 0, maps, active, clocks, pins, links, paused, vote, rulings, rulingNotes, houseRules, split, seatScenes, memories, consequences, standings, props, boosts,
            first = log.firstOrNull()?.id, hours = hours, here = here, places = places, routes = routes, bases = bases, projects = projects, spent = spent,
        )
    }

    /** 某座位可以收到的日志。AI 队友的上下文和共用屏幕的玩家视图都必须经过这里。 */
    fun isVisible(e: GameEvent, viewer: String): Boolean =
        viewer == Seat.KP || (e !is SummaryEvent && e !is AssistantEvent && e !is RulingNoteEvent && e !is ConsequenceEvent && e.vis.canSee(viewer))

    /** 利用 seq 单调递增二分定位首个 seq > after 的下标。 */
    fun firstAfter(log: List<GameEvent>, after: Int): Int {
        if (after <= 0) return 0
        var lo = 0
        var hi = log.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (log[mid].seq <= after) lo = mid + 1 else hi = mid
        }
        return lo
    }

    fun visible(log: List<GameEvent>, viewer: String): List<GameEvent> =
        if (viewer == Seat.KP) log else log.filter { isVisible(it, viewer) }

    /** 只追加列表的 O(1) 只读快照切片，保证历史 GameState.events 不可变。 */
    class ListSlice<T>(private val source: List<T>, private val count: Int) : AbstractList<T>(), RandomAccess {
        override val size: Int get() = count
        override fun get(index: Int): T {
            if (index !in 0 until count) throw IndexOutOfBoundsException("index=$index size=$count")
            return source[index]
        }
    }

    /** O(1) Copy-On-Write 增量推进状态。若 added 含撤回事件则返回 null，调用方回退全量重放。 */
    fun advance(prev: GameState, liveEventsSlice: List<GameEvent>, added: List<GameEvent>, lastSeq: Int, firstId: String? = null): GameState? {
        if (added.isEmpty()) return prev
        for (i in added.indices) if (added[i] is RetractEvent) return null

        var touchSeats = false
        var touchStatus = false
        var touchClues = false
        var touchMaps = false
        var touchClocks = false
        var touchPins = false
        var touchLinks = false
        var touchRulings = false
        var touchRulingNotes = false
        var touchHouseRules = false
        var touchSeatScenes = false
        var touchMemories = false
        var touchCons = false
        var touchStandings = false
        var touchProps = false
        var touchBoosts = false
        var touchPlaces = false
        var touchRoutes = false
        var touchProjects = false
        var touchSpent = false
        var touchBases = false

        for (i in added.indices) when (val ev = added[i]) {
            is StatusEvent -> touchStatus = true
            is SceneEvent -> { touchSeatScenes = true; touchBoosts = true }
            is ClueEvent -> touchClues = true
            is MapEvent -> touchMaps = true
            is ClockEvent -> touchClocks = true
            is WallEvent -> {
                if (ev.pin != null) touchPins = true
                if (ev.link != null) touchLinks = true
                if (ev.removed != null) { touchPins = true; touchLinks = true }
            }
            is RulingEvent, is RulingAnswerEvent -> touchRulings = true
            is MessageEvent -> if (ev.channel == Channel.Action) touchRulings = true
            is RulingNoteEvent -> touchRulingNotes = true
            is MemoryEvent -> touchMemories = true
            is PropEvent -> touchProps = true
            is BoostEvent -> touchBoosts = true
            is PlaceEvent -> touchPlaces = true
            is RouteEvent -> touchRoutes = true
            is DowntimeEvent -> {
                touchSpent = true
                if (ev.item != null) touchProjects = true
            }
            is BaseEvent -> touchBases = true
            is ConsequenceEvent -> touchCons = true
            is StandingEvent -> touchStandings = true
            is HouseRuleEvent -> touchHouseRules = true
            is SeatEvent -> { touchSeats = true; touchStatus = true; touchRulings = true; touchSpent = true }
            else -> Unit
        }

        val seats = if (touchSeats) prev.seats.toMutableList() else prev.seats as? MutableList<Seat> ?: prev.seats.toMutableList()
        val status = if (touchStatus) LinkedHashMap(prev.status) else prev.status as? MutableMap<String, Status> ?: LinkedHashMap(prev.status)
        var scene = prev.scene
        val clues = if (touchClues) prev.clues.toMutableList() else prev.clues as? MutableList<GameEvent> ?: prev.clues.toMutableList()
        var combat = prev.combat
        var summary = prev.summary
        val maps = if (touchMaps) LinkedHashMap(prev.maps) else prev.maps as? MutableMap<String, MapState> ?: LinkedHashMap(prev.maps)
        var active = prev.activeMap
        val clocks = if (touchClocks) ArrayList(prev.clocks) else prev.clocks as? MutableList<ClockEvent> ?: ArrayList(prev.clocks)
        val pins = if (touchPins) ArrayList(prev.pins) else prev.pins as? MutableList<WallEvent> ?: ArrayList(prev.pins)
        val links = if (touchLinks) ArrayList(prev.links) else prev.links as? MutableList<WallEvent> ?: ArrayList(prev.links)
        var paused = prev.paused
        var vote = prev.vote
        val rulings = if (touchRulings) ArrayList(prev.rulings) else prev.rulings as? MutableList<RulingEvent> ?: ArrayList(prev.rulings)
        val rulingNotes = if (touchRulingNotes) HashMap(prev.rulingNotes) else prev.rulingNotes as? MutableMap<String, RulingNoteEvent> ?: HashMap(prev.rulingNotes)
        val houseRules = if (touchHouseRules) ArrayList(prev.houseRules) else prev.houseRules as? MutableList<HouseRuleEvent> ?: ArrayList(prev.houseRules)
        var split = prev.split
        val seatScenes = if (touchSeatScenes) HashMap(prev.seatScenes) else prev.seatScenes as? MutableMap<String, Scene> ?: HashMap(prev.seatScenes)
        var hours = prev.hours
        var here = prev.here
        val places = if (touchPlaces) ArrayList(prev.places) else prev.places as? MutableList<PlaceEvent> ?: ArrayList(prev.places)
        val routes = if (touchRoutes) ArrayList(prev.routes) else prev.routes as? MutableList<RouteEvent> ?: ArrayList(prev.routes)
        val bases = if (touchBases) ArrayList(prev.bases) else prev.bases as? MutableList<BaseEvent> ?: ArrayList(prev.bases)
        val projects = if (touchProjects) ArrayList(prev.projects) else prev.projects as? MutableList<Project> ?: ArrayList(prev.projects)
        val spent = if (touchSpent) HashMap(prev.spent) else prev.spent as? MutableMap<String, Int> ?: HashMap(prev.spent)
        val memories = if (touchMemories) ArrayList(prev.memories) else prev.memories as? MutableList<MemoryEvent> ?: ArrayList(prev.memories)
        val consequences = if (touchCons) ArrayList(prev.consequences) else prev.consequences as? MutableList<ConsequenceEvent> ?: ArrayList(prev.consequences)
        val standings = if (touchStandings) ArrayList(prev.standings) else prev.standings as? MutableList<StandingEvent> ?: ArrayList(prev.standings)
        val props = if (touchProps) ArrayList(prev.props) else prev.props as? MutableList<PropEvent> ?: ArrayList(prev.props)
        val boosts = if (touchBoosts) LinkedHashMap(prev.boosts) else prev.boosts as? MutableMap<String, BoostEvent> ?: LinkedHashMap(prev.boosts)

        @Suppress("UNCHECKED_CAST")
        val clueList = clues as MutableList<ClueEvent>
        for (idx in added.indices) when (val e = added[idx]) {
            is StatusEvent -> status[e.seatId]?.let { status[e.seatId] = e.set.applyTo(it) }
            is SceneEvent -> {
                val now = Scene(e.title, e.description, e.time)
                scene = now
                val there = when (val v = e.vis) {
                    Visibility.Public -> seats.map { it.id }
                    Visibility.Kp -> emptyList()
                    is Visibility.Seats -> v.seats
                }
                for (id in there) {
                    seatScenes[id] = now
                    boosts.remove(BoostEvent.keyOf(id, false))
                    boosts.remove(BoostEvent.keyOf(id, true))
                }
            }
            is ClueEvent -> {
                clueList.removeAll { it.clueId == e.clueId }
                clueList += e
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
            is RulingEvent -> put(rulings, e) { it.seatId == e.seatId }
            is RulingNoteEvent -> rulingNotes[e.rulingId] = e
            is RulingAnswerEvent -> rulings.removeAll { it.rulingId == e.rulingId }
            is MessageEvent -> if (e.channel == Channel.Action) rulings.removeAll { it.seatId == e.by }
            is SplitEvent -> split = e.takeIf { it.groups.isNotEmpty() }
            is TimeEvent -> hours = e.hours
            is TravelEvent -> here = e.placeId
            is PlaceEvent -> if (e.removed) places.removeAll { it.item.id == e.item.id } else put(places, e) { it.item.id == e.item.id }
            is RouteEvent -> if (e.removed) routes.removeAll { it.item.id == e.item.id } else put(routes, e) { it.item.id == e.item.id }
            is BaseEvent -> if (e.removed) bases.removeAll { it.item.id == e.item.id } else put(bases, e) { it.item.id == e.item.id }
            is DowntimeEvent -> {
                spent[e.seatId] = e.until
                e.item?.let { p -> if (p.need == 0) projects.removeAll { it.id == p.id } else put(projects, p) { it.id == p.id } }
            }
            is MemoryEvent -> if (e.removed) memories.removeAll { it.memory.id == e.memory.id } else put(memories, e) { it.memory.id == e.memory.id }
            is ConsequenceEvent -> if (e.removed) consequences.removeAll { it.item.id == e.item.id } else put(consequences, e) { it.item.id == e.item.id }
            is StandingEvent -> if (e.removed) standings.removeAll { it.item.id == e.item.id } else put(standings, e) { it.item.id == e.item.id }
            is PropEvent -> if (e.removed) props.removeAll { it.prop.id == e.prop.id } else put(props, e) { it.prop.id == e.prop.id }
            is BoostEvent -> if (e.used) boosts.remove(e.key) else boosts[e.key] = e
            is HouseRuleEvent -> if (e.removed) houseRules.removeAll { it.ruleId == e.ruleId } else put(houseRules, e) { it.ruleId == e.ruleId }
            is SummaryEvent -> summary = Summary(e.upToSeq, e.text)
            is SeatEvent -> {
                val i = seats.indexOfFirst { it.id == e.seat.id }
                if (e.removed) {
                    if (i >= 0) seats.removeAt(i)
                    rulings.removeAll { it.seatId == e.seat.id }
                } else {
                    val old = seats.getOrNull(i)
                    if (i >= 0) seats[i] = e.seat else seats += e.seat
                    e.seat.character?.takeIf { old?.character?.id != it.id }?.let {
                        status[e.seat.id] = Status.initial(it)
                        spent[e.seat.id] = hours
                    }
                }
            }
            else -> Unit
        }
        return GameState(
            liveEventsSlice, seats, status, scene, clueList, combat, summary, lastSeq, maps, active,
            clocks, pins, links, paused, vote, rulings, rulingNotes, houseRules, split, seatScenes,
            memories, consequences, standings, props, boosts, branchOf = prev.branchOf,
            first = prev.first ?: firstId ?: added.firstOrNull()?.id, hours = hours, here = here,
            places = places, routes = routes, bases = bases, projects = projects, spent = spent,
        )
    }

    /** 某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到，已经被 visible 挡下。 */
    fun withMaps(log: List<GameEvent>, viewer: String, after: Int = 0): List<GameEvent> {
        val seen = visible(log, viewer).filter { it.seq > after }
        return if (viewer == Seat.KP) seen else (seen + MapFog.party(log, after)).sortedBy { it.seq }
    }

    /** 给事件编号。摘要、助理对话、地图、裁定的后果和长期后果强制为仅 KP 可见。 */
    fun stamp(lastSeq: Int, body: GameEvent, by: String, vis: Visibility = body.vis, ts: Long = System.currentTimeMillis(), id: String = newId()): GameEvent =
        body.stamped(id, lastSeq + 1, ts, by, if (body is SummaryEvent || body is AssistantEvent || body is MapEvent || body is RulingNoteEvent || body is ConsequenceEvent) Visibility.Kp else vis)
}
