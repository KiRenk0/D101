package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.aicoc.app.KpForm.F
import com.aicoc.app.KpForm.Kind
import com.aicoc.core.CocException
import com.aicoc.core.RpgSystem
import com.aicoc.core.RuleSystem
import com.aicoc.core.engine.RuleSheet
import com.aicoc.core.play.HostTable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private class KpForm(val name: String, val label: String, val go: String, val fields: List<F>, val action: String? = null) {
    constructor(name: String, label: String, go: String, vararg fields: F, action: String? = null) : this(name, label, go, fields.toList(), action)

    enum class Kind { Seat, To, Text, Area, Num, Bool, Select, Npcs, List, Weapon, Map }
    class F(val key: String, val label: String, val kind: Kind, val def: String = "", val hint: String? = null, val options: List<Option> = emptyList(), val need: Boolean = false)
}

/** 各规则的主持表单，字段名与 AI 使用的工具参数一致。 */
private object KpForms {
    private fun text(key: String, label: String, def: String = "", need: Boolean = false, hint: String? = null) = F(key, label, Kind.Text, def, hint, need = need)
    private fun num(key: String, label: String, def: String = "", hint: String? = null, need: Boolean = false) = F(key, label, Kind.Num, def, hint, need = need)
    private fun flag(key: String, label: String, on: Boolean = false) = F(key, label, Kind.Bool, if (on) "1" else "")
    private fun select(key: String, label: String, vararg options: Option) = F(key, label, Kind.Select, options[0].first, options = options.toList())
    private fun list(key: String, label: String) = F(key, label, Kind.List)

    private val why = text("reason", "原因（玩家可见）")
    private val npc = text("npc", "对手", need = true)
    private val hidden = flag("hidden", "暗骰，只有我知道结果")
    private val secret = flag("hidden", "暗骰", true)
    private val roll = KpForm("roll_dice", "掷骰", "掷骰", text("expr", "骰子", "1D100", true), text("label", "说明", "KP 掷骰"), secret)
    private val clue = KpForm("give_clue", "线索", "发放线索", text("title", "标题", need = true), F("text", "内容", Kind.Area, need = true), F("to", "给谁", Kind.To))
    private val scene = KpForm("set_scene", "场景", "切换场景", text("title", "地点", need = true), text("time", "时间"), F("description", "描述（玩家可见）", Kind.Area))

    private val assist = KpForm(
        "assist", "配合", "记下配合", F("helper", "谁出手", Kind.Seat), F("target", "帮谁", Kind.Seat),
        select("kind", "方式", "help" to "帮忙", "distract" to "引开注意", "cover" to "掩护"), text("how", "怎么帮", need = true),
    )

    // ---------- COC ----------

    private val who = F("investigator", "调查员", Kind.Seat)
    private val arms = F("weapon", "武器", Kind.Weapon)
    private val hard = select("difficulty", "难度", "regular" to "普通", "hard" to "困难", "extreme" to "极难")
    private val bonus = select("bonus", "奖惩骰", "0" to "无", "1" to "奖励 1", "2" to "奖励 2", "-1" to "惩罚 1", "-2" to "惩罚 2")
    private val coc = listOf(
        KpForm("request_check", "检定", "要求检定", who, text("skill", "技能或属性", "侦查", true), hard, bonus, why, hidden),
        KpForm(
            "attack", "角色攻击", "攻击", who, arms, text("target", "目标", need = true),
            select("mode", "方式", "" to "自动", "single" to "单发", "multi" to "速射", "auto" to "连发", "melee" to "近战"),
            num("shots", "发数", hint = "速射 2–3 或连发子弹数"), hard, bonus,
            select("defense", "近战防守", "none" to "无", "dodge" to "闪避", "fightback" to "反击"),
            num("npc_value", "对手技能值"), num("armor", "目标护甲", hint = "已登记敌人可留空"), flag("reload", "只装填弹药"),
        ),
        KpForm("san_check", "理智", "理智检定", who, text("loss", "损失（成功/失败）", "0/1D3", true), why),
        KpForm("apply_damage", "伤害", "造成伤害", who, text("damage", "伤害", "1D6", true), num("armor", "护甲", "0"), why),
        KpForm(
            "opposed_check", "对抗与近战", "判定", who, text("skill", "调查员技能", "闪避", true), npc, text("npc_skill", "对手技能", "格斗", true), num("npc_value", "对手技能值", "50"),
            select("kind", "类型", "melee" to "近战攻防", "opposed" to "一般对抗"), select("attacker", "近战攻击方", "npc" to "对手", "investigator" to "调查员"),
            select("defense", "近战防守方式", "dodge" to "闪避", "fightback" to "反击"), bonus,
        ),
        KpForm("npc_check", "NPC 检定", "掷骰", text("npc", "NPC", need = true), text("skill", "技能", need = true), num("value", "技能值", "50"), hard, bonus, secret),
        roll,
        KpForm(
            "update_status", "调整状态", "应用", who, num("hp", "生命增减", hint = "可以填负数"), num("mp", "魔法增减"), num("san", "理智增减"), num("luck", "幸运增减"), num("mythos", "克苏鲁神话增加"),
            list("add_items", "获得物品"), list("remove_items", "失去物品"), F("add_conditions", "添加状态", Kind.List, hint = "可写 名称:轮数，如 中毒:3"), list("remove_conditions", "移除状态"),
            flag("heal_major_wound", "重伤痊愈"), flag("recover_sanity", "恢复神智"), why,
        ),
        clue, scene, assist,
        KpForm("combat", "开始战斗", "开始战斗", F("npcs", "敌人与敏捷 [生命] [护甲]", Kind.Npcs, hint = "每行一个，如：食尸鬼 65 13 1"), action = "start"),
    )

