package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.aicoc.core.CocException
import com.aicoc.core.Retrieval
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.engine.AiLibrary
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookKind
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.Role
import com.aicoc.core.engine.RulePack
import com.aicoc.core.engine.RuleSheet
import com.aicoc.core.importer.Documents
import com.aicoc.core.importer.LoreEntry
import com.aicoc.core.newId

private class BookRow(val id: String, val role: BookRole, val title: String, val note: String)

private val roles: List<Option> = listOf(BookRole.Module.name to "模组", BookRole.Story.name to "故事书", BookRole.Rules.name to "规则书")

/** “随机表”不是 Book，单独存放 */
private const val TABLES = "Tables"

private fun size(b: Book) = if (b.kind == BookKind.Lorebook) "${b.entries.size} 个词条" else "%,d 字".format(b.text.length)

class LibraryScreen(app: AppModel) : Screen(app) {
    override val title = "资料库"
    override val root = Root.Library
    private var role by mutableStateOf(BookRole.Module)
    private var tables by mutableStateOf(false)
    private var progress by mutableStateOf("")
    private val allTables by stored { it.tables() }

    // 只留列表要用的内容，不把长文都放在内存里
    private val books by stored { s ->
        s.books().map { BookRow(it.id, it.role, it.title, "${it.system?.let { s -> "${RpgSystem.shortLabel(s)} · " }.orEmpty()}${if (it.kind == BookKind.Lorebook) "世界书" else "长文"} · ${size(it)}${if (it.index == null) "" else " · 已建索引"}${if (it.role != BookRole.Rules) "" else if (it.sheet == null) " · 未整理要点" else " · 已有要点"}") }
    }

    private suspend fun import() {
        val files = app.pickFiles(true)
        var last: Book? = null
        try {
            for (f in files) last = io { app.importer.book(f.name, f.data, role) { page, total -> progress = "正在读取 ${f.name}：$page / $total 页" }.also(store::save) }
        } finally {
            progress = ""
        }
        if (last == null) return
        // 规则包可能从别的分类导入，跟着切过去
        role = last.role
        app.say("已导入 ${files.size} 个文件")
        if (files.size == 1) app.open(BookScreen(app, last.id, last.title))
    }

    /** 读 txt 或 csv。是不是牌堆由用户在编辑页里选。 */
    private suspend fun importTable() {
        val f = app.pickFiles().firstOrNull() ?: return
        if (f.data.size > 2 * 1024 * 1024) throw CocException("文件太大")
        app.open(RandomTableScreen(app, null, f.name.substringBeforeLast('.').take(60), Documents.decode(f.data).replace("\r\n", "\n").trim()))
    }

    @Composable
    private fun Kinds() = Segments(roles + (TABLES to "随机表"), if (tables) TABLES else role.name) {
        tables = it == TABLES
        if (!tables) role = BookRole.valueOf(it)
    }

