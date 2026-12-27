package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class CardSource {
    @SerialName("manual") Manual,
    @SerialName("ai") Ai,
    @SerialName("xlsx") Xlsx,
    @SerialName("text") Text,
    @SerialName("tavern") Tavern,
    @SerialName("document") Document,
    @SerialName("sample") Sample,
}

@Serializable
enum class Sanity {
    @SerialName("ok") Ok,
    @SerialName("temporary") Temporary,
    @SerialName("indefinite") Indefinite,
    @SerialName("permanent") Permanent,
}

@Serializable
data class Weapon(
    val name: String = "",
    val skill: String = Skills.BRAWL,
    /** 伤害表达式，可写 DB，例如 1D3+DB */
    val damage: String = "",
    val range: String = "",
    val attacks: String = "1",
    val ammo: String = "",
    val malfunction: String = "",
)

@Serializable
data class Character(
    val id: String,
    val name: String,
    val playerName: String = "",
    val occupation: String = "",
    val age: Int = 25,
    val gender: String = "",
    val residence: String = "",
    val birthplace: String = "",
    val era: String = "1920s",
    val attrs: Attrs,
    val luck: Int = 50,
    /** 当前值；上限由属性推出，hpMax/mpMax 仅在卡上写明不同数值时覆盖 */
    val hp: Int = 0,
    val mp: Int = 0,
    val san: Int = 0,
    val hpMax: Int? = null,
    val mpMax: Int? = null,
    /** 只存与初始值不同的技能 */
    val skills: Map<String, Int> = emptyMap(),
    val weapons: List<Weapon> = emptyList(),
    val items: List<String> = emptyList(),
    val cash: String = "",
    val backstory: String = "",
    /** data: URL，限制体积以免拖慢联机 */
    val avatar: String? = null,
    val source: CardSource = CardSource.Manual,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val system: RuleSystem = RuleSystem.Coc7,
    /** COC 以外的规则必有；此时 attrs、mp、san 不使用 */
    val rpg: RpgSheet? = null,
    /** 已经结算到这张卡上的局。没有结算过时为空，旧版会忽略它 */
    val settled: List<SettledGame>? = null,
    /** 文字表达不了的物品细节；没有时为空，读取请用 held */
    val bag: List<BagItem>? = null,
    /** 用户填写的负重上限；为空时按规则计算 */
    val carryMax: Double? = null,
    /** 立场与心事；没有填写时为空 */
    val persona: Persona? = null,
) {
    val held: List<BagItem> get() = Backpack.of(items, bag)

    /** 用户按行编辑文字后，把原有细节对齐过来。 */
    fun withItems(lines: List<String>): Character {
        val next = lines.map { it.trim() }.filter { it.isNotEmpty() }
        return if (next == items) this else copy(items = next, bag = if (bag == null) null else Backpack.write(Backpack.of(next, bag)).second)
    }
    val sanMax: Int get() = maxOf(0, 99 - (skills[Skills.MYTHOS] ?: 0))
    val derived: Derived
        get() = Rules.derive(attrs, age).let { it.copy(hpMax = hpMax ?: it.hpMax, mpMax = mpMax ?: it.mpMax, sanMax = sanMax) }

    /** 检查长度与取值。来自文件或网络的卡必须先过这里。 */
    fun validated(): Character {
        fun need(ok: Boolean, what: String) {
            if (!ok) throw CocException("角色卡的${what}不合要求")
        }
        fun score(v: Int?) = v == null || v in 0..999
        need(id.length in 1..100, "编号")
        need(name.length in 1..60, "姓名")
        need(playerName.length <= 60 && occupation.length <= 60 && gender.length <= 20 && residence.length <= 100 && birthplace.length <= 100 && era.length <= 30, "基本信息")
        need(age in 1..999, "年龄")
        need(Attr.entries.all { score(attrs[it]) }, "属性")
        need(score(luck) && score(hp) && score(mp) && score(san) && score(hpMax) && score(mpMax), "当前状态")
        need(skills.size <= 300 && skills.all { it.key.length in 1..60 && score(it.value) }, "技能")
        need(
            weapons.size <= 30 && weapons.all {
                it.name.length <= 60 && it.skill.length <= 40 && it.damage.length <= 60 && it.range.length <= 30 && it.attacks.length <= 20 && it.ammo.length <= 20 && it.malfunction.length <= 10
            },
            "武器",
        )
        need(items.size <= 100 && items.all { it.length <= 200 } && cash.length <= 200 && (bag == null || Backpack.valid(bag)) && (carryMax == null || carryMax in 0.0..99999.0), "物品")
        need(backstory.length <= 20000, "背景")
        need(persona == null || listOf(persona.cares, persona.line, persona.voice, persona.want).all { it.length <= Persona.MAX }, "立场")
        need(if (system == RuleSystem.Coc7) rpg == null else rpg != null && (hpMax ?: 0) > 0 && rpg.valid(), "规则数据")
        need((avatar?.length ?: 0) <= 400_000, "头像")
        need(settled == null || (settled.size <= SettledGame.KEEP && settled.all { it.game.length in 1..100 && (it.lines?.size ?: 0) <= 500 }), "结算记录")
        return this
    }

    companion object {
        /** 按属性填好生命、魔法和理智的新卡。 */
        fun create(name: String, attrs: Attrs = Attrs(), age: Int = 25, skills: Map<String, Int> = emptyMap()): Character {
            val d = Rules.derive(attrs, age)
            val c = Character(id = newId(), name = name, attrs = attrs, age = age, skills = skills, hp = d.hpMax, mp = d.mpMax)
            return c.copy(san = minOf(d.sanStart, c.sanMax))
        }
    }
}

