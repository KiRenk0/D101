package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.aicoc.core.BagItem
import com.aicoc.core.BagKind
import com.aicoc.core.BagLoad
import com.aicoc.core.Backpack
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.RuleSystem
import com.aicoc.core.Rules
import com.aicoc.core.Seat
import com.aicoc.core.Status
import com.aicoc.core.engine.Actions
import com.aicoc.core.engine.Prompts
import com.aicoc.core.net.ItemMsg

/**
 * 背包的数据与权限。跑团时来自 Table，角色卡页直接改卡。
 * @param stash 全队公共物品；角色卡页没有
 * @param mates 可以转交的队友
 * @param canAct 能否整理这个背包
 * @param canEdit 能否凭空增加物品、改名称和数量
 */
class BagSource(
    val card: Character, val status: Status?, val items: List<BagItem>, val stash: List<BagItem>?, val mates: List<Seat>, val canAct: Boolean, val canEdit: Boolean,
    val act: suspend (ItemMsg) -> Unit,
)

private val bagKinds = listOf(
    BagKind.Weapon to "武器", BagKind.Armor to "护甲", BagKind.Consumable to "消耗品", BagKind.Tool to "工具", BagKind.Document to "文件", BagKind.Valuable to "贵重物", BagKind.Other to "其他",
)

private fun bagMeta(system: RuleSystem, x: BagItem, inner: Int): String {
    val w = Backpack.weightOf(system, x) * x.count
    val kind = Backpack.kindOf(system, x)
    return listOf(
        if (x.equipped) "装备中" else "", if (kind == BagKind.Other) "" else bagKinds.first { it.first == kind }.second,
        if (w > 0) "${Backpack.number(w)} ${Backpack.unit(system)}" else "", if (!x.container) "" else if (inner > 0) "内有 $inner 种" else "空容器",
    ).filter { it.isNotEmpty() }.joinToString(" · ")
}

/** 背包界面：负重、分类、容器、武器、现金与公共物品。 */
class BagView(private val screen: Screen) {
    private var kind by mutableStateOf("")
    private var query by mutableStateOf("")
    private val folded = mutableStateListOf<String>()

    @Composable
    private fun Load(load: BagLoad) {
        val limit = load.limit
        val text = "负重 ${Backpack.number(load.weight)}${if (limit == null) "" else " / ${Backpack.number(limit)}"} ${load.unit}"
        Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(6.dp)) {
            Muted(if (limit == null) "$text（没有设置上限）" else text)
            if (limit != null) {
                val color = if (load.over) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
                LinearProgressIndicator({ if (limit > 0) (load.weight / limit).coerceIn(0.0, 1.0).toFloat() else 1f }, Modifier.fillMaxWidth().semantics { contentDescription = text }, color)
            }
            if (load.over) Text("已经超重。程序不会自动改变数值，由主持人决定影响。", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
        }
    }

    @Composable
    private fun Summary(system: RuleSystem, x: BagItem, inner: Int) {
        Text(Backpack.format(x), fontWeight = if (x.equipped) FontWeight.SemiBold else null)
        bagMeta(system, x, inner).takeIf { it.isNotEmpty() }?.let { Muted(it) }
        x.note?.let { Story(it, style = MaterialTheme.typography.bodySmall) }
    }

    @Composable
    private fun ItemRow(s: BagSource, x: BagItem, inner: Int, modifier: Modifier = Modifier) {
        if (s.canAct) ListCard({ screen.app.open(ItemScreen(screen.app, s, x)) }, modifier) { Summary(s.card.system, x, inner) }
        else Tile(modifier) { Summary(s.card.system, x, inner) }
    }

