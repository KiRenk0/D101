#import "Rpg.h"
#import "Coc.h"

#define IS(s, x) [(s) isEqual:@x]

static OD *systems(void) {
    static OD *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = DataJson(@"systems.json"); });
    return t;
}
OD *RpgSystemOf(NSString *s) { return systems()[s]; }
NSString *SystemLabel(NSString *s) { return IS(s, "coc7") ? @"克苏鲁的呼唤 第七版" : jstr(RpgSystemOf(s), @"name"); }
NSString *SystemShort(NSString *s) { return IS(s, "coc7") ? @"COC7" : jstr(RpgSystemOf(s), @"short"); }
NSString *SystemPc(NSString *s) { return IS(s, "coc7") ? @"调查员" : jstr(RpgSystemOf(s), @"pc"); }

static id named(NSArray *items, NSString *name) { return First(items, ^BOOL(OD *x) { return [jstr(x, @"name") isEqual:name]; }); }
OD *RpgJob(NSString *s, NSString *name) { return named(jarr(RpgSystemOf(s), @"classes"), name.trimmed); }
OD *RpgOrigin(NSString *s, NSString *name) { return named(jarr(RpgSystemOf(s), @"origins"), name); }
static NSString *names(NSArray *items) { return Join(Each(items, ^id(OD *x) { return x[@"name"]; }), @"、"); }

OD *RpgResourceFrom(id r) {
    return Obj(@"name", jstr(r, @"name"), @"cur", @(jint(r, @"cur")), @"max", @(jint(r, @"max")), @"rest", jtext(r, @"rest") ?: @"none", nil);
}
static OD *intMap(id d, NSString *key) {
    OD *o = [OD new], *m = jmap(d, key);
    for (NSString *k in m) if (jnum(m, k)) o[k] = @(jint(m, k));
    return o;
}
OD *RpgSheetFrom(id r) {
    return Obj(@"origin", jstr(r, @"origin"), @"level", @(jintOr(r, @"level", 1)), @"stats", intMap(r, @"stats"), @"skills", intMap(r, @"skills"), @"saves", jstrs(r, @"saves"),
        @"armor", @(jint(r, @"armor")), @"headArmor", @(jint(r, @"headArmor")), @"resources", Each(jarr(r, @"resources"), ^id(id x) { return RpgResourceFrom(x); }), @"features", jstr(r, @"features"), nil);
}
BOOL RpgSheetValid(NSDictionary *r) {
    BOOL (^in)(int, int, int) = ^BOOL(int v, int lo, int hi) { return v >= lo && v <= hi; };
    BOOL (^map)(OD *) = ^BOOL(OD *m) {
        for (NSString *k in m) if (!in((int)k.length, 1, 60) || !in(jint(m, k), -999, 999)) return NO;
        return m.count <= 300;
    };
    for (NSString *s in r[@"saves"]) if (s.length > 30) return NO;
    for (OD *x in r[@"resources"]) if (!in((int)jstr(x, @"name").length, 1, 40) || !in(jint(x, @"cur"), 0, 9999) || !in(jint(x, @"max"), 0, 9999)) return NO;
    return jstr(r, @"origin").length <= 60 && in(jint(r, @"level"), 0, 99) && map(r[@"stats"]) && map(r[@"skills"]) && [r[@"saves"] count] <= 30 && in(jint(r, @"armor"), -999, 999) &&
        in(jint(r, @"headArmor"), -999, 999) && [r[@"resources"] count] <= 50 && jstr(r, @"features").length <= 20000;
}
OD *RpgStateFrom(id s) {
    return Obj(@"resources", intMap(s, @"resources"), @"tempHp", @(jint(s, @"tempHp")), @"deathFails", @(jint(s, @"deathFails")), @"deathSuccesses", @(jint(s, @"deathSuccesses")),
        @"armorLost", @(jint(s, @"armorLost")), @"headArmorLost", @(jint(s, @"headArmorLost")), nil);
}
OD *TestResultOf(NSString *dice, NSArray *rolls, int kept, int modifier, NSString *parts, int total, NSNumber *target, NSString *compare, NSString *outcome, int mode) {
    return Obj(@"dice", dice, @"rolls", rolls, @"kept", @(kept), @"modifier", @(modifier), @"parts", parts, @"total", @(total), @"target", target, @"compare", compare, @"outcome", outcome, @"mode", @(mode), nil);
}

// ---------- 规则 ----------

NSString *const HIT_DICE = @"生命骰", *const HUMANITY = @"人性";

NSString *Signed(int n) { return F(@"%+d", n); }
int Mod(int score) { return (int)floor((score - 10) / 2.0); }
int Proficiency(int level) { return 2 + (Clamp(level, 1, 20) - 1) / 4; }

static NSString *compact(NSString *s) { return [HalfWidth(s) replace:SP @"+" with:@""]; }
static OD *sheetOf(NSDictionary *c) {
    OD *r = jget(c, @"rpg");
    if (!r) Fail(@"%@的角色卡没有这套规则的数据", c[@"name"]);
    return r;
}

NSString *RpgCanonical(NSString *s, NSString *raw) {
    NSString *n = [compact(raw.trimmed) replace:@"(?:检定|鉴定)$" with:@""];
    return IS(s, "custom") ? n : RpgSystemOf(s)[@"aliases"][n.uppercaseString] ?: n;
}

int WoundPenalty(NSDictionary *c, NSDictionary *s) {
    if (!IS(SystemOf(c), "cpred") || !s) return 0;
    return IS(jstr(s, @"life"), "dying") ? -4 : jbool(s, @"majorWound") ? -2 : 0;
}

static OD *value(NSString *name, int modifier, NSString *parts) { return Obj(@"name", name, @"modifier", @(modifier), @"parts", parts, nil); }

OD *RpgResolve(NSDictionary *c, NSString *raw, NSDictionary *status) {
    OD *r = sheetOf(c), *stats = r[@"stats"], *skills = r[@"skills"];
    NSString *system = SystemOf(c), *name = RpgCanonical(system, raw);
    if (IS(system, "custom")) {
        NSNumber *v = jnum(skills, name) ?: jnum(stats, name);
        return value(name, v.intValue, v ? F(@"%@%d", name, v.intValue) : @"卡上没有这一项，按 0 计算");
    }
    OD *def = RpgSystemOf(system), *skill = def[@"skills"][name];
    if (IS(system, "dnd5e")) {
        int prof = Proficiency(jint(r, @"level"));
        int (^of)(NSString *) = ^int(NSString *k) { return Mod(jintOr(stats, k, 10)); };
        if (IS(name, "先攻")) return value(name, of(@"敏捷"), F(@"敏捷%+d", of(@"敏捷")));
        if ([name hasSuffix:@"豁免"]) {
            NSString *stat = RpgCanonical(system, [name substringToIndex:name.length - 2]);
            if (![def[@"stats"] containsObject:stat]) Fail(@"豁免要写明属性，如“敏捷豁免”，收到：%@", raw);
            BOOL trained = [r[@"saves"] containsObject:stat];
            return value(F(@"%@豁免", stat), of(stat) + (trained ? prof : 0), F(@"%@%+d%@", stat, of(stat), trained ? F(@" 熟练+%d", prof) : @""));
        }
        if ([def[@"stats"] containsObject:name]) return value(name, of(name), F(@"%@%+d", name, of(name)));
        int mult = jint(skills, name);
        NSString *extra = mult > 0 ? F(@"%@+%d", mult > 1 ? @"专精" : @"熟练", prof * mult) : @"";
        if (skill) {
            NSString *stat = skill[@"stat"];
            return value(name, of(stat) + prof * mult, F(@"%@%+d%@%@", stat, of(stat), extra.length ? @" " : @"", extra));
        }
        // 卡上另外写的熟练项，如工具
        if (skills[name]) return value(name, prof * mult, extra);
    } else {
        int wound = WoundPenalty(c, status);
        NSString *end = wound < 0 ? F(@" 伤势%d", wound) : @"";
        if ([def[@"stats"] containsObject:name]) return value(name, jint(stats, name) + wound, F(@"%@%d%@", name, jint(stats, name), end));
        // “语言:日语”这样的专精按大类找属性
        skill = skill ?: def[@"skills"][SkillGroup(name)];
        if (skill || skills[name]) {
            int stat = skill ? jint(stats, skill[@"stat"]) : 0, level = jint(skills, name);
            return value(name, stat + level + wound, F(@"%@%@%d%@", skill ? F(@"%@%d ", skill[@"stat"], stat) : @"", name, level, end));
        }
    }
    Fail(@"没有“%@”这一项。属性有：%@；技能有：%@", raw, Join(def[@"stats"], @"、"), Join([def[@"skills"] allKeys], @"、"));
}

