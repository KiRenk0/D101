package com.aicoc.core.data

import com.aicoc.core.CampaignTime
import com.aicoc.core.HomeBase
import com.aicoc.core.Project
import com.aicoc.core.RegionPlace
import com.aicoc.core.RegionRoute
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.Consequence
import com.aicoc.core.GameEvent
import com.aicoc.core.GameLog
import com.aicoc.core.Memory
import com.aicoc.core.MemoryEvent
import com.aicoc.core.Pace
import com.aicoc.core.RandomTable
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.Standing
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.RulePack
import com.aicoc.core.engine.SampleSet
import com.aicoc.core.json
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.newId
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.Serializable

data class CampaignDraft(val facts: List<String>, val relations: List<String>, val openClues: List<String>)

@Serializable
data class CampaignEnding(val game: String, val title: String, val text: String)

/** 战役：串联多局跑团，继承已知事实、人物关系、遗留线索与常用角色。 */
@Serializable
data class Campaign(
    val id: String,
    val title: String = "",
    val facts: List<String> = emptyList(),
    val relations: List<String> = emptyList(),
    val openClues: List<String> = emptyList(),
    val characterIds: List<String> = emptyList(),
    val createdAt: Long = 0,
    val updatedAt: Long = 0,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val system: RuleSystem = RuleSystem.Coc7,
    /** 共同回忆，各自注明当时谁在场 */
    val memories: List<Memory>? = null,
    /** 还会带来影响的选择，只给 KP 看 */
    val consequences: List<Consequence>? = null,
    val standings: List<Standing>? = null,
    /** 每一局的结局回访 */
    val endings: List<CampaignEnding>? = null,
    val places: List<RegionPlace>? = null,
    val routes: List<RegionRoute>? = null,
    val bases: List<HomeBase>? = null,
    val projects: List<Project>? = null,
    val time: CampaignTime? = null,
) {
    fun toContext(): String {
        if (facts.isEmpty() && relations.isEmpty() && openClues.isEmpty() && endings.isNullOrEmpty()) return ""
        val parts = mutableListOf("# 战役延续（《$title》）")
        if (facts.isNotEmpty()) parts += "## 已知事实\n" + facts.joinToString("\n") { "- $it" }
        if (relations.isNotEmpty()) parts += "## 人物关系\n" + relations.joinToString("\n") { "- $it" }
        if (openClues.isNotEmpty()) parts += "## 遗留线索\n" + openClues.joinToString("\n") { "- $it" }
        if (!endings.isNullOrEmpty()) parts += "## 之前几局的结局\n${endings.takeLast(3).joinToString("\n\n") { "《${it.title}》\n${it.text}" }}"
        return parts.joinToString("\n\n")
    }

    companion object {
        private val bullet = Regex("""^\s*(?:[-*•·]|\d+[.、)）])\s*""")

        fun parseDraft(text: String): CampaignDraft {
            val facts = mutableListOf<String>()
            val relations = mutableListOf<String>()
            val clues = mutableListOf<String>()
            var cur: MutableList<String> = facts
            for (raw in text.replace("\r\n", "\n").split('\n')) {
                val line = raw.trim()
                if (line.isEmpty()) continue
                val heading = line.trimStart('#', ' ', '*').trimEnd('*', '：', ':')
                if (line.startsWith('#') || heading in listOf("已知事实", "人物关系", "遗留线索", "未解线索")) {
                    when {
                        "事实" in heading -> { cur = facts; continue }
                        "关系" in heading -> { cur = relations; continue }
                        "线索" in heading || "悬念" in heading -> { cur = clues; continue }
                    }
                }
                val item = line.replace(bullet, "").trim()
                if (item.isNotEmpty() && item != "无" && item != "暂无") cur += item
            }
            return CampaignDraft(facts, relations, clues)
        }
    }
}

/** 查询结果的一行。 */
interface Row {
    fun string(i: Int): String
    fun long(i: Int): Long
}

/** SQLite 的最小接口：手机上用系统数据库，测试时用 JDBC。参数只会是 String 或 Long。 */
interface Sql : AutoCloseable {
    /** 返回受影响的行数 */
    fun exec(sql: String, vararg args: Any): Int
    fun <T> query(sql: String, vararg args: Any, map: (Row) -> T): List<T>
}