    fun show(list: LazyListScope, s: BagSource) = with(list) {
        val system = s.card.system
        val load = Backpack.load(s.card, s.items)
        if (load.weight > 0 || load.limit != null) item("load") { Load(load) }
        if (s.canEdit) item("add") { PlainBtn("添加物品", icon = Icons.Add) { add(s) } }
        val present = s.items.mapTo(HashSet()) { Backpack.kindOf(system, it) }
        val picked = kind.takeIf { k -> present.any { it.name == k } }.orEmpty()
        if (present.size > 1) item("kinds") { Segments(listOf("" to "全部") + bagKinds.filter { it.first in present }.map { it.first.name to it.second }, picked, fill = false) { kind = it } }
        if (s.items.size > 6 || query.isNotEmpty()) item("find") { Field("查找物品", query, max = 40) { query = it } }
        val q = query.trim()
        fun match(x: BagItem) = (picked.isEmpty() || Backpack.kindOf(system, x).name == picked) && (q.isEmpty() || q in x.name || q in x.note.orEmpty())
        var shown = 0
        for (x in s.items) {
            if (x.inside != null) continue
            val inner = if (x.container) s.items.filter { it.inside == x.id } else emptyList()
            val hits = inner.filter(::match)
            if (!match(x) && hits.isEmpty()) continue
            shown++
            val closed = x.id in folded && q.isEmpty()
            item("i-${x.id}") {
                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                    ItemRow(s, x, inner.size, Modifier.weight(1f))
                    if (inner.isNotEmpty()) PlainBtn(if (closed) "展开" else "折叠", Look.Text) { if (!folded.remove(x.id)) folded += x.id }
                }
            }
            if (!closed) for (y in hits) item("i-${y.id}") { ItemRow(s, y, 0, Modifier.padding(start = 28.dp)) }
        }
        if (shown == 0) item("empty") { Muted(if (s.items.isEmpty()) "背包是空的。" else "没有符合条件的物品。") }
        if (q.isNotEmpty()) return@with

        val c = s.card
        if (c.weapons.isNotEmpty() && (picked.isEmpty() || picked == BagKind.Weapon.name)) item("weapons") {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Strong("武器与弹药")
                for (w in c.weapons) {
                    Text(w.name)
                    val coc = c.system == RuleSystem.Coc7
                    val max = Rules.parseWeaponInt(w.ammo)
                    val ammo = if (coc && max > 0) "弹药 ${s.status?.ammo?.get(w.name) ?: max}/$max" else ""
                    Muted(listOf(if (coc) "${w.skill} ${w.damage}" else Prompts.weaponLine(c, w), w.range, ammo).filter { it.isNotBlank() }.joinToString(" · "))
                }
            }
        }
        if (picked.isNotEmpty()) return@with
        if (c.cash.isNotEmpty()) item("cash") {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Strong("现金与资产")
                Text(c.cash)
            }
        }
        val stash = s.stash ?: return@with
        item("stash-head") { Strong("全队公共物品") }
        if (stash.isEmpty()) item("stash-empty") { Muted("还没有公共物品。点开自己的物品，可以放进来给大家用。") }
        for (x in stash) {
            if (x.inside != null) continue
            item("s-${x.id}") {
                val inner = stash.filter { it.inside == x.id }
                Tile {
                    Summary(system, x, inner.size)
                    if (inner.isNotEmpty()) Muted(Backpack.names(inner))
                    Buttons {
                        if (s.canAct) Btn("取走${x.name}") { howMany(screen, "取走${x.name}", x) { s.act(ItemMsg("take", x.id, it)) } }
                        if (s.canEdit) Btn("移除", Look.Text) { howMany(screen, "移除${x.name}", x) { s.act(ItemMsg("discard", x.id, it)) } }
                    }
                }
            }
        }
    }

    private fun add(s: BagSource) = screen.task {
        var name by mutableStateOf("")
        var n by mutableIntStateOf(1)
        if (!screen.app.confirm("添加物品", ok = "添加") {
                Field("名称", name, placeholder = "例如：急救包") { name = it }
                NumBox("数量", n, range = 1..Backpack.MAX_COUNT) { n = it }
            }) return@task
        if (name.isBlank()) throw CocException("请填写物品名称")
        s.act(ItemMsg("add", name.trim(), n.takeIf { it > 1 }))
    }
}

