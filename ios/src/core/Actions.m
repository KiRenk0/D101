#import "Actions.h"
#import "Bag.h"
#import "Battle.h"
#import "Coc.h"
#import "Desk.h"
#import "Fight.h"
#import "Rpg.h"

#define IS(s, x) [(s) isEqual:@x]

@implementation ActionContext
@end

// ---------- 参数 ----------
// 读取并校验动作参数。模型常把数字写成字符串，这里一并接受。

static void bad(NSString *key, NSString *why) __attribute__((noreturn));
static void bad(NSString *key, NSString *why) { Fail(@"参数不正确：%@ %@", key, why); }

static NSString *aStr(NSDictionary *a, NSString *key, NSString *fallback) {
    id v = jget(a, key);
    if (!v) { if (fallback) return fallback; bad(key, @"不能为空"); }
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]] && !IsBool(v)) return [v stringValue];
    bad(key, @"应为文字");
}
static NSNumber *aOpt(NSDictionary *a, NSString *key, int min, int max) {
    if (!jget(a, key)) return nil;
    NSString *s = aStr(a, key, nil).trimmed;
    double n = s.doubleValue;
    if (![s matches:@"[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?"] || n != floor(n)) bad(key, @"应为整数");
    if (n < min || n > max) bad(key, F(@"须在 %d–%d 之间", min, max));
    return @((int)n);
}
static int aInt(NSDictionary *a, NSString *key, int min, int max) {
    NSNumber *n = aOpt(a, key, min, max);
    if (!n) bad(key, @"不能为空");
    return n.intValue;
}
static int aIntOr(NSDictionary *a, NSString *key, int min, int max, int fallback) { NSNumber *n = aOpt(a, key, min, max); return n ? n.intValue : fallback; }
static BOOL aBool(NSDictionary *a, NSString *key, BOOL fallback) {
    id v = jget(a, key);
    if (!v) return fallback;
    if (!IsBool(v)) bad(key, @"应为 true 或 false");
    return [v boolValue];
}
static NSArray *aArray(NSDictionary *a, NSString *key) {
    id v = jget(a, key);
    if (v && ![v isKindOfClass:[NSArray class]]) bad(key, @"应为列表");
    return v ?: @[];
}
static NSArray *aList(NSDictionary *a, NSString *key) {
    NSArray *v = aArray(a, key);
    for (id x in v) if (![x isKindOfClass:[NSString class]]) bad(key, @"应为文字列表");
    return v;
}
/// 名称到整数的对象，如资源变化
static OD *aMap(NSDictionary *a, NSString *key) {
    id v = jget(a, key);
    if (v && ![v isKindOfClass:[NSDictionary class]]) bad(key, @"应为对象");
    OD *o = [OD new];
    for (NSString *k in v) o[k] = @(aInt(v, k, -9999, 9999));
    return o;
}
static NSArray *aObjects(NSDictionary *a, NSString *key) {
    NSArray *v = aArray(a, key);
    for (id x in v) if (![x isKindOfClass:[NSDictionary class]]) bad(key, @"格式不正确");
    return v;
}
static NSString *aChoice(NSDictionary *a, NSString *key, NSString *fallback, NSArray *options) {
    NSString *s = aStr(a, key, fallback);
    if (![options containsObject:s]) bad(key, F(@"只能是 %@", Join(options, @"、")));
    return s;
}
static NSString *aDifficulty(NSDictionary *a) { return aChoice(a, @"difficulty", @"regular", @[@"regular", @"hard", @"extreme"]); }
static int aBonus(NSDictionary *a) { return aIntOr(a, @"bonus", -2, 2, 0); }

// ---------- 公用 ----------

NSArray *ToolsFor(NSString *system, BOOL rules, BOOL look, BOOL tables) {
    NSArray *base = IS(system, "coc7") ? DataJson(@"tools.json") : jarr(DataJson(@"tools-rpg.json"), system);
    if (rules) base = [base arrayByAddingObject:DataJson(@"tool-rules.json")];
    if (look) base = [base arrayByAddingObject:DataJson(@"tool-look.json")];
    return tables ? [base arrayByAddingObject:DataJson(@"tool-draw.json")] : base;
}

OD *FindSeat(GameState *s, NSString *name) {
    NSString *n = name.trimmed;
    NSArray *all = s.investigators;
    OD *exact = First(all, ^BOOL(OD *x) { return [x[@"id"] isEqual:n] || [SeatName(x) isEqual:n] || [x[@"name"] isEqual:n]; });
    if (exact) return exact;
    NSArray *near = n.length ? Where(all, ^BOOL(OD *x) { return [SeatName(x) has:n] || [n has:SeatName(x)]; }) : @[];
    if (near.count == 1) return near[0];
    NSString *there = Join(Each(all, ^id(OD *x) { return SeatName(x); }), @"、");
    Fail(@"没有叫“%@”的%@。在场的有：%@", name, SystemPc(all.count ? SystemOf(all[0][@"character"]) : @"coc7"), there.length ? there : @"无");
}

NSString *CheckDescribe(NSDictionary *r) {
    int bonus = jint(jget(r, @"roll"), @"bonus");
    return F(@"目标 %d（%@%@），掷出 %d，%@，%@", jint(r, @"target"), DifficultyName(jstr(r, @"difficulty")), bonus ? F(@"，%@骰%d", bonus > 0 ? @"奖励" : @"惩罚", abs(bonus)) : @"",
        jint(jget(r, @"roll"), @"value"), LevelName(jstr(r, @"level")), jbool(r, @"success") ? @"通过" : @"未通过");
}

static OD *statusOf(ActionContext *x, NSDictionary *seat) { return x.state().status[seat[@"id"]]; }
static OD *cardOf(NSDictionary *seat) { return seat[@"character"]; }
static BOOL human(NSDictionary *seat) { return !IS(seat[@"control"], "ai"); }
static id hiddenVis(BOOL hidden) { return hidden ? @"kp" : @"public"; }
static NSString *noteOf(NSArray *xs) { return Join(Where(xs, ^BOOL(NSString *s) { return s.length > 0; }), @"；"); }
static OD *change(NSDictionary *seat, NSDictionary *set, NSString *note) { return Event(@"status", @"seatId", seat[@"id"], @"set", set, @"note", note, @"vis", @"public", nil); }
static OD *rollEvent(NSString *label, NSDictionary *r, BOOL hidden) { return Event(@"roll", @"label", label, @"result", r, @"vis", hiddenVis(hidden), nil); }
static void addAll(OD *o, NSDictionary *more) { for (id k in more) o[k] = more[k]; }
static OD *resourceNamed(NSDictionary *c, NSString *name) { return First(jarr(jget(c, @"rpg"), @"resources"), ^BOOL(OD *r) { return [r[@"name"] isEqual:name]; }); }

/// 读状态、改状态连在一起做，中间不会插入别的写入
static void atomic(ActionContext *x, void (^work)(void)) { if (x.locked) x.locked(work); else work(); }

/// 合并状态与剩余轮数，写进 set；added、removed 写出给人看的名称
static void mergeConditions(NSDictionary *st, NSArray *add, NSArray *del, NSDictionary *explicit, OD *set, NSMutableArray *notes) {
    if (!add.count && !del.count && !explicit.count) return;
    NSMutableArray *list = [jarr(st, @"conditions") mutableCopy], *added = [NSMutableArray new], *removed = [NSMutableArray new];
    OD *rounds = Copy(jmap(st, @"conditionRounds"));
    int n;
    for (NSString *raw in del) {
        NSString *name = ParseCondition(raw, NULL);
        NSUInteger before = list.count;
        [list removeObject:name];
        [list removeObject:raw];
        if (list.count < before) [removed addObject:name];
        [rounds removeObjectForKey:name];
        [rounds removeObjectForKey:raw];
    }
    for (NSString *raw in add) {
        NSString *name = ParseCondition(raw, &n);
        if (!name.length) continue;
        if (![list containsObject:name]) [list addObject:name];
        if (n > 0) rounds[name] = @(n);
        [added addObject:FormatCondition(name, n > 0 ? @{ name: @(n) } : nil)];
    }
    for (NSString *raw in explicit) {
        NSString *name = ParseCondition(raw, NULL);
        if (!name.length || jint(explicit, raw) <= 0) continue;
        if (![list containsObject:name]) [list addObject:name];
        rounds[name] = explicit[raw];
    }
    set[@"conditions"] = list;
    // 空表表示清掉原有的轮数
    if (rounds.count || jget(st, @"conditionRounds")) set[@"conditionRounds"] = rounds;
    if (added.count) [notes addObject:F(@"状态：%@", Join(added, @"、"))];
    if (removed.count) [notes addObject:F(@"解除：%@", Join(removed, @"、"))];
}
static void checkLists(NSDictionary *a) {
    for (NSString *k in @[@"add_conditions", @"remove_conditions", @"add_items", @"remove_items"]) aList(a, k);
    aMap(a, @"condition_rounds");
}
/// 最后一步：按写入那一刻的状态改物品，连同 set 一起写。返回 notes 里要不要写日志由 shown 决定
static void saveStatus(ActionContext *x, NSDictionary *seat, NSDictionary *a, OD *set, NSMutableArray *notes, NSString *(^shown)(void)) {
    atomic(x, ^{
        addAll(set, BagChangeNotes(statusOf(x, seat), aList(a, @"add_items"), aList(a, @"remove_items"), notes));
        if (set.count) x.emit(@[change(seat, set, shown())]);
    });
}

// ---------- 敌人 ----------

static OD *findEnemy(GameState *s, NSString *name) {
    NSString *n = name.trimmed;
    NSArray *npcs = Where(jarr(s.combat, @"order"), ^BOOL(OD *c) { return !jtext(c, @"seatId"); });
    OD *exact = First(npcs, ^BOOL(OD *c) { return [c[@"id"] isEqual:n] || [c[@"name"] isEqual:n]; });
    if (exact || !n.length) return exact;
    NSArray *near = Where(npcs, ^BOOL(OD *c) { return [c[@"name"] has:n] || [n has:c[@"name"]]; });
    return near.count == 1 ? near[0] : nil;
}
static OD *replaced(NSDictionary *combat, NSDictionary *c) { return With(combat, @"order", Each(combat[@"order"], ^id(OD *o) { return [o[@"id"] isEqual:c[@"id"]] ? c : o; }), nil); }
static OD *combatEvent(NSDictionary *c, NSString *note) { return Event(@"combat", @"combat", c, @"note", note.length ? note : nil, @"vis", @"public", nil); }