static NSString *judge(int total, NSNumber *target, NSString *how) {
    if (!target) return @"none";
    int t = target.intValue;
    BOOL ok = IS(how, "ge") ? total >= t : IS(how, "gt") ? total > t : IS(how, "le") ? total <= t : total < t;
    return ok ? @"success" : @"fail";
}

OD *RpgD20(int modifier, NSString *parts, NSNumber *target, int mode, BOOL attack, Rng rng) {
    rng = rng ?: CryptoRng;
    int a = rng(20), kept = a;
    NSArray *rolls = @[@(a)];
    if (mode) {
        int b = rng(20);
        rolls = @[@(a), @(b)];
        kept = mode < 0 ? MIN(a, b) : MAX(a, b);
    }
    NSString *outcome = attack && kept == 20 ? @"critical" : attack && kept == 1 ? @"fumble" : judge(kept + modifier, target, @"ge");
    return TestResultOf(@"1D20", rolls, kept, modifier, parts, kept + modifier, target, @"ge", outcome, Clamp(mode, -1, 1));
}

OD *RpgD10(int modifier, NSString *parts, NSNumber *target, Rng rng) {
    rng = rng ?: CryptoRng;
    int first = rng(10), kept = first;
    NSArray *rolls = @[@(first)];
    if (first == 10 || first == 1) {
        int more = rng(10);
        rolls = @[@(first), @(more)];
        kept = first == 10 ? first + more : first - more;
    }
    return TestResultOf(@"1D10", rolls, kept, modifier, parts, kept + modifier, target, @"gt", judge(kept + modifier, target, @"gt"), 0);
}

OD *RpgFree(NSString *dice, int v, NSString *parts, int modifier, NSNumber *target, BOOL low, Rng rng) {
    OD *r = DiceRoll(dice, rng);
    NSMutableArray *rolls = [NSMutableArray new];
    for (OD *g in r[@"groups"]) [rolls addObjectsFromArray:g[@"rolls"]];
    int sum = v + modifier, t = jint(r, @"total");
    NSString *text = modifier ? F(@"%@ 调整%+d", parts, modifier) : parts;
    if (low) return TestResultOf(r[@"expr"], rolls, t, sum, text, t, @(sum), @"le", judge(t, @(sum), @"le"), 0);
    return TestResultOf(r[@"expr"], rolls, t, sum, text, t + sum, target, @"ge", judge(t + sum, target, @"ge"), 0);
}

BOOL TestSuccess(NSDictionary *t) { return IS(jstr(t, @"outcome"), "success") || IS(jstr(t, @"outcome"), "critical"); }
NSString *OutcomeName(NSString *o) { return IS(o, "critical") ? @"重击" : IS(o, "fumble") ? @"失手" : IS(o, "success") ? @"成功" : IS(o, "fail") ? @"失败" : @""; }

NSString *TestFormula(NSDictionary *r) {
    NSArray *rolls = jarr(r, @"rolls");
    NSString *how = jstr(r, @"compare"), *dice, *name = jstr(r, @"dice");
    int mode = jint(r, @"mode");
    if (rolls.count < 2) dice = F(@"%d", jint(r, @"kept"));
    else if (mode) dice = F(@"%@ 取%@", Join(rolls, @"、"), mode > 0 ? @"高" : @"低");
    else if (IS(name, "1D10") && IS(how, "gt")) dice = F(@"%@%@%@", rolls[0], [rolls[0] intValue] == 10 ? @"+" : @"-", rolls[1]);
    else dice = Join(rolls, @"+");
    if (IS(how, "le") || IS(how, "lt")) return F(@"%@（%@）= %d", name, dice, jint(r, @"total"));
    return F(@"%@（%@）%+d = %d", name, dice, jint(r, @"modifier"), jint(r, @"total"));
}
NSString *TestGoal(NSDictionary *r) {
    if (!jnum(r, @"target")) return @"";
    NSString *how = jstr(r, @"compare");
    return F(@"%@ %d", IS(how, "gt") ? @"须高于" : IS(how, "le") ? @"须不高于" : IS(how, "lt") ? @"须低于" : @"目标", jint(r, @"target"));
}
NSString *TestDescribe(NSDictionary *r) {
    return Join(Where(@[TestGoal(r), F(@"掷出 %@", TestFormula(r)), OutcomeName(jstr(r, @"outcome"))], ^BOOL(NSString *s) { return s.length > 0; }), @"，");
}

// ---------- 武器 ----------

NSString *DoubleDice(NSString *expr) {
    return [expr replace:@"([0-9]*)[dD]([0-9]+)" by:^NSString *(NSArray *g) { return F(@"%dD%@", ([g[1] length] ? [g[1] intValue] : 1) * 2, g[2]); }];
}

OD *WeaponHit(NSDictionary *c, NSDictionary *w, NSDictionary *status) {
    NSArray *m = [compact(jstr(w, @"skill")) groups:@"^(.*?)([+\\-][0-9]+)?$"];
    int bonus = [m[2] intValue];
    NSString *of = m[1];
    OD *v;
    if (IS(SystemOf(c), "dnd5e")) {
        OD *r = sheetOf(c);
        if (IS(of, "灵巧") || !of.length) of = Mod(jintOr(r[@"stats"], @"敏捷", 10)) >= Mod(jintOr(r[@"stats"], @"力量", 10)) ? @"敏捷" : @"力量";
        int prof = Proficiency(jint(r, @"level"));
        v = RpgResolve(c, of, nil);
        v = value(v[@"name"], jint(v, @"modifier") + prof, F(@"%@ 熟练+%d", v[@"parts"], prof));
    } else v = RpgResolve(c, of.length ? of : @"斗殴", status);
    return value(w[@"name"], jint(v, @"modifier") + bonus, bonus ? F(@"%@ 武器%+d", v[@"parts"], bonus) : v[@"parts"]);
}