    @Composable
    private fun Tables(pad: PaddingValues) {
        val all = allTables ?: return
        Body(pad, 12.dp) {
            item("role") { Kinds() }
            item("hint") { Muted("随机表和牌堆可以放到跑团的“桌面”上，由你或 AI 主持来抽，结果由程序掷出。支持手写和导入 txt、csv。") }
            item("import") {
                Buttons {
                    PlainBtn("新建随机表", Look.Primary, icon = Icons.Add) { app.open(RandomTableScreen(app, null)) }
                    Btn("导入文件", icon = Icons.Import) { importTable() }
                    Btn("载入示例", icon = Icons.Book) { io { store.installTables() } }
                }
            }
            if (all.isEmpty()) item("empty") { Empty("还没有随机表。可以新建，或点“载入示例”看看扑克牌和塔罗牌。") }
            items(all, { it.id }) { x ->
                ListCard({ app.open(RandomTableScreen(app, x)) }) {
                    Text(x.title, style = MaterialTheme.typography.titleMediumEmphasized)
                    Muted(if (x.deck) "牌堆 · ${x.cards} 张" else "随机表 · ${x.dice} · ${x.rows.size} 条")
                }
            }
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        if (tables) return Tables(pad)
        val all = books ?: return
        val name = roles.first { it.first == role.name }.second
        val (about, empty) = when (role) {
            BookRole.Module -> "模组是一局的剧本，只给 KP 看。支持 txt、md、docx、文字版 pdf。" to "还没有模组。没有模组也能开团，AI 会即兴创作。"
            BookRole.Story -> "故事书是补充设定：世界书在提到关键词时启用，长文按相关段落检索。支持酒馆世界书 json、txt、md、docx、pdf。" to "还没有故事书。"
            BookRole.Rules -> "规则书告诉 AI 这一局按什么规则裁定，新开一局时选用。支持 txt、md、docx、文字版 pdf，以及规则包 json。" to "还没有规则书。可以导入自己的，或点“载入示例”看看《灯火轻规则》。"
        }
        val shown = all.filter { it.role == role }
        Body(pad, 12.dp) {
            item("role") { Kinds() }
            item("hint") { Muted(about) }
            item("import") {
                Buttons {
                    Btn("导入$name", Look.Primary, Icons.Import, busy = "正在读取…") { import() }
                    PlainBtn("载入示例", icon = Icons.Book) { app.open(SamplesScreen(app)) }
                }
            }
            if (progress.isNotEmpty()) item("progress") { Loading(progress) }
            if (shown.isEmpty()) item("empty") { Empty(empty) }
            items(shown, { it.id }) { b ->
                ListCard({ app.open(BookScreen(app, b.id, b.title)) }) {
                    Text(b.title, style = MaterialTheme.typography.titleMediumEmphasized)
                    Muted(b.note)
                }
            }
        }
    }
}

class BookScreen(app: AppModel, private val id: String, name: String) : Screen(app) {
    private companion object {
        /** 更长的正文在手机输入框里会卡，只提供查看 */
        const val EDITABLE = 40_000
    }

    private var book by mutableStateOf<Book?>(null)
    private var open by mutableStateOf(false)
    private var draft by mutableStateOf<String?>(null)
    private var progress by mutableStateOf("")
    private var sheet by mutableStateOf(SheetDraft(null))
    override var title by mutableStateOf(name)
        private set

    init {
        task {
            val b = io { store.book(id) } ?: throw CocException("这份资料已被删除")
            sheet = SheetDraft(b.sheet)
            book = b
        }
    }

    override suspend fun canLeave() = (draft == null && !sheet.dirty) || app.confirm("放弃未保存的修改？", "${if (draft == null) "规则要点" else "正文"}的改动还没有保存。", "放弃", true)

    private suspend fun save(b: Book) {
        book = b
        title = b.title
        io { store.save(b) }
    }