/// 从登记的生命里扣除。o：armor 指定护甲、half、head、halfArmor、ignoreArmor、critical。没有登记生命时返回空串
static NSString *hurtEnemy(ActionContext *x, NSDictionary *target, int amount, NSDictionary *o) {
    __block NSString *said = @"";
    atomic(x, ^{
        OD *combat = x.state().combat, *e = First(jarr(combat, @"order"), ^BOOL(OD *c) { return [c[@"id"] isEqual:target[@"id"]]; });
        if (!jnum(e, @"hp") || !jnum(e, @"hpMax")) return;
        BOOL head = jbool(o, @"head"), ignore = jbool(o, @"ignoreArmor"), worn = NO;
        NSNumber *given = jnum(o, @"armor"), *armor = jnum(e, @"armor"), *headArmor = jnum(e, @"headArmor");
        int raw = jbool(o, @"half") ? amount / 2 : amount, taken = raw, blocked = 0;
        if (IS(x.system, "cpred")) {
            int sp = ignore ? 0 : (given ?: (head ? headArmor ?: armor : armor)).intValue, real = jbool(o, @"halfArmor") ? (sp + 1) / 2 : sp, through = MAX(0, raw - real);
            blocked = MIN(real, raw);
            if (through > 0 && real > 0 && !ignore && !given) {
                if (head && headArmor.intValue > 0) { headArmor = @(headArmor.intValue - 1); worn = YES; }
                else if (!head && armor.intValue > 0) { armor = @(armor.intValue - 1); worn = YES; }
            }
            taken = through * (head ? 2 : 1) + (jbool(o, @"critical") ? 5 : 0);
        } else if (!IS(x.system, "dnd5e")) {
            int real = ignore ? 0 : MAX(0, (given ?: armor).intValue);
            blocked = MIN(real, raw);
            taken = MAX(0, raw - real);
        }
        int hp = MAX(0, jint(e, @"hp") - taken), max = jint(e, @"hpMax");
        NSString *injury = EnemyInjury(hp, max);
        x.emit(@[combatEvent(replaced(combat, With(e, @"hp", @(hp), @"armor", armor, @"headArmor", headArmor, @"injury", injury, nil)), F(@"%@：%@", e[@"name"], injury))]);
        said = F(@"%@ %@失去 %d 点生命（剩余 %d/%d，%@%@）", e[@"name"], blocked > 0 ? F(@"护甲挡下 %d 点，", blocked) : @"", taken, hp, max, injury, worn ? F(@"，护甲磨损为 %@", head ? headArmor : armor) : @"");
    });
    return said;
}
/// apply_damage 写了敌人的名字时，直接扣敌人的生命；不是敌人时返回 nil
static OD *enemyInstead(ActionContext *x, NSString *who) {
    if (Try(^{ FindSeat(x.state(), who); }) == nil) return nil;
    OD *e = findEnemy(x.state(), who);
    return jnum(e, @"hp") ? e : nil;
}
static OD *enemyRoll(ActionContext *x, NSDictionary *e, NSDictionary *a) {
    OD *d = DiceRoll(aStr(a, @"damage", nil), x.rng);
    if (jarr(d, @"groups").count) x.emit(@[rollEvent(F(@"对%@的伤害", e[@"name"]), d, NO)]);
    return d;
}

// ---------- 第七版 ----------

/// options：difficulty、bonus、hidden、reason、pushed、final（不能花幸运也不能孤注一掷）、checkId
/// 返回 {result, name, luckSpent}
static OD *doCheck(ActionContext *x, NSDictionary *seat, NSString *skill, NSDictionary *o) {
    OD *card = cardOf(seat);
    BOOL hidden = jbool(o, @"hidden"), pushed = jbool(o, @"pushed"), final = jbool(o, @"final"), person = human(seat) && !hidden;
    NSString *reason = jget(o, @"reason"), *checkId = jtext(o, @"checkId") ?: NewId();
    if (person) [x.gates confirmRoll:seat what:F(@"%@检定%@", ResolveValue(card, skill, statusOf(x, seat))[@"name"], reason.length ? [@"：" stringByAppendingString:reason] : @"")];
    // 等待期间数值可能已变化，掷骰前才取
    OD *v = ResolveValue(card, skill, statusOf(x, seat));
    __block OD *result = Check(jint(v, @"value"), jtext(o, @"difficulty") ?: @"regular", jint(o, @"bonus"), x.rng);
    OD *(^event)(NSNumber *) = ^OD *(NSNumber *spent) {
        return Event(@"check", @"checkId", checkId, @"seatId", seat[@"id"], @"name", SeatName(seat), @"skillName", v[@"name"], @"result", result, @"pushed", pushed ? @YES : nil, @"final", final ? @YES : nil,
            @"luckSpent", spent, @"reason", reason, @"vis", hiddenVis(hidden), nil);
    };
    x.emit(@[event(nil)]);

    // 幸运与理智检定、孤注一掷不能花费幸运
    int spent = 0, cost = LuckCost(result);
    if (person && !pushed && !final && !IS(v[@"kind"], "luck") && !IS(v[@"kind"], "san") && cost >= 0 && cost <= jint(statusOf(x, seat), @"luck") && [x.gates offerLuck:seat result:result cost:cost]) {
        spent = cost;
        result = With(result, @"success", @YES, @"level", result[@"difficulty"], nil);
        x.emit(@[event(@(cost)), change(seat, Obj(@"luck", @(MAX(0, jint(statusOf(x, seat), @"luck") - cost)), nil), F(@"花费 %d 点幸运", cost))]);
    }
    NSArray *ticked = jarr(statusOf(x, seat), @"ticked");
    NSString *name = v[@"name"];
    // 用了奖励骰或幸运的成功不记成长
    if (jbool(result, @"success") && IS(v[@"kind"], "skill") && !spent && jint(result[@"roll"], @"bonus") <= 0 && ![name isEqual:CREDIT] && ![name isEqual:MYTHOS] && ![ticked containsObject:name])
        x.emit(@[With(change(seat, Obj(@"ticked", [ticked arrayByAddingObject:name], nil), @""), @"vis", hiddenVis(hidden), nil)]);
    return Obj(@"result", result, @"name", name, @"luckSpent", @(spent), nil);
}

NSString *PushCheck(ActionContext *x, NSString *checkId) {
    NSArray *past = Where(x.state().events, ^BOOL(OD *e) { return IS(e[@"type"], "check") && [e[@"checkId"] isEqual:checkId]; });
    OD *last = past.lastObject;
    if (!jtext(last, @"seatId")) Fail(@"找不到这次检定");
    if (First(past, ^BOOL(OD *e) { return jbool(e, @"pushed"); })) Fail(@"同一次检定只能孤注一掷一次");
    if (jbool(last, @"final")) Fail(@"这类检定不能孤注一掷");
    OD *old = last[@"result"];
    if (!CanPush(old)) Fail(@"只有失败且不是大失败的检定才能孤注一掷");
    OD *seat = FindSeat(x.state(), last[@"seatId"]);
    OD *r = doCheck(x, seat, last[@"skillName"], Obj(@"difficulty", old[@"difficulty"], @"bonus", @(jint(old[@"roll"], @"bonus")), @"hidden", Bool(IS(jget(last, @"vis"), "kp")), @"reason", jget(last, @"reason"), @"pushed", @YES, @"checkId", checkId, nil));
    return F(@"%@孤注一掷 %@：%@", SeatName(seat), r[@"name"], CheckDescribe(r[@"result"]));
}

static NSString *requestCheck(ActionContext *x, NSDictionary *a) {
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil));
    OD *r = doCheck(x, seat, aStr(a, @"skill", nil), Obj(@"difficulty", aDifficulty(a), @"bonus", @(aBonus(a)), @"hidden", Bool(aBool(a, @"hidden", NO)), @"reason", aStr(a, @"reason", @""), nil));
    int spent = jint(r, @"luckSpent");
    return F(@"%@ %@：%@%@", SeatName(seat), r[@"name"], CheckDescribe(r[@"result"]), spent > 0 ? F(@"（花费 %d 点幸运改为成功）", spent) : @"");
}

static OD *npcEvent(NSString *npc, NSString *skill, NSDictionary *r, BOOL hidden) { return Event(@"check", @"checkId", NewId(), @"name", npc, @"skillName", skill, @"result", r, @"vis", hiddenVis(hidden), nil); }

static NSString *npcCheck(ActionContext *x, NSDictionary *a) {
    NSString *npc = aStr(a, @"npc", nil), *skill = aStr(a, @"skill", nil);
    BOOL hidden = aBool(a, @"hidden", YES);
    int value = aInt(a, @"value", 1, 999);
    NSString *difficulty = aDifficulty(a);
    OD *r = Check(value, difficulty, aBonus(a), x.rng);
    x.emit(@[npcEvent(npc, skill, r, hidden)]);
    return F(@"%@ %@：%@", npc, skill, CheckDescribe(r));
}

static NSString *opposedCheck(ActionContext *x, NSDictionary *a) {
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil));
    NSString *npc = aStr(a, @"npc", nil), *npcSkill = aStr(a, @"npc_skill", nil), *me = SeatName(seat);
    int npcValue = aInt(a, @"npc_value", 1, 999);
    BOOL melee = IS(aChoice(a, @"kind", @"opposed", @[@"opposed", @"melee"]), "melee");
    BOOL attacking = IS(aChoice(a, @"attacker", @"npc", @[@"investigator", @"npc"]), "investigator");
    BOOL dodge = IS(aChoice(a, @"defense", @"dodge", @[@"dodge", @"fightback"]), "dodge");
    NSString *skill = aStr(a, @"skill", nil);
    OD *mine = doCheck(x, seat, skill, Obj(@"bonus", @(aBonus(a)), @"final", @YES, @"reason", F(@"与%@对抗", npc), nil)), *my = mine[@"result"];
    OD *theirs = Check(npcValue, @"regular", 0, x.rng);
    x.emit(@[npcEvent(npc, npcSkill, theirs, NO)]);
    NSString *verdict;
    if (!melee) {
        NSString *w = Opposed(jint(my, @"skill"), my[@"level"], npcValue, theirs[@"level"]);
        verdict = IS(w, "a") ? F(@"%@获胜", me) : IS(w, "b") ? F(@"%@获胜", npc) : @"平局，双方僵持";
    } else {
        NSString *atk = attacking ? me : npc, *def = attacking ? npc : me;
        NSString *w = attacking ? ResolveMelee(my[@"level"], theirs[@"level"], dodge) : ResolveMelee(theirs[@"level"], my[@"level"], dodge);
        verdict = IS(w, "none") ? @"双方都没有命中" : IS(w, "attacker") ? F(@"%@命中，应掷伤害", atk) : dodge ? F(@"%@成功闪避", def) : F(@"%@反击命中，应掷伤害", def);
    }
    return F(@"%@ %@：%@\n%@ %@：%@\n判定：%@", me, mine[@"name"], CheckDescribe(my), npc, npcSkill, CheckDescribe(theirs), verdict);
}