@Serializable
data class Game(
    val id: String,
    val title: String = "",
    /** 开局时的座位；其后的变化在日志里 */
    val seats: List<Seat> = emptyList(),
    val moduleId: String? = null,
    val bookIds: List<String> = emptyList(),
    /** 键为 kp、player、summary；没有的用设置里的默认模型 */
    val models: Map<String, String> = emptyMap(),
    /** 额外的主持要求，如风格、尺度 */
    val house: String = "",
    val createdAt: Long = 0,
    val updatedAt: Long = 0,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val system: RuleSystem = RuleSystem.Coc7,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val campaignId: String? = null,
    /** 放到桌上的随机表和牌堆 */
    val tableIds: List<String>? = null,
    /** 安全边界：不出现的内容、只能淡化处理的内容 */
    val lines: String? = null,
    val veils: String? = null,
    /** 开桌约定里的节奏；没有特别约定时为空 */
    val pace: Pace? = null,
    /** 每次开桌，每名加入者最多请求几次行动灵感；为空时用 DEFAULT_GUEST_IDEAS，0 为不开放 */
    val guestIdeas: Int? = null,
    /** 由别的存档分支出来时，原来那个故事的标记，见 GameState.story */
    val story: String? = null,
) {
    val limits: String get() = com.aicoc.core.Desk.limits(lines.orEmpty(), veils.orEmpty())

    companion object {
        const val DEFAULT_GUEST_IDEAS = 10
    }
}

data class Stamped<T>(val value: T, val updated: Long)

/** 本地数据库。可在任意线程调用，但会读写磁盘，界面应放到后台执行。 */
class Store(private val db: Sql) : AutoCloseable {
    private companion object {
        const val CHARACTER = "character"
        const val BOOK = "book"
        const val GAME = "game"
        const val PROFILE = "profile"
        const val CAMPAIGN = "campaign"
    }

    private val lock = Any()
    private var depth = 0
    private val version = MutableStateFlow(0)
    private val settingRaw = HashMap<String, String?>()
    private val docRaw = HashMap<String, Pair<String, Long>?>()
    private val docListRaw = HashMap<String, List<Pair<String, Long>>>()
    private val logCache = LinkedHashMap<String, ArrayList<GameEvent>>()
    private val maxLogCache = 8

    /** 角色卡、资料、存档或接口有增删改时变化，不含游戏内的事件追加。 */
    val changes: StateFlow<Int> = version

    init {
        db.exec("CREATE TABLE IF NOT EXISTS docs (kind TEXT NOT NULL, id TEXT NOT NULL, updated INTEGER NOT NULL, json TEXT NOT NULL, UNIQUE (kind, id))")
        db.exec("CREATE INDEX IF NOT EXISTS idx_docs_kind_updated ON docs(kind, updated DESC)")
        db.exec("CREATE TABLE IF NOT EXISTS events (game TEXT NOT NULL, seq INTEGER NOT NULL, json TEXT NOT NULL, PRIMARY KEY (game, seq)) WITHOUT ROWID")
        db.exec("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, json TEXT NOT NULL)")
    }

    private fun clearCaches() {
        settingRaw.clear()
        docRaw.clear()
        docListRaw.clear()
        logCache.clear()
    }

    private fun invalidateKind(kind: String, id: String? = null) {
        docListRaw.remove(kind)
        if (id != null) docRaw.remove("$kind:$id")
        else {
            val prefix = "$kind:"
            docRaw.keys.removeAll { it.startsWith(prefix) }
        }
    }

    override fun close() = synchronized(lock) { db.close() }

    private fun exec(sql: String, vararg args: Any) = synchronized(lock) { db.exec(sql, *args) }

    /** 全部成功或全部撤销。可以嵌套。 */
    fun <T> transaction(run: () -> T): T = synchronized(lock) {
        if (depth > 0) return run()
        db.exec("BEGIN IMMEDIATE")
        depth++
        try {
            run().also { db.exec("COMMIT") }
        } catch (e: Throwable) {
            db.exec("ROLLBACK")
            clearCaches()
            throw e
        } finally {
            depth--
        }
    }

    // ---------- 文档 ----------

    // 旧版 Android 的 SQLite 没有 ON CONFLICT DO UPDATE；先更新再插入，也能保住原来的排列顺序
    private fun put(kind: String, id: String, value: String, updated: Long) {
        transaction {
            if (db.exec("UPDATE docs SET updated = ?, json = ? WHERE kind = ? AND id = ?", updated, value, kind, id) == 0)
                db.exec("INSERT INTO docs (kind, id, updated, json) VALUES (?, ?, ?, ?)", kind, id, updated, value)
            invalidateKind(kind, id)
            docRaw["$kind:$id"] = value to updated
        }
        version.update { it + 1 }
    }

    private inline fun <reified T> all(kind: String, order: String): List<Stamped<T>> = synchronized(lock) {
        val raw = docListRaw[kind] ?: db.query("SELECT json, updated FROM docs WHERE kind = ? ORDER BY $order", kind) { it.string(0) to it.long(1) }.also { docListRaw[kind] = it }
        raw.map { Stamped(json.decodeFromString<T>(it.first), it.second) }
    }

