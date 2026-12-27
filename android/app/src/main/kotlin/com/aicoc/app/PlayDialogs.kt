package com.aicoc.app

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import com.aicoc.core.CocException
import com.aicoc.core.Control
import com.aicoc.core.HandoutEvent
import com.aicoc.core.LifeState
import com.aicoc.core.Pace
import com.aicoc.core.RpgRules
import com.aicoc.core.RpgState
import com.aicoc.core.RuleSystem
import com.aicoc.core.Sanity
import com.aicoc.core.Seat
import com.aicoc.core.Visibility
import com.aicoc.core.data.Game
import com.aicoc.core.engine.Book
import com.aicoc.core.engine.BookRole
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.launch

// ---------- 手动修正数值 ----------

class CorrectStatusScreen(app: AppModel, private val host: HostTable, private val seatId: String) : Screen(app) {
    private val seat = host.session.state.seat(seatId) ?: throw CocException("找不到这个座位")
    private val c = seat.character!!
    private val before = host.session.state.status.getValue(seat.id)
    private val coc = c.rpg == null
    private val cp = c.system == RuleSystem.Cpred

    override val title = "修正 ${seat.displayName} 的数值"

    private var hp by mutableIntStateOf(before.hp)
    private var mp by mutableIntStateOf(before.mp)
    private var san by mutableIntStateOf(before.san)
    private var luck by mutableIntStateOf(before.luck)
    private var major by mutableStateOf(before.majorWound)
    private var life by mutableStateOf(before.life)
    private var sanity by mutableStateOf(before.sanity)
    private var tempHp by mutableIntStateOf(before.rpg?.tempHp ?: 0)
    private var armor by mutableIntStateOf(if (cp) RpgRules.armorOf(c, before) else 0)
    private var headArmor by mutableIntStateOf(if (cp) RpgRules.armorOf(c, before, true) else 0)
    private val res = mutableStateMapOf<String, Int>().apply {
        c.rpg?.resources?.forEach { def -> put(def.name, before.rpg?.resources?.get(def.name) ?: def.cur) }
    }
    private var conditions by mutableStateOf(before.conditions.joinToString("、") { x ->
        val r = before.conditionRounds?.get(x) ?: 0
        if (r > 0) "$x:$r" else x
    })
    private var items by mutableStateOf(before.items.joinToString("、"))
    private var reason by mutableStateOf("")

    private fun splitList(raw: String) = raw.split(',', '，', '、', '\n').map { it.trim() }.filter { it.isNotEmpty() }

    @Composable
    override fun Actions(row: RowScope) = Btn("保存", Look.Primary, Icons.Save) {
        val nextRpg = c.rpg?.let { r ->
            (before.rpg ?: RpgState()).copy(
                tempHp = tempHp,
                armorLost = if (cp) (r.armor - armor).coerceIn(0, maxOf(0, r.armor)) else before.rpg?.armorLost ?: 0,
                headArmorLost = if (cp) (r.headArmor - headArmor).coerceIn(0, maxOf(0, r.headArmor)) else before.rpg?.headArmorLost ?: 0,
                resources = LinkedHashMap(res),
            )
        }
        val parsedConds = mutableListOf<String>()
        val parsedRounds = LinkedHashMap<String, Int>()
        for (raw in splitList(conditions)) {
            val (cn, cr) = com.aicoc.core.Rules.parseCondition(raw)
            if (cn.isEmpty()) continue
            if (cn !in parsedConds) parsedConds += cn
            if (cr != null && cr > 0) parsedRounds[cn] = cr
            else if (':' !in raw && '：' !in raw && '轮' !in raw) before.conditionRounds?.get(cn)?.let { parsedRounds[cn] = it }
        }
        val target = before.copy(
            hp = hp, mp = mp, san = san, luck = luck, majorWound = major, life = life, sanity = sanity,
            conditions = parsedConds, conditionRounds = parsedRounds.ifEmpty { null }, items = splitList(items), rpg = nextRpg,
        )
        host.session.correctStatus(seat.id, target, reason)
        app.say("已修正")
        app.close(this@CorrectStatusScreen)
    }