NSString *RpgWeaponDamage(NSDictionary *c, NSDictionary *w) {
    NSString *expr = compact(jstr(w, @"damage"));
    if (!expr.length) return @"0";
    if (!IS(SystemOf(c), "dnd5e")) return expr;
    __block BOOL named = NO;
    for (NSString *stat in RpgSystemOf(@"dnd5e")[@"stats"]) expr = [expr replace:F(@"\\+?%@", stat) by:^NSString *(NSArray *g) {
        named = YES;
        int n = jint(RpgResolve(c, stat, nil), @"modifier");
        return n ? Signed(n) : @"";
    }];
    if (named) return expr;
    int add = jint(WeaponHit(c, w, nil), @"modifier") - Proficiency(jint(sheetOf(c), @"level"));
    return add ? [expr stringByAppendingString:Signed(add)] : expr;
}

// ---------- 伤害与恢复 ----------

static OD *stateOf(NSDictionary *c, NSDictionary *s) { return RpgStateFrom(jget(s, @"rpg") ?: jget(InitialStatus(c), @"rpg")); }
static BOOL seriously(int hp, int max) { return hp > 0 && hp * 2 < max; }
static OD *change(NSDictionary *set, NSString *note, int taken) { return Obj(@"set", set, @"note", note, @"taken", @(taken), nil); }
static void add(OD *st, NSString *k, int n) { st[k] = @(jint(st, k) + n); }

BOOL IsCriticalInjury(NSDictionary *r) {
    int n = 0;
    for (OD *g in jarr(r, @"groups")) if (jint(g, @"sides") == 6) for (NSNumber *v in g[@"rolls"]) n += v.intValue == 6;
    return n >= 2;
}

int ArmorOf(NSDictionary *c, NSDictionary *s, BOOL head) {
    OD *r = sheetOf(c), *st = stateOf(c, s);
    return MAX(0, head ? jint(r, @"headArmor") - jint(st, @"headArmorLost") : jint(r, @"armor") - jint(st, @"armorLost"));
}

OD *RpgHurt(NSDictionary *c, NSDictionary *s, int damage, NSDictionary *o) {
    NSString *life = jstr(s, @"life"), *system = SystemOf(c);
    if (IS(life, "dead")) Fail(@"%@已经死亡", c[@"name"]);
    OD *st = stateOf(c, s);
    int max = jint(DerivedOf(c), @"hpMax"), hp = jint(s, @"hp"), amount = MAX(0, damage - MAX(0, jint(o, @"reduce")));
    BOOL critical = jbool(o, @"critical"), head = jbool(o, @"head");
    NSMutableArray *notes = [NSMutableArray new];
    if (IS(system, "cpred")) {
        int sp = jbool(o, @"ignoreArmor") ? 0 : ArmorOf(c, s, head);
        if (jbool(o, @"halfArmor")) sp = (sp + 1) / 2;
        int through = MAX(0, amount - sp);
        if (through > 0 && sp > 0) {
            add(st, head ? @"headArmorLost" : @"armorLost", 1);
            [notes addObject:F(@"%@护甲挡下 %d 点并磨损 1 点", head ? @"头部" : @"", sp)];
        } else if (amount > 0 && through == 0) [notes addObject:@"被护甲完全挡住"];
        if (head) through *= 2;
        if (critical) [notes addObject:@"造成重创，额外 5 点"];
        int total = through + (critical ? 5 : 0), left = MAX(0, hp - total);
        if (total > 0 && hp == 0) add(st, @"deathFails", 1);
        [notes insertObject:F(@"受到 %d 点伤害，生命 %d → %d", total, hp, left) atIndex:0];
        if (left == 0) [notes addObject:hp == 0 ? @"濒死中再次受伤，死亡豁免更难" : @"濒死，每回合需要死亡豁免"];
        else if (seriously(left, max) && !jbool(s, @"majorWound")) [notes addObject:@"重伤，所有检定 -2"];
        return change(Obj(@"hp", @(left), @"majorWound", Bool(seriously(left, max)), @"life", left == 0 ? @"dying" : @"ok", @"rpg", st, nil), Join(notes, @"，"), total);
    }
    int temp = MIN(jint(st, @"tempHp"), amount), rest = amount - temp, left = MAX(0, hp - rest);
    [notes addObject:F(@"受到 %d 点伤害%@，生命 %d → %d", amount, temp > 0 ? F(@"（临时生命抵消 %d 点）", temp) : @"", hp, left)];
    add(st, @"tempHp", -temp);
    if (IS(system, "custom")) {
        if (left == 0) {
            if (!IS(life, "unconscious")) [notes addObject:@"倒下，失去行动能力"];
            life = @"unconscious";
        }
    } else if (rest > 0 && left == 0) {
        life = @"dying";
        // 溢出的伤害达到生命上限时当场死亡
        if (rest - hp >= max) life = @"dead";
        else if (hp == 0) {
            st[@"deathFails"] = @(MIN(3, jint(st, @"deathFails") + (critical ? 2 : 1)));
            [notes addObject:F(@"死亡豁免失败累计 %d 次", jint(st, @"deathFails"))];
            if (jint(st, @"deathFails") >= 3) life = @"dead";
        } else st[@"deathFails"] = st[@"deathSuccesses"] = @0;
        [notes addObject:IS(life, "dead") ? @"当场死亡" : @"倒地濒死，每回合需要死亡豁免"];
    }
    return change(Obj(@"hp", @(left), @"life", life, @"rpg", st, nil), Join(notes, @"，"), amount);
}

OD *RpgHeal(NSDictionary *c, NSDictionary *s, int amount) {
    NSString *life = jstr(s, @"life");
    if (IS(life, "dead")) Fail(@"%@已经死亡", c[@"name"]);
    int max = jint(DerivedOf(c), @"hpMax"), hp = MIN(max, jint(s, @"hp") + MAX(0, amount));
    return change(Obj(@"hp", @(hp), @"majorWound", Bool(IS(SystemOf(c), "cpred") && seriously(hp, max)), @"life", hp > 0 ? @"ok" : life,
        @"rpg", hp > 0 ? With(stateOf(c, s), @"deathFails", @0, @"deathSuccesses", @0, nil) : nil, nil),
        F(@"生命 %d → %d%@", jint(s, @"hp"), hp, !IS(life, "ok") && hp > 0 ? @"，恢复清醒" : @""), 0);
}

