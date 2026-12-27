package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef

/** D&D、赛博朋克与通用规则的动作。 */
internal object RpgActions {
    val tools: Map<RuleSystem, List<ToolDef>> by lazy { json.decodeFromString(GameData.text("tools-rpg.json")) }

    suspend fun run(ctx: ActionContext, name: String, a: Args): String {
        // 模型只能用这套规则自己的工具
        if (tools.getValue(ctx.system).none { it.name == name }) throw CocException("没有名为 $name 的工具")
        return when (name) {
            "request_check" -> ctx.check(a)
            "npc_check" -> ctx.npcCheck(a)
            "opposed_check" -> ctx.opposed(a)
            "attack" -> ctx.attack(a)
            "npc_attack" -> ctx.npcAttack(a)
            "apply_damage" -> ctx.damage(a)
            "update_status" -> ctx.update(a)
            "death_save" -> ctx.deathSave(a)
            "rest" -> ctx.rest(a)
            else -> throw CocException("没有名为 $name 的工具")
        }
    }

    private fun ActionContext.seat(a: Args) = Actions.findSeat(state(), a.str("character"))
    private fun ActionContext.statusOf(s: Seat) = state().status.getValue(s.id)
    private fun change(seat: Seat, set: StatusPatch, note: String) = StatusEvent(seat.id, set, note)
    private fun npcTest(npc: String, name: String, r: TestResult, hidden: Boolean = false, reason: String? = null) =
        TestEvent(newId(), null, npc, name, r, reason = reason, vis = if (hidden) Visibility.Kp else Visibility.Public)

    private class Roll(
        val target: Int? = null, val mode: Int = 0, val modifier: Int = 0, val luck: Int = 0, val attack: Boolean = false, val hidden: Boolean = false,
        val reason: String = "", val dice: String = "1D20", val low: Boolean = false,
    )

    /** 角色掷一次检定。value 在掷骰前现取，因为等待期间伤势可能变化。 */
    private suspend fun ActionContext.roll(seat: Seat, o: Roll, value: () -> RpgValue): TestResult {
        // 名称不对时先报错，免得玩家点了掷骰才发现
        val name = value().name
        if (o.luck > statusOf(seat).luck) throw CocException("${seat.displayName}只剩 ${statusOf(seat).luck} 点幸运")
        if (seat.control != Control.Ai && !o.hidden) gates?.confirmRoll(seat, "$name${if (o.attack) "攻击" else "检定"}${if (o.reason.isEmpty()) "" else "：${o.reason}"}")
        val v = value()
        val boost = if (o.hidden) null else SceneActions.boostOf(this, seat)
        val mode = if (boost != null && system == RuleSystem.Dnd5e) minOf(1, o.mode + 1) else o.mode
        val modifier = o.modifier + if (boost != null && system == RuleSystem.Cpred) 1 else 0
        val parts = listOf(
            v.parts, if (system != RuleSystem.Custom && modifier != 0) "调整${RpgRules.signed(modifier)}" else "", if (o.luck > 0) "幸运+${o.luck}" else "",
        ).filter { it.isNotEmpty() }.joinToString(" ")
        val sum = v.modifier + modifier + o.luck
        val r = when (system) {
            RuleSystem.Dnd5e -> RpgRules.d20(sum, parts, o.target, mode, o.attack, rng)
            RuleSystem.Cpred -> RpgRules.d10(sum, parts, o.target, rng)
            else -> RpgRules.free(o.dice, v.modifier, v.parts, modifier, o.target, o.low, rng)
        }
        emit(
            listOfNotNull(
                TestEvent(newId(), seat.id, seat.displayName, name, r, o.luck.takeIf { it > 0 }, o.reason, if (o.hidden) Visibility.Kp else Visibility.Public),
                if (o.luck > 0) change(seat, StatusPatch(luck = maxOf(0, statusOf(seat).luck - o.luck)), "花费 ${o.luck} 点幸运") else null,
                boost,
            ),
        )
        return r
    }

    private fun ActionContext.named(seat: Seat, name: String): () -> RpgValue = { RpgRules.resolve(seat.character!!, name, statusOf(seat)) }
    fun mode(a: Args) = a.int("advantage", -1, 1, 0)

    class FreeRoll(val dice: String, val low: Boolean, val target: Int?)

    /** 通用规则没有指明掷法时按规则书。 */
    fun ActionContext.freeRoll(a: Args): FreeRoll {
        val low = a.choice("compare", if (check?.low == true) "at_most" else "at_least", "at_least", "at_most") == "at_most"
        return FreeRoll(a.str("dice", check?.dice ?: "1D20"), low, a.optInt("target", -999, 999) ?: check?.target.takeUnless { low })
    }