static NSString *rollDice(ActionContext *x, NSDictionary *a) {
    NSString *label = aStr(a, @"label", @"掷骰");
    BOOL hidden = aBool(a, @"hidden", NO);
    OD *r = DiceRoll(aStr(a, @"expr", nil), x.rng);
    x.emit(@[rollEvent(label, r, hidden)]);
    return F(@"%@：%@ = %d", label, r[@"expr"], jint(r, @"total"));
}

static NSString *sanCheck(ActionContext *x, NSDictionary *a) {
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil));
    NSString *me = SeatName(seat), *reason = aStr(a, @"reason", @""), *loss = aStr(a, @"loss", nil);
    // 先检查格式，免得玩家点了掷骰才报错
    ParseSanLoss(loss);
    if (jint(statusOf(x, seat), @"san") <= 0) Fail(@"%@的理智已经归零", me);
    if (human(seat)) [x.gates confirmRoll:seat what:F(@"理智检定%@", reason.length ? [@"：" stringByAppendingString:reason] : @"")];
    OD *st = statusOf(x, seat);
    OD *r = SanCheck(jint(st, @"san"), jint(st, @"dayStartSan"), jint(st, @"sanLostToday"), loss, 0, x.rng);
    BOOL permanent = jbool(r, @"permanent"), indefinite = jbool(r, @"indefinite");
    NSString *sanity = permanent ? @"permanent" : indefinite && !IS(st[@"sanity"], "permanent") ? @"indefinite" : nil;
    int before = jint(r, @"before"), after = jint(r, @"after"), lost = jint(r, @"loss");
    x.emit(@[Event(@"san", @"seatId", seat[@"id"], @"reason", reason, @"expr", loss, @"result", r, @"vis", @"public", nil),
        change(seat, Obj(@"san", @(after), @"sanLostToday", @(jint(st, @"sanLostToday") + lost), @"sanity", sanity, nil), lost ? F(@"理智 %d → %d", before, after) : @"")]);
    // 疯狂发作按轮数倒数，战斗中自动解除
    NSString *(^bout)(NSString *, BOOL) = ^NSString *(NSString *say, BOOL temporary) {
        OD *mad = RollMadness(x.rng);
        atomic(x, ^{
            OD *cur = statusOf(x, seat);
            NSString *name = [@"疯狂发作：" stringByAppendingString:mad[@"symptom"]];
            NSArray *had = jarr(cur, @"conditions");
            x.emit(@[change(seat, Obj(@"sanity", temporary && IS(cur[@"sanity"], "ok") ? @"temporary" : nil, @"conditions", [had containsObject:name] ? had : [had arrayByAddingObject:name],
                @"conditionRounds", With(jmap(cur, @"conditionRounds"), name, mad[@"rounds"], nil), nil), F(@"%@%@（%@ 轮）", say, mad[@"symptom"], mad[@"rounds"]))]);
        });
        return F(@"%@（%@），持续 %@ 轮", mad[@"symptom"], mad[@"description"], mad[@"rounds"]);
    };
    NSMutableArray *notes = [@[F(@"%@ 理智检定：掷出 %d，%@，损失 %d 点，理智 %d → %d", me, jint(r[@"roll"], @"value"), jbool(r, @"fumble") ? @"大失败" : jbool(r, @"success") ? @"成功" : @"失败", lost, before, after)] mutableCopy];
    if (permanent) [notes addObject:F(@"%@理智归零，陷入永久疯狂，不再受玩家控制", me)];
    else {
        BOOL mad = NO;
        if (jbool(r, @"needsIntCheck")) {
            if (jbool(doCheck(x, seat, @"智力", Obj(@"reason", @"是否理解了眼前的恐怖", @"final", @YES, nil))[@"result"], @"success")) {
                mad = YES;
                [notes addObject:F(@"智力检定成功，%@陷入疯狂发作：%@", me, bout(@"陷入疯狂发作：", !indefinite))];
            } else [notes addObject:@"智力检定失败，压抑了记忆，没有陷入临时疯狂"];
        }
        if (indefinite) {
            [notes addObject:F(@"当日损失已达五分之一，%@陷入不定期疯狂", me)];
            if (!mad) [notes addObject:[@"发作症状：" stringByAppendingString:bout(@"疯狂发作：", NO)]];
        }
    }
    return Join(notes, @"。");
}

static OD *cocWeapon(NSDictionary *seat, NSString *name) {
    NSArray *all = jarr(cardOf(seat), @"weapons");
    NSString *n = name.trimmed;
    OD *w = First(all, ^BOOL(OD *x) { return [x[@"name"] isEqual:n]; });
    if (!w && n.length) w = First(all, ^BOOL(OD *x) { return [x[@"name"] has:n] || [n has:x[@"name"]]; });
    if (w) return w;
    if (IS(n, "徒手") || IS(n, "拳头") || IS(n, "斗殴")) return WeaponFrom(Obj(@"name", @"徒手", @"skill", BRAWL, @"damage", @"1D3+DB", nil));
    Fail(@"%@没有“%@”。可用武器：%@", SeatName(seat), name, Join([Each(all, ^id(OD *x) { return x[@"name"]; }) arrayByAddingObject:@"徒手"], @"、"));
}
static BOOL isBest(NSString *level) { return IS(level, "extreme") || IS(level, "critical"); }

static NSString *cocAttack(ActionContext *x, NSDictionary *a) {
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil)), *c = cardOf(seat), *w = cocWeapon(seat, aStr(a, @"weapon", nil));
    NSString *me = SeatName(seat), *weapon = w[@"name"];
    int maxAmmo = WeaponInt(jstr(w, @"ammo"), 0);
    int (^ammo)(void) = ^int { return jintOr(jmap(statusOf(x, seat), @"ammo"), weapon, maxAmmo); };
    void (^setAmmo)(int, NSString *) = ^(int n, NSString *note) {
        atomic(x, ^{ x.emit(@[change(seat, Obj(@"ammo", With(jmap(statusOf(x, seat), @"ammo"), weapon, @(n), nil), nil), note)]); });
    };
    if (aBool(a, @"reload", NO)) {
        if (maxAmmo <= 0) Fail(@"%@不需要装填弹药", weapon);
        setAmmo(maxAmmo, F(@"%@装填弹药至 %d/%d", weapon, maxAmmo, maxAmmo));
        return F(@"%@为%@装填弹药至 %d/%d", me, weapon, maxAmmo, maxAmmo);
    }
    NSString *target = aStr(a, @"target", nil), *skill = jstr(w, @"skill"), *db = DerivedOf(c)[@"db"];
    OD *enemy = findEnemy(x.state(), target);
    NSNumber *armor = aOpt(a, @"armor", 0, 999);
    BOOL impale = aBool(a, @"impale", IsImpaling(w)), gun = ([skill hasPrefix:@"射击:"] && ![skill has:@"弓"]) || maxAmmo > 0;
    NSString *mode = aChoice(a, @"mode", gun ? @"single" : @"melee", @[@"single", @"multi", @"auto", @"melee"]), *difficulty = aDifficulty(a);
    int bonus = aBonus(a);
    if (!skill.length) skill = gun ? @"射击:手枪" : BRAWL;
    NSString *damage = jtext(w, @"damage") ?: @"1D3+DB", *shown = ReplaceDb(damage, db);
    // 伤害写法不对时，掷骰前就报错
    DiceRange(shown);

    NSString *(^resolve)(int, int) = ^NSString *(int normal, int best) {
        int all = 0;
        NSMutableArray *details = [NSMutableArray new];
        for (int i = 0; i < normal + best; i++) {
            OD *d = CocDamage(damage, db, i >= normal, impale, x.rng);
            all += jint(d, @"total");
            [details addObject:i < normal ? F(@"普通 %@", d[@"total"]) : jbool(d, @"impaled") ? F(@"贯穿 %@（满伤 %@+掷 %@）", d[@"total"], d[@"maxPart"], d[@"roll"][@"total"]) : F(@"极难满伤 %@", d[@"total"])];
        }
        NSString *label = F(@"%@伤害%@", weapon, normal + best > 1 ? F(@"（命中 %d 发）", normal + best) : best ? (impale ? @"（贯穿）" : @"（满伤）") : @"");
        x.emit(@[rollEvent(label, Obj(@"expr", shown, @"total", @(all), @"groups", @[], nil), NO)]);
        NSString *msg = F(@"造成 %d 点伤害%@", all, details.count > 1 || best ? F(@"（%@）", Join(details, @"，")) : @""), *took = enemy ? hurtEnemy(x, enemy, all, Obj(@"armor", armor, nil)) : @"";
        return took.length ? F(@"%@。%@", msg, took) : F(@"%@，请结合%@的护甲处理", msg, target);
    };

    if (!IS(mode, "melee")) {
        int shots = aIntOr(a, @"shots", 1, 100, IS(mode, "auto") ? 3 : IS(mode, "multi") ? 2 : 1);
        if (maxAmmo > 0 && ammo() < shots) Fail(@"%@弹药不足（剩余 %d/%d），请先装填或减少发数", weapon, ammo(), maxAmmo);
        BOOL one = IS(mode, "single");
        ResolveValue(c, skill, statusOf(x, seat));
        if (human(seat)) [x.gates confirmRoll:seat what:F(@"%@射击（%@）", weapon, target)];
        OD *v = ResolveValue(c, skill, statusOf(x, seat)), *fire = CocFirearm(jint(v, @"value"), difficulty, bonus, WeaponInt(jstr(w, @"malfunction"), 100), mode, shots, x.rng);
        NSString *name = v[@"name"];
        int normal = jint(fire, @"normalHits"), best = jint(fire, @"impaleHits"), used = jint(fire, @"ammoUsed"), i = 0;
        BOOL jam = jbool(fire, @"malfunctioned");
        OD *(^event)(OD *, NSNumber *, NSString *, BOOL) = ^OD *(OD *r, NSNumber *spent, NSString *why, BOOL final) {
            return Event(@"check", @"checkId", NewId(), @"seatId", seat[@"id"], @"name", me, @"skillName", name, @"result", r, @"final", final ? @YES : nil, @"luckSpent", spent, @"reason", why, @"vis", @"public", nil);
        };
        NSMutableArray *lines = [NSMutableArray new];
        for (OD *y in fire[@"volleys"]) {
            i++;
            NSString *burst = F(@"第 %d 轮点射（%@ 发）", i, y[@"bullets"]);
            if (jbool(y, @"impossible")) { [lines addObject:F(@"%@：难度过高无法命中", burst)]; continue; }
            // 连发的每一轮不能单独孤注一掷
            x.emit(@[event(y[@"check"], nil, one ? F(@"射击%@", target) : F(@"射击%@（第 %d 轮，%@ 发）", target, i, y[@"bullets"]), !one)]);
            [lines addObject:F(@"%@：%@%@", one ? F(@"%@ %@", me, name) : burst, CheckDescribe(y[@"check"]), jbool(y, @"malfunctioned") ? @"【故障卡壳！】" : @"")];
        }
        OD *only = one ? fire[@"volleys"][0][@"check"] : nil;
        int cost = only && !jam && human(seat) && !jbool(only, @"success") ? LuckCost(only) : -1;
        if (cost >= 0 && cost <= jint(statusOf(x, seat), @"luck") && [x.gates offerLuck:seat result:only cost:cost]) {
            OD *up = With(only, @"success", @YES, @"level", only[@"difficulty"], nil);
            x.emit(@[event(up, @(cost), F(@"射击%@", target), NO), change(seat, Obj(@"luck", @(MAX(0, jint(statusOf(x, seat), @"luck") - cost)), nil), F(@"花费 %d 点幸运", cost))]);
            best = isBest(up[@"level"]);
            normal = !best;
            lines[lines.count - 1] = F(@"%@ %@：%@（花费 %d 点幸运改为成功）", me, name, CheckDescribe(up), cost);
        }
        if (maxAmmo > 0) {
            int now = ammo(), left = MAX(0, now - used);
            setAmmo(left, F(@"%@弹药 %d → %d", weapon, now, left));
            [lines addObject:F(@"弹药 %d → %d/%d", now, left, maxAmmo)];
        }
        if (jam) [lines addObject:F(@"%@发生故障卡壳，剩余子弹未能射出", weapon)];
        [lines addObject:normal + best > 0 ? resolve(normal, best) : @"没有命中"];
        return Join(lines, @"\n");
    }

    // 近战
    NSString *defense = aChoice(a, @"defense", @"none", @[@"none", @"dodge", @"fightback"]);
    if (IS(defense, "none") || !jget(a, @"npc_value")) {
        OD *r = doCheck(x, seat, skill, Obj(@"difficulty", difficulty, @"bonus", @(bonus), @"reason", F(@"攻击%@", target), nil))[@"result"];
        NSString *line = F(@"%@用%@攻击%@：%@", me, weapon, target, CheckDescribe(r));
        if (!jbool(r, @"success")) return F(@"%@，没有命中", line);
        BOOL best = isBest(r[@"level"]);
        return F(@"%@。\n%@", line, resolve(!best, best));
    }
    BOOL dodge = IS(defense, "dodge");
    NSString *npcSkill = aStr(a, @"npc_skill", dodge ? @"闪避" : @"格斗");
    int npcValue = aInt(a, @"npc_value", 1, 999);
    OD *mine = doCheck(x, seat, skill, Obj(@"bonus", @(bonus), @"final", @YES, @"reason", F(@"用%@攻击%@", weapon, target), nil)), *my = mine[@"result"], *theirs = Check(npcValue, @"regular", 0, x.rng);
    x.emit(@[npcEvent(target, npcSkill, theirs, NO)]);
    NSString *winner = ResolveMelee(my[@"level"], theirs[@"level"], dodge), *head = F(@"%@ %@：%@\n%@ %@：%@", me, mine[@"name"], CheckDescribe(my), target, npcSkill, CheckDescribe(theirs));
    if (IS(winner, "attacker")) {
        BOOL best = isBest(my[@"level"]);
        return F(@"%@\n判定：%@命中。\n%@", head, me, resolve(!best, best));
    }
    return F(@"%@\n判定：%@", head, IS(winner, "none") ? @"双方都没有命中" : dodge ? F(@"%@成功闪避", target) : F(@"%@反击命中，应对%@调用 apply_damage", target, me));
}