    // ---------- 其他规则 ----------

    private val pc = F("character", "角色", Kind.Seat)
    private val target = F("character", "目标角色", Kind.Seat)
    private val edge = select("advantage", "优势", "0" to "普通", "1" to "优势", "-1" to "劣势")
    private val extra = num("modifier", "临时调整", hint = "可以填负数")
    private val luck = num("luck", "花费幸运")
    private val dice = text("dice", "检定骰", "1D20", true)
    private val way = select("compare", "成功条件", "at_least" to "总值不低于目标", "at_most" to "骰子不高于数值")
    private val heal = num("hp", "生命增减", hint = "治疗填正数")
    private fun change(hint: String) = listOf(
        F("resources", "资源增减", Kind.Map, hint = hint), list("add_items", "获得物品"), list("remove_items", "失去物品"), F("add_conditions", "添加状态", Kind.List, hint = "可写 名称:轮数，如 中毒:3"), list("remove_conditions", "移除状态"), why,
    )
    private fun fight(hint: String) = KpForm("combat", "开始战斗", "掷先攻", F("npcs", "敌人与先攻加值", Kind.Npcs, hint = hint), action = "start")

    private val dnd = listOf(
        KpForm("request_check", "检定", "要求检定", pc, text("name", "技能、属性或豁免", "察觉", true), num("dc", "难度 DC", "15", need = true), edge, extra, why, hidden),
        KpForm("attack", "角色攻击", "攻击", pc, arms, text("target", "目标", need = true), num("target_ac", "目标护甲等级", "13", hint = "已登记敌人可留空"), edge, extra),
        KpForm("npc_attack", "敌人攻击", "攻击", npc, text("attack", "招式", "攻击"), num("to_hit", "命中加值", "4", need = true), text("damage", "伤害", "1D6+2", true), target, edge),
        KpForm("apply_damage", "伤害", "造成伤害", pc, text("damage", "伤害", "2D6", true), flag("half", "豁免成功，减半"), why),
        KpForm("update_status", "调整状态", "应用", listOf(pc, heal, num("temp_hp", "临时生命")) + change("例如：1环法术位 -1，生命骰 +1")),
        KpForm("rest", "休息", "全队休息", select("kind", "类型", "short" to "短休", "long" to "长休"), num("hit_dice", "每人花费生命骰", "1", "只对短休有效")),
        KpForm("opposed_check", "对抗", "判定", pc, text("name", "角色的技能", "运动", true), npc, text("npc_name", "对手的技能", "运动", true), num("npc_modifier", "对手加值", "0"), edge),
        KpForm("npc_check", "NPC 检定", "掷骰", text("npc", "NPC", need = true), text("name", "技能", need = true), num("modifier", "加值", "0"), num("dc", "难度 DC", "15"), edge, secret),
        roll, clue, scene, assist, fight("每行一个，例如：地精 +2"),
    )
    private val cp = listOf(
        KpForm("request_check", "检定", "要求检定", pc, text("name", "技能或属性", "察觉", true), num("dv", "难度 DV", "13", need = true), extra, luck, why, hidden),
        KpForm(
            "attack", "角色攻击", "攻击", pc, arms, text("target", "目标", need = true), num("dv", "射击难度 DV", hint = "按距离：近处 13–15，远处 20 以上"),
            num("defense_base", "目标闪避基础值", hint = "近战或目标能闪避时填，填了就不用 DV"), num("target_sp", "目标护甲值", hint = "已登记敌人可留空"), luck, extra, flag("head", "瞄准头部（-8，穿透伤害翻倍）"),
        ),
        KpForm(
            "npc_attack", "敌人攻击", "攻击", npc, text("attack", "武器", "手枪"), num("base", "攻击基础值", "10", need = true), text("damage", "伤害", "3D6", true), target,
            num("dv", "射击难度 DV", hint = "留空则由目标闪避"), flag("melee", "近战武器（护甲减半）"), flag("head", "瞄准头部"),
        ),
        KpForm("apply_damage", "伤害", "造成伤害", pc, text("damage", "伤害", "2D6", true), flag("head", "命中头部"), flag("ignore_armor", "无视护甲"), why),
        KpForm("update_status", "调整状态", "应用", listOf(pc, heal, num("luck", "幸运增减"), flag("repair_armor", "修好护甲")) + change("例如：人性 -3")),
        KpForm("rest", "休整", "应用", select("kind", "类型", "day" to "休养一天，恢复生命", "session" to "新的一场，恢复幸运")),
        KpForm(
            "opposed_check", "对抗", "判定", pc, text("name", "角色的技能", "隐匿", true), npc, text("npc_name", "对手的技能", "察觉", true), num("npc_base", "对手基础值", "10"),
            select("attacker", "主动方", "character" to "角色", "npc" to "对手"), luck,
        ),
        KpForm("npc_check", "NPC 检定", "掷骰", text("npc", "NPC", need = true), text("name", "技能", need = true), num("base", "基础值", "10"), num("dv", "难度 DV", "13"), secret),
        roll, clue, scene, assist, fight("每行一个，例如：安保 +6"),
    )
    private val free = listOf(
        KpForm("request_check", "检定", "要求检定", pc, text("name", "技能或属性", need = true), dice, way, num("target", "目标值", "15"), extra, why, hidden),
        KpForm("apply_damage", "伤害", "造成伤害", pc, text("damage", "伤害", "1D6", true), num("armor", "减去护甲", "0"), why),
        KpForm("update_status", "调整状态", "应用", listOf(pc, heal) + change("例如：法力 -3")),
        KpForm("rest", "休息", "全队充分休息"),
        KpForm("npc_check", "NPC 检定", "掷骰", text("npc", "NPC", need = true), text("name", "技能", need = true), num("value", "数值", "0"), dice, way, num("target", "目标值", "15"), secret),
        roll, clue, scene, assist, fight("每行一个，例如：守卫 +2"),
    )