    @Composable
    override fun Actions(row: RowScope) = IconBtn(Icons.Delete, "删除") {
        task {
            if (!app.confirm("删除《$title》？", ok = "删除", danger = true)) return@task
            io { store.deleteBook(id) }
            app.close(this)
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val b = book ?: return
        Body(pad) {
            item("head") {
                Panel {
                    LateField("标题", b.title, max = 100) { v -> if (v.isNotBlank()) task { save(book!!.copy(title = v.trim())) } }
                    Pick("用途", roles, b.role.name) { v -> task { save(book!!.copy(role = BookRole.valueOf(v))) } }
                    Pick("适用规则", listOf("" to "任意规则") + systemOptions(), b.system?.name.orEmpty()) { v -> task { save(book!!.copy(system = v.ifEmpty { null }?.let(RuleSystem::valueOf))) } }
                    Muted(size(b))
                }
            }
            if (b.role == BookRole.Rules) item("sheet") { Sheet(b) }
            if (b.kind == BookKind.Lorebook) lore(b)
            else {
                if (b.role == BookRole.Module) item("index") { Index(b) }
                text(b)
            }
        }
    }

    // ---------- 规则要点 ----------

    /** 编辑中的要点。文字框保留原样，保存时才解析。 */
    private class SheetDraft(from: RuleSheet?) {
        private val x = from ?: RuleSheet()
        var dice by mutableStateOf(x.dice)
        var low by mutableStateOf(x.low)
        var target by mutableStateOf(x.target?.toString().orEmpty())
        var hp by mutableIntStateOf(x.hp)
        var stats by mutableStateOf(RuleSheet.mapText(x.stats))
        var skills by mutableStateOf(RuleSheet.mapText(x.skills))
        var resources by mutableStateOf(RuleSheet.resourceText(x.resources))
        var summary by mutableStateOf(x.summary)
        private val start = now()
        private fun now() = listOf(dice, low, target, hp, stats, skills, resources, summary)
        val dirty get() = now() != start

        fun result(): RuleSheet {
            val t = target.trim()
            if (!low && t.isNotEmpty() && t.toIntOrNull() == null) throw CocException("固定目标值应为整数")
            return RuleSheet(dice, low, t.toIntOrNull(), hp, RuleSheet.parseMap(stats), RuleSheet.parseMap(skills), RuleSheet.parseResources(resources), summary).checked()
        }
    }

    private suspend fun saveSheet(x: RuleSheet) {
        save(book!!.copy(sheet = x))
        sheet = SheetDraft(x)
    }

    @Composable
    private fun Sheet(b: Book) = Panel("规则要点") {
        val x = sheet
        Muted("要点用于车卡和默认检定。书很长时，AI 主持靠要点和目录把握规则，具体条文再到书里查。不填也能使用。")
        Btn("用 AI 整理", if (b.sheet == null) Look.Primary else Look.Tonal, Icons.Sparkle, busy = "整理中…") {
            if ((b.sheet != null || x.dirty) && !app.confirm("重新整理要点？", "现有的要点会被替换。", "重新整理")) return@Btn
            saveSheet(AiLibrary.readRules({ services.chat(Role.Summary, it) }, book!!))
            app.say("要点已整理好，请对照原书核对")
        }
        Field("检定骰", x.dice, placeholder = "例如 2D6、1D100", max = 40) { x.dice = it }
        Pick("成功条件", listOf("0" to "骰子加数值，达到目标", "1" to "骰子不大于数值"), if (x.low) "1" else "0") { x.low = it == "1" }
        if (!x.low) Field("固定目标值", x.target, placeholder = "不固定就留空", max = 4) { x.target = it }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("新角色生命（0 表示没有写）", Modifier.weight(1f))
            NumBox("新角色生命", x.hp, Modifier.width(80.dp)) { x.hp = it }
        }
        Field("属性与默认值", x.stats, placeholder = "例如：体魄 1，身手 1", max = 8000, lines = 2) { x.stats = it }
        Field("技能与默认值", x.skills, placeholder = "例如：搏斗 0，潜行 0", max = 8000, lines = 2) { x.skills = it }
        Field("资源", x.resources, placeholder = "例如：法力 5 长休，运气 3", max = 4000) { x.resources = it }
        Field("规则摘要", x.summary, placeholder = "检定、战斗、受伤与恢复的要点", max = RuleSheet.MAX_SUMMARY, lines = 4) { x.summary = it }
        Buttons {
            if (x.dirty) {
                Btn("保存要点", Look.Primary) {
                    saveSheet(x.result())
                    app.say("已保存")
                }
                PlainBtn("放弃修改") { sheet = SheetDraft(b.sheet) }
            }
            Btn("导出规则包") { if (app.saveFile("${b.title}.json", io { RulePack.write(book!!).toByteArray() })) app.say("规则包已导出") }
        }
        Muted("规则包可以分享，也可以在电脑上导入。")
    }

    // ---------- 索引 ----------