static NSString *hurt(ActionContext *x, NSDictionary *seat, int amount, int armor, NSString *reason, OD *roll) {
    NSString *me = SeatName(seat);
    OD *st = statusOf(x, seat);
    if (IS(st[@"life"], "dead")) Fail(@"%@已经死亡", me);
    OD *r = ApplyDamage(jint(st, @"hp"), jint(DerivedOf(cardOf(seat)), @"hpMax"), jbool(st, @"majorWound"), amount, armor);
    NSString *life = r[@"life"];
    NSMutableArray *notes = [@[F(@"受到 %d 点伤害，生命 %d → %d", jint(r, @"damage"), jint(st, @"hp"), jint(r, @"hp"))] mutableCopy];
    if (jbool(r, @"newMajorWound")) [notes addObject:@"受到重伤"];
    if (!IS(life, "ok")) [notes addObject:IS(life, "unconscious") ? @"陷入昏迷" : IS(life, "dying") ? @"濒死，需尽快急救" : @"当场死亡"];
    OD *e = change(seat, Obj(@"hp", r[@"hp"], @"majorWound", r[@"majorWound"], @"life", life, nil), noteOf([@[reason] arrayByAddingObjectsFromArray:notes]));
    x.emit(roll ? @[roll, e] : @[e]);
    if (jbool(r, @"needsConCheck")) {
        BOOL ok = jbool(doCheck(x, seat, @"体质", Obj(@"reason", @"重伤后保持清醒", @"final", @YES, nil))[@"result"], @"success");
        if (!ok) x.emit(@[change(seat, Obj(@"life", @"unconscious", nil), @"因重伤昏迷")]);
        [notes addObject:ok ? @"体质检定成功，仍保持清醒" : @"体质检定失败，昏迷"];
    }
    return [me stringByAppendingString:Join(notes, @"，")];
}

static NSString *applyDamage(ActionContext *x, NSDictionary *a) {
    OD *enemy = enemyInstead(x, aStr(a, @"investigator", nil));
    if (enemy) {
        NSNumber *given = aOpt(a, @"armor", 0, 999);
        return hurtEnemy(x, enemy, jint(enemyRoll(x, enemy, a), @"total"), Obj(@"armor", given, nil));
    }
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil));
    int armor = aIntOr(a, @"armor", 0, 999, 0);
    NSString *reason = aStr(a, @"reason", @"");
    if (IS(statusOf(x, seat)[@"life"], "dead")) Fail(@"%@已经死亡", SeatName(seat));
    OD *roll = DiceRoll(aStr(a, @"damage", nil), x.rng);
    return hurt(x, seat, jint(roll, @"total"), armor, reason, jarr(roll, @"groups").count ? rollEvent(F(@"对%@的伤害", SeatName(seat)), roll, NO) : nil);
}

static NSString *updateStatus(ActionContext *x, NSDictionary *a) {
    OD *seat = FindSeat(x.state(), aStr(a, @"investigator", nil)), *card = cardOf(seat);
    NSString *me = SeatName(seat);
    int hp = aIntOr(a, @"hp", -999, 999, 0), mp = aIntOr(a, @"mp", -999, 999, 0), sanBy = aIntOr(a, @"san", -999, 999, 0), luck = aIntOr(a, @"luck", -999, 999, 0), mythos = aIntOr(a, @"mythos", 0, 99, 0);
    checkLists(a);
    NSArray *addC = aList(a, @"add_conditions"), *delC = aList(a, @"remove_conditions");
    NSString *reload = aStr(a, @"reload_weapon", @"");
    // 物品名不对时先报错，免得伤害已经写入
    BagChangeNotes(statusOf(x, seat), aList(a, @"add_items"), aList(a, @"remove_items"), nil);
    BOOL heal = aBool(a, @"heal_major_wound", NO), recover = aBool(a, @"recover_sanity", NO);
    NSString *reason = aStr(a, @"reason", @"");
    NSMutableArray *notes = [NSMutableArray new];
    if (hp < 0) [notes addObject:[hurt(x, seat, -hp, 0, reason, nil) substringFromIndex:me.length]];
    OD *d = DerivedOf(card), *st = statusOf(x, seat), *set = [OD new], *skills = jmap(st, @"skills");
    NSNumber *(^shift)(NSString *, int, int, int) = ^NSNumber *(NSString *label, int from, int by, int max) {
        int to = Clamp(from + by, 0, MAX(max, 0));
        [notes addObject:F(@"%@ %d → %d", label, from, to)];
        return @(to);
    };
    int known = jnum(skills, MYTHOS) ? jint(skills, MYTHOS) : jint(jmap(card, @"skills"), MYTHOS);
    if (mythos > 0) {
        known = shift(MYTHOS, known, mythos, 99).intValue;
        set[@"skills"] = With(skills, MYTHOS, @(known), nil);
    }
    if (hp > 0) {
        if (IS(st[@"life"], "dead")) Fail(@"%@已经死亡", me);
        set[@"hp"] = shift(@"生命", jint(st, @"hp"), hp, jint(d, @"hpMax"));
        set[@"life"] = @"ok";
    }
    if (mp) set[@"mp"] = shift(@"魔法", jint(st, @"mp"), mp, jint(d, @"mpMax"));
    if (luck) set[@"luck"] = shift(@"幸运", jint(st, @"luck"), luck, 99);
    // 神话知识增长会压低理智上限
    int now = jint(st, @"san"), san = Clamp(now + sanBy, 0, 99 - known);
    if (san != now) {
        [notes addObject:F(@"理智 %d → %d", now, san)];
        set[@"san"] = @(san);
        if (san < now) set[@"sanLostToday"] = @(jint(st, @"sanLostToday") + now - san);
        if (!san) set[@"sanity"] = @"permanent";
    }
    if (heal) {
        set[@"majorWound"] = @NO;
        if (jbool(st, @"majorWound")) [notes addObject:@"重伤痊愈"];
    }
    if (recover && !IS(st[@"sanity"], "permanent") && san > 0) {
        set[@"sanity"] = @"ok";
        NSArray *mad = Where(jarr(st, @"conditions"), ^BOOL(NSString *c) { return [c hasPrefix:@"疯狂发作"]; });
        delC = [delC arrayByAddingObjectsFromArray:mad];
        if (!IS(st[@"sanity"], "ok") || mad.count) [notes addObject:@"恢复神智"];
    }
    mergeConditions(st, addC, delC, aMap(a, @"condition_rounds"), set, notes);
    if (reload.length) {
        OD *w = cocWeapon(seat, reload);
        int max = WeaponInt(jstr(w, @"ammo"), 0);
        if (max <= 0) Fail(@"%@不需要装填弹药", w[@"name"]);
        set[@"ammo"] = With(jmap(st, @"ammo"), w[@"name"], @(max), nil);
        [notes addObject:F(@"%@装填至 %d/%d", w[@"name"], max, max)];
    }
    saveStatus(x, seat, a, set, notes, ^{ return noteOf([@[reason] arrayByAddingObjectsFromArray:notes]); });
    return F(@"%@：%@", me, notes.count ? Join(notes, @"；") : @"没有变化");
}