OD *RpgDeathSave(NSDictionary *c, NSDictionary *s, Rng rng) {
    if (!IS(jstr(s, @"life"), "dying")) Fail(@"%@现在不需要死亡豁免", c[@"name"]);
    OD *st = stateOf(c, s);
    int fails = jint(st, @"deathFails");
    if (IS(SystemOf(c), "cpred")) {
        int body = jint(sheetOf(c)[@"stats"], @"体格"), roll = (rng ?: CryptoRng)(10);
        BOOL ok = roll != 10 && roll + fails < body;
        OD *r = TestResultOf(@"1D10", @[@(roll)], roll, fails, fails > 0 ? F(@"累计减值%+d", fails) : @"", roll + fails, @(body), @"lt", ok ? @"success" : @"fail", 0);
        return Obj(@"result", r, @"change", change(Obj(@"life", ok ? @"dying" : @"dead", @"rpg", With(st, @"deathFails", @(fails + 1), nil), nil), ok ? @"撑过了这一回合，仍然濒死" : @"没能撑住，死亡", 0), nil);
    }
    if (!IS(SystemOf(c), "dnd5e")) Fail(@"这套规则没有死亡豁免");
    OD *t = RpgD20(0, @"", @10, 0, YES, rng), *clean = With(st, @"deathFails", @0, @"deathSuccesses", @0, nil);
    OD *(^out)(OD *, NSString *) = ^OD *(OD *set, NSString *note) { return Obj(@"result", t, @"change", change(set, note, 0), nil); };
    int kept = jint(t, @"kept");
    if (kept == 20) return out(Obj(@"hp", @1, @"life", @"ok", @"rpg", clean, nil), @"掷出 20，恢复 1 点生命并醒来");
    // 1 记两次失败；其余按 10 判定
    if (TestSuccess(t)) add(st, @"deathSuccesses", 1); else st[@"deathFails"] = @(MIN(3, fails + (kept == 1 ? 2 : 1)));
    if (jint(st, @"deathFails") >= 3) return out(Obj(@"life", @"dead", @"rpg", st, nil), @"第三次失败，死亡");
    if (jint(st, @"deathSuccesses") >= 3) return out(Obj(@"life", @"unconscious", @"rpg", clean, nil), @"第三次成功，伤势稳定但仍昏迷");
    return out(Obj(@"rpg", st, nil), F(@"死亡豁免 成功 %d/3，失败 %d/3", jint(st, @"deathSuccesses"), jint(st, @"deathFails")));
}

OD *RpgRest(NSDictionary *c, NSDictionary *s, NSString *kind, int hitDice, Rng rng) {
    OD *r = sheetOf(c), *st = stateOf(c, s), *res = Copy(st[@"resources"]);
    NSString *system = SystemOf(c);
    int max = jint(DerivedOf(c), @"hpMax"), hp = jint(s, @"hp");
    if (IS(kind, "session")) {
        int luck = jint(r[@"stats"], @"幸运");
        return change(Obj(@"luck", @(luck), nil), F(@"幸运点恢复到 %d", luck), 0);
    }
    if (IS(jstr(s, @"life"), "dead")) return change([OD new], @"已经死亡", 0);
    if (IS(kind, "day")) return hp <= 0 ? change([OD new], @"伤势尚未稳定，无法靠休养恢复", 0) : RpgHeal(c, s, jint(r[@"stats"], @"体格"));
    if (IS(kind, "short")) {
        for (OD *x in r[@"resources"]) if (IS(jstr(x, @"rest"), "short")) res[x[@"name"]] = x[@"max"];
        // 满血的同伴不用陪着花生命骰
        int n = hp >= 1 && hp < max ? MIN(hitDice, jint(res, HIT_DICE)) : 0;
        if (n <= 0) return change(Obj(@"rpg", With(st, @"resources", res, nil), nil), @"短休", 0);
        OD *roll = DiceRoll(F(@"%dD%d", n, jintOr(RpgJob(system, jstr(c, @"occupation")), @"hd", 8)), rng);
        add(res, HIT_DICE, -n);
        int now = MIN(max, hp + MAX(0, jint(roll, @"total") + Mod(jintOr(r[@"stats"], @"体质", 10)) * n));
        return change(Obj(@"hp", @(now), @"rpg", With(st, @"resources", res, nil), nil), F(@"短休，花费 %d 颗生命骰，生命 %d → %d", n, hp, now), 0);
    }
    BOOL dnd = IS(system, "dnd5e");
    if (hp <= 0 && dnd) return change([OD new], @"生命为 0，无法从长休中获益", 0);
    for (OD *x in r[@"resources"]) if (!IS(jstr(x, @"rest"), "none") || IS(system, "custom")) {
        int top = jint(x, @"max");
        res[x[@"name"]] = @([x[@"name"] isEqual:HIT_DICE] && dnd ? MIN(top, jint(res, x[@"name"]) + MAX(1, top / 2)) : top);
    }
    return change(Obj(@"hp", @(max), @"life", @"ok", @"rpg", With(st, @"resources", res, @"tempHp", @0, @"deathFails", @0, @"deathSuccesses", @0, nil), nil),
        F(@"充分休息，生命 %d → %d，资源恢复", hp, max), 0);
}

OD *RpgInitiative(NSDictionary *c, NSDictionary *s, Rng rng) {
    if (IS(SystemOf(c), "cpred")) {
        // 先攻不加骰也不减骰
        OD *v = RpgResolve(c, @"反应", s);
        int roll = (rng ?: CryptoRng)(10), m = jint(v, @"modifier");
        return TestResultOf(@"1D10", @[@(roll)], roll, m, v[@"parts"], roll + m, nil, @"ge", @"none", 0);
    }
    if (IS(SystemOf(c), "dnd5e")) {
        OD *v = RpgResolve(c, @"先攻", nil);
        return RpgD20(jint(v, @"modifier"), v[@"parts"], nil, 0, NO, rng);
    }
    OD *r = sheetOf(c);
    return RpgD20(jintOr(r[@"skills"], @"先攻", jint(r[@"stats"], @"先攻")), @"", nil, 0, NO, rng);
}

NSArray *RpgSummary(NSDictionary *c) {
    OD *r = sheetOf(c), *job = RpgJob(SystemOf(c), jstr(c, @"occupation"));
    NSString *system = SystemOf(c);
    NSMutableArray *a = [NSMutableArray new];
    if (IS(system, "cpred")) {
        [a addObject:F(@"护甲 躯干%d 头部%d", jint(r, @"armor"), jint(r, @"headArmor"))];
        [a addObject:F(@"重伤线 %d", (jint(DerivedOf(c), @"hpMax") + 1) / 2)];
        [a addObject:F(@"死亡豁免 %d", jint(r[@"stats"], @"体格"))];
        if (job) [a addObject:F(@"职业能力 %@ %d", jstr(job, @"ability"), jint(r, @"level"))];
        return a;
    }
    if (!IS(system, "dnd5e")) return jint(r, @"armor") ? @[F(@"护甲 %d", jint(r, @"armor"))] : @[];
    int prof = Proficiency(jint(r, @"level")), speed = jint(RpgOrigin(system, jstr(r, @"origin")), @"speed");
    [a addObject:F(@"护甲等级 %d", jint(r, @"armor"))];
    [a addObject:F(@"熟练加值 +%d", prof)];
    [a addObject:F(@"先攻 %+d", jint(RpgResolve(c, @"先攻", nil), @"modifier"))];
    [a addObject:F(@"被动察觉 %d", 10 + jint(RpgResolve(c, @"察觉", nil), @"modifier"))];
    if (speed > 0) [a addObject:F(@"速度 %d 尺", speed)];
    NSString *cast = jtext(job, @"castStat");
    if (cast) {
        int m = Mod(jintOr(r[@"stats"], cast, 10));
        [a addObject:F(@"法术豁免 DC %d", 8 + prof + m)];
        [a addObject:F(@"法术攻击 %+d", prof + m)];
    }
    return a;
}

// ---------- 车卡 ----------

