package com.aicoc.core.engine

import com.aicoc.core.BagItem
import com.aicoc.core.BagKind
import com.aicoc.core.Backpack
import com.aicoc.core.Character
import com.aicoc.core.CocException
import com.aicoc.core.Dice
import com.aicoc.core.GameEvent
import com.aicoc.core.GameLog
import com.aicoc.core.Seat
import com.aicoc.core.StashEvent
import com.aicoc.core.Status
import com.aicoc.core.StatusEvent
import com.aicoc.core.StatusPatch
import com.aicoc.core.Visibility
import com.aicoc.core.net.ItemMsg

/** 物品的增减、转交和整理，各规则通用。 */
internal object ItemActions {
    /** 按物品名增减，返回新的补丁和说明。找不到要移除的物品时抛出。 */
    fun change(st: Status, set: StatusPatch, add: List<String>, del: List<String>): Pair<StatusPatch, List<String>> {
        if ((add + del).isEmpty()) return set to emptyList()
        val (rest, removed) = Backpack.remove(st.held, del)
        val notes = listOfNotNull(
            if (add.isEmpty()) null else "获得：${add.joinToString("、")}",
            if (removed.isEmpty()) null else "失去：${removed.joinToString("、")}",
        )
        return set.carrying(st, Backpack.add(rest, add)) to notes
    }

    /** 不在跑团时整理角色卡上的物品，规则与局内相同。 */
    suspend fun onCard(card: Character, m: ItemMsg): Character {
        val id = "card"
        val log = mutableListOf<GameEvent>()
        fun state() = GameLog.replay(listOf(Seat(id, card.name, character = card)), log)
        val ctx = ActionContext(::state, { log += it }, Dice.crypto, null, { "" }, { "" }, card.system)
        move(ctx, Args(m.toArgs(id)))
        val s = state().status.getValue(id)
        return card.copy(items = s.items, bag = s.bag)
    }