    /** 有规则书时，检定骰、成功条件和目标值按书里的填好。 */
    private fun free(s: RuleSheet) = free.map { f ->
        KpForm(f.name, f.label, f.go, f.fields.map { x ->
            val def = when (x.key) {
                "dice" -> s.dice
                "compare" -> if (s.low) "at_most" else "at_least"
                "target" -> s.target?.toString()
                else -> null
            }
            if (def == null) x else F(x.key, x.label, x.kind, def, x.hint, x.options, x.need)
        }, f.action)
    }

    /** 裁定表单沿用检定的参数：先把打算和代价说给玩家听，照做时才掷骰。 */
    private fun withRuling(forms: List<KpForm>): List<KpForm> {
        val check = forms[0].fields
        val asked = check.drop(1).filter { it.key != why.key }.map { if (it.need && (it.key == "skill" || it.key == "name")) F(it.key, it.label, it.kind, "", "留空表示不用掷骰", it.options) else it }
        val form = KpForm(
            "offer_ruling", "裁定", "说给玩家听",
            listOf(check[0], F("goal", "玩家想做什么", Kind.Area, need = true)) + asked + F("risk", "能预见的代价（玩家可见）", Kind.Area) + F("fail", "失败的后果（只有你看到）", Kind.Area),
        )
        return listOf(forms[0], form) + forms.drop(1)
    }