OD *RpgSpecFrom(id x) {
    return Obj(@"system", jtext(x, @"system") ?: @"coc7", @"name", jstr(x, @"name"), @"class", jstr(x, @"class"), @"origin", jstr(x, @"origin"), @"level", @(jintOr(x, @"level", 1)),
        @"stats", intMap(x, @"stats"), @"skills", intMap(x, @"skills"), @"weapons", jstrs(x, @"weapons"), @"armor", jstr(x, @"armor"), @"shield", Bool(jbool(x, @"shield")), nil);
}

NSNumber *PointCost(NSArray *scores) {
    static const int cost[] = { 0, 1, 2, 3, 4, 5, 7, 9 };
    int n = 0;
    for (NSNumber *s in scores) {
        int v = s.intValue;
        if (v < 8 || v > 15) return nil;
        n += cost[v - 8];
    }
    return @(n);
}
static int sumOf(NSArray *a) {
    int n = 0;
    for (NSNumber *x in a) n += x.intValue;
    return n;
}
NSArray *RollScores(Rng rng) {
    rng = rng ?: CryptoRng;
    NSMutableArray *a = [NSMutableArray new];
    for (int i = 0; i < 6; i++) {
        int sum = 0, low = 6;
        for (int k = 0; k < 4; k++) { int v = rng(6); sum += v; low = MIN(low, v); }
        [a addObject:@(sum - low)];
    }
    return Sorted(a, ^NSComparisonResult(id x, id y) { return [y compare:x]; });
}
int SkillPicks(NSDictionary *x) { return jint(RpgJob(x[@"system"], jstr(x, @"class")), @"pick") + jint(RpgOrigin(x[@"system"], jstr(x, @"origin")), @"freeSkills"); }

static int costOf(NSString *system, NSString *skill) { return jintOr(RpgSystemOf(system)[@"skills"][SkillGroup(skill)], @"cost", 1); }
int SkillCost(NSString *s, NSDictionary *skills) {
    int n = 0;
    for (NSString *k in skills) n += jint(skills, k) * costOf(s, k);
    return n;
}

static OD *jobOf(NSString *s, NSString *name) {
    OD *c = RpgJob(s, name);
    if (!c) Fail(@"没有“%@”这个%@", name, RpgSystemOf(s)[@"className"]);
    return c;
}
static int topLevel(NSString *s) { return IS(s, "dnd5e") ? 20 : 10; }
static NSRange statRange(NSString *s) {
    if (IS(s, "dnd5e")) return NSMakeRange(3, 15);
    int lo = jint(RpgSystemOf(s), @"statMin");
    return NSMakeRange(lo, jint(RpgSystemOf(s), @"statMax") - lo);
}
static OD *zip(NSArray *keys, NSArray *values) {
    OD *o = [OD new];
    for (NSUInteger i = 0; i < MIN(keys.count, values.count); i++) o[keys[i]] = values[i];
    return o;
}
static NSArray *positive(NSDictionary *m) { return Where(m, ^BOOL(NSString *k) { return jint(m, k) > 0; }); }
static NSString *armorName(NSDictionary *job) { return jget(job, @"armor") ? jstr(job, @"armor") : @"无甲"; }

OD *RpgSuggest(NSString *s, NSString *job, NSString *origin, int level, NSArray *scores) {
    OD *def = RpgSystemOf(s), *c = jobOf(s, job);
    return RpgFit(Obj(@"system", s, @"name", @"", @"class", c[@"name"], @"origin", RpgOrigin(s, origin)[@"name"] ?: def[@"origins"][0][@"name"], @"level", @(level > 0 ? level : IS(s, "cpred") ? 4 : 1),
        @"stats", zip(jarr(c, @"order"), scores ?: jarr(def, @"scores")), @"skills", [OD new], @"weapons", jarr(c, @"weapons"), @"armor", armorName(c), @"shield", Bool(jbool(c, @"shield")), nil));
}

/// “语言:日语”也算作语言
static int best(NSDictionary *skills, NSString *name) {
    int n = 0;
    BOOL any = NO;
    for (NSString *k in skills) if ([SkillGroup(k) isEqual:name]) { n = any ? MAX(n, jint(skills, k)) : jint(skills, k); any = YES; }
    return n;
}

NSArray *RpgCheckSpec(NSDictionary *x) {
    NSString *s = x[@"system"];
    OD *def = RpgSystemOf(s), *c = RpgJob(s, jstr(x, @"class")), *o = RpgOrigin(s, jstr(x, @"origin")), *skills = jmap(x, @"skills"), *stats = jmap(x, @"stats");
    if (!c) return @[F(@"没有“%@”这个%@，可选：%@", x[@"class"], def[@"className"], names(def[@"classes"]))];
    if (!o) return @[F(@"没有“%@”这个%@，可选：%@", x[@"origin"], def[@"originName"], names(def[@"origins"]))];
    NSMutableArray *errors = [NSMutableArray new];
    int top = topLevel(s), level = jint(x, @"level");
    if (level < 1 || level > top) [errors addObject:F(@"%@须在 1–%d 之间", def[@"levelName"], top)];
    NSRange range = statRange(s);
    int lo = (int)range.location, hi = (int)NSMaxRange(range), sum = 0;
    for (NSString *k in def[@"stats"]) {
        int v = jint(stats, k);
        sum += v;
        if (v < lo || v > hi) [errors addObject:F(@"%@须在 %d–%d 之间，当前 %d", k, lo, hi, v)];
    }
    for (NSString *w in x[@"weapons"]) if (!named(def[@"weapons"], w)) [errors addObject:F(@"没有“%@”这件武器，可选：%@", w, names(def[@"weapons"]))];
    if (!named(def[@"armors"], x[@"armor"])) [errors addObject:F(@"没有“%@”这种护甲，可选：%@", x[@"armor"], names(def[@"armors"]))];
    if (IS(s, "dnd5e")) {
        NSArray *own = positive(skills), *bad = Where(own, ^BOOL(NSString *k) { return !def[@"skills"][k]; });
        if (bad.count) [errors addObject:F(@"没有这些技能：%@", Join(bad, @"、"))];
        int free = jint(o, @"freeSkills"), picks = SkillPicks(x);
        if (Where(own, ^BOOL(NSString *k) { return def[@"skills"][k] && ![jarr(c, @"skills") containsObject:k]; }).count > free)
            [errors addObject:F(@"%@的技能只能从这些里选：%@%@", c[@"name"], Join(jarr(c, @"skills"), @"、"), free > 0 ? F(@"（另有 %d 项不限）", free) : @"")];
        if (own.count != picks) [errors addObject:F(@"需要选 %d 项技能，当前 %d 项", picks, (int)own.count)];
        for (NSString *k in jarr(o, @"skills")) if ([own containsObject:k]) [errors addObject:F(@"%@自带%@，不用再选", o[@"name"], k)];
        return errors;
    }
    if (sum != jint(def, @"statPoints")) [errors addObject:F(@"属性合计须为 %d，当前 %d", jint(def, @"statPoints"), sum)];
    for (NSString *k in skills) {
        int v = jint(skills, k), max = jint(def, @"skillMax");
        if (!def[@"skills"][SkillGroup(k)]) [errors addObject:F(@"没有“%@”这个技能", k)];
        if (v < 0 || v > max) [errors addObject:F(@"%@须在 0–%d 之间", k, max)];
    }
    NSArray *low = Where(jarr(def, @"required"), ^BOOL(NSString *k) { return best(skills, k) < 2; });
    if (low.count) [errors addObject:F(@"这些基础技能至少为 2：%@", Join(low, @"、"))];
    int cost = SkillCost(s, skills), points = jint(def, @"skillPoints");
    if (cost != points) [errors addObject:F(@"技能点须正好用完 %d 点，当前 %d 点（标 ×2 的技能花费加倍）", points, cost)];
    return errors;
}