    private suspend fun ActionContext.check(a: Args): String {
        val seat = seat(a)
        val name = a.str("name")
        val free = if (system == RuleSystem.Custom) freeRoll(a) else null
        val o = Roll(
            // 玩家自己点的检定没有目标值，只报总值
            target = when (system) {
                RuleSystem.Dnd5e -> a.optInt("dc", 1, 40)
                RuleSystem.Cpred -> a.optInt("dv", 1, 60)
                else -> free?.target
            },
            mode = mode(a), modifier = a.int("modifier", -999, 999, 0), luck = if (system == RuleSystem.Cpred) a.int("luck", 0, 10, 0) else 0,
            hidden = a.bool("hidden"), reason = a.str("reason", ""), dice = free?.dice ?: "1D20", low = free?.low == true,
        )
        if (system == RuleSystem.Custom) Dice.range(o.dice)
        return "${seat.displayName} $name：${RpgRules.describe(roll(seat, o, named(seat, name)))}"
    }

    private suspend fun ActionContext.npcCheck(a: Args): String {
        val npc = a.str("npc")
        val name = a.str("name")
        val hidden = a.bool("hidden", true)
        val r = when (system) {
            RuleSystem.Dnd5e -> RpgRules.d20(a.int("modifier", -20, 30), "", a.int("dc", 1, 40), mode(a), false, rng)
            RuleSystem.Cpred -> RpgRules.d10(a.int("base", 0, 40), "", a.int("dv", 1, 60), rng)
            else -> freeRoll(a).let { RpgRules.free(it.dice, a.int("value", -999, 999), "", 0, it.target, it.low, rng) }
        }
        emit(listOf(npcTest(npc, name, r, hidden)))
        return "$npc $name：${RpgRules.describe(r)}"
    }

    private suspend fun ActionContext.opposed(a: Args): String {
        val seat = seat(a)
        val name = a.str("name")
        val npc = a.str("npc")
        val npcName = a.str("npc_name")
        val me = seat.displayName
        val cp = system == RuleSystem.Cpred
        val theirs = if (cp) a.int("npc_base", 0, 40) else a.int("npc_modifier", -20, 30)
        val active = !cp || a.choice("attacker", "character", "character", "npc") == "character"
        val mine = roll(seat, Roll(mode = mode(a), luck = if (cp) a.int("luck", 0, 10, 0) else 0, reason = "与${npc}对抗"), named(seat, name))
        val other = if (cp) RpgRules.d10(theirs, "", null, rng) else RpgRules.d20(theirs, "", null, 0, false, rng)
        emit(listOf(npcTest(npc, npcName, other)))
        val verdict = when {
            mine.total > other.total -> "${me}获胜"
            mine.total < other.total -> "${npc}获胜"
            !cp -> "平手，维持原状"
            else -> "平手，防守方${if (active) npc else me}获胜"
        }
        return "$me $name：${RpgRules.describe(mine)}\n$npc $npcName：${RpgRules.describe(other)}\n判定：$verdict"
    }

    private fun findWeapon(seat: Seat, name: String): Weapon {
        val c = seat.character!!
        val n = name.trim()
        val bare = n == "徒手" || n == "拳头"
        return c.weapons.find { it.name == n } ?: c.weapons.find { n.isNotEmpty() && (n in it.name || it.name in n) }
            ?: when {
                c.system == RuleSystem.Dnd5e && bare -> Weapon("徒手", "力量", "1")
                c.system == RuleSystem.Cpred && (bare || n == "斗殴") -> Weapon("徒手", "斗殴", brawl(c))
                else -> throw CocException("${seat.displayName}没有“$name”。可用武器：${(c.weapons.map { it.name } + "徒手").joinToString("、")}")
            }
    }

    /** 赛博朋克徒手伤害随体格提高 */
    private fun brawl(c: Character): String = (c.rpg!!.stats["体格"] ?: 0).let { if (it <= 4) "1D6" else if (it <= 6) "2D6" else if (it <= 10) "3D6" else "4D6" }
    private fun melee(w: Weapon) = listOf("近战武器", "斗殴", "武术").any(w.skill::startsWith)