    private inline fun <reified T> one(kind: String, id: String): Stamped<T>? = synchronized(lock) {
        val key = "$kind:$id"
        val raw = if (docRaw.containsKey(key)) docRaw[key] else db.query("SELECT json, updated FROM docs WHERE kind = ? AND id = ?", kind, id) { it.string(0) to it.long(1) }.firstOrNull().also { docRaw[key] = it }
        raw?.let { Stamped(json.decodeFromString<T>(it.first), it.second) }
    }

    private fun remove(kind: String, id: String) {
        synchronized(lock) {
            exec("DELETE FROM docs WHERE kind = ? AND id = ?", kind, id)
            invalidateKind(kind, id)
        }
        version.update { it + 1 }
    }

    private fun now() = System.currentTimeMillis()

    fun characterRows(): List<Stamped<Character>> = all(CHARACTER, "updated DESC, rowid DESC")
    fun characters(): List<Character> = characterRows().map { it.value }
    fun character(id: String): Character? = one<Character>(CHARACTER, id)?.value
    fun save(c: Character, updated: Long = now()) = put(CHARACTER, c.id, json.encodeToString(c.validated()), updated)
    fun deleteCharacter(id: String) = remove(CHARACTER, id)

    fun books(): List<Book> = all<Book>(BOOK, "rowid DESC").map { it.value }
    fun book(id: String): Book? = one<Book>(BOOK, id)?.value
    fun save(b: Book) = put(BOOK, b.id, json.encodeToString(b), now())

    /** 正在被存档使用的模组和故事书不能删，否则那局会缺资料。 */
    fun deleteBook(id: String) {
        val used = games().filter { it.moduleId == id || id in it.bookIds }
        if (used.isNotEmpty()) throw CocException("还有存档在使用它：${used.joinToString("、") { it.title }}")
        remove(BOOK, id)
    }

    fun tables(): List<RandomTable> = all<RandomTable>("table", "rowid DESC").map { it.value }
    fun table(id: String): RandomTable? = one<RandomTable>("table", id)?.value
    fun save(t: RandomTable) = put("table", t.id, json.encodeToString(t), now())
    fun deleteTable(id: String) = remove("table", id)

    /** 随程序附带的牌堆和随机表。 */
    fun installTables() = transaction { for (t in RandomTable.samples()) save(t.copy(createdAt = now())) }

    fun campaigns(): List<Campaign> = all<Campaign>(CAMPAIGN, "updated DESC, rowid DESC").map { it.value.copy(updatedAt = it.updated) }
    fun campaign(id: String): Campaign? = one<Campaign>(CAMPAIGN, id)?.let { it.value.copy(updatedAt = it.updated) }
    fun save(c: Campaign, updated: Long = now()) = put(CAMPAIGN, c.id, json.encodeToString(c), updated)
    fun deleteCampaign(id: String) = remove(CAMPAIGN, id)

    fun games(): List<Game> = all<Game>(GAME, "updated DESC, rowid DESC").map { it.value.copy(updatedAt = it.updated) }
    fun game(id: String): Game? = one<Game>(GAME, id)?.let { it.value.copy(updatedAt = it.updated) }
    fun save(g: Game, updated: Long = now()) = put(GAME, g.id, json.encodeToString(g), updated)
    fun deleteGame(id: String) = transaction {
        exec("DELETE FROM events WHERE game = ?", id)
        removeSetting("unsent:$id")
        removeSetting("usage:$id")
        removeSetting("notes:$id")
        removeSetting("world:$id")
        removeSetting("opened:$id")
        exec("DELETE FROM settings WHERE key LIKE ?", "recap:$id:%")
        val prefix = "recap:$id:"
        settingRaw.keys.removeAll { it.startsWith(prefix) }
        logCache.remove(id)
        remove(GAME, id)
    }

    /** 从指定序号处复制出一份新存档分支，原存档与日志保持不变。 */
    fun branchGame(gameId: String, upToSeq: Int, title: String? = null): Game = transaction {
        val orig = game(gameId) ?: throw CocException("找不到这个存档")
        val all = log(gameId)
        val ids = all.filter { it.seq <= upToSeq }.associate { it.id to newId() }
        val log = all.filter { it.seq <= upToSeq }.map { e ->
            // 回忆要指向新存档里的那一条
            val from = (e as? MemoryEvent)?.memory?.eventId?.let(ids::get)
            (if (e is MemoryEvent && from != null) e.copy(memory = e.memory.copy(eventId = from)) else e).stamped(ids.getValue(e.id), e.seq, e.ts, e.by, e.vis)
        }
        val now = now()
        val nextTitle = title?.trim()?.takeIf { it.isNotEmpty() } ?: "${orig.title}（分支）"
        val copy = orig.copy(id = newId(), title = nextTitle.take(60), story = orig.story ?: all.firstOrNull()?.id, createdAt = now, updatedAt = now)
        save(copy, now)
        addRaw(copy.id, log)
        setting<String>("notes:$gameId")?.let { setSetting("notes:${copy.id}", it) }
        setting<WorldNotes>("world:$gameId")?.let { setSetting("world:${copy.id}", it) }
        copy
    }