static NSComparisonResult text(NSString *a, NSString *b) { return [a compare:b options:NSLiteralSearch]; }

OD *RpgFit(NSDictionary *spec) {
    NSString *s = spec[@"system"];
    OD *def = RpgSystemOf(s), *c = jobOf(s, jstr(spec, @"class")), *o = RpgOrigin(s, jstr(spec, @"origin")) ?: def[@"origins"][0], *stats = [OD new];
    NSArray *order = jarr(c, @"order"), *jobSkills = jarr(c, @"skills");
    OD *fallback = zip(order, jarr(def, @"scores"));
    NSRange range = statRange(s);
    int lo = (int)range.location, hi = (int)NSMaxRange(range);
    for (NSString *k in def[@"stats"]) stats[k] = @(Clamp(jintOr(spec[@"stats"], k, jint(fallback, k)), lo, hi));
    NSArray *weapons = Where(jarr(spec, @"weapons"), ^BOOL(NSString *w) { return named(def[@"weapons"], w) != nil; });
    OD *x = With(spec, @"origin", o[@"name"], @"level", @(Clamp(jint(spec, @"level"), 1, topLevel(s))), @"weapons", weapons.count ? weapons : jarr(c, @"weapons"),
        @"armor", named(def[@"armors"], jstr(spec, @"armor")) ? spec[@"armor"] : armorName(c), @"stats", stats, nil);
    OD *table = def[@"skills"];
    if (IS(s, "dnd5e")) {
        int picks = SkillPicks(x), free = jint(o, @"freeSkills");
        OD *chosen = [OD new];
        NSArray *all = [[positive(jmap(x, @"skills")) arrayByAddingObjectsFromArray:jobSkills] arrayByAddingObjectsFromArray:table.allKeys];
        for (NSString *k in all) {
            if ((int)chosen.count >= picks || chosen[k] || !table[k] || [jarr(o, @"skills") containsObject:k]) continue;
            if (![jobSkills containsObject:k] && free-- <= 0) continue;
            chosen[k] = @1;
        }
        x[@"skills"] = chosen;
        return x;
    }
    // 属性：多则从高的减，少则按优先顺序加
    int points = jint(def, @"statPoints");
    while (sumOf(stats.allValues) > points) {
        NSString *top = nil;
        for (NSString *k in order.reverseObjectEnumerator) if (!top || jint(stats, k) > jint(stats, top)) top = k;
        add(stats, top, -1);
    }
    while (sumOf(stats.allValues) < points) add(stats, First(order, ^BOOL(NSString *k) { return jint(stats, k) < hi; }), 1);

    OD *skills = [OD new], *given = jmap(x, @"skills");
    int max = jint(def, @"skillMax");
    NSArray *required = jarr(def, @"required");
    for (NSString *k in given) if (table[SkillGroup(k)] && jint(given, k) > 0) skills[k] = @(MIN(jint(given, k), max));
    for (NSString *k in required) if (best(skills, k) < 2) skills[First(skills, ^BOOL(NSString *n) { return [SkillGroup(n) isEqual:k]; }) ?: k] = @2;
    int left = jint(def, @"skillPoints") - SkillCost(s, skills);
    while (left < 0) {
        // 先从不是必备的低等级技能里扣
        NSString *k = nil;
        for (NSString *n in skills) {
            if (jint(skills, n) <= ([required containsObject:SkillGroup(n)] ? 2 : 0)) continue;
            if (!k || jint(skills, n) < jint(skills, k) || (jint(skills, n) == jint(skills, k) && text(n, k) < 0)) k = n;
        }
        left += costOf(s, k);
        if (jint(skills, k) == 1) [skills removeObjectForKey:k]; else add(skills, k, -1);
    }
    NSMutableArray *fill = [NSMutableArray new];
    [fill addObjectsFromArray:Sorted(Where(skills, ^BOOL(NSString *k) { return jint(skills, k) > 2; }), ^NSComparisonResult(NSString *a, NSString *b) {
        return jint(skills, a) != jint(skills, b) ? (jint(skills, a) > jint(skills, b) ? NSOrderedAscending : NSOrderedDescending) : text(a, b);
    })];
    [fill addObjectsFromArray:jobSkills];
    [fill addObjectsFromArray:required];
    [fill addObjectsFromArray:table.allKeys];
    for (NSString *k in fill) while (left >= costOf(s, k) && jint(skills, k) < max) {
        add(skills, k, 1);
        left -= costOf(s, k);
    }
    x[@"skills"] = skills;
    return x;
}

NSArray *ClassResources(NSDictionary *c, int level, NSDictionary *stats) {
    NSMutableArray *a = [NSMutableArray new];
    void (^put)(NSString *, int, NSString *) = ^(NSString *name, int n, NSString *rest) { [a addObject:Obj(@"name", name, @"cur", @(n), @"max", @(n), @"rest", rest, nil)]; };
    put(HIT_DICE, level, @"long");
    for (OD *x in jarr(c, @"resources")) {
        int n = 0;
        if (jget(x, @"steps")) {
            for (NSArray *step in x[@"steps"]) if ([step[0] intValue] <= level) n = [step[1] intValue];
        } else if (jtext(x, @"stat")) n = MAX(1, Mod(jintOr(stats, x[@"stat"], 10)));
        else if (level >= jintOr(x, @"from", 1)) n = level * jint(x, @"perLevel");
        if (n > 0) put(x[@"name"], n, jtext(x, @"rest") ?: @"none");
    }
    NSString *caster = jtext(c, @"caster");
    if (IS(caster, "pact")) put(F(@"%d环法术位", MIN(5, (level + 1) / 2)), level == 1 ? 1 : level <= 10 ? 2 : level <= 16 ? 3 : 4, @"short");
    else if (caster) {
        int at = !IS(caster, "half") ? level : level < 2 ? 0 : (level + 1) / 2, i = 0;
        if (at > 0) for (NSNumber *n in RpgSystemOf(@"dnd5e")[@"slots"][at - 1]) put(F(@"%d环法术位", ++i), n.intValue, @"long");
    }
    return a;
}