/** 只有一件时直接执行，多件时先问数量。 */
private suspend fun howMany(screen: Screen, title: String, x: BagItem, run: suspend (Int?) -> Unit) {
    if (x.count == 1) return run(null)
    var n by mutableIntStateOf(x.count)
    if (screen.app.confirm(title, "共 ${x.count} 件") { NumBox("数量", n, range = 1..x.count) { n = it } }) run(n)
}

/** 一件物品的详情与操作。 */
class ItemScreen(app: AppModel, private val s: BagSource, private val x: BagItem) : Screen(app) {
    override val title = x.name
    private val system = s.card.system
    private val boxes = s.items.filter { it.container && it.id != x.id }
    private var n by mutableIntStateOf(x.count)
    private var to by mutableStateOf(s.mates.firstOrNull()?.id.orEmpty())
    private var secret by mutableStateOf(false)
    private var box by mutableStateOf(x.inside.orEmpty())

    private fun num(v: Double?) = v?.let(Backpack::number).orEmpty()
    private var name by mutableStateOf(x.name)
    private var count by mutableIntStateOf(x.count)
    private var kind by mutableStateOf(Backpack.kindOf(system, x))
    private var note by mutableStateOf(x.note.orEmpty())
    private var weight by mutableStateOf(num(x.weight))
    private var capacity by mutableStateOf(num(x.capacity))
    private var container by mutableStateOf(x.container)

    private suspend fun run(m: ItemMsg) {
        s.act(m)
        app.close(this)
    }

    private fun read(raw: String, what: String): Double? {
        val t = raw.trim()
        if (t.isEmpty()) return null
        return t.toDoubleOrNull()?.takeIf { it in 0.0..9999.0 } ?: throw CocException("${what}应为 0–9999 的数字")
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item("info") {
            Panel {
                Muted(listOf("共 ${x.count} 件", bagMeta(system, x, s.items.count { it.inside == x.id })).filter { it.isNotEmpty() }.joinToString(" · "))
                x.note?.let { Story(it) }
                if (x.count > 1) {
                    NumBox("操作数量", n, range = 1..x.count) { n = it }
                    Muted("转交、放入公共物品、丢弃和存放时使用这个数量")
                }
                Buttons {
                    if (s.stash != null) Btn(if (Backpack.kindOf(system, x) == BagKind.Consumable) "使用一份" else "使用", Look.Primary) { run(ItemMsg("use", x.id)) }
                    Btn(if (x.equipped) "收起" else "装备") { run(ItemMsg(if (x.equipped) "unequip" else "equip", x.id)) }
                    if (s.stash != null) Btn("放入公共物品") { run(ItemMsg("stash", x.id, n)) }
                    Btn("丢弃", Look.Danger) {
                        val inner = x.container && s.items.any { it.inside == x.id }
                        if (app.confirm("丢弃 ${Backpack.format(x.copy(count = n))}？", if (inner) "容器里的东西也会一起丢掉。" else "", "丢弃", true)) run(ItemMsg("drop", x.id, n))
                    }
                }
            }
        }
        if (s.mates.isNotEmpty()) item("give") {
            Panel("转交给队友") {
                Pick("转交给", s.mates.map { it.id to it.displayName }, to) { to = it }
                CheckRow("只让双方知道", secret) { secret = it }
                Btn("转交", Look.Primary) { run(ItemMsg("give", x.id, n, to, secret = secret)) }
            }
        }
        if (!x.container && boxes.isNotEmpty()) item("store") {
            Panel("存放位置") {
                Pick("放在哪里", listOf("" to "不放进容器") + boxes.map { it.id to it.name }, box) { box = it }
                Btn("移动") { run(ItemMsg("store", x.id, n, container = box)) }
            }
        }
        item("edit") {
            Panel("编辑物品") {
                if (s.canEdit) {
                    Field("名称", name) { name = it }
                    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Text("数量")
                        NumBox("数量", count, range = 1..Backpack.MAX_COUNT) { count = it }
                    }
                }
                Pick("分类", bagKinds.map { it.first.name to it.second }, kind.name) { kind = BagKind.valueOf(it) }
                val guess = Backpack.known(system, x.name)?.weight
                Field("单件重量（${Backpack.unit(system)}）", weight, hint = if (guess == null) "留空不计" else "留空按 ${Backpack.number(guess)} 计", max = 8, keyboard = KeyboardType.Decimal) { weight = it }
                Field("说明", note, placeholder = "来历、效果或剩余次数", max = 500, lines = 3) { note = it }
                CheckRow("可以装别的东西（容器）", container) { container = it }
                if (container) Field("容器容量（${Backpack.unit(system)}）", capacity, hint = "留空表示不限", max = 8, keyboard = KeyboardType.Decimal) { capacity = it }
                Btn("保存修改", Look.Primary, Icons.Save) {
                    // 分类没有手动改过时继续由物品表决定
                    val k = if (kind == Backpack.kindOf(system, x)) x.kind else kind
                    if (name.isBlank()) throw CocException("请填写物品名称")
                    run(ItemMsg("edit", x.id, detail = x.copy(name = name.trim(), count = count, kind = k, note = note.trim().ifEmpty { null }, weight = read(weight, "重量"), capacity = read(capacity, "容量"), container = container)))
                }
            }
        }
    }
}