/** 局内状态。角色卡本身不在跑团中改动，结束时再由用户决定是否写回。 */
@Serializable
data class Status(
    val hp: Int,
    val mp: Int,
    val san: Int,
    val luck: Int,
    val majorWound: Boolean = false,
    val life: LifeState = LifeState.Ok,
    val sanity: Sanity = Sanity.Ok,
    val dayStartSan: Int = 0,
    val sanLostToday: Int = 0,
    val conditions: List<String> = emptyList(),
    /** 限时状态的剩余轮数；没有限时状态时为 null */
    val conditionRounds: Map<String, Int>? = null,
    /** 武器当前剩余弹药（键为武器名）；未开枪时为 null */
    val ammo: Map<String, Int>? = null,
    /** 局内技能变化，如克苏鲁神话增长 */
    val skills: Map<String, Int> = emptyMap(),
    /** 本局成功使用过的技能，供幕后成长 */
    val ticked: List<String> = emptyList(),
    val items: List<String> = emptyList(),
    val rpg: RpgState? = null,
    /** 同 Character.bag */
    val bag: List<BagItem>? = null,
) {
    val held: List<BagItem> get() = Backpack.of(items, bag)

    companion object {
        fun formatCondition(name: String, rounds: Map<String, Int>?): String {
            val r = rounds?.get(name) ?: 0
            return if (r > 0) "${name}（剩 $r 轮）" else name
        }

        private fun sameRounds(a: Map<String, Int>?, b: Map<String, Int>?): Boolean {
            if (a.isNullOrEmpty()) return b.isNullOrEmpty()
            return a == b
        }

        fun initial(c: Character) = Status(
            hp = c.hp, mp = c.mp, san = c.san, luck = c.luck, dayStartSan = c.san, items = c.items, bag = c.bag,
            majorWound = c.system == RuleSystem.Cpred && c.hp > 0 && c.hp * 2 < c.derived.hpMax,
            life = if (c.system != RuleSystem.Coc7 && c.hp == 0) LifeState.Unconscious else LifeState.Ok,
            rpg = c.rpg?.let { r -> RpgState(r.resources.associate { it.name to it.cur }) },
        )

        /** 比较手动修正前后的状态，只写入真正改变的字段。没有任何变化时返回 null。 */
        fun diff(c: Character, before: Status, after: Status, reason: String = ""): Pair<StatusPatch, String>? {
            var patch = StatusPatch()
            val parts = mutableListOf<String>()
            val coc = c.rpg == null
            val cp = c.system == RuleSystem.Cpred

            val hp = after.hp.coerceIn(0, 999)
            if (hp != before.hp) {
                patch = patch.copy(hp = hp)
                parts += "生命 ${before.hp} → $hp"
            }
            if (coc) {
                val mp = after.mp.coerceIn(0, 999)
                val san = after.san.coerceIn(0, 99)
                val luck = after.luck.coerceIn(0, 99)
                if (mp != before.mp) { patch = patch.copy(mp = mp); parts += "魔法 ${before.mp} → $mp" }
                if (san != before.san) { patch = patch.copy(san = san); parts += "理智 ${before.san} → $san" }
                if (luck != before.luck) { patch = patch.copy(luck = luck); parts += "幸运 ${before.luck} → $luck" }
                if (after.sanity != before.sanity) {
                    patch = patch.copy(sanity = after.sanity)
                    val oldS = if (before.sanity == Sanity.Ok) "正常" else com.aicoc.core.engine.Prompts.name(before.sanity)
                    val newS = if (after.sanity == Sanity.Ok) "正常" else com.aicoc.core.engine.Prompts.name(after.sanity)
                    parts += "神智 $oldS → $newS"
                }
            } else if (cp) {
                val luck = after.luck.coerceIn(0, 99)
                if (luck != before.luck) { patch = patch.copy(luck = luck); parts += "幸运 ${before.luck} → $luck" }
            }
            if ((coc || cp) && after.majorWound != before.majorWound) {
                patch = patch.copy(majorWound = after.majorWound)
                parts += if (after.majorWound) "标记重伤" else "解除重伤"
            }
            if (after.life != before.life) {
                patch = patch.copy(life = after.life)
                val oldL = if (before.life == LifeState.Ok) "正常" else com.aicoc.core.engine.Prompts.name(before.life)
                val newL = if (after.life == LifeState.Ok) "正常" else com.aicoc.core.engine.Prompts.name(after.life)
                parts += "状态 $oldL → $newL"
            }
            if (before.conditions != after.conditions || !sameRounds(before.conditionRounds, after.conditionRounds)) {
                val cleaned = after.conditionRounds?.filter { it.key in after.conditions && it.value > 0 }?.takeIf { it.isNotEmpty() }
                patch = patch.copy(conditions = after.conditions.toList(), conditionRounds = cleaned ?: if (before.conditionRounds == null) null else emptyMap())
                parts += "异常状态：${after.conditions.joinToString("、") { formatCondition(it, cleaned) }.ifEmpty { "无" }}"
            }
            if (before.items != after.items) {
                patch = patch.copy(items = after.items.toList())
                val added = after.items.toMutableList()
                val removed = mutableListOf<String>()
                for (x in before.items) if (!added.remove(x)) removed += x
                if (added.isNotEmpty()) parts += "获得：${added.joinToString("、")}"
                if (removed.isNotEmpty()) parts += "失去：${removed.joinToString("、")}"
                if (added.isEmpty() && removed.isEmpty()) parts += "调整物品"
            }
            c.rpg?.let { r ->
                val b = before.rpg ?: RpgState()
                val a = after.rpg ?: RpgState()
                val tempHp = a.tempHp.coerceIn(0, 999)
                val armorLost = a.armorLost.coerceIn(0, maxOf(0, r.armor))
                val headLost = a.headArmorLost.coerceIn(0, maxOf(0, r.headArmor))
                val res = LinkedHashMap(b.resources)
                var resChanged = false
                for (def in r.resources) {
                    val oldV = b.resources[def.name] ?: def.cur
                    val newV = (a.resources[def.name] ?: oldV).coerceIn(0, maxOf(0, def.max))
                    if (newV != oldV) {
                        res[def.name] = newV
                        resChanged = true
                        parts += "${def.name} $oldV → $newV"
                    }
                }
                if (tempHp != b.tempHp) parts += "临时生命 ${b.tempHp} → $tempHp"
                if (armorLost != b.armorLost) parts += "躯干护甲 ${maxOf(0, r.armor - b.armorLost)} → ${maxOf(0, r.armor - armorLost)}"
                if (headLost != b.headArmorLost) parts += "头部护甲 ${maxOf(0, r.headArmor - b.headArmorLost)} → ${maxOf(0, r.headArmor - headLost)}"
                if (resChanged || tempHp != b.tempHp || armorLost != b.armorLost || headLost != b.headArmorLost) {
                    patch = patch.copy(rpg = b.copy(tempHp = tempHp, armorLost = armorLost, headArmorLost = headLost, resources = res))
                }
            }
            if (parts.isEmpty()) return null
            val why = reason.trim()
            if (why.isNotEmpty()) parts.add(0, why)
            return patch to "（手动修正）${parts.joinToString("；")}"
        }
    }
}