    @Composable
    private fun Index(b: Book) = Panel("场景索引") {
        val long = Retrieval.estimateTokens(b.text) > 20000
        Muted(if (long) "这个模组较长，AI 主持时不会每次读全文。建好索引后，它能更准确地找到场景、人物和线索。" else "这个模组不长，AI 主持时会直接读全文，不建索引也可以。")
        Btn(if (b.index == null) "用 AI 整理索引" else "重新整理", if (long && b.index == null) Look.Primary else Look.Tonal, Icons.Sparkle, busy = "整理中…") {
            try {
                val index = AiLibrary.indexModule({ services.chat(Role.Summary, it) }, io { Retrieval.splitChunks(b.text) }) { d, t -> progress = "已读 $d / $t 部分" }
                save(book!!.copy(index = index))
                app.say("索引已建好")
            } finally {
                progress = ""
            }
        }
        if (progress.isNotEmpty()) Muted(progress)
        if (open) b.index?.groups?.forEach { (label, items) -> Fold("$label（${items.size}）") { for (i in items) Text("${i.name}：${i.note}", style = MaterialTheme.typography.bodyMedium) } }
    }

    // ---------- 正文 ----------

    private fun LazyListScope.text(b: Book) {
        if (b.role == BookRole.Module && !open) {
            item("hidden") {
                Panel("内容") {
                    Muted("会剧透。如果打算当玩家，建议不要看。")
                    PlainBtn("显示内容") { open = true }
                }
            }
            return
        }
        val editing = draft
        if (editing != null) {
            item("edit") {
                Panel("内容") {
                    Field("正文", editing, max = 2_000_000, lines = 12, story = true) { draft = it }
                    Buttons {
                        Btn("保存修改", Look.Primary) {
                            // 正文变了，旧索引不再可信
                            save(book!!.copy(text = editing, index = null))
                            draft = null
                            app.say("已保存")
                        }
                        PlainBtn("放弃修改") { draft = null }
                    }
                }
            }
            return
        }
        item("tools") { if (b.text.length <= EDITABLE) PlainBtn("编辑正文", icon = Icons.Edit) { draft = b.text } else Muted("正文较长，手机上只能查看，修改请在电脑上进行。") }
        items(paragraphs(b.text)) { SelectionContainer { Story(it) } }
    }

    // ---------- 世界书 ----------

    private fun LazyListScope.lore(b: Book) {
        items(b.entries, { it.id }) { e -> Panel { Fold("${e.title}${if (e.enabled) "" else "（停用）"}${if (e.constant) "（常驻）" else ""}") { Entry(e) } } }
        item("add") { Btn("添加词条", icon = Icons.Add) { save(book!!.let { it.copy(entries = it.entries + LoreEntry(newId(), "新词条")) }) } }
    }

    private fun patch(id: String, change: (LoreEntry) -> LoreEntry) = task { save(book!!.let { b -> b.copy(entries = b.entries.map { if (it.id == id) change(it) else it }) }) }

    @Composable
    private fun Entry(e: LoreEntry) {
        LateField("标题", e.title, max = 200) { v -> patch(e.id) { it.copy(title = v) } }
        LateField("关键词", e.keys.joinToString("，"), hint = "用逗号分隔", max = 2000) { v -> patch(e.id) { x -> x.copy(keys = v.split(',', '，').map { it.trim() }.filter { it.isNotEmpty() }) } }
        LateField("内容", e.content, max = 100_000, lines = 4, story = true) { v -> patch(e.id) { it.copy(content = v) } }
        CheckRow("启用", e.enabled, Modifier.fillMaxWidth()) { v -> patch(e.id) { it.copy(enabled = v) } }
        CheckRow("常驻（不需要关键词）", e.constant, Modifier.fillMaxWidth()) { v -> patch(e.id) { it.copy(constant = v) } }
        Btn("删除词条", icon = Icons.Delete) { save(book!!.let { b -> b.copy(entries = b.entries.filter { it.id != e.id }) }) }
    }
}

/** 长文分段显示，每段不超过约一屏，滚动才流畅。 */
fun paragraphs(text: String): List<String> = text.split('\n').filter { it.isNotBlank() }.flatMap { it.chunked(800) }