    private suspend fun ActionContext.attack(a: Args): String {
        val seat = seat(a)
        val w = findWeapon(seat, a.str("weapon"))
        val target = a.str("target")
        val enemy = Actions.findEnemy(state(), target)
        val me = seat.displayName
        val c = seat.character!!
        val value = { RpgRules.weaponHit(c, w, statusOf(seat)) }
        val damage = RpgRules.weaponDamage(c, w)
        Dice.range(damage)
        if (system == RuleSystem.Dnd5e) {
            val ac = if (a.has("target_ac")) a.int("target_ac", 1, 40) else enemy?.armor ?: throw CocException("请提供目标护甲等级 target_ac，或在开战时登记${target}的 ac")
            val hit = roll(seat, Roll(ac, mode(a), a.int("modifier", -20, 20, 0), attack = true, reason = "攻击$target"), value)
            val line = "${me}用${w.name}攻击$target：${RpgRules.describe(hit)}"
            if (!hit.success) return "$line，没有命中"
            val crit = hit.outcome == Outcome.Critical
            val d = Dice.roll(if (crit) RpgRules.doubleDice(damage) else damage, rng)
            val dmg = maxOf(0, d.total)
            emit(listOf(RollEvent("${w.name}伤害${if (crit) "（重击）" else ""}", d)))
            if (enemy?.hp != null) {
                val hurtLine = Actions.hurtEnemy(this, enemy, dmg, null)
                if (hurtLine.isNotEmpty()) return "$line，造成 $dmg 点伤害。$hurtLine"
            }
            return "$line，造成 $dmg 点伤害，请从${target}的生命中扣除"
        }
        val head = a.bool("head")
        val modifier = a.int("modifier", -20, 20, 0) - if (head) 8 else 0
        val luck = a.int("luck", 0, 10, 0)
        val defense = a.optInt("defense_base", 0, 40)
        if (defense == null && !a.has("dv")) throw CocException("远程攻击需要 dv，近战攻击需要 defense_base")
        var dv = if (defense == null) a.int("dv", 1, 60) else 0
        val explicitSp = a.optInt("target_sp", 0, 30)
        val armor = explicitSp ?: if (head) enemy?.headArmor ?: enemy?.armor else enemy?.armor
        val lines = mutableListOf<String>()
        if (defense != null) {
            val dodge = RpgRules.d10(defense, "", null, rng)
            emit(listOf(npcTest(target, "闪避", dodge)))
            dv = dodge.total
            lines += "$target 闪避：${RpgRules.describe(dodge)}"
        }
        val r = roll(seat, Roll(dv, modifier = modifier, luck = luck, attack = true, reason = "攻击$target${if (head) "的头部" else ""}"), value)
        lines += "${me}用${w.name}攻击$target：${RpgRules.describe(r)}"
        if (!r.success) return (lines + "没有命中").joinToString("\n")
        val d = Dice.roll(damage, rng)
        emit(listOf(RollEvent("${w.name}伤害", d)))
        val injury = RpgRules.isCriticalInjury(d)
        if (enemy?.hp != null) {
            val hurtLine = Actions.hurtEnemy(this, enemy, d.total, explicitSp, head = head, halfArmor = melee(w), critical = injury)
            lines += "伤害 ${d.total}。$hurtLine"
        } else if (armor != null) {
            val real = if (melee(w)) (armor + 1) / 2 else armor
            val through = maxOf(0, d.total - real) * if (head) 2 else 1
            lines += "伤害 ${d.total}，护甲挡下 ${minOf(real, d.total)}，${target}实际失去 ${through + if (injury) 5 else 0} 点生命${if (through > 0 && armor > 0) "，护甲值降为 ${armor - 1}" else ""}"
        } else lines += "伤害 ${d.total}，请减去${target}的护甲值${if (melee(w)) "的一半" else ""}后扣除生命${if (head) "，穿透部分翻倍" else ""}${if (injury) "，再加 5 点" else ""}；有伤害穿透时护甲值减 1"
        if (injury) lines += "造成重创，请描述具体伤情"
        return lines.joinToString("\n")
    }

    /** 对角色造成伤害并写入状态。 */
    private suspend fun ActionContext.hurt(seat: Seat, d: DiceResult, o: HurtOptions, reason: String, amount: Int = d.total): String {
        val x = RpgRules.hurt(seat.character!!, statusOf(seat), amount, o)
        emit(listOfNotNull(if (d.groups.isEmpty()) null else RollEvent("对${seat.displayName}的伤害", d), change(seat, x.set, if (reason.isEmpty()) x.note else "$reason；${x.note}")))
        return x.note
    }