static NSString *newDay(ActionContext *x) {
    GameState *s = x.state();
    x.emit(Each(s.investigators, ^id(OD *seat) { return change(seat, Obj(@"dayStartSan", @(jint(s.status[seat[@"id"]], @"san")), @"sanLostToday", @0, nil), @"新的一天"); }));
    return @"已进入新的一天";
}

// ---------- 各规则共用 ----------

static OD *only(ActionContext *x, NSArray *names) { return Obj(@"seats", Each(names, ^id(NSString *n) { return FindSeat(x.state(), n)[@"id"]; }), nil); }

static NSString *giveClue(ActionContext *x, NSDictionary *a) {
    NSString *title = aStr(a, @"title", nil), *text = aStr(a, @"text", nil);
    NSArray *to = aList(a, @"to");
    OD *old = First(x.state().clues, ^BOOL(OD *c) { return [c[@"title"] isEqual:title]; });
    x.emit(@[Event(@"clue", @"clueId", jtext(old, @"clueId") ?: NewId(), @"title", title, @"text", text, @"vis", to.count ? only(x, to) : @"public", nil)]);
    return F(@"线索“%@”已记录", title);
}

static NSString *setScene(ActionContext *x, NSDictionary *a) {
    NSString *title = aStr(a, @"title", nil), *time = aStr(a, @"time", @"");
    x.emit(@[Event(@"scene", @"title", title, @"description", aStr(a, @"description", @""), @"time", time.length ? time : nil, @"vis", @"public", nil)]);
    return F(@"场景已切换为“%@”", title);
}

static NSString *whisper(ActionContext *x, NSDictionary *a) {
    NSArray *to = aList(a, @"to");
    if (!to.count) Fail(@"参数不正确：to 不能为空");
    x.emit(@[Event(@"message", @"channel", @"narration", @"speaker", @"KP", @"text", aStr(a, @"text", nil), @"vis", only(x, to), nil)]);
    return @"已私下告知";
}

static OD *combatant(NSString *id, NSString *name, int dex, NSString *seatId) { return Obj(@"id", id, @"name", name, @"dex", @(dex), @"seatId", seatId, nil); }
static OD *makeNpc(ActionContext *x, NSString *id, NSDictionary *n, int dex) {
    BOOL dnd = IS(x.system, "dnd5e"), cp = IS(x.system, "cpred");
    NSNumber *hp = aOpt(n, @"hp", 1, 9999), *armor = dnd ? aOpt(n, @"ac", 1, 40) : cp ? aOpt(n, @"sp", 0, 30) : aOpt(n, @"armor", 0, 999);
    return Obj(@"id", id, @"name", aStr(n, @"name", nil), @"dex", @(dex), @"hp", hp, @"hpMax", hp, @"armor", armor, @"headArmor", cp ? aOpt(n, @"head_sp", 0, 30) ?: armor : nil,
        @"injury", hp ? EnemyInjury(hp.intValue, hp.intValue) : nil, nil);
}
/// 先攻或敏捷从高到低；相同的保持原来的先后
static NSArray *byTurn(NSArray *order) { return Sorted(order, ^NSComparisonResult(id p, id q) { return [q[@"dex"] compare:p[@"dex"]]; }); }

static NSString *combatUpdate(ActionContext *x, NSDictionary *a, OD *c) {
    OD *e = findEnemy(x.state(), aStr(a, @"target", nil));
    if (!e) Fail(@"战斗中没有叫“%@”的敌人", aStr(a, @"target", nil));
    BOOL dnd = IS(x.system, "dnd5e"), cp = IS(x.system, "cpred");
    NSMutableArray *notes = [NSMutableArray new];
    NSNumber *by = aOpt(a, @"hp", -999, 999), *hp = jnum(e, @"hp"), *max = jnum(e, @"hpMax");
    if (by && hp && max) {
        hp = @(Clamp(hp.intValue + by.intValue, 0, max.intValue));
        [notes addObject:EnemyInjury(hp.intValue, max.intValue)];
    }
    NSNumber *armor = (dnd ? aOpt(a, @"ac", 1, 40) : cp ? aOpt(a, @"sp", 0, 30) : aOpt(a, @"armor", 0, 999)) ?: jnum(e, @"armor"), *head = (cp ? aOpt(a, @"head_sp", 0, 30) : nil) ?: jnum(e, @"headArmor");
    OD *set = [OD new];
    mergeConditions(e, aList(a, @"add_conditions"), aList(a, @"remove_conditions"), aMap(a, @"condition_rounds"), set, notes);
    OD *next = With(e, @"hp", hp, @"armor", armor, @"headArmor", head, @"injury", hp && max ? EnemyInjury(hp.intValue, max.intValue) : jtext(e, @"injury"), nil);
    if (set.count) next = With(next, @"conditions", jarr(set, @"conditions").count ? set[@"conditions"] : nil, @"conditionRounds", [jmap(set, @"conditionRounds") count] ? set[@"conditionRounds"] : nil, nil);
    NSString *note = notes.count ? F(@"%@：%@", e[@"name"], Join(notes, @"；")) : F(@"%@状态已更新", e[@"name"]);
    x.emit(@[combatEvent(replaced(c, next), note)]);
    return F(@"%@%@", note, hp && max ? F(@"（生命 %@/%@）", hp, max) : @"");
}

static NSString *combat(ActionContext *x, NSDictionary *a) {
    GameState *s = x.state();
    BOOL coc = IS(x.system, "coc7");
    NSString *action = aChoice(a, @"action", @"", @[@"start", @"next", @"end", @"add", @"update"]);
    if (IS(action, "end")) {
        if (s.combat) x.emit(@[combatEvent(nil, nil)]);
        return @"战斗结束";
    }
    int (^place)(OD *) = ^int(OD *n) { return coc ? aInt(n, @"dex", 0, 999) : x.rng(IS(x.system, "cpred") ? 10 : 20) + aIntOr(n, @"initiative", -99, 99, 0); };
    // 写入战斗，并把没有棋子的参战者放上地图。返回放置说明
    NSString *(^begin)(OD *, NSString *) = ^NSString *(OD *c, NSString *note) {
        OD *spots = BattlePlace(s, c);
        x.emit(spots ? @[combatEvent(c, note), spots] : @[combatEvent(c, note)]);
        return BattlePlaceText(s, spots) ?: @"";
    };
    if (IS(action, "start")) {
        NSArray *npcs = aObjects(a, @"npcs"), *able = Where(s.investigators, ^BOOL(OD *seat) { return IS(s.status[seat[@"id"]][@"life"], "ok"); });
        // 先读完 NPC 参数再掷骰
        for (OD *n in npcs) { makeNpc(x, @"", n, 0); if (coc) aInt(n, @"dex", 0, 999); else aIntOr(n, @"initiative", -99, 99, 0); }
        NSMutableArray *order = [Each(able, ^id(OD *seat) { return combatant(seat[@"id"], SeatName(seat), coc ? jint(cardOf(seat)[@"attrs"], @"DEX") : jint(RpgInitiative(cardOf(seat), s.status[seat[@"id"]], x.rng), @"total"), seat[@"id"]); }) mutableCopy];
        for (NSUInteger i = 0; i < npcs.count; i++) [order addObject:makeNpc(x, F(@"npc%d", (int)i), npcs[i], place(npcs[i]))];
        if (!order.count) Fail(@"没有可以参战的角色");
        NSArray *sorted = byTurn(order);
        NSString *spots = begin(Obj(@"round", @1, @"turn", @0, @"order", sorted, nil), nil);
        return F(@"第 1 轮，%@顺序：%@。现在轮到 %@%@", coc ? @"行动" : @"先攻", Join(Each(sorted, ^id(OD *c) { return F(@"%@(%d)", c[@"name"], jint(c, @"dex")); }), @" → "), sorted[0][@"name"], spots);
    }
    OD *c = s.combat;
    if (!c) Fail(@"当前没有战斗，请先 start");
    if (IS(action, "update")) return combatUpdate(x, a, c);
    NSArray *order = c[@"order"];
    int round = jint(c, @"round"), was = round, turn = jint(c, @"turn");
    if (IS(action, "add")) {
        NSArray *npcs = aObjects(a, @"npcs");
        if (!npcs.count) Fail(@"请提供要加入战斗的敌人");
        int had = (int)Where(order, ^BOOL(OD *o) { return !jtext(o, @"seatId"); }).count;
        for (OD *n in npcs) makeNpc(x, @"", n, 0);
        NSMutableArray *added = [NSMutableArray new];
        for (NSUInteger i = 0; i < npcs.count; i++) [added addObject:makeNpc(x, F(@"npc%d_%@", had + (int)i, [NewId() substringToIndex:4]), npcs[i], place(npcs[i]))];
        NSArray *all = byTurn([order arrayByAddingObjectsFromArray:added]);
        NSString *now = order[Clamp(turn, 0, (int)order.count - 1)][@"id"], *note = F(@"敌人加入战斗：%@", Join(Each(added, ^id(OD *n) { return n[@"name"]; }), @"、"));
        NSUInteger at = [all indexOfObjectPassingTest:^BOOL(OD *o, NSUInteger i, BOOL *stop) { return [o[@"id"] isEqual:now]; }];
        if (at == NSNotFound) at = 0;
        NSString *spots = begin(Obj(@"round", @(round), @"turn", @(at), @"order", all, nil), note);
        return F(@"%@。当前仍轮到 %@%@", note, all[at][@"name"], spots);
    }
    BOOL (^dying)(NSString *) = ^BOOL(NSString *id) { return !coc && id && IS(jstr(s.status[id], @"life"), "dying"); };
    // 跳过已倒下的调查员与敌人；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
    for (NSUInteger i = 0; i < order.count; i++) {
        if (++turn >= (int)order.count) { turn = 0; round++; }
        NSString *id = jtext(order[turn], @"seatId");
        if (id ? IS(jstr(s.status[id], @"life"), "ok") || dying(id) : !jnum(order[turn], @"hp") || jint(order[turn], @"hp") > 0) break;
    }
    NSMutableArray *events = [NSMutableArray new], *over = [NSMutableArray new];
    if (round > was) {
        // 跨轮：倒数所有角色和敌人的限时状态，再推进进度钟
        for (OD *seat in s.investigators) {
            OD *st = s.status[seat[@"id"]];
            if (![jmap(st, @"conditionRounds") count]) continue;
            OD *t = TickConditions(jarr(st, @"conditions"), st[@"conditionRounds"]);
            NSString *gone = Join(t[@"expired"], @"、");
            if (gone.length) [over addObject:F(@"%@的「%@」已到期", SeatName(seat), gone)];
            [events addObject:change(seat, Obj(@"conditions", t[@"conditions"], @"conditionRounds", jget(t, @"rounds") ?: @{}, nil), gone.length ? [@"状态到期已解除：" stringByAppendingString:gone] : @"")];
        }
        order = Each(order, ^id(OD *o) {
            if (jtext(o, @"seatId") || ![jmap(o, @"conditionRounds") count]) return o;
            OD *t = TickConditions(jarr(o, @"conditions"), o[@"conditionRounds"]);
            if ([t[@"expired"] count]) [over addObject:F(@"%@的「%@」已到期", o[@"name"], Join(t[@"expired"], @"、"))];
            return With(o, @"conditions", [t[@"conditions"] count] ? t[@"conditions"] : nil, @"conditionRounds", jget(t, @"rounds"), nil);
        });
        for (OD *clock in DeskTick(s)) {
            [events addObject:clock];
            [over addObject:jstr(clock, @"note")];
        }
    }
    [events insertObject:combatEvent(Obj(@"round", @(round), @"turn", @(turn), @"order", order, nil), nil) atIndex:0];
    x.emit(events);
    return F(@"第 %d 轮，轮到 %@%@%@", round, order[turn][@"name"], dying(jtext(order[turn], @"seatId")) ? @"（濒死，请用 death_save）" : @"", over.count ? F(@"。提醒：%@", Join(over, @"；")) : @"");
}

