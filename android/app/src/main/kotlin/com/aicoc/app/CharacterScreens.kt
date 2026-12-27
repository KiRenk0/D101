package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.aicoc.core.Allocation
import com.aicoc.core.Attr
import com.aicoc.core.Attrs
import com.aicoc.core.CardSource
import com.aicoc.core.Character
import com.aicoc.core.Chargen
import com.aicoc.core.CocException
import com.aicoc.core.GameData
import com.aicoc.core.RpgChargen
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.Rules
import com.aicoc.core.Skills
import com.aicoc.core.engine.AiCardOptions
import com.aicoc.core.engine.AiLibrary
import com.aicoc.core.engine.Ask
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookKind
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.Role
import com.aicoc.core.importer.CardImport
import com.aicoc.core.importer.Drafts
import com.aicoc.core.importer.RpgText
import com.aicoc.core.importer.Tavern
import com.aicoc.core.newId

class CharactersScreen(app: AppModel) : Screen(app) {
    override val title = "角色卡"
    override val root = Root.Characters
    private val cards by stored { it.characters() }
    private var filter by mutableStateOf("")

    private suspend fun import() {
        val f = app.pickFiles().firstOrNull() ?: return
        val r = io {
            app.importer.card(f.name, f.data).also { if (Tavern.isPng(f.data)) it.draft.avatar = makeAvatar(f.data) }
        }
        app.open(ReviewScreen.imported(app, r, RpgText.guess(r.text)))
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val all = cards ?: return
        val kinds = all.map { it.system }.distinct().sorted()
        val now = filter.takeIf { f -> kinds.any { it.name == f } }.orEmpty()
        Body(pad, 12.dp) {
            item("new") {
                Buttons {
                    PlainBtn("AI 车卡", Look.Primary, icon = Icons.Sparkle) { app.open(AiCreateScreen(app)) }
                    Btn("导入", icon = Icons.Import, busy = "正在读取…") { import() }
                    PlainBtn("手动车卡", icon = Icons.Edit) { app.open(createScreen(app, app.lastSystem)) }
                }
            }
            item("hint") { Muted("可导入 Excel 半自动卡、.st 文字、酒馆卡（PNG / JSON）、Word 和文字版 PDF。") }
            if (all.isEmpty()) item("empty") { Empty("还没有角色卡。导入一张，或让 AI 按你的设想车一张。") }
            if (kinds.size > 1) item("filter") { Segments(listOf("" to "全部") + systemOptions(kinds), now) { filter = it } }
            items(all.filter { now.isEmpty() || it.system.name == now }, { it.id }) { c ->
                ListCard({ app.open(CharacterScreen(app, c)) }) {
                    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        Avatar(c, 52.dp)
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(c.name, style = MaterialTheme.typography.titleMediumEmphasized)
                            Muted(if (kinds.size > 1) "${RpgSystem.shortLabel(c.system)} · ${subtitle(c)}" else subtitle(c))
                        }
                    }
                }
            }
        }
    }
}

/** 通用规则能用的规则书。 */
private fun Screen.ruleBooks() = stored { s -> s.books().filter { it.role == BookRole.Rules && (it.system == null || it.system == RuleSystem.Custom) } }

private class AiCreateScreen(app: AppModel) : Screen(app) {
    override val title = "AI 车卡"
    private val rules by ruleBooks()
    private var book by mutableStateOf("")
    private var concept by mutableStateOf("")
    private var system by mutableStateOf(app.lastSystem)
    private var level by mutableIntStateOf(base(system))
    private var era by mutableStateOf("1920s")
    private var step by mutableStateOf("")

