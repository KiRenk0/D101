package com.aicoc.core.data

import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.GameEvent
import com.aicoc.core.engine.Book
import com.aicoc.core.json
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.newId
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/** @param copied 与现有内容不同，另存成副本的数量 */
data class ImportReport(val added: Int, val copied: Int, val skipped: Int)

/** 备份文件，与 Windows 端通用。不含 API 密钥和房间凭证。 */
object Backup {
    private const val FORMAT = "aicoc-backup"
    private const val FILE = "backup.json"
    private const val MAX_SIZE = 256 * 1024 * 1024

    @Serializable
    private data class CharacterRow(val id: String, val character: Character, val updatedAt: Long = 0)

    @Serializable
    private data class Payload(
        val format: String,
        val version: Int,
        val characters: List<CharacterRow> = emptyList(),
        val books: List<Book> = emptyList(),
        val games: List<Game> = emptyList(),
        /** 事件本身加上 gameId 字段 */
        val events: List<JsonObject> = emptyList(),
        val profiles: List<LlmProfile> = emptyList(),
    )

    /** 导出全部，或只导出一局（含它用到的模组和故事书）。 */
    fun export(store: Store, gameId: String? = null): ByteArray {
        val games = if (gameId == null) store.games() else listOf(store.game(gameId) ?: throw CocException("找不到这个存档"))
        val needed = games.flatMap { it.bookIds + listOfNotNull(it.moduleId) }.toSet()
        val data = Payload(
            FORMAT, 1,
            characters = if (gameId == null) store.characterRows().map { CharacterRow(it.value.id, it.value, it.updated) } else emptyList(),
            books = store.books().filter { gameId == null || it.id in needed },
            games = games,
            events = games.flatMap { g -> store.log(g.id).map { JsonObject(json.encodeToJsonElement<GameEvent>(it).jsonObject + ("gameId" to JsonPrimitive(g.id))) } },
            profiles = if (gameId == null) store.profiles().map { it.copy(hasKey = false) } else emptyList(),
        )
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            zip.putNextEntry(ZipEntry(FILE))
            zip.write(json.encodeToString(data).encodeToByteArray())
            zip.closeEntry()
        }
        return out.toByteArray()
    }

    private fun unzip(file: ByteArray): String {
        ZipInputStream(ByteArrayInputStream(file)).use { zip ->
            while (true) {
                val e = zip.nextEntry ?: throw IOException("缺少 $FILE")
                if (e.name != FILE) continue
                val out = ByteArrayOutputStream()
                val buf = ByteArray(65536)
                while (true) {
                    val n = zip.read(buf)
                    if (n < 0) return out.toByteArray().decodeToString()
                    out.write(buf, 0, n)
                    if (out.size() > MAX_SIZE) throw IOException("文件过大")
                }
            }
        }
    }

    private fun read(file: ByteArray): Payload {
        fun bad() = CocException("这不是本软件导出的备份，或文件已损坏")
        try {
            val data = json.decodeFromString<Payload>(unzip(file))
            if (data.format != FORMAT || data.version != 1) throw bad()
            data.characters.forEach { it.character.validated() }
            data.games.forEach { g -> g.seats.forEach { it.character?.validated() } }
            return data
        } catch (_: IOException) {
            throw bad()
        } catch (_: IllegalArgumentException) {
            throw bad()
        }
    }

    /**
     * 只增不改：相同的跳过，同一条目但内容不同则另存为副本，绝不覆盖现有数据。
     *
     * @param onlyMissing 只加回现在没有的，内容不同的不另存副本
     */
    fun import(store: Store, file: ByteArray, onlyMissing: Boolean = false): ImportReport {
        val data = read(file)
        val events = try {
            data.events.groupBy({ it.getValue("gameId").jsonPrimitive.content }, { json.decodeFromJsonElement<GameEvent>(it) })
        } catch (e: RuntimeException) {
            throw CocException("备份里的游戏记录已损坏")
        }
        var added = 0
        var copied = 0
        var skipped = 0
        return store.transaction {
            for (row in data.characters) {
                val c = row.character.copy(id = row.id)
                val old = store.character(c.id)
                if (old == null) {
                    store.save(c, row.updatedAt)
                    added++
                } else if (onlyMissing || old == c) skipped++ else {
                    store.save(c.copy(id = newId(), name = "${c.name}（导入）".take(60)), row.updatedAt)
                    copied++
                }
            }
            val bookId = mutableMapOf<String, String>()
            for (b in data.books.asReversed()) {
                val old = store.book(b.id)
                if (old == null) {
                    store.save(b)
                    added++
                } else if (onlyMissing || old.copy(createdAt = b.createdAt) == b) skipped++ else {  // 加入时间不算内容：两台设备各自载入的示例应视为相同
                    val id = newId()
                    bookId[b.id] = id
                    store.save(b.copy(id = id, title = "${b.title}（导入）"))
                    copied++
                }
            }
            for (g in data.games) {
                val log = events[g.id].orEmpty().sortedBy { it.seq }
                val exists = store.game(g.id) != null
                if (exists && (onlyMissing || store.log(g.id).map { it.id } == log.map { it.id })) {
                    skipped++
                    continue
                }
                val id = if (exists) newId() else g.id
                store.save(
                    g.copy(id = id, title = if (exists) "${g.title}（导入）" else g.title, moduleId = g.moduleId?.let { bookId[it] ?: it }, bookIds = g.bookIds.map { bookId[it] ?: it }),
                    g.updatedAt,
                )
                store.addRaw(id, log)
                if (exists) copied++ else added++
            }
            for (p in data.profiles) {
                if (store.profile(p.id) != null) skipped++ else {
                    store.save(p.copy(hasKey = false))
                    added++
                }
            }
            ImportReport(added, copied, skipped)
        }
    }
}