    fun of(s: RuleSystem, rules: RuleSheet? = null) = withRuling(
        when (s) {
            RuleSystem.Coc7 -> coc
            RuleSystem.Dnd5e -> dnd
            RuleSystem.Cpred -> cp
            RuleSystem.Custom -> if (rules == null) free else free(rules)
        },
    )

    /** 执行后保留的常用设置，其余一次性文字清空。 */
    val sticky = setOf(
        "character", "name", "dc", "dv", "weapon", "target", "target_ac", "target_sp", "defense_base", "attack", "to_hit", "base", "npc_name", "npc_modifier", "npc_base", "dice", "compare", "hit_dice",
        "investigator", "skill", "difficulty", "npc", "npc_skill", "npc_value", "value", "hidden", "expr", "label", "kind", "attacker", "defense", "loss", "damage", "bonus",
    )
}

/** 主持工具，与 AI KP 共用同一组动作，规则完全一致。 */
class KpTools(private val page: PlayScreen, private val host: HostTable) {
    private companion object {
        val npcLine = Regex("(.+?)[ \\t:：,，]+([+-]?[0-9]{1,3})(?:[ \\t,，]+([0-9]{1,4})(?:[ \\t,，]+([0-9]{1,3}))?)?")
        val mapPart = Regex("(.+?)[ \\t]*([+-]?[0-9]{1,4})")
    }

    private var nowName by mutableStateOf(KpForms.of(host.system, host.library.check)[0].name)
    private val values = mutableStateMapOf<String, String>()
    private val people get() = page.view.state.investigators

    private fun get(form: KpForm, f: F): String = values["${form.name}.${f.key}"] ?: when (f.kind) {
        // 配合要选两个人，第二个默认不同
        Kind.Seat -> (if (f.key == "target") people.getOrNull(1) else people.firstOrNull())?.id.orEmpty()
        Kind.Weapon -> weapons(form)[0]
        else -> f.def
    }

    private fun weapons(form: KpForm): List<String> {
        val whoKey = if (host.system == RuleSystem.Coc7) "${form.name}.investigator" else "${form.name}.character"
        val id = values[whoKey]
        return ((people.find { it.id == id } ?: people.firstOrNull())?.character?.weapons.orEmpty().map { it.name } + "徒手").distinct()
    }