    private fun base(s: RuleSystem) = if (s == RuleSystem.Cpred) 4 else 1

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item {
            Panel {
                SystemPick(app, system) {
                    system = it
                    level = base(it)
                }
                Field("你想要什么样的角色", concept, hint = "一句话就够，也可以留空让它自由发挥。", placeholder = "例如：战后归来、嗜酒但枪法很准的前军医", max = 6000, lines = 4) { concept = it }
                when (system) {
                    RuleSystem.Coc7 -> Field("时代", era, max = 30) { era = it }
                    RuleSystem.Custom -> rules?.takeIf { it.isNotEmpty() }?.let { all -> Pick("规则书", listOf("" to "不使用") + all.map { it.id to it.title }, book) { book = it } }
                    else -> Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        val label = RpgSystem.of(system).levelName
                        Text(label)
                        NumBox(label, level, Modifier.width(80.dp), 1..if (system == RuleSystem.Dnd5e) 20 else 10) { level = it }
                    }
                }
                Muted(step.ifEmpty {
                    when (system) {
                        RuleSystem.Coc7 -> "属性由程序掷骰，技能点由程序核对，AI 只负责构思和分配。"
                        RuleSystem.Custom -> if (rules.isNullOrEmpty()) "请在设想里写明规则：有哪些属性和技能、数值范围、检定用什么骰子。也可以先到资料库导入规则书。" else "选一本规则书，或在设想里写明：有哪些属性和技能、数值范围、检定用什么骰子。"
                        else -> "AI 负责构思和分配，点数、生命和护甲由程序核对与计算。"
                    }
                })
                Btn("开始车卡", Look.Primary, Icons.Sparkle, Modifier.fillMaxWidth(), "正在车卡…") {
                    try {
                        val r = AiLibrary.createCard({ services.chat(Role.Kp, it) }, AiCardOptions(concept, era, system = system, level = level, onStep = { step = "正在$it…" }, rules = rules?.find { it.id == book && system == RuleSystem.Custom }))
                        app.replace(ReviewScreen(app, r.character, r.notes, null))
                    } finally {
                        step = ""
                    }
                }
            }
        }
    }
}

/** 导入或 AI 生成后的核对页，确认后才保存。 */
class ReviewScreen(app: AppModel, character: Character, notes: List<String>, private val source: CardImport?, private val blank: Boolean = false) : Screen(app) {
    companion object {
        /** 按指定规则解读导入的文件。 */
        private fun read(r: CardImport, s: RuleSystem): Pair<Character, List<String>> =
            r.direct?.takeIf { it.system == s }?.let { it to emptyList() }
                ?: if (s == RuleSystem.Coc7) Drafts.toCharacter(r.draft) to Drafts.review(r.draft)
                else RpgText.from(s, r).let { it.character to it.warnings }

        fun imported(app: AppModel, r: CardImport, s: RuleSystem) = read(r, s).let { (c, notes) -> ReviewScreen(app, c, notes, r) }
    }

    override val title = if (blank) "手动车卡：通用规则" else "核对角色卡"
    private var system by mutableStateOf(character.system)
    private var editor by mutableStateOf(cardEditor(app, character))
    private var notes by mutableStateOf(notes)
    private var saved = false
    private val rules by ruleBooks()
    private var book by mutableStateOf("")

    private suspend fun useBook(id: String) {
        if (editor.dirty && !app.confirm("换一本规则书？", "已经填写的内容会被清空。", "清空并更换", true)) return
        book = id
        put(rules?.find { it.id == id }?.sheet?.newCard() ?: RpgChargen.blank(RuleSystem.Custom), notes)
    }

    override suspend fun canLeave() = saved || (blank && !editor.dirty) || app.confirm("不保存就离开？", "这张卡还没有保存，离开后需要重新导入或生成。", "离开", true)

    private fun put(c: Character, n: List<String>) {
        system = c.system
        editor = cardEditor(app, c)
        notes = n
    }

    @Composable
    override fun Actions(row: RowScope) = Btn("保存", Look.Primary, Icons.Save) {
        val c = editor.result()
        io { store.save(c) }
        saved = true
        app.say("角色卡已保存")
        app.close(this)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 10.dp) {
        if (blank) item("system") { SystemPick(app, system) { app.replace(createScreen(app, it)) } }
        val ready = rules.orEmpty().filter { it.sheet != null }
        if (blank && ready.isNotEmpty()) item("rules") {
            Panel("规则书") {
                Pick("按规则书建卡", listOf("" to "不使用") + ready.map { it.id to it.title }, book) { task { useBook(it) } }
                Muted("属性、技能、资源和生命会按书里的要点填好，再自行调整。")
            }
        }
        if (notes.isNotEmpty()) item("notes") { Notes("请留意", notes) }
        if (source != null && source.direct == null) item("source") { Source(source) }
        with(editor) { view() }
    }