    fun profiles(): List<LlmProfile> = all<LlmProfile>(PROFILE, "rowid").map { it.value }
    fun profile(id: String): LlmProfile? = one<LlmProfile>(PROFILE, id)?.value
    fun save(p: LlmProfile) = put(PROFILE, p.id, json.encodeToString(p), now())
    fun deleteProfile(id: String) = remove(PROFILE, id)

    /** 有没有角色卡、资料或存档 */
    val hasContent: Boolean get() = synchronized(lock) { db.query("SELECT EXISTS (SELECT 1 FROM docs WHERE kind <> ?)", PROFILE) { it.long(0) } }.first() == 1L

    // ---------- 事件 ----------

    fun log(gameId: String): List<GameEvent> = synchronized(lock) {
        logCache[gameId]?.let { return it.toList() }
        val loaded = ArrayList<GameEvent>()
        db.query("SELECT json FROM events WHERE game = ? ORDER BY seq", gameId) { loaded += json.decodeFromString<GameEvent>(it.string(0)) }
        if (logCache.size >= maxLogCache) logCache.entries.firstOrNull()?.key?.let { logCache.remove(it) }
        logCache[gameId] = loaded
        loaded.toList()
    }

    /** 追加事件。序号在事务内分配，同时追加也不会重号。 */
    fun append(gameId: String, items: List<GameEvent>, by: String): List<GameEvent> = transaction {
        val cached = logCache[gameId]
        var last = if (cached != null && cached.isNotEmpty()) cached.last().seq else db.query("SELECT COALESCE(MAX(seq), 0) FROM events WHERE game = ?", gameId) { it.long(0).toInt() }.first()
        val added = items.map { GameLog.stamp(last++, it, by) }
        addRaw(gameId, added)
        exec("UPDATE docs SET updated = ? WHERE kind = ? AND id = ?", now(), GAME, gameId)
        invalidateKind(GAME, gameId)
        added
    }

    internal fun addRaw(gameId: String, events: List<GameEvent>) {
        val cached = logCache[gameId]
        for (e in events) {
            exec("INSERT INTO events (game, seq, json) VALUES (?, ?, ?)", gameId, e.seq.toLong(), json.encodeToString<GameEvent>(e))
            cached?.add(e)
        }
    }

    // ---------- 设置 ----------

    fun rawSetting(key: String): String? = synchronized(lock) {
        if (settingRaw.containsKey(key)) return settingRaw[key]
        db.query("SELECT json FROM settings WHERE key = ?", key) { it.string(0) }.firstOrNull().also { settingRaw[key] = it }
    }
    fun setRawSetting(key: String, value: String) {
        synchronized(lock) {
            exec("INSERT OR REPLACE INTO settings (key, json) VALUES (?, ?)", key, value)
            settingRaw[key] = value
        }
    }

    fun removeSetting(key: String) {
        synchronized(lock) {
            exec("DELETE FROM settings WHERE key = ?", key)
            settingRaw[key] = null
        }
    }

    inline fun <reified T> setting(key: String): T? = rawSetting(key)?.let { json.decodeFromString<T>(it) }
    inline fun <reified T> setSetting(key: String, value: T) = setRawSetting(key, json.encodeToString(value))

    /** 载入示例。已有的不重复添加，也不覆盖用户改过的内容。 */
    /** 通用规则的示例是一本小规则书，其余为短模组和示例卡。 */
    fun installSamples(system: RuleSystem = RuleSystem.Coc7) = transaction {
        if (system == RuleSystem.Custom) {
            val rules = RulePack.sample()
            if (book(rules.id) == null) save(rules.copy(createdAt = now()))
            return@transaction
        }
        val s = SampleSet.load(system)
        for (c in s.characters) if (character(c.id) == null) save(c)
        if (book(s.module.id) == null) save(s.module.copy(createdAt = now()))
    }

    /** 载入长篇原创示例模组（以及缺失的 COC 示例角色卡）。幂等，不覆盖已有内容。 */
    fun installLongSample() = transaction {
        val s = SampleSet.load(RuleSystem.Coc7)
        for (c in s.characters) if (character(c.id) == null) save(c)
        for (m in s.extraModules) if (book(m.id) == null) save(m.copy(createdAt = now()))
    }
}
