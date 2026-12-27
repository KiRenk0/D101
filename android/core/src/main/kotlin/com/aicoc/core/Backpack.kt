package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlin.math.floor

@Serializable
enum class BagKind {
    @SerialName("other") Other,
    @SerialName("weapon") Weapon,
    @SerialName("armor") Armor,
    @SerialName("consumable") Consumable,
    @SerialName("tool") Tool,
    @SerialName("document") Document,
    @SerialName("valuable") Valuable,
}

/** 背包里的一件（或一叠）物品。 */
@Serializable
data class BagItem(
    /** 同一背包内唯一。由名称生成，如“绷带”“绷带#2” */
    val id: String = "",
    val name: String = "",
    val count: Int = 1,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val kind: BagKind = BagKind.Other,
    val note: String? = null,
    /** 单件重量；为空时按物品表估计 */
    val weight: Double? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val equipped: Boolean = false,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val container: Boolean = false,
    /** 容器能装的重量；为空表示不限 */
    val capacity: Double? = null,
    /** 所在容器的编号；容器本身不能再放进容器 */
    val inside: String? = null,
)

/** @param limit 负重上限；为空表示不限 */
@Serializable
data class BagLoad(val weight: Double, val limit: Double?, val unit: String, val over: Boolean)

/** 常见物品的分类与重量，只用来补全没有填写的内容。 */
@Serializable
data class GearInfo(val name: String, val kind: BagKind, val weight: Double? = null)

/**
 * 背包的全部计算。旧版只有一串文字（items），这里能从文字得到物品，也总能写回文字。
 * 只有文字表达不了的内容才另存 bag，因此旧存档的格式不变。
 */
object Backpack {
    const val MAX_ENTRIES = 100
    const val MAX_COUNT = 9999

    private val gear: Map<String, List<GearInfo>> by lazy { json.decodeFromString(GameData.text("items.json")) }
    private val gearExactDnd: Map<String, GearInfo> by lazy { gear["dnd5e"].orEmpty().associateBy { it.name } }
    private val gearExactCommon: Map<String, GearInfo> by lazy { gear["common"].orEmpty().associateBy { it.name } }
    private val stack = Regex("^(.*[^ \\t\\u3000])(?:[ \\t\\u3000]*×[ \\t\\u3000]*|[ \\t\\u3000]+[xX*][ \\t\\u3000]*)([1-9][0-9]{0,3})$")
    private val digits = Regex("[0-9.]+")

    // ---------- 文字与物品互换 ----------

    /** “绷带×3”读作 3 份绷带；没写数量时为空。 */
    fun parse(text: String): Pair<String, Int?> {
        val t = text.trim()
        val m = stack.find(t) ?: return t to null
        return if (digits.matches(m.groupValues[1])) t to null else m.groupValues[1] to m.groupValues[2].toInt()
    }

    fun format(x: BagItem): String = if (x.count == 1) x.name else "${x.name}×${x.count}"
    fun names(list: List<BagItem>): String = list.joinToString("、", transform = ::format)

    private fun unique(used: List<BagItem>, name: String): String {
        val ids = used.mapTo(HashSet()) { it.id }
        if (name !in ids) return name
        var n = 2
        while ("$name#$n" in ids) n++
        return "$name#$n"
    }

    /** 以文字为准，沿用 bag 里同名物品的详细信息。旧版软件只会改文字，靠这里对齐。 */
    fun of(items: List<String>, bag: List<BagItem>?): List<BagItem> {
        if (!bag.isNullOrEmpty() && bag.map(::format) == items) return bag
        val left = bag.orEmpty().toMutableList()
        // 先认出原有的物品，新物品的编号才不会与它们冲突
        val known = arrayOfNulls<BagItem>(items.size)
        for (i in items.indices) left.find { format(it) == items[i] }?.let {
            known[i] = it
            left.remove(it)
        }
        for (i in items.indices) {
            if (known[i] != null) continue
            val (name, count) = parse(items[i])
            val near = left.find { it.name == name } ?: continue
            known[i] = near.copy(count = count ?: 1)
            left.remove(near)
        }
        val result = ArrayList<BagItem>(items.size)
        val usedIds = HashSet<String>(items.size * 2)
        for (k in known) if (k != null) usedIds += k.id
        for (i in items.indices) {
            if (items[i].isBlank()) continue
            val existing = known[i]
            if (existing != null) result += existing
            else {
                val (name, count) = parse(items[i])
                var id = name
                if (!usedIds.add(id)) {
                    var n = 2
                    while (!usedIds.add("$name#$n")) n++
                    id = "$name#$n"
                }
                result += BagItem(id, name, count ?: 1)
            }
        }
        return tidy(result)
    }

    /** 写回存档格式。文字足以还原时不另存 bag。 */
    fun write(list: List<BagItem>): Pair<List<String>, List<BagItem>?> {
        val items = list.map(::format)
        return items to if (of(items, null) == list) null else list
    }