OD *RpgBuild(NSDictionary *x) {
    NSString *s = x[@"system"];
    OD *def = RpgSystemOf(s), *c = jobOf(s, jstr(x, @"class")), *o = RpgOrigin(s, jstr(x, @"origin")), *armor = named(def[@"armors"], x[@"armor"]), *stats = Copy(x[@"stats"]), *skills = [OD new];
    BOOL dnd = IS(s, "dnd5e"), shield = jbool(x, @"shield");
    int level = jint(x, @"level");
    NSArray *weapons = Each(x[@"weapons"], ^id(NSString *w) { return WeaponFrom(named(def[@"weapons"], w)); });
    NSMutableArray *items = [NSMutableArray new];
    if (!IS(armor[@"name"], "无甲")) [items addObject:armor[@"name"]];
    if (shield && dnd) [items addObject:@"盾牌"];
    NSString *name = jstr(x, @"name").trimmed;
    OD *(^card)(int, int, OD *) = ^OD *(int hp, int luck, OD *rpg) {
        return CharacterFrom(Obj(@"id", NewId(), @"name", name.length ? name : @"未命名角色", @"system", s, @"occupation", c[@"name"], @"attrs", DefaultAttrs(), @"era", @"", @"luck", @(luck),
            @"weapons", weapons, @"items", items, @"hp", @(hp), @"hpMax", @(hp), @"rpg", rpg, nil));
    };
    if (!dnd) {
        int hp = 10 + 5 * ((jint(stats, @"体格") + jint(stats, @"意志") + 1) / 2), humanity = jint(stats, @"共情") * 10;
        for (NSString *k in positive(x[@"skills"])) skills[k] = x[@"skills"][k];
        return card(hp, jint(stats, @"幸运"), Obj(@"origin", o[@"name"], @"level", @(level), @"stats", stats, @"skills", skills, @"armor", armor[@"value"], @"headArmor", armor[@"value"],
            @"resources", @[Obj(@"name", HUMANITY, @"cur", @(humanity), @"max", @(humanity), nil)], @"features", F(@"%@：%@", jstr(c, @"ability"), jstr(c, @"note")), nil));
    }
    OD *bonus = jmap(o, @"bonus");
    NSArray *order = jarr(c, @"order");
    for (NSString *k in bonus) add(stats, k, jint(bonus, k));
    // 自选加值与等级提升都给优先属性，上限 20
    for (NSString *k in Take(Where(order, ^BOOL(NSString *k) { return !bonus[k]; }), jint(o, @"free"))) add(stats, k, 1);
    int points = 0;
    for (NSNumber *n in jget(c, @"asi") ?: @[@4, @8, @12, @16, @19]) if (n.intValue <= level) points += 2;
    for (NSString *k in order) while (points > 0 && jint(stats, k) < 20) { add(stats, k, 1); points--; }
    int (^mod)(NSString *) = ^int(NSString *k) { return Mod(jint(stats, k)); };
    int ac = jint(armor, @"value") + MIN(mod(@"敏捷"), jintOr(armor, @"cap", 99)) + (shield ? 2 : 0);
    NSString *bare = jtext(c, @"unarmored");
    if (IS(armor[@"name"], "无甲") && bare && !(shield && IS(bare, "感知"))) ac += mod(bare);
    int hd = jintOr(c, @"hd", 8), con = mod(@"体质"), hp = MAX(level, hd + con + (level - 1) * (hd / 2 + 1 + con) + level * jint(o, @"hpPerLevel"));
    for (NSString *k in [positive(x[@"skills"]) arrayByAddingObjectsFromArray:jarr(o, @"skills")]) skills[k] = @1;
    return card(hp, 0, Obj(@"origin", o[@"name"], @"level", @(level), @"stats", stats, @"skills", skills, @"saves", jarr(c, @"saves"), @"armor", @(ac),
        @"resources", ClassResources(c, level, stats), @"features", jstr(o, @"note"), nil));
}

OD *RpgLevelUp(NSDictionary *card) {
    OD *r = jget(card, @"rpg");
    if (!IS(SystemOf(card), "dnd5e") || !r) Fail(@"只有 D&D 角色可以自动升级");
    int old = jint(r, @"level"), level = old + 1;
    if (old >= 20) Fail(@"已经是最高等级");
    OD *c = RpgJob(@"dnd5e", jstr(card, @"occupation")), *stats = r[@"stats"];
    if (!c) Fail(@"“%@”不在内置职业里，请手动修改等级和生命", card[@"occupation"]);
    int gain = MAX(1, jintOr(c, @"hd", 8) / 2 + 1 + Mod(jintOr(stats, @"体质", 10)) + jint(RpgOrigin(@"dnd5e", jstr(r, @"origin")), @"hpPerLevel"));
    NSArray *fresh = ClassResources(c, level, stats);
    // 契约法术位升环后，旧的一档要去掉；自己添加的资源保留
    NSArray *builtIn = Each([ClassResources(c, old, stats) arrayByAddingObjectsFromArray:fresh], ^id(OD *x) { return x[@"name"]; });
    NSArray *kept = Where(r[@"resources"], ^BOOL(OD *x) { return ![builtIn containsObject:x[@"name"]]; });
    OD *next = With(card, @"hp", @(jint(card, @"hp") + gain), @"hpMax", @(jint(DerivedOf(card), @"hpMax") + gain),
        @"rpg", With(r, @"level", @(level), @"resources", [fresh arrayByAddingObjectsFromArray:kept], nil), nil);
    BOOL asi = [jget(c, @"asi") ?: @[@4, @8, @12, @16, @19] containsObject:@(level)];
    return Obj(@"card", next, @"note", F(@"升到 %d 级，生命上限 +%d%@", level, gain, asi ? @"。这一级可以提升属性：把 2 点加到属性上" : @""), nil);
}

OD *RpgBlank(NSString *s, NSString *name) {
    BOOL dnd = IS(s, "dnd5e");
    OD *stats = [OD new];
    for (NSString *k in jarr(RpgSystemOf(s), @"stats")) stats[k] = dnd ? @10 : @5;
    return CharacterFrom(Obj(@"id", NewId(), @"name", name ?: @"未命名角色", @"system", s, @"attrs", DefaultAttrs(), @"era", @"", @"hp", @10, @"hpMax", @10, @"luck", @0,
        @"rpg", Obj(@"stats", stats, @"armor", dnd ? @10 : @0, nil), nil));
}

// ---------- 文字导入 ----------

static BOOL mentions(NSString *t, NSString *zh, NSString *codes) {
    return [t finds:F(@"(?i)%@|(?<![\\p{L}\\p{N}_])(?:%@)(?![\\p{L}\\p{N}_])", zh, codes)];
}
NSString *RpgGuess(NSString *t) {
    if (mentions(t, @"共情", @"EMP") && mentions(t, @"反应", @"REF")) return @"cpred";
    if (mentions(t, @"感知", @"WIS") && mentions(t, @"魅力", @"CHA") && !mentions(t, @"体型|教育", @"SIZ|EDU")) return @"dnd5e";
    return @"coc7";
}

static NSString *vital(NSString *name) {
    static NSDictionary *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        t = @{ @"HP": @"hp", @"生命": @"hp", @"生命值": @"hp", @"体力": @"hp", @"AC": @"armor", @"护甲等级": @"armor", @"防御等级": @"armor", @"SP": @"armor", @"护甲": @"armor", @"护甲值": @"armor",
            @"躯干护甲": @"armor", @"头部护甲": @"head", @"头盔": @"head", @"等级": @"level", @"LV": @"level", @"LEVEL": @"level", @"职业等级": @"level", @"年龄": @"age", @"人性": @"humanity" };
    });
    return t[name.uppercaseString];
}

