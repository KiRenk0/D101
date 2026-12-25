#import "Actions.h"
#import "Coc.h"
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

NSArray *ToolsFor(NSString *system, BOOL rules) {
    NSArray *base = IS(system, "coc7") ? DataJson(@"tools.json") : jarr(DataJson(@"tools-rpg.json"), system);
    return rules ? [base arrayByAddingObject:DataJson(@"tool-rules.json")] : base;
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
static NSArray *distinct(NSArray *a) { return [NSOrderedSet orderedSetWithArray:a].array; }
static NSArray *without(NSArray *a, NSArray *gone) { return Where(a, ^BOOL(id x) { return ![gone containsObject:x]; }); }
static OD *resourceNamed(NSDictionary *c, NSString *name) { return First(jarr(jget(c, @"rpg"), @"resources"), ^BOOL(OD *r) { return [r[@"name"] isEqual:name]; }); }

/// 状态与物品的增减，两套规则写法相同
static void changeLists(NSDictionary *a, NSDictionary *st, OD *set, NSMutableArray *notes) {
    NSArray *addC = aList(a, @"add_conditions"), *delC = aList(a, @"remove_conditions"), *addI = aList(a, @"add_items"), *delI = aList(a, @"remove_items");
    if (addC.count + delC.count) set[@"conditions"] = distinct([without(jarr(st, @"conditions"), delC) arrayByAddingObjectsFromArray:addC]);
    if (addI.count + delI.count) set[@"items"] = [without(jarr(st, @"items"), delI) arrayByAddingObjectsFromArray:addI];
    NSArray *all = @[@[@"获得", addI], @[@"失去", delI], @[@"状态", addC], @[@"解除", delC]];
    for (NSArray *p in all) if ([p[1] count]) [notes addObject:F(@"%@：%@", p[0], Join(p[1], @"、"))];
}
static void checkLists(NSDictionary *a) { for (NSString *k in @[@"add_conditions", @"remove_conditions", @"add_items", @"remove_items"]) aList(a, k); }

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
    NSMutableArray *notes = [@[F(@"%@ 理智检定：掷出 %d，%@，损失 %d 点，理智 %d → %d", me, jint(r[@"roll"], @"value"), jbool(r, @"fumble") ? @"大失败" : jbool(r, @"success") ? @"成功" : @"失败", lost, before, after)] mutableCopy];
    if (permanent) [notes addObject:F(@"%@理智归零，陷入永久疯狂，不再受玩家控制", me)];
    else {
        if (jbool(r, @"needsIntCheck")) {
            if (jbool(doCheck(x, seat, @"智力", Obj(@"reason", @"是否理解了眼前的恐怖", @"final", @YES, nil))[@"result"], @"success")) {
                int rounds = jint(DiceRoll(@"1D10", x.rng), @"total");
                if (!indefinite && IS(statusOf(x, seat)[@"sanity"], "ok")) x.emit(@[change(seat, Obj(@"sanity", @"temporary", nil), @"陷入临时疯狂")]);
                [notes addObject:F(@"智力检定成功，%@陷入疯狂发作，持续 %d 轮，请描述其症状", me, rounds)];
            } else [notes addObject:@"智力检定失败，压抑了记忆，没有陷入临时疯狂"];
        }
        if (indefinite) [notes addObject:F(@"当日损失已达五分之一，%@陷入不定期疯狂", me)];
    }
    return Join(notes, @"。");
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
        if (!IS(st[@"sanity"], "ok")) [notes addObject:@"恢复神智"];
    }
    changeLists(a, st, set, notes);
    if (set.count) x.emit(@[change(seat, set, noteOf([@[reason] arrayByAddingObjectsFromArray:notes]))]);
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