// ---------- D&D、赛博朋克与通用规则 ----------

#define DND IS(x.system, "dnd5e")
#define CP IS(x.system, "cpred")
#define FREE IS(x.system, "custom")
static OD *seatIn(ActionContext *x, NSDictionary *a) { return FindSeat(x.state(), aStr(a, @"character", nil)); }
static int aMode(NSDictionary *a) { return aIntOr(a, @"advantage", -1, 1, 0); }

static OD *npcTest(NSString *npc, NSString *name, NSDictionary *r, BOOL hidden, NSString *reason) {
    return Event(@"test", @"checkId", NewId(), @"name", npc, @"skillName", name, @"result", r, @"reason", reason, @"vis", hiddenVis(hidden), nil);
}

/// 角色掷一次检定。value 在掷骰前现取，因为等待期间伤势可能变化。
/// o：target、mode、modifier、luck、attack、hidden、reason、dice、low
static OD *rollTest(ActionContext *x, NSDictionary *seat, NSDictionary *o, OD *(^value)(void)) {
    // 名称不对时先报错，免得玩家点了掷骰才发现
    NSString *name = value()[@"name"], *reason = jstr(o, @"reason");
    int luck = jint(o, @"luck"), by = jint(o, @"modifier"), have = jint(statusOf(x, seat), @"luck");
    BOOL attack = jbool(o, @"attack"), hidden = jbool(o, @"hidden");
    if (luck > have) Fail(@"%@只剩 %d 点幸运", SeatName(seat), have);
    if (human(seat) && !hidden) [x.gates confirmRoll:seat what:F(@"%@%@%@", name, attack ? @"攻击" : @"检定", reason.length ? [@"：" stringByAppendingString:reason] : @"")];
    OD *v = value();
    NSString *parts = Join(Where(@[jstr(v, @"parts"), !FREE && by ? [@"调整" stringByAppendingString:Signed(by)] : @"", luck > 0 ? F(@"幸运+%d", luck) : @""], ^BOOL(NSString *s) { return s.length > 0; }), @" ");
    int sum = jint(v, @"modifier") + by + luck;
    NSNumber *target = jnum(o, @"target");
    OD *r = DND ? RpgD20(sum, parts, target, jint(o, @"mode"), attack, x.rng) : CP ? RpgD10(sum, parts, target, x.rng)
        : RpgFree(jtext(o, @"dice") ?: @"1D20", jint(v, @"modifier"), jstr(v, @"parts"), by, target, jbool(o, @"low"), x.rng);
    OD *e = Event(@"test", @"checkId", NewId(), @"seatId", seat[@"id"], @"name", SeatName(seat), @"skillName", name, @"result", r, @"luckSpent", luck > 0 ? @(luck) : nil, @"reason", reason, @"vis", hiddenVis(hidden), nil);
    x.emit(luck > 0 ? @[e, change(seat, Obj(@"luck", @(MAX(0, jint(statusOf(x, seat), @"luck") - luck)), nil), F(@"花费 %d 点幸运", luck))] : @[e]);
    return r;
}
static OD *(^named(ActionContext *x, NSDictionary *seat, NSString *name))(void) { return ^OD *{ return RpgResolve(cardOf(seat), name, statusOf(x, seat)); }; }

/// 通用规则没有指明掷法时按规则书。返回 {dice, low, target}
static OD *freeRoll(ActionContext *x, NSDictionary *a) {
    BOOL low = IS(aChoice(a, @"compare", jbool(x.check, @"low") ? @"at_most" : @"at_least", @[@"at_least", @"at_most"]), "at_most");
    NSString *dice = aStr(a, @"dice", x.check ? jstr(x.check, @"dice") : @"1D20");
    return Obj(@"dice", dice, @"low", Bool(low), @"target", aOpt(a, @"target", -999, 999) ?: low ? nil : jnum(x.check, @"target"), nil);
}

static NSString *rpgCheck(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a), *free = nil;
    NSString *name = aStr(a, @"name", nil);
    if (FREE) free = freeRoll(x, a);
    // 玩家自己点的检定没有目标值，只报总值
    NSNumber *target = DND ? aOpt(a, @"dc", 1, 40) : CP ? aOpt(a, @"dv", 1, 60) : jnum(free, @"target");
    OD *o = Obj(@"target", target, @"mode", @(aMode(a)), @"modifier", @(aIntOr(a, @"modifier", -999, 999, 0)), @"luck", @(CP ? aIntOr(a, @"luck", 0, 10, 0) : 0), @"hidden", Bool(aBool(a, @"hidden", NO)),
        @"reason", aStr(a, @"reason", @""), @"dice", jget(free, @"dice"), @"low", Bool(jbool(free, @"low")), nil);
    if (FREE) DiceRange(o[@"dice"]);
    return F(@"%@ %@：%@", SeatName(seat), name, TestDescribe(rollTest(x, seat, o, named(x, seat, name))));
}

static NSString *rpgNpcCheck(ActionContext *x, NSDictionary *a) {
    NSString *npc = aStr(a, @"npc", nil), *name = aStr(a, @"name", nil);
    BOOL hidden = aBool(a, @"hidden", YES);
    OD *r;
    if (DND) r = RpgD20(aInt(a, @"modifier", -20, 30), @"", @(aInt(a, @"dc", 1, 40)), aMode(a), NO, x.rng);
    else if (CP) r = RpgD10(aInt(a, @"base", 0, 40), @"", @(aInt(a, @"dv", 1, 60)), x.rng);
    else {
        OD *f = freeRoll(x, a);
        r = RpgFree(f[@"dice"], aInt(a, @"value", -999, 999), @"", 0, jnum(f, @"target"), jbool(f, @"low"), x.rng);
    }
    x.emit(@[npcTest(npc, name, r, hidden, nil)]);
    return F(@"%@ %@：%@", npc, name, TestDescribe(r));
}

static NSString *rpgOpposed(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a);
    NSString *name = aStr(a, @"name", nil), *npc = aStr(a, @"npc", nil), *npcName = aStr(a, @"npc_name", nil), *me = SeatName(seat);
    BOOL cp = CP;
    int theirs = cp ? aInt(a, @"npc_base", 0, 40) : aInt(a, @"npc_modifier", -20, 30);
    BOOL active = !cp || IS(aChoice(a, @"attacker", @"character", @[@"character", @"npc"]), "character");
    OD *mine = rollTest(x, seat, Obj(@"mode", @(aMode(a)), @"luck", @(cp ? aIntOr(a, @"luck", 0, 10, 0) : 0), @"reason", F(@"与%@对抗", npc), nil), named(x, seat, name));
    OD *other = cp ? RpgD10(theirs, @"", nil, x.rng) : RpgD20(theirs, @"", nil, 0, NO, x.rng);
    x.emit(@[npcTest(npc, npcName, other, NO, nil)]);
    int p = jint(mine, @"total"), q = jint(other, @"total");
    NSString *verdict = p > q ? F(@"%@获胜", me) : p < q ? F(@"%@获胜", npc) : !cp ? @"平手，维持原状" : F(@"平手，防守方%@获胜", active ? npc : me);
    return F(@"%@ %@：%@\n%@ %@：%@\n判定：%@", me, name, TestDescribe(mine), npc, npcName, TestDescribe(other), verdict);
}

static OD *findWeapon(NSDictionary *seat, NSString *name) {
    OD *c = cardOf(seat);
    NSArray *all = jarr(c, @"weapons");
    NSString *n = name.trimmed, *system = SystemOf(c);
    BOOL bare = IS(n, "徒手") || IS(n, "拳头");
    OD *w = First(all, ^BOOL(OD *x) { return [x[@"name"] isEqual:n]; }) ?: n.length ? First(all, ^BOOL(OD *x) { return [x[@"name"] isEqual:n] || [x[@"name"] has:n] || [n has:x[@"name"]]; }) : nil;
    if (w) return w;
    if (IS(system, "dnd5e") && bare) return WeaponFrom(Obj(@"name", @"徒手", @"skill", @"力量", @"damage", @"1", nil));
    if (IS(system, "cpred") && (bare || IS(n, "斗殴"))) {
        // 徒手伤害随体格提高
        int body = jint(jmap(c[@"rpg"], @"stats"), @"体格");
        return WeaponFrom(Obj(@"name", @"徒手", @"skill", @"斗殴", @"damage", body <= 4 ? @"1D6" : body <= 6 ? @"2D6" : body <= 10 ? @"3D6" : @"4D6", nil));
    }
    Fail(@"%@没有“%@”。可用武器：%@", SeatName(seat), name, Join([Each(all, ^id(OD *x) { return x[@"name"]; }) arrayByAddingObject:@"徒手"], @"、"));
}