    private suspend fun ActionContext.npcAttack(a: Args): String {
        val seat = seat(a)
        val npc = a.str("npc")
        val how = a.str("attack", "攻击")
        val damage = a.str("damage")
        val me = seat.displayName
        Dice.range(damage)
        if (statusOf(seat).life == LifeState.Dead) throw CocException("${me}已经死亡")
        if (system == RuleSystem.Dnd5e) {
            // 有人掩护时按半身掩护算
            val cover = SceneActions.boostOf(this, seat, cover = true)
            val hit = RpgRules.d20(a.int("to_hit", -10, 30), "", seat.character!!.rpg!!.armor + if (cover == null) 0 else 2, mode(a), true, rng)
            emit(listOfNotNull(npcTest(npc, how, hit, reason = "攻击$me"), cover))
            if (!hit.success) return "$npc $how：${RpgRules.describe(hit)}，没有命中$me"
            val crit = hit.outcome == Outcome.Critical
            return "$npc $how：${RpgRules.describe(hit)}。$me${hurt(seat, Dice.roll(if (crit) RpgRules.doubleDice(damage) else damage, rng), HurtOptions(critical = crit), "${npc}的$how")}"
        }
        val skill = a.int("base", 0, 40)
        val head = a.bool("head")
        val melee = a.bool("melee")
        val lines = mutableListOf<String>()
        val dv = a.optInt("dv", 1, 60) ?: roll(seat, Roll(reason = "躲开${npc}的$how"), named(seat, "闪避")).let {
            lines += "$me 闪避：${RpgRules.describe(it)}"
            it.total
        }
        val r = RpgRules.d10(skill - if (head) 8 else 0, "", dv, rng)
        emit(listOf(npcTest(npc, how, r, reason = "攻击$me${if (head) "的头部" else ""}")))
        lines += "$npc $how：${RpgRules.describe(r)}"
        if (!r.success) return (lines + "没有命中$me").joinToString("\n")
        val d = Dice.roll(damage, rng)
        val injury = RpgRules.isCriticalInjury(d)
        lines += me + hurt(seat, d, HurtOptions(head = head, halfArmor = melee, critical = injury), "${npc}的$how")
        if (injury) lines += "请描述具体伤情，并用 update_status 记为状态"
        return lines.joinToString("\n")
    }

    private suspend fun ActionContext.damage(a: Args): String {
        val who = a.str("character")
        val half = a.bool("half")
        val head = a.bool("head")
        val ignore = a.bool("ignore_armor")
        val armor = a.int("armor", 0, 999, 0)
        val hasArmor = a.has("armor")
        val reason = a.str("reason", "")
        val seat = try { Actions.findSeat(state(), who) } catch (e: CocException) {
            val enemy = Actions.findEnemy(state(), who)?.takeIf { it.hp != null } ?: throw e
            val dr = Dice.roll(a.str("damage"), rng)
            if (dr.groups.isNotEmpty()) emit(listOf(RollEvent("对${enemy.name}的伤害", dr)))
            val crit = system == RuleSystem.Cpred && RpgRules.isCriticalInjury(dr)
            return Actions.hurtEnemy(this, enemy, dr.total, if (system == RuleSystem.Custom && hasArmor) armor else null, half, head, ignoreArmor = ignore, critical = crit)
        }
        val d = Dice.roll(a.str("damage"), rng)
        val o = HurtOptions(head, ignore, critical = system == RuleSystem.Cpred && RpgRules.isCriticalInjury(d), reduce = if (system == RuleSystem.Custom) armor else 0)
        return seat.displayName + hurt(seat, d, o, reason, if (half) d.total / 2 else d.total)
    }