/** 跑团页的“背包”栏。 */
class BagPanel(private val page: PlayScreen) {
    var seat by mutableStateOf("")
    private val bag = BagView(page)

    @Composable
    fun View() {
        val state = page.view.state
        val host = page.host
        val all = state.seats.filter { it.character != null && (host != null || it.id in page.t.mine) }.sortedBy { if (it.id in page.t.mine) 0 else 1 }
        val s = all.find { it.id == seat } ?: all.firstOrNull()
        Pane {
            if (s == null) {
                item("none") { Muted("没有可以查看的背包。") }
                if (state.stash.isNotEmpty()) item("public") { Text("全队公共物品：${Backpack.names(state.stash)}") }
                return@Pane
            }
            if (all.size > 1) item("who") { Pick("谁的背包", all.map { it.id to it.displayName }, s.id) { seat = it } }
            val st = state.status.getValue(s.id)
            bag.show(this, BagSource(s.character!!, st, st.held, state.stash, state.investigators.filter { it.id != s.id }, host != null || s.id in page.t.mine, host != null) { page.t.item(s.id, it) })
        }
    }
}

/** 角色页只留一行摘要，细节在“背包”栏。 */
@Composable
internal fun BagLine(c: Character, st: Status, open: () -> Unit) = Tile {
    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Strong("物品")
            Muted("${if (st.items.isEmpty()) "没有物品" else "${st.items.size} 种"}${if (Backpack.load(c, st.held).over) "，已超重" else ""}")
        }
        PlainBtn("打开背包", onClick = open)
    }
}

/** 角色卡的背包页，改动立即保存。 */
class CardBagScreen(app: AppModel, private var card: Character, private val onSaved: (Character) -> Unit) : Screen(app) {
    override val title = "背包"
    override val subtitle = card.name
    private var now by mutableStateOf(card)
    private var limit by mutableStateOf(card.carryMax?.let(Backpack::number).orEmpty())
    private val bag = BagView(this)

    private suspend fun save(c: Character) {
        io { store.save(c) }
        card = c
        now = c
        onSaved(c)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 10.dp) {
        item("limit") {
            Panel("负重上限") {
                val auto = Backpack.load(now.copy(carryMax = null), emptyList()).limit
                Field("上限（${Backpack.unit(now.system)}）", limit, hint = if (auto == null) "留空表示不限" else "留空按力量计算：${Backpack.number(auto)}", max = 8, keyboard = KeyboardType.Decimal) { limit = it }
                Btn("保存上限") {
                    val t = limit.trim()
                    val v = if (t.isEmpty()) null else t.toDoubleOrNull()?.takeIf { it in 0.0..99999.0 } ?: throw CocException("负重上限应为 0–99999 的数字")
                    save(card.copy(carryMax = v))
                    app.say("已保存")
                }
            }
        }
        bag.show(this, BagSource(now, null, now.held, null, emptyList(), true, true) { save(Actions.moveOnCard(card, it).validated()) })
    }
}