static NSString *combat(ActionContext *x, NSDictionary *a) {
    GameState *s = x.state();
    BOOL coc = IS(x.system, "coc7");
    OD *(^event)(OD *) = ^OD *(OD *c) { return Event(@"combat", @"combat", c, @"vis", @"public", nil); };
    NSString *action = aChoice(a, @"action", @"", @[@"start", @"next", @"end"]);
    if (IS(action, "end")) {
        if (s.combat) x.emit(@[event(nil)]);
        return @"战斗结束";
    }
    if (IS(action, "start")) {
        __block int i = 0;
        // 先读完 NPC 参数再掷骰
        NSArray *npcs = Each(aObjects(a, @"npcs"), ^id(OD *n) { return combatant(F(@"npc%d", i++), aStr(n, @"name", nil), coc ? aInt(n, @"dex", 0, 999) : aIntOr(n, @"initiative", -99, 99, 0), nil); });
        NSArray *able = Where(s.investigators, ^BOOL(OD *seat) { return IS(s.status[seat[@"id"]][@"life"], "ok"); });
        NSArray *order = Each(able, ^id(OD *seat) { return combatant(seat[@"id"], SeatName(seat), coc ? jint(cardOf(seat)[@"attrs"], @"DEX") : jint(RpgInitiative(cardOf(seat), s.status[seat[@"id"]], x.rng), @"total"), seat[@"id"]); });
        if (!coc) npcs = Each(npcs, ^id(OD *n) { return With(n, @"dex", @(x.rng(IS(x.system, "cpred") ? 10 : 20) + jint(n, @"dex")), nil); });
        order = Sorted([order arrayByAddingObjectsFromArray:npcs], ^NSComparisonResult(id p, id q) { return [q[@"dex"] compare:p[@"dex"]]; });
        if (!order.count) Fail(@"没有可以参战的角色");
        x.emit(@[event(Obj(@"round", @1, @"turn", @0, @"order", order, nil))]);
        return F(@"第 1 轮，%@顺序：%@。现在轮到 %@", coc ? @"行动" : @"先攻", Join(Each(order, ^id(OD *c) { return F(@"%@(%d)", c[@"name"], jint(c, @"dex")); }), @" → "), order[0][@"name"]);
    }
    OD *c = s.combat;
    if (!c) Fail(@"当前没有战斗，请先 start");
    NSArray *order = c[@"order"];
    int round = jint(c, @"round"), turn = jint(c, @"turn");
    BOOL (^dying)(NSString *) = ^BOOL(NSString *id) { return !coc && id && IS(jstr(s.status[id], @"life"), "dying"); };
    // 跳过已倒下的调查员；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
    for (NSUInteger i = 0; i < order.count; i++) {
        if (++turn >= (int)order.count) { turn = 0; round++; }
        NSString *id = jtext(order[turn], @"seatId");
        if (!id || IS(jstr(s.status[id], @"life"), "ok") || dying(id)) break;
    }
    x.emit(@[event(Obj(@"round", @(round), @"turn", @(turn), @"order", order, nil))]);
    return F(@"第 %d 轮，轮到 %@%@", round, order[turn][@"name"], dying(jtext(order[turn], @"seatId")) ? @"（濒死，请用 death_save）" : @"");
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
    OD *(^value)(void) = ^OD *{ return WeaponHit(c, w, statusOf(x, seat)); };
    DiceRange(damage);
    if (DND) {
        OD *hit = rollTest(x, seat, Obj(@"target", @(aInt(a, @"target_ac", 1, 40)), @"mode", @(aMode(a)), @"modifier", @(aIntOr(a, @"modifier", -20, 20, 0)), @"attack", @YES, @"reason", [@"攻击" stringByAppendingString:target], nil), value);
        NSString *line = F(@"%@用%@攻击%@：%@", me, weapon, target, TestDescribe(hit));
        if (!TestSuccess(hit)) return F(@"%@，没有命中", line);
        BOOL crit = IS(hit[@"outcome"], "critical");
        OD *d = DiceRoll(crit ? DoubleDice(damage) : damage, x.rng);
        x.emit(@[rollEvent(F(@"%@伤害%@", weapon, crit ? @"（重击）" : @""), d, NO)]);
        return F(@"%@，造成 %d 点伤害，请从%@的生命中扣除", line, MAX(0, jint(d, @"total")), target);
    }
    BOOL head = aBool(a, @"head", NO), melee = [w[@"skill"] hasPrefix:@"近战武器"] || [w[@"skill"] hasPrefix:@"斗殴"] || [w[@"skill"] hasPrefix:@"武术"];
    int modifier = aIntOr(a, @"modifier", -20, 20, 0) - (head ? 8 : 0), luck = aIntOr(a, @"luck", 0, 10, 0);
    NSNumber *defense = aOpt(a, @"defense_base", 0, 40);
    if (!defense && !jget(a, @"dv")) Fail(@"远程攻击需要 dv，近战攻击需要 defense_base");
    int dv = defense ? 0 : aInt(a, @"dv", 1, 60);
    NSNumber *armor = aOpt(a, @"target_sp", 0, 30);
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
    if (armor) {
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
    changeLists(a, st, set, notes);
    // 失去生命的部分已经单独写过日志
    NSArray *shown = hp < 0 ? [notes subarrayWithRange:NSMakeRange(1, notes.count - 1)] : [@[reason] arrayByAddingObjectsFromArray:notes];
    if (set.count) x.emit(@[change(seat, set, noteOf(shown))]);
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

NSString *RunAction(ActionContext *x, NSString *name, NSDictionary *a) {
    if (IS(name, "roll_dice")) return rollDice(x, a);
    if (IS(name, "give_clue")) return giveClue(x, a);
    if (IS(name, "set_scene")) return setScene(x, a);
    if (IS(name, "whisper")) return whisper(x, a);
    if (IS(name, "combat")) return combat(x, a);
    NSString *(^look)(NSString *) = IS(name, "lookup_module") ? x.lookupModule : IS(name, "lookup_lore") ? x.lookupLore : IS(name, "lookup_rules") ? x.lookupRules : nil;
    if (look) {
        NSString *found = look(aStr(a, @"query", nil));
        return found.length ? found : F(@"%@里没有找到相关内容", IS(name, "lookup_module") ? @"模组" : IS(name, "lookup_lore") ? @"资料" : @"规则书");
    }
    typedef NSString *(*Action)(ActionContext *, NSDictionary *);
    Action f = NULL;
    if (IS(x.system, "coc7")) {
        if (IS(name, "new_day")) return newDay(x);
        f = IS(name, "request_check") ? requestCheck : IS(name, "npc_check") ? npcCheck : IS(name, "opposed_check") ? opposedCheck : IS(name, "san_check") ? sanCheck : IS(name, "apply_damage") ? applyDamage
            : IS(name, "update_status") ? updateStatus : NULL;
    } else if (First(ToolsFor(x.system, NO), ^BOOL(OD *t) { return [t[@"name"] isEqual:name]; })) {
        // 模型只能用这套规则自己的工具
        f = IS(name, "request_check") ? rpgCheck : IS(name, "npc_check") ? rpgNpcCheck : IS(name, "opposed_check") ? rpgOpposed : IS(name, "attack") ? rpgAttack : IS(name, "npc_attack") ? rpgNpcAttack
            : IS(name, "apply_damage") ? rpgDamage : IS(name, "update_status") ? rpgUpdate : IS(name, "death_save") ? rpgDeathSave : IS(name, "rest") ? rpgRest : NULL;
    }
    if (!f) Fail(@"没有名为 %@ 的工具", name);
    return f(x, a);
}