    @Composable
    private fun NumRow(label: String, value: Int, range: IntRange, onChange: (Int) -> Unit) = Row(
        Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f))
        NumBox(label, value, Modifier.width(88.dp), range, onChange)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 12.dp) {
        item("hint") { Muted("记录里会注明这是手动修正，不会自动触发重伤或昏迷检定。") }
        item("nums") {
            Panel("数值") {
                NumRow("生命（上限 ${c.derived.hpMax}）", hp, 0..999) { hp = it }
                if (coc) {
                    NumRow("理智（上限 ${c.sanMax}）", san, 0..99) { san = it }
                    NumRow("魔法（上限 ${c.derived.mpMax}）", mp, 0..999) { mp = it }
                    NumRow("幸运", luck, 0..99) { luck = it }
                } else if (cp) {
                    val rpg = c.rpg!!
                    NumRow("幸运", luck, 0..99) { luck = it }
                    NumRow("躯干护甲（上限 ${rpg.armor}）", armor, 0..maxOf(0, rpg.armor)) { armor = it }
                    NumRow("头部护甲（上限 ${rpg.headArmor}）", headArmor, 0..maxOf(0, rpg.headArmor)) { headArmor = it }
                } else if (c.system == RuleSystem.Dnd5e) {
                    NumRow("临时生命", tempHp, 0..999) { tempHp = it }
                }
                c.rpg?.resources?.forEach { def ->
                    NumRow("${def.name}（上限 ${def.max}）", res[def.name] ?: def.cur, 0..maxOf(0, def.max)) { res[def.name] = it }
                }
            }
        }
        item("state") {
            Panel("状态与物品") {
                Pick("存活状态", listOf("Ok" to "正常", "Unconscious" to "昏迷", "Dying" to "濒死", "Dead" to "死亡"), life.name) { life = LifeState.valueOf(it) }
                if (coc) Pick("神智状态", listOf("Ok" to "正常", "Temporary" to "临时疯狂", "Indefinite" to "不定期疯狂", "Permanent" to "永久疯狂"), sanity.name) { sanity = Sanity.valueOf(it) }
                if (coc || cp) CheckRow("重伤", major, Modifier.fillMaxWidth()) { major = it }
                Field("异常状态", conditions, placeholder = "用逗号分隔；限时可写 名称:轮数，如 中毒:3", max = 400) { conditions = it }
                Field("携带物品", items, placeholder = "用逗号分隔，留空为无", max = 1000, lines = 2) { items = it }
                Field("备注（可选）", reason, placeholder = "例如：AI 少算了治疗", max = 200) { reason = it }
            }
        }
    }
}

// ---------- 本局设置 ----------

class GameSettingsScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "本局设置"
    private val g = host.game
    private val allBooks by stored { s -> s.books().map { it.copy(text = "", entries = emptyList()) } }
    private val allCampaigns by stored { it.campaigns() }
    private val profiles by stored { it.profiles() }

    private var name by mutableStateOf(g.title)
    private var module by mutableStateOf(g.moduleId.orEmpty())
    private var campaignId by mutableStateOf(g.campaignId.orEmpty())
    private var house by mutableStateOf(g.house)
    private var lines by mutableStateOf(g.lines.orEmpty())
    private var veils by mutableStateOf(g.veils.orEmpty())
    private var pace by mutableStateOf(g.pace ?: Pace())
    private var guestIdeas by mutableIntStateOf(g.guestIdeas ?: Game.DEFAULT_GUEST_IDEAS)
    private val selected = mutableStateListOf<String>().apply { addAll(g.bookIds) }
    private val models = mutableStateMapOf<String, String>().apply { putAll(g.models) }

    @Composable
    override fun Actions(row: RowScope) = Btn("保存", Look.Primary, Icons.Save) {
        host.updateGame(g.copy(title = name, moduleId = module.ifEmpty { null }, campaignId = campaignId.ifEmpty { null }, bookIds = selected.toList(), models = LinkedHashMap(models), house = house, tableIds = host.game.tableIds, lines = lines, veils = veils, pace = pace, guestIdeas = guestIdeas))
        app.say("本局设置已保存，下一轮起生效")
        app.close(this@GameSettingsScreen)
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val books = (allBooks ?: return).filter { it.system == null || it.system == g.system }
        val camps = allCampaigns.orEmpty().filter { it.system == g.system }
        val profs = profiles.orEmpty()
        val modelOpts = listOf("" to "按设置") + profs.map { it.id to it.name }
        Body(pad, 12.dp) {
            item("hint") { Muted("修改后从下一轮开始生效，不会改动已经发生的记录。") }
            item("basic") {
                Panel("名称与模型") {
                    Field("存档名称", name, max = 60) { name = it }
                    if (profs.isNotEmpty()) {
                        for ((role, label) in listOf("kp" to "KP 模型", "player" to "AI 队友模型", "summary" to "摘要模型", "vision" to "读图模型", "fallback" to "备用模型")) {
                            Pick(label, modelOpts, models[role].orEmpty()) { v -> if (v.isEmpty()) models.remove(role) else models[role] = v }
                        }
                    }
                }
            }
            item("books") {
                Panel("模组与资料") {
                    Pick("模组", listOf("" to "无") + books.filter { it.role == BookRole.Module }.map { it.id to it.title }, module) { module = it }
                    Pick("所属战役", listOf("" to "无") + camps.map { it.id to it.title }, campaignId) { campaignId = it }
                    Choose("规则书", books.filter { it.role == BookRole.Rules })
                    Choose("故事书", books.filter { it.role == BookRole.Story })
                    Field("给 AI 的额外要求", house, max = 4000, lines = 4) { house = it }
                }
            }
            item("pace") {
                Panel("节奏") {
                    Pacing(pace) { pace = it }
                    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("每名加入者可用几次行动灵感")
                            Muted("用你的模型接口，每次开桌重新计算；0 为不开放")
                        }
                        NumBox("加入者的行动灵感次数", guestIdeas, Modifier.width(88.dp), 0..999) { guestIdeas = it }
                    }
                }
            }
            item("limits") {
                Panel("安全边界") {
                    Muted("AI 主持和 AI 队友都会遵守。")
                    Limits(lines, { lines = it }, veils) { veils = it }
                }
            }
        }
    }

    @Composable
    private fun Choose(label: String, of: List<Book>) {
        if (of.isNotEmpty()) {
            Strong(label)
            for (b in of) CheckRow(b.title, b.id in selected, Modifier.fillMaxWidth()) { if (it) { if (b.id !in selected) selected += b.id } else selected -= b.id }
        }
    }
}

// ---------- 前情摘要 ----------

class SummaryScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "前情摘要"
    private val cur = host.session.state.summary
    private var text by mutableStateOf(cur?.text.orEmpty())

    @Composable
    override fun Actions(row: RowScope) = Btn("保存", Look.Primary, Icons.Save) {
        host.session.setSummary(text)
        app.say("前情摘要已保存")
        app.close(this@SummaryScreen)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 12.dp) {
        item("hint") {
            Muted(if ((cur?.upToSeq ?: 0) > 0) "已压缩到第 ${cur!!.upToSeq} 条记录。修改后仅 KP 可见，下一轮 AI 将使用新的摘要。" else "当前还没有自动生成前情摘要，也可以手动补充。")
        }
        item("box") { Field("摘要内容", text, placeholder = "还没有生成前情摘要，可以在这里手动编写。", max = 20000, lines = 12, story = true) { text = it } }
    }
}

// ---------- 添加 / 换卡座位 ----------

class AddSeatScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "添加座位"
    private val allCards by stored { it.characters() }
    private var control by mutableStateOf(Control.Ai)
    private var cardId by mutableStateOf("")
    private var name by mutableStateOf("")

    @Composable
    override fun Content(pad: PaddingValues) {
        val cards = (allCards ?: return).filter { it.system == host.game.system }
        Body(pad, 12.dp) {
            item {
                Panel {
                    Segments(listOf("Ai" to "AI", "Local" to "本机玩家"), control.name) { control = Control.valueOf(it) }
                    Pick("角色卡", listOf("" to "请选择") + cards.map { it.id to if (it.occupation.isEmpty()) it.name else "${it.name}（${it.occupation}）" }, cardId) { cardId = it }
                    Field("玩家称呼（可选）", name, max = 40) { name = it }
                    Btn("添加", Look.Primary, Icons.Add, Modifier.fillMaxWidth()) {
                        host.addSeat(control, name, cards.find { it.id == cardId })
                        app.close(this@AddSeatScreen)
                    }
                }
            }
        }
    }
}

class EditSeatCardScreen(app: AppModel, private val host: HostTable, private val seat: Seat) : Screen(app) {
    override val title = "为 ${seat.displayName} 更换角色卡"
    private val allCards by stored { it.characters() }
    private var cardId by mutableStateOf(seat.character?.id.orEmpty())

    @Composable
    override fun Content(pad: PaddingValues) {
        val cards = (allCards ?: return).filter { it.system == host.game.system }
        Body(pad, 12.dp) {
            item {
                Panel {
                    if (seat.character != null) Muted("换卡后新角色会按新卡的初始状态入场。如需保留旧角色本局的变化，请先在“结团”里结算。")
                    Pick("角色卡", listOf("" to "请选择") + cards.map { it.id to if (it.occupation.isEmpty()) it.name else "${it.name}（${it.occupation}）" }, cardId) { cardId = it }
                    Btn("确定", Look.Primary, Icons.Save, Modifier.fillMaxWidth()) {
                        val card = cards.find { it.id == cardId } ?: throw CocException("请先选择角色卡")
                        host.updateSeat(seat.id, seat.control, seat.name, card)
                        app.say("已更换角色卡")
                        app.close(this@EditSeatCardScreen)
                    }
                }
            }
        }
    }
}

// ---------- 用量统计 ----------

class UsageScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "用量统计"
    private var tick by mutableIntStateOf(0)

    @Composable
    override fun Content(pad: PaddingValues) {
        val u = remember(tick) { host.usage }
        val tot = u.totalTokens
        val hitRate = if (tot.input > 0) "${(tot.cacheRead * 100.0 / tot.input).toInt()}%" else "—"
        Body(pad, 12.dp) {
            item("summary") {
                Panel("本局累计") {
                    Grid(
                        listOf(
                            Triple("输入 token", "%,d".format(tot.input), null),
                            Triple("缓存命中", "%,d".format(tot.cacheRead), "命中率 $hitRate"),
                            Triple("输出 token", "%,d".format(tot.output), null),
                            Triple("估算费用", com.aicoc.core.play.GameUsage.formatCosts(u.totalCosts), null),
                        ),
                        120.dp,
                    ) { (label, value, foot) -> StatBox(label, foot) { BigNum(value) } }
                    if (tot.cacheWrite > 0) Muted("缓存写入：%,d token".format(tot.cacheWrite))
                    Muted("金额按接口设置中填写的每百万 token 单价估算，未填单价时只统计 token 数。")
                    if (!tot.empty) Btn("清零统计", Look.Danger) {
                        if (!app.confirm("清零本局用量统计？", "不会影响存档进度。", "清零", true)) return@Btn
                        host.clearUsage()
                        tick++
                    }
                }
            }
            if (u.turns.isEmpty()) item("empty") { Muted("本局还没有记录到 token 用量。") }
            else {
                item("head") { Strong("最近记录（共 ${u.turns.size} 条）") }
                for (turn in u.turns.asReversed().take(50)) {
                    item("t-${turn.ts}-${turn.profileName}-${turn.tokens.input}-${turn.tokens.output}") {
                        val role = when (turn.role) {
                            "kp" -> "KP"
                            "player" -> "队友"
                            "summary" -> "摘要"
                            "vision" -> "读图"
                            else -> turn.role
                        }
                        val cache = if (turn.tokens.cacheRead > 0) "（缓存 %,d）".format(turn.tokens.cacheRead) else ""
                        val cost = turn.cost?.let { com.aicoc.core.play.GameUsage.formatCost(it, turn.currency) } ?: "—"
                        Tile {
                            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                                androidx.compose.foundation.layout.Column(Modifier.weight(1f)) {
                                    Strong("$role · ${turn.profileName}")
                                    Muted(turn.model)
                                }
                                Text("入 %,d%s\n出 %,d　%s".format(turn.tokens.input, cache, turn.tokens.output, cost))
                            }
                        }
                    }
                }
            }
        }
    }
}

