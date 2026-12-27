package com.aicoc.core.data

import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.GameEvent
import com.aicoc.core.HandoutEvent
import com.aicoc.core.RandomTable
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
import java.util.Base64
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
        val campaigns: List<Campaign> = emptyList(),
        val games: List<Game> = emptyList(),
        /** 事件本身加上 gameId 字段 */
        val events: List<JsonObject> = emptyList(),
        val profiles: List<LlmProfile> = emptyList(),
        val notes: Map<String, String> = emptyMap(),
        val worldNotes: Map<String, WorldNotes> = emptyMap(),
        /** 随机表与牌堆；旧版导入时会忽略 */
        val tables: List<RandomTable> = emptyList(),
    )

    private fun extOfMime(mime: String): String = when (mime.lowercase()) {
        "image/png" -> "png"
        "image/webp" -> "webp"
        "image/gif" -> "gif"
        else -> "jpg"
    }

    private fun mimeOfExt(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        else -> "image/jpeg"
    }

    /** 导出全部，或只导出一局（含它用到的模组、故事书、战役、笔记与手书图片）。 */
    fun export(store: Store, gameId: String? = null): ByteArray {
        val games = if (gameId == null) store.games() else listOf(store.game(gameId) ?: throw CocException("找不到这个存档"))
        val needed = games.flatMap { it.bookIds + listOfNotNull(it.moduleId) }.toSet()
        val neededCamps = games.mapNotNull { it.campaignId }.toSet()
        val assets = linkedMapOf<String, ByteArray>()
        val notes = linkedMapOf<String, String>()
        val worlds = linkedMapOf<String, WorldNotes>()
        for (g in games) {
            store.setting<String>("notes:${g.id}")?.takeIf { it.isNotEmpty() }?.let { notes[g.id] = it }
            store.setting<WorldNotes>("world:${g.id}")?.takeIf { it.npcs.isNotEmpty() || it.places.isNotEmpty() }?.let { worlds[g.id] = it }
        }
        val events = games.flatMap { g ->
            store.log(g.id).map { e ->
                val map = json.encodeToJsonElement<GameEvent>(e).jsonObject.toMutableMap()
                map["gameId"] = JsonPrimitive(g.id)
                if (e is HandoutEvent && e.image.startsWith("data:image/", ignoreCase = true)) {
                    val marker = ";base64,"
                    val idx = e.image.indexOf(marker, ignoreCase = true)
                    if (idx > 5) {
                        val mime = e.image.substring(5, idx)
                        val path = "handouts/${e.handoutId}.${extOfMime(mime)}"
                        try {
                            assets[path] = Base64.getDecoder().decode(e.image.substring(idx + marker.length))
                            map["image"] = JsonPrimitive("zip:$path")
                        } catch (_: IllegalArgumentException) {
                        }
                    }
                }
                JsonObject(map)
            }
        }
        val data = Payload(
            FORMAT, 2,
            characters = if (gameId == null) store.characterRows().map { CharacterRow(it.value.id, it.value, it.updated) } else emptyList(),
            books = store.books().filter { gameId == null || it.id in needed },
            campaigns = store.campaigns().filter { gameId == null || it.id in neededCamps },
            games = games,
            events = events,
            profiles = if (gameId == null) store.profiles().map { it.copy(hasKey = false) } else emptyList(),
            notes = notes,
            worldNotes = worlds,
            tables = store.tables().filter { t -> gameId == null || games.any { t.id in it.tableIds.orEmpty() } },
        )
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            zip.putNextEntry(ZipEntry(FILE))
            zip.write(json.encodeToString(data).encodeToByteArray())
            zip.closeEntry()
            for ((path, bytes) in assets) {
                zip.putNextEntry(ZipEntry(path))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }

    private fun readEntry(zip: ZipInputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(65536)
        while (true) {
            val n = zip.read(buf)
            if (n < 0) return out.toByteArray()
            out.write(buf, 0, n)
            if (out.size() > maxBytes) throw IOException("文件过大")
        }
    }

    private fun unzip(file: ByteArray): Pair<String, Map<String, ByteArray>> {
        var body: String? = null
        val assets = linkedMapOf<String, ByteArray>()
        var total = 0
        ZipInputStream(ByteArrayInputStream(file)).use { zip ->
            while (true) {
                val e = zip.nextEntry ?: break
                when {
                    e.name == FILE -> {
                        val bytes = readEntry(zip, MAX_SIZE)
                        total += bytes.size
                        body = bytes.decodeToString()
                    }
                    e.name.startsWith("handouts/") -> {
                        val bytes = readEntry(zip, 8 * 1024 * 1024)
                        total += bytes.size
                        if (total > MAX_SIZE) throw IOException("文件过大")
                        assets[e.name] = bytes
                    }
                }
            }
        }
        return (body ?: throw IOException("缺少 $FILE")) to assets
    }

    /** 快速判断一个字节数组是不是本软件导出的备份压缩包。 */
    fun isBackup(file: ByteArray): Boolean {
        if (file.size < 22) return false
        return try {
            ZipInputStream(ByteArrayInputStream(file)).use { zip ->
                var found = false
                while (true) {
                    val e = zip.nextEntry ?: break
                    if (e.name == FILE) {
                        val buf = ByteArray(4096)
                        var read = 0
                        while (read < buf.size) {
                            val n = zip.read(buf, read, buf.size - read)
                            if (n <= 0) break
                            read += n
                        }
                        found = String(buf, 0, read, Charsets.UTF_8).contains("\"$FORMAT\"")
                        break
                    }
                }
                found
            }
        } catch (_: IOException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    private fun read(file: ByteArray): Pair<Payload, Map<String, ByteArray>> {
        fun bad() = CocException("这不是本软件导出的备份，或文件已损坏")
        try {
            val (body, assets) = unzip(file)
            val data = json.decodeFromString<Payload>(body)
            if (data.format != FORMAT || (data.version != 1 && data.version != 2)) throw bad()
            data.characters.forEach { it.character.validated() }
            data.tables.forEach { it.checked() }
            data.games.forEach { g -> g.seats.forEach { it.character?.validated() } }
            return data to assets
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
        val (data, assets) = read(file)
        val events = try {
            data.events.map { obj ->
                val raw = if (obj["type"]?.jsonPrimitive?.content == "handout") {
                    val img = obj["image"]?.jsonPrimitive?.content.orEmpty()
                    if (img.startsWith("zip:")) {
                        val path = img.substring(4)
                        val bytes = assets[path]
                        if (bytes != null) {
                            JsonObject(obj + ("image" to JsonPrimitive("data:${mimeOfExt(path)};base64,${Base64.getEncoder().encodeToString(bytes)}")))
                        } else obj
                    } else obj
                } else obj
                raw.getValue("gameId").jsonPrimitive.content to json.decodeFromJsonElement<GameEvent>(raw)
            }.groupBy({ it.first }, { it.second })
        } catch (_: RuntimeException) {
            throw CocException("备份里的游戏记录已损坏")
        }
        var added = 0
        var copied = 0
        var skipped = 0
        return store.transaction {
            val cardId = mutableMapOf<String, String>()
            for (row in data.characters) {
                val c = row.character.copy(id = row.id)
                val old = store.character(c.id)
                if (old == null) {
                    store.save(c, row.updatedAt)
                    added++
                } else if (onlyMissing || old == c) skipped++ else {
                    val id = newId()
                    cardId[c.id] = id
                    store.save(c.copy(id = id, name = "${c.name}（导入）".take(60)), row.updatedAt)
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
            val campId = mutableMapOf<String, String>()
            for (raw in data.campaigns.asReversed()) {
                // 换了编号的角色，新旧编号都算在场：旧存档里仍是旧编号
                val c = if (cardId.isEmpty()) raw else raw.copy(memories = raw.memories?.map { m -> m.copy(who = m.who + m.who.mapNotNull(cardId::get)) })
                val old = store.campaign(c.id)
                if (old == null) {
                    store.save(c, c.updatedAt)
                    added++
                } else if (onlyMissing || old.copy(createdAt = c.createdAt, updatedAt = c.updatedAt) == c) skipped++ else {
                    val id = newId()
                    campId[c.id] = id
                    store.save(c.copy(id = id, title = "${c.title}（导入）"), c.updatedAt)
                    copied++
                }
            }
            val tableId = mutableMapOf<String, String>()
            for (t in data.tables.asReversed()) {
                val old = store.table(t.id)
                if (old == null) {
                    store.save(t)
                    added++
                } else if (onlyMissing || old.copy(createdAt = t.createdAt) == t) skipped++ else {
                    val id = newId()
                    tableId[t.id] = id
                    store.save(t.copy(id = id, title = "${t.title}（导入）"))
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
                    g.copy(
                        id = id, title = if (exists) "${g.title}（导入）" else g.title,
                        moduleId = g.moduleId?.let { bookId[it] ?: it },
                        bookIds = g.bookIds.map { bookId[it] ?: it },
                        tableIds = g.tableIds?.map { tableId[it] ?: it },
                        campaignId = g.campaignId?.let { campId[it] ?: it },
                    ),
                    g.updatedAt,
                )
                store.addRaw(id, log)
                data.notes[g.id]?.takeIf { it.isNotEmpty() }?.let { store.setSetting("notes:$id", it) }
                data.worldNotes[g.id]?.let { store.setSetting("world:$id", it) }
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