/** 某一局结算时的状态。含理智、物品等私密内容，不能发给别的设备。 */
@Serializable
data class SettledGame(
    val game: String,
    val status: Status,
    /** 这一局到目前为止的成长检定；没有时为空 */
    val lines: List<GrowthLine>? = null,
) {
    companion object {
        /** 每张卡最多保留的局数 */
        const val KEEP = 20
    }
}

@Serializable
enum class ValueKind {
    @SerialName("attr") Attr,
    @SerialName("luck") Luck,
    @SerialName("san") San,
    @SerialName("skill") Skill,
}

@Serializable
data class Resolved(val name: String, val value: Int, val kind: ValueKind)

@Serializable
data class GrowthLine(val skill: String, val roll: Int, val before: Int, val after: Int)

@Serializable
data class Settlement(val character: Character, val lines: List<GrowthLine>, val sanGain: Int)

/**
 * @param lines 这一局已经做过的成长检定
 * @param pending 还没有做成长检定的技能
 * @param changed 现在结算会不会改动角色卡
 */
@Serializable
data class SettleState(val settled: Boolean, val lines: List<GrowthLine>, val pending: List<String>, val changed: Boolean)

object Sheet {
    /** 把“侦查”“力量”“幸运”等名称解析为当前数值。 */
    fun resolve(c: Character, raw: String, status: Status? = null): Resolved = when (val a = Skills.attrOf(raw)) {
        "LUCK" -> Resolved("幸运", status?.luck ?: c.luck, ValueKind.Luck)
        "SAN" -> Resolved("理智", status?.san ?: c.san, ValueKind.San)
        null -> Skills.normalize(raw).let { Resolved(it, status?.skills?.get(it) ?: c.skills[it] ?: Skills.base(it, c.attrs), ValueKind.Skill) }
        else -> Resolved(raw.trim(), c.attrs[Attr.valueOf(a)], ValueKind.Attr)
    }