    /** 容器不在了，里面的东西就放回外面。 */
    private fun tidy(list: List<BagItem>): List<BagItem> {
        val boxes = list.filter { it.container }.mapTo(HashSet()) { it.id }
        return list.map { if (it.inside != null && (it.container || it.inside !in boxes)) it.copy(inside = null) else it }
    }

    // ---------- 增减 ----------

    fun find(list: List<BagItem>, text: String): BagItem {
        val t = text.trim()
        val name = parse(t).first
        (list.find { it.id == t } ?: list.find { format(it) == t } ?: list.find { it.name == name })?.let { return it }
        val near = if (name.isEmpty()) emptyList() else list.filter { name in it.name || it.name in name }
        return near.singleOrNull() ?: throw CocException("没有“$t”。现有物品：${names(list).ifEmpty { "无" }}")
    }

    /** 取出若干件，返回剩下的和取出的。整件取走容器时连同里面的东西一起取走。 */
    fun take(list: List<BagItem>, id: String, count: Int? = null): Pair<List<BagItem>, List<BagItem>> {
        val item = list.first { it.id == id }
        val n = count ?: item.count
        if (n < 1) throw CocException("数量至少为 1")
        if (n > item.count) throw CocException("${item.name}只有 ${item.count} 件")
        val taken = item.copy(count = n, inside = null, equipped = false)
        if (n < item.count) return list.map { if (it.id == id) it.copy(count = item.count - n) else it } to listOf(taken)
        val inner = if (item.container) list.filter { it.inside == id } else emptyList()
        return list.filter { it.id != id && it !in inner } to listOf(taken) + inner
    }

    private fun stacks(a: BagItem, b: BagItem) = !a.container && !b.container && a.copy(id = "", count = 1) == b.copy(id = "", count = 1)

    /** 放入物品：能叠放的合成一叠，编号重复时另起一个。 */
    fun put(list: List<BagItem>, added: List<BagItem>): List<BagItem> {
        val result = pack(list, added)
        result.find { it.count > MAX_COUNT }?.let { throw CocException("${it.name}最多放 $MAX_COUNT 件") }
        if (result.size > MAX_ENTRIES) throw CocException("物品最多 $MAX_ENTRIES 种，请先整理")
        return result
    }

    /** @param split 一叠放不下时另起一叠，不超过单叠上限 */
    private fun pack(list: List<BagItem>, added: List<BagItem>, split: Boolean = false): List<BagItem> {
        val result = list.toMutableList()
        val renamed = HashMap<String, String>()
        for (raw in added) {
            val x = if (raw.inside == null) raw else raw.copy(inside = renamed[raw.inside] ?: raw.inside)
            val i = result.indexOfFirst { stacks(x, it) && !(split && it.count + x.count > MAX_COUNT) }
            if (i >= 0) {
                result[i] = result[i].copy(count = result[i].count + x.count)
                continue
            }
            val id = if (x.id.isEmpty() || result.any { it.id == x.id }) unique(result, x.name) else x.id
            renamed[x.id] = id
            result += x.copy(id = id)
        }
        return result
    }

    fun add(list: List<BagItem>, texts: List<String>): List<BagItem> {
        var result = list
        for (t in texts) {
            if (t.isBlank()) continue
            val (name, count) = parse(t)
            if (name.length > 200) throw CocException("物品名称不能超过 200 字")
            val n = count ?: 1
            // 已有同名物品时加在它上面，说明和重量随之沿用
            val i = result.indexOfFirst { it.name == name && !it.container && !it.equipped }
            result = if (i >= 0 && result[i].count + n <= MAX_COUNT) result.mapIndexed { k, x -> if (k == i) x.copy(count = x.count + n) else x }
            else put(result, listOf(BagItem(name = name, count = n)))
        }
        return result
    }

    /** 没写数量时移除全部同名物品，与旧版一致。返回剩下的和移除了什么。 */
    fun remove(list: List<BagItem>, texts: List<String>): Pair<List<BagItem>, List<String>> {
        var result = list
        val removed = mutableListOf<String>()
        for (t in texts) {
            if (t.isBlank()) continue
            val found = find(result, t)
            val has = result.filter { it.name == found.name }.sumOf { it.count }
            var left = parse(t).second ?: has
            if (left > has) throw CocException("${found.name}只有 $has 件")
            removed += format(found.copy(count = left))
            while (left > 0) {
                val x = result.first { it.name == found.name }
                val by = minOf(left, x.count)
                val (rest, taken) = take(result, x.id, by)
                result = rest
                removed += taken.drop(1).map(::format)
                left -= by
            }
        }
        return result to removed
    }