    /**
     * 使用、丢弃、转交、存取公共物品、装备和放进容器。
     * 全部在写入时按最新状态计算，几个人同时操作也不会多出或丢失物品。
     */
    suspend fun move(ctx: ActionContext, a: Args): String {
        val who = Actions.findSeat(ctx.state(), a.str(if (a.has("character")) "character" else "investigator"))
        val action = a.choice("action", "", "use", "drop", "give", "stash", "take", "equip", "unequip", "store", "add", "edit", "discard")
        val text = a.str("item")
        val count = a.optInt("count", 1, Backpack.MAX_COUNT)
        val to = if (action == "give") Actions.findSeat(ctx.state(), a.str("to")) else null
        if (to?.id == who.id) throw CocException("不能转交给自己")
        val secret = a.bool("secret")
        val box = a.str("container", "")
        val me = who.displayName
        var result = ""

        ctx.update { s ->
            val st = s.status[who.id] ?: throw CocException("${me}已经离场")
            val mine = st.held
            // 公共物品的清单人人看得到，分头时改动会让另一组知道这边的事
            if (s.split != null && (action == "stash" || action == "take" || action == "discard")) throw CocException("分头行动时不能动公共物品，会合后再整理")
            fun mine(list: List<BagItem>, note: String, vis: Visibility = Visibility.Public) = StatusEvent(who.id, StatusPatch().carrying(st, list), note, vis)
            when (action) {
                "use" -> {
                    val x = Backpack.find(mine, text)
                    if (Backpack.kindOf(ctx.system, x) != BagKind.Consumable) {
                        result = "${me}使用了${x.name}"
                        return@update listOf(StatusEvent(who.id, StatusPatch(), "使用 ${x.name}"))
                    }
                    val (rest, taken) = Backpack.take(mine, x.id, count ?: 1)
                    val left = x.count - taken[0].count
                    result = "${me}使用了${Backpack.names(taken)}，${if (left > 0) "还剩 $left" else "已经用完"}"
                    listOf(mine(rest, "使用 ${Backpack.names(taken)}（${if (left > 0) "剩 $left" else "已用完"}）"))
                }
                "drop" -> {
                    val (rest, taken) = Backpack.take(mine, Backpack.find(mine, text).id, count)
                    result = "${me}丢下了${Backpack.names(taken)}"
                    listOf(mine(rest, "丢弃 ${Backpack.names(taken)}"))
                }
                "give" -> {
                    val other = s.status[to!!.id] ?: throw CocException("${to.displayName}已经离场")
                    if (!s.together(who.id, to.id)) throw CocException("${to.displayName}不在这里，会合后才能转交")
                    val (rest, taken) = Backpack.take(mine, Backpack.find(mine, text).id, count)
                    val theirs = Backpack.put(other.held, taken)
                    val vis = if (secret) Visibility.Seats(listOf(who.id, to.id)) else Visibility.Public
                    result = "${me}把${Backpack.names(taken)}交给了${to.displayName}"
                    listOf(
                        mine(rest, "把 ${Backpack.names(taken)} 交给${to.displayName}", vis),
                        StatusEvent(to.id, StatusPatch().carrying(other, theirs), "", vis),
                    )
                }
                "stash" -> {
                    val (rest, taken) = Backpack.take(mine, Backpack.find(mine, text).id, count)
                    result = "${me}把${Backpack.names(taken)}放进了公共物品"
                    listOf(mine(rest, ""), StashEvent(Backpack.put(s.stash, taken), "${me}放入 ${Backpack.names(taken)}"))
                }
                "take" -> {
                    val (rest, taken) = Backpack.take(s.stash, Backpack.find(s.stash, text).id, count)
                    result = "${me}从公共物品里取走了${Backpack.names(taken)}"
                    listOf(mine(Backpack.put(mine, taken), ""), StashEvent(rest, "${me}取走 ${Backpack.names(taken)}"))
                }
                "discard" -> {
                    val (rest, taken) = Backpack.take(s.stash, Backpack.find(s.stash, text).id, count)
                    result = "公共物品里的${Backpack.names(taken)}已移除"
                    listOf(StashEvent(rest, "移除 ${Backpack.names(taken)}"))
                }
                "equip", "unequip" -> {
                    val on = action == "equip"
                    val x = Backpack.find(mine, text)
                    result = "$me${if (on) "装备了" else "收起了"}${x.name}"
                    // 装备中的东西总是拿在外面
                    if (x.equipped == on) emptyList()
                    else listOf(mine(mine.map { if (it.id == x.id) it.copy(equipped = on, inside = if (on) null else it.inside) else it }, "${if (on) "装备" else "收起"} ${x.name}"))
                }
                "store" -> {
                    val x = Backpack.find(mine, text)
                    val into = if (box.isEmpty()) null else Backpack.find(mine, box)
                    result = if (into == null) "${me}取出了${x.name}" else "${me}把${x.name}放进了${into.name}"
                    listOf(mine(Backpack.store(ctx.system, mine, x.id, into?.id, count), ""))
                }
                "add" -> {
                    result = "${me}获得$text"
                    listOf(mine(Backpack.add(mine, listOf(if (count != null) "$text×$count" else text)), "获得：${if ((count ?: 1) > 1) "$text×$count" else text}"))
                }
                else -> {
                    val x = mine.find { it.id == text } ?: throw CocException("这件物品已经不在背包里了")
                    var next = x.copy(
                        name = a.str("name", x.name).trim(), count = count ?: x.count,
                        kind = BagKind.entries.find { it.name.equals(a.str("kind", x.kind.name), ignoreCase = true) } ?: throw CocException("没有这种物品分类"),
                        note = a.str("note", x.note.orEmpty()).trim().ifEmpty { null },
                        weight = a.number("weight", x.weight), capacity = a.number("capacity", x.capacity), container = a.bool("is_container", x.container),
                    )
                    if (next.container) next = next.copy(inside = null)
                    if (!Backpack.valid(next)) throw CocException("物品的名称、数量、重量或说明不合要求")
                    result = "已修改${next.name}"
                    val list = mine.map { if (it.id == x.id) next else if (!next.container && it.inside == x.id) it.copy(inside = null) else it }
                    val changed = x.name != next.name || x.count != next.count
                    listOf(mine(list, if (changed) "（手动修正）${Backpack.format(x)} 改为 ${Backpack.format(next)}" else ""))
                }
            }
        }
        return result
    }
}