static NSString *rpgAttack(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a), *c = cardOf(seat), *w = findWeapon(seat, aStr(a, @"weapon", nil));
    NSString *target = aStr(a, @"target", nil), *me = SeatName(seat), *weapon = w[@"name"], *damage = RpgWeaponDamage(c, w);
    OD *enemy = findEnemy(x.state(), target);
    OD *(^value)(void) = ^OD *{ return WeaponHit(c, w, statusOf(x, seat)); };
    DiceRange(damage);
    if (DND) {
        NSNumber *ac = aOpt(a, @"target_ac", 1, 40) ?: jnum(enemy, @"armor");
        if (!ac) Fail(@"请提供目标护甲等级 target_ac，或在开战时登记%@的 ac", target);
        OD *hit = rollTest(x, seat, Obj(@"target", ac, @"mode", @(aMode(a)), @"modifier", @(aIntOr(a, @"modifier", -20, 20, 0)), @"attack", @YES, @"reason", [@"攻击" stringByAppendingString:target], nil), value);
        NSString *line = F(@"%@用%@攻击%@：%@", me, weapon, target, TestDescribe(hit));
        if (!TestSuccess(hit)) return F(@"%@，没有命中", line);
        BOOL crit = IS(hit[@"outcome"], "critical");
        OD *d = DiceRoll(crit ? DoubleDice(damage) : damage, x.rng);
        x.emit(@[rollEvent(F(@"%@伤害%@", weapon, crit ? @"（重击）" : @""), d, NO)]);
        int dealt = MAX(0, jint(d, @"total"));
        NSString *took = enemy ? hurtEnemy(x, enemy, dealt, nil) : @"";
        return took.length ? F(@"%@，造成 %d 点伤害。%@", line, dealt, took) : F(@"%@，造成 %d 点伤害，请从%@的生命中扣除", line, dealt, target);
    }
    BOOL head = aBool(a, @"head", NO), melee = [w[@"skill"] hasPrefix:@"近战武器"] || [w[@"skill"] hasPrefix:@"斗殴"] || [w[@"skill"] hasPrefix:@"武术"];
    int modifier = aIntOr(a, @"modifier", -20, 20, 0) - (head ? 8 : 0), luck = aIntOr(a, @"luck", 0, 10, 0);
    NSNumber *defense = aOpt(a, @"defense_base", 0, 40);
    if (!defense && !jget(a, @"dv")) Fail(@"远程攻击需要 dv，近战攻击需要 defense_base");
    int dv = defense ? 0 : aInt(a, @"dv", 1, 60);
    NSNumber *given = aOpt(a, @"target_sp", 0, 30), *armor = given ?: (head ? jnum(enemy, @"headArmor") : nil) ?: jnum(enemy, @"armor");
    NSMutableArray *lines = [NSMutableArray new];
    if (defense) {
        OD *dodge = RpgD10(defense.intValue, @"", nil, x.rng);
        x.emit(@[npcTest(target, @"闪避", dodge, NO, nil)]);
        dv = jint(dodge, @"total");
        [lines addObject:F(@"%@ 闪避：%@", target, TestDescribe(dodge))];
    }
    OD *r = rollTest(x, seat, Obj(@"target", @(dv), @"modifier", @(modifier), @"luck", @(luck), @"attack", @YES, @"reason", F(@"攻击%@%@", target, head ? @"的头部" : @""), nil), value);
    [lines addObject:F(@"%@用%@攻击%@：%@", me, weapon, target, TestDescribe(r))];
    if (!TestSuccess(r)) return Join([lines arrayByAddingObject:@"没有命中"], @"\n");
    OD *d = DiceRoll(damage, x.rng);
    x.emit(@[rollEvent(F(@"%@伤害", weapon), d, NO)]);
    BOOL injury = IsCriticalInjury(d);
    int total = jint(d, @"total"), sp = armor.intValue;
    NSString *took = enemy ? hurtEnemy(x, enemy, total, Obj(@"armor", given, @"head", Bool(head), @"halfArmor", Bool(melee), @"critical", Bool(injury), nil)) : @"";
    if (took.length) [lines addObject:F(@"伤害 %d。%@", total, took)];
    else if (armor) {
        int real = melee ? (sp + 1) / 2 : sp, through = MAX(0, total - real) * (head ? 2 : 1);
        [lines addObject:F(@"伤害 %d，护甲挡下 %d，%@实际失去 %d 点生命%@", total, MIN(real, total), target, through + (injury ? 5 : 0), through > 0 && sp > 0 ? F(@"，护甲值降为 %d", sp - 1) : @"")];
    } else [lines addObject:F(@"伤害 %d，请减去%@的护甲值%@后扣除生命%@%@；有伤害穿透时护甲值减 1", total, target, melee ? @"的一半" : @"", head ? @"，穿透部分翻倍" : @"", injury ? @"，再加 5 点" : @"")];
    if (injury) [lines addObject:@"造成重创，请描述具体伤情"];
    return Join(lines, @"\n");
}

/// 对角色造成伤害并写入状态
static NSString *rpgHurt(ActionContext *x, NSDictionary *seat, NSDictionary *d, NSDictionary *o, NSString *reason, int amount) {
    OD *r = RpgHurt(cardOf(seat), statusOf(x, seat), amount, o), *e = change(seat, r[@"set"], reason.length ? F(@"%@；%@", reason, r[@"note"]) : r[@"note"]);
    x.emit(jarr(d, @"groups").count ? @[rollEvent(F(@"对%@的伤害", SeatName(seat)), d, NO), e] : @[e]);
    return r[@"note"];
}

static NSString *rpgNpcAttack(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a);
    NSString *npc = aStr(a, @"npc", nil), *how = aStr(a, @"attack", @"攻击"), *damage = aStr(a, @"damage", nil), *me = SeatName(seat), *why = F(@"%@的%@", npc, how);
    DiceRange(damage);
    if (IS(statusOf(x, seat)[@"life"], "dead")) Fail(@"%@已经死亡", me);
    if (DND) {
        OD *hit = RpgD20(aInt(a, @"to_hit", -10, 30), @"", @(jint(cardOf(seat)[@"rpg"], @"armor")), aMode(a), YES, x.rng);
        x.emit(@[npcTest(npc, how, hit, NO, [@"攻击" stringByAppendingString:me])]);
        if (!TestSuccess(hit)) return F(@"%@ %@：%@，没有命中%@", npc, how, TestDescribe(hit), me);
        BOOL crit = IS(hit[@"outcome"], "critical");
        OD *d = DiceRoll(crit ? DoubleDice(damage) : damage, x.rng);
        return F(@"%@ %@：%@。%@%@", npc, how, TestDescribe(hit), me, rpgHurt(x, seat, d, Obj(@"critical", Bool(crit), nil), why, jint(d, @"total")));
    }
    int skill = aInt(a, @"base", 0, 40);
    BOOL head = aBool(a, @"head", NO), melee = aBool(a, @"melee", NO);
    NSMutableArray *lines = [NSMutableArray new];
    NSNumber *dv = aOpt(a, @"dv", 1, 60);
    if (!dv) {
        OD *dodge = rollTest(x, seat, Obj(@"reason", F(@"躲开%@的%@", npc, how), nil), named(x, seat, @"闪避"));
        [lines addObject:F(@"%@ 闪避：%@", me, TestDescribe(dodge))];
        dv = @(jint(dodge, @"total"));
    }
    OD *r = RpgD10(skill - (head ? 8 : 0), @"", dv, x.rng);
    x.emit(@[npcTest(npc, how, r, NO, F(@"攻击%@%@", me, head ? @"的头部" : @""))]);
    [lines addObject:F(@"%@ %@：%@", npc, how, TestDescribe(r))];
    if (!TestSuccess(r)) return Join([lines arrayByAddingObject:F(@"没有命中%@", me)], @"\n");
    OD *d = DiceRoll(damage, x.rng);
    BOOL injury = IsCriticalInjury(d);
    [lines addObject:[me stringByAppendingString:rpgHurt(x, seat, d, Obj(@"head", Bool(head), @"halfArmor", Bool(melee), @"critical", Bool(injury), nil), why, jint(d, @"total"))]];
    if (injury) [lines addObject:@"请描述具体伤情，并用 update_status 记为状态"];
    return Join(lines, @"\n");
}

static NSString *rpgDamage(ActionContext *x, NSDictionary *a) {
    OD *enemy = enemyInstead(x, aStr(a, @"character", nil));
    if (enemy) {
        NSNumber *given = FREE ? aOpt(a, @"armor", 0, 999) : nil;
        OD *how = Obj(@"armor", given, @"half", Bool(aBool(a, @"half", NO)), @"head", Bool(aBool(a, @"head", NO)), @"ignoreArmor", Bool(aBool(a, @"ignore_armor", NO)), nil), *d = enemyRoll(x, enemy, a);
        return hurtEnemy(x, enemy, jint(d, @"total"), With(how, @"critical", Bool(CP && IsCriticalInjury(d)), nil));
    }
    OD *seat = seatIn(x, a);
    BOOL half = aBool(a, @"half", NO), head = aBool(a, @"head", NO), ignore = aBool(a, @"ignore_armor", NO);
    int armor = aIntOr(a, @"armor", 0, 999, 0);
    NSString *reason = aStr(a, @"reason", @"");
    OD *d = DiceRoll(aStr(a, @"damage", nil), x.rng);
    int total = jint(d, @"total");
    OD *o = Obj(@"head", Bool(head), @"ignoreArmor", Bool(ignore), @"critical", Bool(CP && IsCriticalInjury(d)), @"reduce", @(FREE ? armor : 0), nil);
    return [SeatName(seat) stringByAppendingString:rpgHurt(x, seat, d, o, reason, half ? total / 2 : total)];
}