// ---------- 上次讲到 ----------

class RecapScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "上次讲到"
    private var text by mutableStateOf("")
    private var loading by mutableStateOf(true)

    private fun refresh(force: Boolean) = task {
        loading = true
        try {
            text = host.generateRecap(force)
        } finally {
            loading = false
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        LaunchedEffect(Unit) { refresh(false) }
        Body(pad, 12.dp) {
            item("hint") { Muted("仅基于玩家已亲身经历的可见记录生成，不包含 KP 摘要、模组内幕或隐藏信息。") }
            item("body") {
                Panel {
                    if (loading) Loading("正在整理玩家视角的回顾…")
                    else Rich(text)
                }
            }
            item("refresh") {
                Btn("重新生成", icon = Icons.Refresh, enabled = !loading) { refresh(true) }
            }
        }
    }
}

// ---------- 图片手书 ----------

class SendHandoutScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "发放图片手书"
    private var name by mutableStateOf("")
    private var caption by mutableStateOf("")
    private var to by mutableStateOf("public")
    private var image by mutableStateOf("")

    @Composable
    override fun Actions(row: RowScope) = Btn("发放", Look.Primary, Icons.Send) {
        if (image.isEmpty()) throw CocException("请先选择一张图片")
        val vis = when (to) {
            "public" -> Visibility.Public
            "kp" -> Visibility.Kp
            else -> Visibility.Seats(listOf(to))
        }
        host.session.sendHandout(name, caption, image, vis)
        app.say("手书已发放")
        app.close(this@SendHandoutScreen)
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val pcs = host.session.state.investigators
        val bmp = remember(image) { if (image.isEmpty()) null else decodeAvatar(image)?.asImageBitmap() }
        Body(pad, 12.dp) {
            item("pick") {
                Panel {
                    Btn("选择图片", icon = Icons.Image) {
                        val picked = app.pickFiles(multiple = false, mime = "image/*").firstOrNull() ?: return@Btn
                        image = io { makeHandout(picked.data) }
                        if (name.isEmpty()) name = picked.name.substringBeforeLast('.')
                    }
                    if (bmp != null) Image(bmp, name, Modifier.fillMaxWidth().heightIn(max = 260.dp), contentScale = ContentScale.Fit)
                    else Muted("支持 PNG / JPG / WebP，自动缩放至长边 1600px。")
                }
            }
            item("meta") {
                Panel {
                    Field("手书标题", name, placeholder = "例如：旧收条、老水闸草图", max = 80) { name = it }
                    Field("说明文字（可选）", caption, placeholder = "给玩家的提示", max = 1000, lines = 3) { caption = it }
                    Pick("发给谁", listOf("public" to "所有人", "kp" to "仅自己") + pcs.map { it.id to "只给 ${it.displayName}" }, to) { to = it }
                }
            }
        }
    }
}

class HandoutViewScreen(app: AppModel, private val h: HandoutEvent) : Screen(app) {
    override val title = h.title

    @Composable
    override fun Content(pad: PaddingValues) {
        val bmp = remember(h.image) { decodeAvatar(h.image)?.asImageBitmap() }
        Body(pad, 12.dp) {
            if (bmp != null) item("img") {
                Image(bmp, h.title, Modifier.fillMaxWidth().heightIn(max = 600.dp), contentScale = ContentScale.Fit)
            }
            if (h.caption.isNotEmpty()) item("cap") { Story(h.caption) }
        }
    }
}

// ---------- 手机当房主：局域网房间 ----------