    /** 放进容器；box 为空表示取出来。 */
    fun store(system: RuleSystem, list: List<BagItem>, id: String, box: String?, count: Int? = null): List<BagItem> {
        val item = list.first { it.id == id }
        if (item.inside == box) return list
        if (box != null) {
            val into = list.find { it.id == box }?.takeIf { it.container } ?: throw CocException("只能放进容器")
            if (item.container) throw CocException("容器不能放进另一个容器")
            into.capacity?.let { max ->
                val load = round((list.filter { it.inside == box } + item.copy(count = count ?: item.count)).sumOf { weightOf(system, it) * it.count })
                if (load > max) throw CocException("${into.name}装不下，最多 ${number(max)} ${unit(system)}")
            }
        }
        val (rest, taken) = take(list, id, count)
        return put(rest, listOf(taken[0].copy(inside = box)))
    }

    // ---------- 重量与分类 ----------

    private fun round(v: Double) = floor(v * 100 + 0.5) / 100
    fun number(v: Double): String = java.math.BigDecimal.valueOf(round(v)).stripTrailingZeros().let { if (it.signum() == 0) "0" else it.toPlainString() }
    fun unit(s: RuleSystem): String = if (s == RuleSystem.Dnd5e) "磅" else "千克"

    /** 物品表里名称相同的一项；没有时取名称包含的最长一项。 */
    fun known(system: RuleSystem, name: String): GearInfo? {
        val exact = if (system == RuleSystem.Dnd5e) gearExactDnd else gearExactCommon
        exact[name]?.let { return it }
        var best: GearInfo? = null
        for (g in gear[if (system == RuleSystem.Dnd5e) "dnd5e" else "common"].orEmpty()) {
            if (g.name in name && g.name.length > (best?.name?.length ?: 0)) best = g
        }
        return best
    }

    fun kindOf(system: RuleSystem, x: BagItem): BagKind = if (x.kind != BagKind.Other) x.kind else known(system, x.name)?.kind ?: BagKind.Other
    fun weightOf(system: RuleSystem, x: BagItem): Double = x.weight ?: known(system, x.name)?.weight ?: 0.0

    /** 总重与上限。角色卡武器栏里的武器按名称计入；只有 D&D 自带上限，其他规则由用户填写。 */
    fun load(c: Character, list: List<BagItem>): BagLoad {
        val total = round(list.sumOf { weightOf(c.system, it) * it.count } + c.weapons.sumOf { known(c.system, it.name)?.weight ?: 0.0 })
        val limit = c.carryMax ?: if (c.system == RuleSystem.Dnd5e) c.rpg?.stats?.get("力量")?.let { it * 15.0 } else null
        return BagLoad(total, limit, unit(c.system), limit != null && total > limit)
    }

    /** 给模型看的一行：装备中的和容器里的都写明。 */
    fun describe(list: List<BagItem>): String = list.filter { it.inside == null }.joinToString("、") { x ->
        val inner = if (x.container) names(list.filter { it.inside == x.id }) else ""
        "${format(x)}${if (x.equipped) "（装备中）" else ""}${if (inner.isEmpty()) "" else "〔内有 $inner〕"}"
    }

    // ---------- 结团 ----------

    /** 把 before 到 now 的变化加到 latest 上。数量按名称合计，说明等只在 latest 没改过时更新。 */
    fun merge(latest: List<BagItem>, before: List<BagItem>, now: List<BagItem>): List<BagItem> {
        if (latest == before) return now
        fun sum(list: List<BagItem>, name: String) = list.filter { it.name == name }.sumOf { it.count }
        var result = latest.toMutableList()
        for (name in (before + now).map { it.name }.distinct()) {
            val delta = sum(now, name) - sum(before, name)
            var left = -delta
            while (left > 0) {
                val i = result.indexOfFirst { it.name == name }
                if (i < 0) break
                val x = result[i]
                val by = minOf(left, x.count)
                // 只去掉它本身，容器里的东西由各自的变化决定
                if (by == x.count) result.removeAt(i) else result[i] = x.copy(count = x.count - by)
                left -= by
            }
            // 结团不受上限限制，免得丢东西
            if (delta > 0) result = pack(result, listOf(now.first { it.name == name }.copy(count = delta, inside = null, equipped = false)), true).toMutableList()
        }
        for (n in now) {
            val b = before.find { it.id == n.id && it.name == n.name } ?: continue
            if (n.copy(count = b.count) == b) continue
            val i = result.indexOfFirst { it.id == n.id && it.copy(count = b.count) == b }
            if (i >= 0) result[i] = n.copy(count = result[i].count)
        }
        return tidy(result)
    }

    // ---------- 校验 ----------

    /** 来自文件或网络的背包必须先过这里。 */
    fun valid(list: List<BagItem>): Boolean = list.size <= MAX_ENTRIES && list.map { it.id }.distinct().size == list.size && list.all(::valid)
    fun valid(x: BagItem): Boolean = x.id.length in 1..210 && x.name.isNotBlank() && x.name.length <= 200 && x.count in 1..MAX_COUNT && (x.note?.length ?: 0) <= 500 &&
        (x.weight == null || x.weight in 0.0..9999.0) && (x.capacity == null || x.capacity in 0.0..9999.0) && (x.inside?.length ?: 0) <= 210
}