static NSString *rpgUpdate(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a), *c = cardOf(seat);
    NSString *me = SeatName(seat);
    int hp = aIntOr(a, @"hp", -999, 999, 0), temp = aIntOr(a, @"temp_hp", 0, 999, 0), luck = aIntOr(a, @"luck", -10, 10, 0);
    id wanted = jget(a, @"resources");
    if (wanted && ![wanted isKindOfClass:[NSDictionary class]]) bad(@"resources", @"应为对象");
    for (NSString *k in wanted) aInt(wanted, k, -9999, 9999);
    checkLists(a);
    BagChangeNotes(statusOf(x, seat), aList(a, @"add_items"), aList(a, @"remove_items"), nil);
    BOOL repair = aBool(a, @"repair_armor", NO);
    NSString *reason = aStr(a, @"reason", @"");
    NSMutableArray *notes = [NSMutableArray new];
    OD *st = statusOf(x, seat), *res = Copy(jmap(jget(st, @"rpg"), @"resources"));
    for (NSString *raw in wanted) {
        NSString *name = res[raw] ? raw : First(res, ^BOOL(NSString *k) { return [k has:raw] || [raw has:k]; });
        if (!name) Fail(@"%@没有“%@”。现有资源：%@", me, raw, res.count ? Join(Each(res, ^id(id k) { return k; }), @"、") : @"无");
        int now = jint(res, name), by = aInt(wanted, raw, -9999, 9999);
        if (now + by < 0) Fail(@"%@不足，只剩 %d", name, now);
        OD *def = resourceNamed(c, name);
        int to = MIN(def ? jint(def, @"max") : 9999, now + by);
        [notes addObject:F(@"%@ %d → %d", name, now, to)];
        res[name] = @(to);
    }
    if (hp < 0) {
        // 直接失去生命，不经过护甲
        [notes insertObject:rpgHurt(x, seat, Obj(@"expr", F(@"%d", -hp), @"total", @(-hp), @"groups", @[], nil), Obj(@"ignoreArmor", @YES, nil), reason, -hp) atIndex:0];
        st = statusOf(x, seat);
    }
    OD *set = [OD new], *now = jget(st, @"rpg") ?: RpgStateFrom(@{});
    if (hp > 0) {
        OD *h = RpgHeal(c, st, hp);
        set = Copy(h[@"set"]);
        now = jget(set, @"rpg") ?: now;
        [notes addObject:h[@"note"]];
    }
    if ([wanted count]) now = With(now, @"resources", res, nil);
    if (temp > jint(now, @"tempHp")) {
        now = With(now, @"tempHp", @(temp), nil);
        [notes addObject:F(@"临时生命 %d", temp)];
    }
    if (repair) {
        now = With(now, @"armorLost", @0, @"headArmorLost", @0, nil);
        [notes addObject:@"护甲修复如新"];
    }
    if (![now isEqual:jget(st, @"rpg")]) set[@"rpg"] = now;
    if (luck && CP) {
        int from = jint(st, @"luck"), to = Clamp(from + luck, 0, MAX(0, jint(jmap(c[@"rpg"], @"stats"), @"幸运")));
        [notes addObject:F(@"幸运 %d → %d", from, to)];
        set[@"luck"] = @(to);
    }
    mergeConditions(st, aList(a, @"add_conditions"), aList(a, @"remove_conditions"), aMap(a, @"condition_rounds"), set, notes);
    // 失去生命的部分已经单独写过日志
    saveStatus(x, seat, a, set, notes, ^{ return noteOf(hp < 0 ? [notes subarrayWithRange:NSMakeRange(1, notes.count - 1)] : [@[reason] arrayByAddingObjectsFromArray:notes]); });
    return F(@"%@：%@", me, notes.count ? Join(notes, @"；") : @"没有变化");
}

static NSString *rpgDeathSave(ActionContext *x, NSDictionary *a) {
    OD *seat = seatIn(x, a);
    NSString *me = SeatName(seat);
    if (!IS(statusOf(x, seat)[@"life"], "dying")) Fail(@"%@现在不需要死亡豁免", me);
    if (human(seat)) [x.gates confirmRoll:seat what:@"死亡豁免"];
    OD *d = RpgDeathSave(cardOf(seat), statusOf(x, seat), x.rng), *r = d[@"result"], *c = d[@"change"];
    x.emit(@[Event(@"test", @"checkId", NewId(), @"seatId", seat[@"id"], @"name", me, @"skillName", @"死亡豁免", @"result", r, @"vis", @"public", nil), change(seat, c[@"set"], c[@"note"])]);
    return F(@"%@ 死亡豁免：%@。%@", me, TestDescribe(r), c[@"note"]);
}

static NSString *rpgRest(ActionContext *x, NSDictionary *a) {
    NSString *kind = DND ? aChoice(a, @"kind", @"", @[@"short", @"long"]) : CP ? aChoice(a, @"kind", @"", @[@"day", @"session"]) : @"long";
    int dice = aIntOr(a, @"hit_dice", 0, 20, 0);
    GameState *s = x.state();
    NSArray *all = Each(s.investigators, ^id(OD *seat) { return @[seat, RpgRest(cardOf(seat), s.status[seat[@"id"]], kind, dice, x.rng)]; });
    x.emit(Each(all, ^id(NSArray *p) { return change(p[0], p[1][@"set"], p[1][@"note"]); }));
    return Join(Each(all, ^id(NSArray *p) { return F(@"%@：%@", SeatName(p[0]), p[1][@"note"]); }), @"\n");
}

// ---------- 入口 ----------

/// 模型漏登记时先退回请求，避免掷完伤害却没有地方扣血。真人 KP 仍可单独掷骰
static void checkModelCall(ActionContext *x, NSString *name, NSDictionary *a) {
    if (!x.fromModel || !IS(x.system, "coc7")) return;
    if (IS(name, "combat")) {
        NSString *action = aStr(a, @"action", nil);
        if ((IS(action, "start") || IS(action, "add")) && First(aObjects(a, @"npcs"), ^BOOL(OD *n) { return !jget(n, @"hp"); })) Fail(@"请给每个敌人填写 hp 后重新登记");
    }
    if (!IS(name, "attack") || aBool(a, @"reload", NO)) return;
    GameState *s = x.state();
    NSString *target = aStr(a, @"target", nil);
    OD *enemy = findEnemy(s, target);
    if (!enemy) Fail(@"尚未掷骰。请先用 combat %@ 登记%@的 dex、hp 和 armor，再按顺序用 attack", s.combat ? @"add" : @"start", target);
    if (!jnum(enemy, @"hp")) Fail(@"%@没有登记生命，尚未掷骰，请先核对敌人数值", target);
}

static NSString *runRules(ActionContext *x, NSString *name, NSDictionary *a);

NSString *RunAction(ActionContext *x, NSString *name, NSDictionary *a) {
    checkModelCall(x, name, a);
    if (IS(name, "look_map")) {
        NSString *question = aStr(a, @"question", nil);
        if (!x.lookMap) Fail(@"当前地图没有底图可看，请以地图文字说明为准");
        return x.lookMap(question);
    }
    // 这些动作不等玩家，整段连着做完
    static NSSet *maps, *desk;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        maps = [NSSet setWithObjects:@"draw_map", @"move_token", @"map_area", @"map_door", @"reveal_map", @"switch_map", @"step_token", @"edit_map", nil];
        desk = [NSSet setWithObjects:@"clock", @"draw_table", @"wall", nil];
    });
    BOOL map = [maps containsObject:name], tool = [desk containsObject:name], item = IS(name, "move_item");
    if (map || tool || item || IS(name, "combat")) {
        __block NSString *said = nil;
        atomic(x, ^{ said = map ? BattleAction(x, name, a) : tool ? DeskAction(x, name, a) : item ? BagAction(x, a) : combat(x, a); });
        return said;
    }
    if (!IS(name, "attack") && !IS(name, "npc_attack")) return runRules(x, name, a);
    // 攻击照规则结算，再附上地图上的距离。以攻击前的位置为准
    __block NSString *hint = @"";
    Try(^{
        GameState *s = x.state();
        hint = BattleRange(s, SeatName(FindSeat(s, aStr(a, IS(x.system, "coc7") ? @"investigator" : @"character", nil))), aStr(a, IS(name, "attack") ? @"target" : @"npc", nil));
    });
    return [runRules(x, name, a) stringByAppendingString:hint ?: @""];
}

static NSString *runRules(ActionContext *x, NSString *name, NSDictionary *a) {
    if (IS(name, "roll_dice")) return rollDice(x, a);
    if (IS(name, "give_clue")) return giveClue(x, a);
    if (IS(name, "set_scene")) return setScene(x, a);
    if (IS(name, "whisper")) return whisper(x, a);
    NSString *(^look)(NSString *) = IS(name, "lookup_module") ? x.lookupModule : IS(name, "lookup_lore") ? x.lookupLore : IS(name, "lookup_rules") ? x.lookupRules : nil;
    if (look) {
        NSString *found = look(aStr(a, @"query", nil));
        return found.length ? found : F(@"%@里没有找到相关内容", IS(name, "lookup_module") ? @"模组" : IS(name, "lookup_lore") ? @"资料" : @"规则书");
    }
    typedef NSString *(*Action)(ActionContext *, NSDictionary *);
    Action f = NULL;
    if (IS(x.system, "coc7")) {
        if (IS(name, "new_day")) return newDay(x);
        f = IS(name, "request_check") ? requestCheck : IS(name, "npc_check") ? npcCheck : IS(name, "opposed_check") ? opposedCheck : IS(name, "attack") ? cocAttack : IS(name, "san_check") ? sanCheck : IS(name, "apply_damage") ? applyDamage
            : IS(name, "update_status") ? updateStatus : NULL;
    } else if (First(ToolsFor(x.system, NO, NO, NO), ^BOOL(OD *t) { return [t[@"name"] isEqual:name]; })) {
        // 模型只能用这套规则自己的工具
        f = IS(name, "request_check") ? rpgCheck : IS(name, "npc_check") ? rpgNpcCheck : IS(name, "opposed_check") ? rpgOpposed : IS(name, "attack") ? rpgAttack : IS(name, "npc_attack") ? rpgNpcAttack
            : IS(name, "apply_damage") ? rpgDamage : IS(name, "update_status") ? rpgUpdate : IS(name, "death_save") ? rpgDeathSave : IS(name, "rest") ? rpgRest : NULL;
    }
    if (!f) Fail(@"没有名为 %@ 的工具", name);
    return f(x, a);
}