    @Composable
    fun View() {
        val forms = page.view.let { KpForms.of(host.system, host.library.check) }
        val form = forms.find { it.name == nowName } ?: forms[0]
        Pane {
            item("tabs") { Buttons { for (f in forms) FilterChip(f.name == form.name, { nowName = f.name }, { Text(f.label) }) } }
            if (people.isEmpty()) item("none") { Muted("还没有${RpgSystem.pc(host.system)}。") }
            else {
                items(form.fields, { "${form.name}.${it.key}" }) { Input(form, it) }
                item("go") { Btn(form.go, Look.Primary, modifier = Modifier.fillMaxWidth(), busy = "等待掷骰…") { submit(form) } }
            }
            val fighting = page.view.state.combat != null
            val coc = host.system == RuleSystem.Coc7
            if (fighting || coc) item("flow") {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Strong("流程")
                    Buttons {
                        if (fighting) {
                            Btn("下一位") { act("combat", "action" to JsonPrimitive("next")) }
                            ChipPick("结束战斗", listOf("won" to "打赢了", "fled" to "撤离", "talked" to "谈成了", "evaded" to "躲过去了", "captured" to "制服了对方", "" to "不说明"), "-") { how ->
                                page.task { act("combat", "action" to JsonPrimitive("end"), "outcome" to JsonPrimitive(how)) }
                            }
                        }
                        if (coc) Btn("新的一天") { act("new_day") }
                    }
                }
            }
        }
    }

    private suspend fun act(name: String, vararg args: Pair<String, JsonElement>): String = host.session.act(name, JsonObject(args.toMap()))

    @Composable
    private fun Input(form: KpForm, f: F) {
        val v = get(form, f)
        fun set(x: String) {
            values["${form.name}.${f.key}"] = x
            // 换人后武器列表也要换
            if (f.kind == Kind.Seat) values -= "${form.name}.weapon"
        }
        val seats = people.map { it.id to it.displayName }
        when (f.kind) {
            Kind.Bool -> CheckRow(f.label, v == "1", Modifier.fillMaxWidth()) { set(if (it) "1" else "0") }
            Kind.Seat -> Pick(f.label, seats, v, onChange = ::set)
            Kind.To -> Pick(f.label, listOf("" to "所有人") + seats, v, onChange = ::set)
            Kind.Select -> Pick(f.label, f.options, v, onChange = ::set)
            Kind.Weapon -> Pick(f.label, weapons(form).map { it to it }, v, onChange = ::set)
            Kind.Area, Kind.Npcs -> Field(f.label, v, hint = f.hint, max = 4000, lines = 3, onChange = ::set)
            Kind.List -> Field(f.label, v, hint = f.hint ?: "多项用逗号分隔", max = 4000, onChange = ::set)
            // 数字键盘在部分输入法里没有负号，所以用普通键盘
            else -> Field(f.label, v, hint = f.hint, max = 4000, onChange = ::set)
        }
    }

    private fun parts(v: String) = v.split(',', '，', '、', '\n').map { it.trim() }.filter { it.isNotEmpty() }

    private fun npc(line: String): JsonObject {
        val m = npcLine.matchEntire(line)
        if (host.system != RuleSystem.Coc7) {
            val map = linkedMapOf<String, JsonElement>(
                "name" to JsonPrimitive(m?.groupValues?.get(1) ?: line),
                "initiative" to JsonPrimitive(m?.groupValues?.get(2)?.toInt() ?: 0),
            )
            m?.groupValues?.get(3)?.takeIf { it.isNotEmpty() }?.let { map["hp"] = JsonPrimitive(it.toInt()) }
            m?.groupValues?.get(4)?.takeIf { it.isNotEmpty() }?.let {
                map[when (host.system) {
                    RuleSystem.Dnd5e -> "ac"
                    RuleSystem.Cpred -> "sp"
                    else -> "armor"
                }] = JsonPrimitive(it.toInt())
            }
            return JsonObject(map)
        }
        if (m == null) throw CocException("“$line”缺少敏捷，写法例如：食尸鬼 65 或 食尸鬼 65 13 1")
        val map = linkedMapOf<String, JsonElement>("name" to JsonPrimitive(m.groupValues[1]), "dex" to JsonPrimitive(m.groupValues[2]))
        m.groupValues[3].takeIf { it.isNotEmpty() }?.let { map["hp"] = JsonPrimitive(it.toInt()) }
        m.groupValues[4].takeIf { it.isNotEmpty() }?.let { map["armor"] = JsonPrimitive(it.toInt()) }
        return JsonObject(map)
    }

    private suspend fun submit(form: KpForm) {
        val args = linkedMapOf<String, JsonElement>()
        form.action?.let { args["action"] = JsonPrimitive(it) }
        for (f in form.fields) {
            val v = get(form, f).trim()
            if (f.need && v.isEmpty()) throw CocException("请填写${f.label}")
            when (f.kind) {
                Kind.Bool -> args[f.key] = JsonPrimitive(v == "1")
                Kind.To -> args[f.key] = JsonArray(if (v.isEmpty()) emptyList() else listOf(JsonPrimitive(v)))
                Kind.List -> args[f.key] = JsonArray(parts(v).map(::JsonPrimitive))
                Kind.Map -> args[f.key] = JsonObject(parts(v).associate { p ->
                    val m = mapPart.matchEntire(p) ?: throw CocException("“$p”看不懂，写法例如：生命骰 -1")
                    m.groupValues[1] to JsonPrimitive(m.groupValues[2].toInt())
                })
                Kind.Npcs -> args[f.key] = JsonArray(lines(v).map(::npc))
                else -> if (v.isNotEmpty()) args[f.key] = JsonPrimitive(v)
            }
        }
        host.session.act(form.name, JsonObject(args))
        page.app.say("已${form.go}，结果在“对话”里")
        for (f in form.fields) if (f.key !in KpForms.sticky) values -= "${form.name}.${f.key}"
    }
}