    private suspend fun ActionContext.update(a: Args): String {
        val seat = seat(a)
        val c = seat.character!!
        val me = seat.displayName
        val hp = a.int("hp", -999, 999, 0)
        val temp = a.int("temp_hp", 0, 999, 0)
        val luck = a.int("luck", -10, 10, 0)
        val wanted = a.map("resources")
        val addC = a.list("add_conditions")
        val delC = a.list("remove_conditions")
        val condRounds = a.map("condition_rounds")
        val addI = a.list("add_items")
        val delI = a.list("remove_items")
        val repair = a.bool("repair_armor")
        val reason = a.str("reason", "")
        val notes = mutableListOf<String>()
        var st = statusOf(seat)
        ItemActions.change(st, StatusPatch(), addI, delI)
        val res = LinkedHashMap(st.rpg?.resources.orEmpty())
        for ((raw, by) in wanted) {
            val name = if (raw in res) raw else res.keys.firstOrNull { raw in it || it in raw } ?: throw CocException("${me}没有“$raw”。现有资源：${res.keys.joinToString("、").ifEmpty { "无" }}")
            val now = res.getValue(name)
            if (now + by < 0) throw CocException("${name}不足，只剩 $now")
            val to = minOf(c.rpg!!.resources.find { it.name == name }?.max ?: 9999, now + by)
            notes += "$name $now → $to"
            res[name] = to
        }
        if (hp < 0) {
            // 直接失去生命，不经过护甲
            notes.add(0, hurt(seat, DiceResult("${-hp}", -hp, emptyList()), HurtOptions(ignoreArmor = true), reason))
            st = statusOf(seat)
        }
        var set = StatusPatch()
        var now = st.rpg ?: RpgState()
        if (hp > 0) {
            val h = RpgRules.heal(c, st, hp)
            set = h.set
            now = h.set.rpg ?: now
            notes += h.note
        }
        if (wanted.isNotEmpty()) now = now.copy(resources = res)
        if (temp > now.tempHp) {
            now = now.copy(tempHp = temp)
            notes += "临时生命 $temp"
        }
        if (repair) {
            now = now.copy(armorLost = 0, headArmorLost = 0)
            notes += "护甲修复如新"
        }
        if (now != st.rpg) set = set.copy(rpg = now)
        if (luck != 0 && system == RuleSystem.Cpred) {
            val to = (st.luck + luck).coerceIn(0, maxOf(0, c.rpg!!.stats["幸运"] ?: 0))
            notes += "幸运 ${st.luck} → $to"
            set = set.copy(luck = to)
        }
        if ((addC + delC).isNotEmpty() || condRounds.isNotEmpty()) {
            val m = Actions.mergeConditions(st.conditions, st.conditionRounds, addC, delC, condRounds)
            set = set.copy(conditions = m.conditions, conditionRounds = m.rounds ?: if (st.conditionRounds == null) null else emptyMap())
            if (m.added.isNotEmpty()) notes += "状态：${m.added.joinToString("、")}"
            if (m.removed.isNotEmpty()) notes += "解除：${m.removed.joinToString("、")}"
        }
        update { s ->
            val (full, itemNotes) = ItemActions.change(s.status.getValue(seat.id), set, addI, delI)
            notes += itemNotes
            // 失去生命的部分已经单独写过日志
            val shown = if (hp < 0) notes.drop(1) else listOf(reason) + notes
            if (full == StatusPatch()) emptyList() else listOf(change(seat, full, shown.filter { it.isNotEmpty() }.joinToString("；")))
        }
        return "$me：${notes.joinToString("；").ifEmpty { "没有变化" }}"
    }

    private suspend fun ActionContext.deathSave(a: Args): String {
        val seat = seat(a)
        val me = seat.displayName
        if (statusOf(seat).life != LifeState.Dying) throw CocException("${me}现在不需要死亡豁免")
        if (seat.control != Control.Ai) gates?.confirmRoll(seat, "死亡豁免")
        val (r, x) = RpgRules.deathSave(seat.character!!, statusOf(seat), rng)
        emit(listOf(TestEvent(newId(), seat.id, me, "死亡豁免", r), change(seat, x.set, x.note)))
        return "$me 死亡豁免：${RpgRules.describe(r)}。${x.note}"
    }

    private suspend fun ActionContext.rest(a: Args): String {
        val kind = when (system) {
            RuleSystem.Dnd5e -> a.choice("kind", "", "short", "long")
            RuleSystem.Cpred -> a.choice("kind", "", "day", "session")
            else -> "long"
        }
        val dice = a.int("hit_dice", 0, 20, 0)
        val s = state()
        val all = s.investigators.map { it to RpgRules.rest(it.character!!, s.status.getValue(it.id), kind, dice, rng) }
        emit(all.map { (seat, x) -> change(seat, x.set, x.note) })
        return all.joinToString("\n") { (seat, x) -> "${seat.displayName}：${x.note}" }
    }

    /** 掷先攻。NPC 只给加值，由系统掷骰。 */
    fun initiative(ctx: ActionContext, a: Args): List<Combatant> {
        val s = ctx.state()
        val npcArgs = a.objects("npcs")
        val order = Actions.here(s).filter { s.status.getValue(it.id).life == LifeState.Ok }
            .map { Combatant(it.id, it.displayName, RpgRules.initiative(it.character!!, s.status[it.id], ctx.rng).total, it.id) } +
            npcArgs.mapIndexed { i, n -> Actions.makeNpc(ctx.system, "npc$i", n, ctx.rng(if (ctx.system == RuleSystem.Cpred) 10 else 20) + n.int("initiative", -99, 99, 0)) }
        return order.sortedByDescending { it.dex }
    }
}
