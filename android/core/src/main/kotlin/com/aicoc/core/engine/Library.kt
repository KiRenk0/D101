package com.aicoc.core.engine

import com.aicoc.core.Bm25
import com.aicoc.core.Character
import com.aicoc.core.Chunk
import com.aicoc.core.CocException
import com.aicoc.core.GameData
import com.aicoc.core.Retrieval
import com.aicoc.core.RuleSystem
import com.aicoc.core.importer.LoreEntry
import com.aicoc.core.importer.Lorebook
import com.aicoc.core.json
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class BookRole {
    @SerialName("module") Module,
    @SerialName("story") Story,
    @SerialName("rules") Rules,
}

@Serializable
enum class BookKind {
    @SerialName("text") Text,
    @SerialName("lorebook") Lorebook,
}

@Serializable
data class IndexItem(val name: String, val note: String = "")

@Serializable
data class ModuleIndex(val scenes: List<IndexItem> = emptyList(), val npcs: List<IndexItem> = emptyList(), val clues: List<IndexItem> = emptyList()) {
    val groups: List<Pair<String, List<IndexItem>>> get() = listOf("场景" to scenes, "人物" to npcs, "线索" to clues).filter { it.second.isNotEmpty() }
}

/** 模组、故事书与规则书。长文存 text，世界书存 entries。 */
@Serializable
data class Book(
    val id: String,
    val role: BookRole = BookRole.Module,
    val kind: BookKind = BookKind.Text,
    val title: String = "",
    val text: String = "",
    val entries: List<LoreEntry> = emptyList(),
    val index: ModuleIndex? = null,
    val createdAt: Long = 0,
    /** 为空表示任何规则都可以用 */
    val system: RuleSystem? = null,
    /** 规则书的要点 */
    val sheet: RuleSheet? = null,
)

/** @param outline 各节标题，长规则书用它代替全文 */
class RuleText(val book: Book, val outline: String)

/**
 * 模组、故事书与规则书的检索。索引只建一次。
 * @param tables 放到桌上的随机表和牌堆
 */
class Library(val module: Book?, books: List<Book>, val tables: List<com.aicoc.core.RandomTable> = emptyList()) {
    private val moduleIndex: Bm25? by lazy { module?.takeIf { it.text.isNotEmpty() }?.let { Bm25(Retrieval.splitChunks(it.text)) } }
    private val storyBooks = books.filter { it.role != BookRole.Rules && it.kind == BookKind.Text }
    private val stories: List<Pair<Book, Bm25>> by lazy { storyBooks.map { it to Bm25(Retrieval.splitChunks(it.text)) } }
    private val lore = (books.filter { it.role != BookRole.Rules } + listOfNotNull(module)).filter { it.entries.isNotEmpty() }
    private val ruleBooks = books.filter { it.role == BookRole.Rules }
    private val ruleIndex: List<Pair<Book, Bm25>> by lazy { ruleBooks.map { it to Bm25(ruleChunks(it)) } }

    val rules: List<RuleText> by lazy { ruleBooks.map { book -> RuleText(book, ruleChunks(book).map { it.heading }.filter { it.isNotEmpty() }.distinct().take(300).joinToString("、")) } }

    /** 通用规则的默认检定方式，取第一本写明检定骰的规则书 */
    val check: RuleSheet? get() = rules.firstNotNullOfOrNull { r -> r.book.sheet?.takeIf { it.dice.isNotEmpty() } }

    val hasLore: Boolean get() = lore.isNotEmpty() || storyBooks.isNotEmpty()

    fun searchModule(query: String, limit: Int = 4): String =
        moduleIndex?.search(query, limit).orEmpty().joinToString("\n\n") { "【${it.chunk.heading.ifEmpty { "模组" }}】\n${it.chunk.text}" }

    fun searchRules(query: String, limit: Int = 4): String = search(ruleIndex, query, limit).joinToString("\n\n")

    private fun search(all: List<Pair<Book, Bm25>>, query: String, limit: Int) = all.flatMap { (book, index) -> index.search(query, limit).map { book to it } }.sortedByDescending { it.second.score }.take(limit)
        .map { (book, hit) -> "【${book.title}${if (hit.chunk.heading.isEmpty()) "" else "·${hit.chunk.heading}"}】\n${hit.chunk.text}" }

    companion object {
        /** 规则书统一切块检索；词条形式的每条作为一块。 */
        fun ruleChunks(b: Book): List<Chunk> =
            if (b.kind == BookKind.Text) Retrieval.splitChunks(b.text) else b.entries.filter { it.enabled }.mapIndexed { i, e -> Chunk(i, e.title, e.content) }
    }

    fun searchLore(query: String, limit: Int = 4): String {
        val entries = lore.flatMap { Lorebook.trigger(it.entries, query) }.map { "【${it.title}】\n${it.content}" }
        return (entries + search(stories, query, limit)).joinToString("\n\n")
    }
}

/** 随程序附带的短模组和两张示例卡。 */
@Serializable
data class SampleSet(val characters: List<Character>, val module: Book, val extraModules: List<Book> = emptyList()) {
    companion object {
        fun load(system: RuleSystem = RuleSystem.Coc7): SampleSet = when (system) {
            RuleSystem.Coc7 -> json.decodeFromString(GameData.text("samples.json"))
            RuleSystem.Custom -> throw CocException("通用规则没有示例")
            else -> json.decodeFromString<Map<RuleSystem, SampleSet>>(GameData.text("samples-rpg.json")).getValue(system)
        }
    }
}