    @Composable
    private fun Source(r: CardImport) = Panel("来源") {
        val d = r.draft
        val ask: Ask = { services.chat(Role.Kp, it) }
        Muted("这张卡用的规则。识别错了可以在这里改，会重新读取原文。")
        Segments(systemOptions(), system.name) { v -> read(r, RuleSystem.valueOf(v)).let { (c, n) -> put(c, n) } }
        Buttons {
            if (d.source == CardSource.Tavern) Btn("AI 补全数值", Look.Primary, Icons.Sparkle, busy = "AI 正在补全…") {
                val x = AiLibrary.createCard(ask, AiCardOptions(r.text.take(6000), keep = d, system = system))
                put(x.character, x.notes)
            } else Btn("用 AI 重新整理", if (if (system == RuleSystem.Coc7) r.needsAi else RpgText.from(system, r).needsAi) Look.Primary else Look.Tonal, Icons.Sparkle, busy = "AI 正在整理…") {
                if (system == RuleSystem.Coc7) {
                    val x = AiLibrary.extractCard(ask, r.text, d.source)
                    put(Drafts.toCharacter(x), Drafts.review(x))
                } else {
                    val x = AiLibrary.extractRpgCard(ask, system, r.text, d.source)
                    put(x.character, x.warnings)
                }
            }
            if (r.lore.isNotEmpty()) Btn("保存内嵌世界书（${r.lore.size} 条）") {
                io { store.save(Book(newId(), BookRole.Story, BookKind.Lorebook, "${d.name ?: "角色"}的世界书", entries = r.lore, createdAt = System.currentTimeMillis())) }
                app.say("已存入故事书")
            }
        }
        Fold("查看读取到的原文") { Story(r.text.take(20000), style = MaterialTheme.typography.bodySmall) }
    }
}

class CharacterScreen(app: AppModel, character: Character) : Screen(app) {
    private val editor = cardEditor(app, character)
    private val id = character.id
    private val isCoc = character.system == RuleSystem.Coc7
    override var title by mutableStateOf(character.name)
        private set

    override suspend fun canLeave() = !editor.dirty || app.confirm("放弃未保存的修改？", ok = "放弃", danger = true)

    @Composable
    override fun Actions(row: RowScope) {
        Btn("保存", Look.Primary, Icons.Save) {
            val c = editor.result()
            io { store.save(c) }
            editor.saved(c)
            title = c.name
            app.say("已保存")
        }
        MoreMenu(
            "更多",
            buildList {
                add("背包" to {
                    if (editor.dirty) throw CocException("请先保存这张卡，再整理背包")
                    app.open(CardBagScreen(app, editor.result()) { editor.saved(it) })
                })
                add("导出 JSON" to {
                    val c = editor.result()
                    if (app.saveFile("${c.name}.json", com.aicoc.core.importer.CardPack.write(c))) app.say("角色卡已导出")
                })
                if (isCoc) add("复制 .st" to {
                    app.copyText(com.aicoc.core.importer.CardPack.toSt(editor.result()))
                    app.say("已复制 .st 文字")
                })
                add("复制一张" to {
                    val c = editor.result()
                    io { store.save(c.copy(id = newId(), name = "${c.name}（副本）".take(60))) }
                    app.say("已复制")
                })
                add("删除" to {
                    if (app.confirm("删除“$title”？", "已经开局的存档不受影响。", "删除", true)) {
                        io { store.deleteCharacter(id) }
                        app.close(this@CharacterScreen)
                    }
                })
            },
        )
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 10.dp) { with(editor) { view() } }
}

// ---------- 手动车卡 ----------

internal class CreateScreen(app: AppModel) : Screen(app) {
    private class Done(val attrs: Attrs, val luck: Int, val edu: String)

    private val t = GameData.rules
    private var method by mutableStateOf("roll")
    private var base by mutableStateOf(Chargen.rollAttrs())
    private var age by mutableIntStateOf(28)
    private var split by mutableStateOf<Map<Attr, Int>>(emptyMap())
    private var done by mutableStateOf<Done?>(null)
    private var occupation by mutableStateOf(Chargen.find("记者")!!)
    private var alloc by mutableStateOf(Allocation())
    private val extra = mutableStateListOf<String>()
    private var adding by mutableStateOf("")
    private var name by mutableStateOf("")
    private var story by mutableStateOf("")

    override val title get() = if (done == null) "手动车卡：属性" else "职业与技能"
    override suspend fun canLeave() = done == null || app.confirm("放弃这张卡？", "还没有保存。", "放弃", true)