    /** 把武器伤害中的 DB（含 1/2DB / 半DB）换成实际加值。 */
    fun weaponDamage(c: Character, damage: String): String = Rules.replaceDb(damage, c.derived.db)

    /**
     * 幕后成长：把一局的变化合并进角色卡，并对成功用过的技能做成长检定。
     * 以最新的卡为底，只加上本局的变化量，这样开局后在卡上的修改和别局的成长都会保留。
     *
     * @param start 开局时的卡
     * @param latest 角色卡里现在的样子；已删除时为空
     * @param game 这一局的编号。记在卡上，再次结算时只算新增的变化；空串表示不记
     */
    fun settle(start: Character, s: Status, rng: Rng = Dice.crypto, latest: Character? = null, game: String = ""): Settlement {
        val c = latest?.takeIf { it.system == start.system } ?: start
        val last = if (game.isEmpty()) null else c.settled?.find { it.game == game }
        val old = last?.status
        val from = old ?: Status.initial(start)
        val hpMax = c.derived.hpMax
        // 活着的角色写回时至少有 1 点生命，比较时也按写回的数算
        val hp = if (s.life == LifeState.Dead) (if (old?.life == LifeState.Dead) c.hp else 0)
        else minOf(hpMax, maxOf(1, merge(c.hp, if (old == null || old.life == LifeState.Dead) from.hp else maxOf(1, from.hp), s.hp, hpMax)))
        fun record(added: List<GrowthLine>) = if (game.isEmpty()) c.settled else c.settled.orEmpty().filter { it.game != game }.takeLast(SettledGame.KEEP - 1) +
            SettledGame(game, s.copy(ticked = (from.ticked + s.ticked).distinct()), if (added.isEmpty()) last?.lines else last?.lines.orEmpty() + added)
        val (items, bag) = Backpack.write(Backpack.merge(c.held, from.held, s.held))
        val base = c.copy(hp = hp, luck = merge(c.luck, from.luck, s.luck, 99), items = items, bag = bag)
        if (c.rpg != null) return Settlement(
            base.copy(
                settled = record(emptyList()),
                luck = if (c.system == RuleSystem.Cpred) c.rpg.stats["幸运"] ?: 0 else base.luck,
                rpg = c.rpg.copy(resources = c.rpg.resources.map { x ->
                    val now = s.rpg?.resources?.get(x.name)
                    x.copy(cur = (if (now == null) x.cur else merge(x.cur, from.rpg?.resources?.get(x.name) ?: now, now, x.max)).coerceIn(0, x.max))
                }),
            ),
            emptyList(), 0,
        )
        val skills = LinkedHashMap(c.skills)
        for (k in s.skills.keys + from.skills.keys) skills[k] = merge(resolve(c, k).value, resolve(start, k, from).value, resolve(start, k, s).value, 99)
        var sanGain = 0
        val lines = (s.ticked - from.ticked.toSet()).map { skill ->
            val before = resolve(c.copy(skills = skills), skill).value
            val r = Rules.improveSkill(before, rng)
            sanGain += r.sanGain
            if (r.gain > 0) skills[skill] = r.value
            GrowthLine(skill, r.roll, before, r.value)
        }
        val next = base.copy(skills = skills, settled = record(lines))
        val san = merge(c.san, from.san, s.san, 99)
        return Settlement(next.copy(mp = next.derived.mpMax, san = minOf(next.sanMax, san + if (san > 0) sanGain else 0)), lines, sanGain)
    }

    /** 这一局结算到哪一步了，供结团页显示。参数含义与 settle 相同。 */
    fun settled(start: Character, s: Status, latest: Character?, game: String): SettleState {
        val last = latest?.takeIf { game.isNotEmpty() && it.system == start.system }?.settled?.find { it.game == game }
        val pending = (s.ticked - last?.status?.ticked.orEmpty().toSet())
        return SettleState(
            last != null, last?.lines.orEmpty(), pending,
            last == null || pending.isNotEmpty() || settle(start, s, latest = latest, game = game).character.copy(settled = null) != latest.copy(settled = null),
        )
    }

    /** 把 before 到 now 的变化加到 latest 上。只有一边改过时，结果就是改过的那个值。 */
    private fun merge(latest: Int, before: Int, now: Int, max: Int): Int =
        if (now == before) latest else if (latest == before) now else (latest + now - before).coerceIn(0, maxOf(max, latest, now))
}