OD *RpgParseText(NSString *system, NSString *input, NSString *source) {
    OD *def = RpgSystemOf(system), *table = def[@"skills"];
    BOOL dnd = IS(system, "dnd5e"), cp = IS(system, "cpred");
    NSString *text = [[HalfWidth(input) swap:@"\r\n" to:@"\n"] swap:@"\r" to:@"\n"];
    NSArray *fields = [text allGroups:@"(姓名|名字|角色名|种族|文化背景|出身|职业|性别|年龄|玩家)" SP @"*[:=]" SP @"*([^" WS @",;|，；、。]+)"];
    NSString *(^field)(NSArray *) = ^NSString *(NSArray *keys) { return First(fields, ^BOOL(NSArray *g) { return [keys containsObject:g[1]]; })[2] ?: @""; };
    NSString *name = field(@[@"姓名", @"名字", @"角色名"]), *job = field(@[@"职业"]);
    if (!job.length) job = First(def[@"classes"], ^BOOL(OD *c) { return [text has:c[@"name"]]; })[@"name"] ?: @"";
    // “战士3”这样的写法
    int level = 0;
    NSArray *m = [job fullGroups:@"(.+?)([0-9]{1,2})级?"];
    if (m) { job = m[1]; level = [m[2] intValue]; }

    OD *stats = [OD new], *vitals = [OD new];
    NSMutableArray *raw = [NSMutableArray new];
    NSNumber *max = nil;
    static NSString *const pair = @"((?:[A-Za-z]+(?: [A-Za-z]+)+|[A-Za-z\\u4e00-\\u9fff][A-Za-z\\u4e00-\\u9fff:]*))" SP @"*[:=]?" SP @"*([+\\-]?[0-9]{1,4})(?![0-9dD])(?:" SP @"*/" SP @"*([0-9]{1,4}))?";
    for (NSArray *g in [[text replace:@"[0-9]*" SP @"*[dD]" SP @"*[0-9]+(?:" SP @"*[+\\-]" SP @"*[0-9]+)?" with:@" "] allGroups:pair]) {
        int v = [g[2] intValue];
        NSString *label = [g[1] trimmed], *kind = vital(label);
        if (kind) {
            vitals[kind] = @(v);
            if (IS(kind, "hp") && [g[3] length]) max = @([g[3] intValue]);
            continue;
        }
        NSString *key = RpgCanonical(system, label);
        if (![def[@"stats"] containsObject:key]) [raw addObject:@[key, @(v), Bool([g[2] hasPrefix:@"+"] || [g[2] hasPrefix:@"-"])]];
        else if (!stats[key]) stats[key] = @(v);
    }
    level = jintOr(vitals, @"level", level);
    level = Clamp(level ?: cp ? 4 : 1, 1, 99);

    OD *skills = [OD new];
    NSMutableOrderedSet *saves = [NSMutableOrderedSet new];
    for (NSArray *r in raw) {
        NSString *k = r[0], *key = Cut(k, 60);
        int v = [r[1] intValue];
        if (IS(system, "custom")) {
            if (!skills[key]) skills[key] = @(Clamp(v, -999, 999));
        } else if (cp) {
            // 超过 10 的是“属性 + 等级”的总值
            OD *skill = table[SkillGroup(k)];
            if (skill && !skills[key]) skills[key] = @(Clamp(v > 10 ? v - jintOr(stats, skill[@"stat"], 5) : v, 0, 10));
        } else {
            // 卡上写的是最终加值，倒推是否熟练
            BOOL save = [k hasSuffix:@"豁免"];
            NSString *stat = save ? RpgCanonical(system, [k substringToIndex:k.length - 2]) : table[k][@"stat"];
            if (!stat || ![def[@"stats"] containsObject:stat] || ![r[2] boolValue]) continue;
            int over = v - Mod(jintOr(stats, stat, 10)), prof = Proficiency(level);
            if (over < prof) continue;
            if (save) [saves addObject:stat]; else skills[k] = over >= prof * 2 ? @2 : @1;
        }
    }

    NSArray *missing = Where(def[@"stats"], ^BOOL(NSString *k) { return !stats[k]; });
    NSMutableArray *warnings = [NSMutableArray new];
    if (missing.count) [warnings addObject:F(@"未识别到属性：%@（暂按 %d 处理）", Join(missing, @"、"), dnd ? 10 : 5)];
    if (!vitals[@"hp"]) [warnings addObject:@"未识别到生命值"];
    if (!name.length) [warnings addObject:@"未识别到姓名"];
    if (!skills.count) [warnings addObject:@"未识别到技能"];
    for (NSString *k in stats) if (jint(stats, k) < (dnd ? 1 : 0) || jint(stats, k) > (dnd ? 30 : 20)) [warnings addObject:F(@"%@为 %d，超出常见范围", k, jint(stats, k))];

    OD *blank = RpgBlank(system, nil), *base = blank[@"rpg"], *all = Copy(base[@"stats"]);
    for (NSString *k in stats) all[k] = @(Clamp(jint(stats, k), -999, 999));
    int hpMax = Clamp(max ? max.intValue : jintOr(vitals, @"hp", cp ? 10 + 5 * ((jint(all, @"体格") + jint(all, @"意志") + 1) / 2) : 10), 1, 999);
    OD *cls = RpgJob(system, job);
    NSArray *res = @[];
    if (dnd && cls) res = ClassResources(cls, MIN(level, 20), all);
    else if (cp) {
        int top = Clamp(jint(all, @"共情") * 10, 0, 999);
        res = @[Obj(@"name", HUMANITY, @"cur", @(Clamp(jintOr(vitals, @"humanity", top), 0, top)), @"max", @(top), nil)];
    }
    NSString *title = Cut(name, 60);
    int armor = jintOr(vitals, @"armor", jint(base, @"armor"));
    OD *card = CharacterFrom(With(blank, @"source", source, @"backstory", Cut(input.trimmed, 20000), @"name", title.length ? title : blank[@"name"], @"occupation", Cut(job, 60), @"gender", Cut(field(@[@"性别"]), 20),
        @"playerName", Cut(field(@[@"玩家"]), 60), @"age", @(Clamp(jintOr(vitals, @"age", 25), 1, 999)), @"hpMax", @(hpMax), @"hp", @(Clamp(jintOr(vitals, @"hp", hpMax), 0, hpMax)),
        @"luck", @(cp ? Clamp(jint(all, @"幸运"), 0, 999) : 0),
        @"rpg", With(base, @"origin", Cut(field(@[@"种族", @"文化背景", @"出身"]), 60), @"level", @(level), @"stats", all, @"skills", skills, @"saves", saves.array, @"resources", res,
            @"armor", @(Clamp(armor, 0, 999)), @"headArmor", @(Clamp(jintOr(vitals, @"head", cp ? jint(vitals, @"armor") : 0), 0, 999)), nil), nil));
    return Obj(@"character", card, @"warnings", warnings, @"needsAi", Bool(IS(system, "custom") ? !skills.count : missing.count > 0), nil);
}

OD *RpgFromImport(NSString *system, NSDictionary *file) {
    OD *draft = file[@"draft"], *x = RpgParseText(system, file[@"text"], draft[@"source"]);
    if (!IS(draft[@"source"], "tavern")) return x;
    // 酒馆卡保留名字、头像与背景
    OD *c = x[@"character"];
    NSString *name = Cut(jstr(draft, @"name").trimmed, 60);
    return With(x, @"character", With(c, @"name", name.length ? name : c[@"name"], @"avatar", jtext(draft, @"avatar"), @"backstory", Cut(jstr(draft, @"backstory"), 20000), nil), @"needsAi", @YES, nil);
}