    @Composable
    override fun Content(pad: PaddingValues) {
        val d = done
        if (d == null) Body(pad) {
            item("system") { SystemPick(app, RuleSystem.Coc7) { app.replace(createScreen(app, it)) } }
            attrStep()
        } else Body(pad, 10.dp) { skillStep(d) }
    }

    private fun choose(m: String) {
        method = m
        base = when (m) {
            "roll" -> Chargen.rollAttrs()
            "quick" -> Attrs.of { t.quickArray[it.ordinal] }
            else -> Attrs(55, 55, 60, 55, 55, 60, 60, 60)
        }
    }

    private fun LazyListScope.attrStep() {
        val rule = if (age in 15..89) Rules.ageRule(age) else null
        val problems = if (method == "buy") Chargen.checkPointBuy(base) else emptyList()
        item("attrs") {
            Panel("属性") {
                Segments(listOf("roll" to "掷骰", "buy" to "购点", "quick" to "快速分配"), method, onChange = ::choose)
                Muted(when (method) {
                    "buy" -> "把 ${t.pointBuy.total} 点分给八项属性，每项 ${t.pointBuy.min}–${t.pointBuy.max}。当前合计 ${Attr.entries.sumOf { base[it] }}。"
                    "quick" -> "把 ${t.quickArray.joinToString("、")} 分给八项属性。选一个值时会与原来持有它的属性对调。"
                    else -> "按规则掷出八项属性，不满意可以重掷。"
                })
                Grid(Attr.entries.toList(), 76.dp) { k ->
                    StatBox(Rules.name(k)) {
                        when (method) {
                            "buy" -> NumBox(Rules.name(k), base[k], Modifier.fillMaxWidth(), 0..99) { base = base.with(k, it) }
                            "quick" -> ChipPick(Rules.name(k), t.quickArray.distinct().map { "$it" to "$it" }, "${base[k]}") { s ->
                                val v = s.toInt()
                                val old = base[k]
                                // 与原来持有这个值的属性对调
                                if (v != old) base = base.with(Attr.entries.first { it != k && base[it] == v }, old).with(k, v)
                            }
                            else -> BigNum("${base[k]}")
                        }
                    }
                }
                if (method == "roll") PlainBtn("重新掷骰", icon = Icons.Dice) { base = Chargen.rollAttrs() }
                for (p in problems) Text(p, color = LocalCoc.current.danger)
            }
        }
        item("age") {
            Panel("年龄") {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    NumBox("年龄", age, Modifier.width(80.dp), 0..99) {
                        if (it != age) split = emptyMap()
                        age = it
                    }
                    Text("岁（15–89）")
                }
                if (rule == null) Text("年龄须在 15–89 岁之间", color = LocalCoc.current.danger)
                else {
                    val effects = listOf(
                        if (rule.deduct > 0) "需扣减 ${rule.deduct} 点" else "", if (rule.appPenalty > 0) "外貌 −${rule.appPenalty}" else "", if (rule.eduPenalty > 0) "教育 −${rule.eduPenalty}" else "",
                        if (rule.eduChecks > 0) "教育成长检定 ${rule.eduChecks} 次" else "", if (rule.luckTwice) "幸运掷两次取高" else "",
                    ).filter { it.isNotEmpty() }
                    if (effects.isNotEmpty()) Muted(effects.joinToString("；"))
                    if (rule.deduct > 0) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("分配扣减（${split.values.sum()} / ${rule.deduct}）", Modifier.weight(1f))
                            Btn("自动分摊") { split = Chargen.autoAgeSplit(base, age) ?: throw CocException("属性太低，扣不出这么多点，请调整属性或年龄") }
                        }
                        Grid(rule.deductFrom, 88.dp) { k ->
                            StatBox(Rules.name(k), "${base[k]} → ${base[k] - (split[k] ?: 0)}") { NumBox("${Rules.name(k)}扣减", split[k] ?: 0, Modifier.fillMaxWidth(), 0..99) { split = split + (k to it) } }
                        }
                    }
                }
            }
        }
        item("next") {
            Btn("确定属性，下一步", Look.Primary, modifier = Modifier.fillMaxWidth(), enabled = rule != null && problems.isEmpty() && split.values.sum() == rule.deduct) {
                val r = Rules.applyAge(base, age, split)
                done = Done(r.attrs, Chargen.rollLuck(age), r.eduRolls.joinToString("；") { if (it.gain > 0) "掷 ${it.roll}，教育 +${it.gain}" else "掷 ${it.roll}，未成长" })
                alloc = Allocation()
            }
        }
    }

    private fun LazyListScope.skillStep(x: Done) {
        val a = x.attrs
        val occ = occupation
        val check = Chargen.check(a, occ, alloc)
        val fixed = occ.skills.filterNot { it.endsWith(":*") }.toSet()
        item("person") {
            Panel("人物") {
                val d = Rules.derive(a, age)
                Terms(Attr.entries.map { "${Rules.name(it)} ${a[it]}" } + "幸运 ${x.luck}")
                Muted("生命 ${d.hpMax}　魔法 ${d.mpMax}　理智 ${d.sanStart}　移动 ${d.mov}　伤害加值 ${d.db}${if (x.edu.isEmpty()) "" else "\n教育成长：${x.edu}"}")
                Field("姓名", name, max = 60) { name = it }
                Pick("职业", t.occupations.map { it.name to it.name }, occ.name) {
                    occupation = Chargen.find(it)!!
                    alloc = alloc.copy(occupation = emptyMap())
                }
                Muted("本职技能：${Chargen.describe(occ)}。信用评级 ${occ.credit[0]}–${occ.credit[1]}。")
                Btn("重新确定属性", Look.Text) { if (app.confirm("回到上一步？", "年龄修正和幸运会重新掷骰。")) done = null }
            }
        }
        // 滚动时始终能看到剩余点数
        stickyHeader("left") {
            Tile(color = MaterialTheme.colorScheme.secondaryContainer) {
                Strong("职业点剩余 ${check.occupationLeft} / ${Chargen.occupationPoints(occ, a)}　兴趣点剩余 ${check.interestLeft} / ${Chargen.interestPoints(a)}")
                for (e in check.errors) Text(e, color = LocalCoc.current.danger, style = MaterialTheme.typography.bodySmall)
            }
        }
        item("hint") { Muted("两个输入框依次为职业点和兴趣点，※ 为固定的本职技能。") }
        items((listOf(Skills.CREDIT) + fixed + extra + Skills.all.filter { it != Skills.MYTHOS }).distinct(), { it }) { k ->
            Tile(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(if (k in fixed) "$k ※" else k, Modifier.weight(1f), fontWeight = if (k in fixed) FontWeight.SemiBold else null)
                    fun put(m: Map<String, Int>, v: Int) = if (v > 0) m + (k to v) else m - k
                    NumBox("${k}职业点", alloc.occupation[k] ?: 0, Modifier.width(60.dp)) { alloc = alloc.copy(occupation = put(alloc.occupation, it)) }
                    NumBox("${k}兴趣点", alloc.interest[k] ?: 0, Modifier.width(60.dp)) { alloc = alloc.copy(interest = put(alloc.interest, it)) }
                    Text("${Skills.base(k, a) + (alloc.occupation[k] ?: 0) + (alloc.interest[k] ?: 0)}", Modifier.width(32.dp), fontWeight = FontWeight.SemiBold, textAlign = TextAlign.End)
                }
            }
        }
        item("extra") {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Field("添加专精", adding, Modifier.weight(1f), placeholder = "如 外语:法语", max = 40) { adding = it }
                Btn("添加", enabled = adding.isNotBlank()) {
                    val n = Skills.normalize(adding)
                    if (!Skills.isKnown(n)) throw CocException("没有“$n”这个技能。专精写作“大类:名称”，如 外语:法语")
                    if (n !in extra) extra += n
                    adding = ""
                    app.say("已添加“$n”，在技能列表里分配点数")
                }
            }
        }
        item("story") { Field("背景故事", story, max = 20000, lines = 5, story = true) { story = it } }
        item("save") {
            Btn("保存角色卡", Look.Primary, Icons.Save, Modifier.fillMaxWidth(), enabled = check.errors.isEmpty() && name.isNotBlank()) {
                val rest = check.occupationLeft + check.interestLeft
                if (rest > 0 && !app.confirm("还有 $rest 点没有分配，仍要保存吗？")) return@Btn
                val c = Character.create(name.trim(), a, age, Chargen.skillValues(a, alloc)).copy(occupation = occ.name, luck = x.luck, backstory = story)
                io { store.save(c) }
                app.replace(CharacterScreen(app, c))
            }
        }
    }
}