class RoomScreen(app: AppModel, private val host: HostTable, private val roomScope: kotlinx.coroutines.CoroutineScope) : Screen(app) {
    override val title = "局域网房间"
    private var tick by mutableIntStateOf(0)
    private var port by mutableIntStateOf(38917)
    private var pickedIp by mutableStateOf("")
    private val addresses = com.aicoc.core.net.RoomServer.addresses()

    init {
        scope.launch { host.changes.collect { tick++ } }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val room = tick.let { host.room }
        val save = tick.let { host.roomSave }
        val joins = tick.let { host.joins.toList() }
        val remote = tick.let { host.session.state.seats.filter { it.control == Control.Remote } }
        Body(pad, 12.dp) {
            if (room == null || save == null) {
                item("open") {
                    Panel {
                        Text("同一 WiFi 或 Tailscale 网络里的手机和电脑可以加入。")
                        Muted("数据在网络里不加密，请只在信任的网络使用。房间开启期间会保持前台服务运行，避免切到后台后断开。")
                        Strong("端口")
                        NumBox("端口", port, Modifier.fillMaxWidth(), 1024..65535) { port = it }
                        Btn("打开房间", Look.Primary, Icons.Group, Modifier.fillMaxWidth()) {
                            host.openRoom(port, roomScope)
                            app.requestNotifyPermission?.invoke()
                        }
                    }
                }
                return@Body
            }
            val ip = pickedIp.ifEmpty { addresses.firstOrNull() ?: "127.0.0.1" }
            val link = com.aicoc.core.net.RoomLink(ip, host.roomPort, save.code).toString()
            item("qr") {
                Panel {
                    val bmp = remember(link) { makeQrBitmap(link)?.asImageBitmap() }
                    if (bmp != null) {
                        androidx.compose.foundation.layout.Box(Modifier.fillMaxWidth(), Alignment.Center) {
                            Image(bmp, "加入房间的二维码", Modifier.width(190.dp).heightIn(max = 190.dp))
                        }
                    }
                    if (addresses.size > 1) {
                        Pick("地址", addresses.map { it to "$it:${host.roomPort}" }, ip) { pickedIp = it }
                    } else {
                        Strong(if (addresses.isNotEmpty()) "$ip:${host.roomPort}" else "未找到局域网地址（端口 ${host.roomPort}）")
                    }
                    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Text("房间码：${save.code}", style = androidx.compose.material3.MaterialTheme.typography.headlineSmall)
                    }
                    if (room.spectatorCount > 0) Muted("旁观：${room.spectatorCount} 人")
                    Buttons {
                        Btn("复制地址", icon = Icons.Copy) {
                            app.copyText("$ip:${host.roomPort}")
                            app.say("已复制地址")
                        }
                        Btn("复制链接", icon = Icons.Copy) {
                            app.copyText(link)
                            app.say("已复制房间链接")
                        }
                    }
                }
            }
            if (joins.isNotEmpty()) {
                item("joins") {
                    Panel("加入请求") {
                        for (j in joins) {
                            Note {
                                Text("${j.name}（${j.address}）请求加入这一局。")
                                Buttons {
                                    PlainBtn("同意", Look.Primary) { j.reply(true) }
                                    PlainBtn("拒绝", Look.Text) { j.reply(false) }
                                }
                            }
                        }
                    }
                }
            }
            item("seats") {
                Panel("局域网座位") {
                    if (remote.isEmpty()) Muted("这一局还没有留给局域网玩家的座位。")
                    for (s in remote) {
                        val state = when {
                            room.online(s.id) -> "在线"
                            room.taken(s.id) -> "离线"
                            else -> "空位"
                        }
                        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                            Text("${s.displayName}　$state", Modifier.weight(1f))
                            if (room.taken(s.id)) PlainBtn("收回", Look.Danger) {
                                task {
                                    if (app.confirm("收回这个座位？", "原来的玩家会离开，角色保留，可以由别人接手。", "收回", true)) {
                                        room.release(s.id)
                                    }
                                }
                            }
                        }
                    }
                    Buttons {
                        Btn("添加空位", icon = Icons.Add) { host.addRemoteSeat() }
                        Btn("关闭房间", Look.Danger) { host.closeRoom() }
                    }
                }
            }
        }
    }
}
