#import "Fight.h"
#import "Coc.h"

#define IS(s, x) [(s) isEqual:@x]

NSString *EnemyInjury(int hp, int hpMax) {
    return hp <= 0 ? @"已倒下" : hpMax <= 0 || hp >= hpMax ? @"未受伤" : hp * 2 > hpMax ? @"轻伤" : hp * 4 > hpMax ? @"重伤" : @"濒死";
}

int WeaponInt(NSString *raw, int fallback) {
    NSArray *g = [raw groups:@"\\A\\s*([0-9]{1,9})"];
    return g ? [g[1] intValue] : fallback;
}

BOOL IsImpaling(NSDictionary *w) {
    NSString *skill = jstr(w, @"skill");
    if ([skill hasPrefix:@"射击:"] || [@[@"格斗:剑", @"格斗:斧", @"格斗:矛", @"格斗:链锯"] containsObject:skill]) return YES;
    if ([@[@"格斗:斗殴", @"格斗:鞭", @"格斗:连枷", @"格斗:绞索"] containsObject:skill]) return NO;
    return [jstr(w, @"name") finds:@"枪|炮|弓|弩|箭|刀|匕首|剑|矛|斧|刺|叉|钉|锯"];
}

/// 投掷武器只加一半伤害加值
static NSString *halfDb(NSString *db) {
    NSString *s = DiceNormalize(db);
    if (IS(s, "-2") || IS(s, "-1")) return @"-1";
    if (IS(s, "1D4")) return @"1D2";
    if (IS(s, "1D6")) return @"1D3";
    NSArray *g = [s fullGroups:@"([0-9]+)D6"];
    if (!g) return s;
    int n = [g[1] intValue];
    return n % 2 ? F(@"%dD3", n) : F(@"%dD6", n / 2);
}

#define HALF_DB @"(?i)([+\\-])?\\s*(?:1/2|½|半)\\s*(?:DB|伤害加值)"
#define FULL_DB @"(?i)([+\\-])?\\s*(?:DB|伤害加值)"

NSString *ReplaceDb(NSString *expr, NSString *db) {
    NSString *half = halfDb(db);
    NSString *(^put)(NSString *, NSArray *) = ^NSString *(NSString *v, NSArray *g) { return IS(v, "0") ? @"" : F(@"%@(%@)", g[1], v); };
    NSString *s = [expr replace:HALF_DB by:^NSString *(NSArray *g) { return put(half, g); }];
    s = [s replace:FULL_DB by:^NSString *(NSArray *g) { return put(db, g); }].trimmed;
    return s.length ? s : @"0";
}
static NSString *stripDb(NSString *expr) {
    NSString *s = [[expr replace:HALF_DB with:@""] replace:FULL_DB with:@""].trimmed;
    if ([s hasSuffix:@"+"] || [s hasSuffix:@"-"]) s = [s substringToIndex:s.length - 1].trimmed;
    return s.length ? s : @"0";
}

OD *CocDamage(NSString *expr, NSString *db, BOOL extreme, BOOL impale, Rng rng) {
    NSString *full = ReplaceDb(expr, db);
    if (!extreme) {
        OD *r = DiceRoll(full, rng);
        return Obj(@"total", @(MAX(0, jint(r, @"total"))), @"maxPart", @0, @"roll", r, @"impaled", @NO, @"maxed", @NO, nil);
    }
    int most = MAX(0, jint(DiceRange(full), @"max"));
    if (!impale) return Obj(@"total", @(most), @"maxPart", @(most), @"impaled", @NO, @"maxed", @YES, nil);
    // 贯穿：满伤之外再掷一次武器本身的伤害
    OD *extra = DiceRoll(stripDb(expr), rng);
    return Obj(@"total", @(MAX(0, most + jint(extra, @"total"))), @"maxPart", @(most), @"roll", extra, @"impaled", @YES, @"maxed", @YES, nil);
}

OD *CocFirearm(int skill, NSString *difficulty, int bonus, int malfunction, NSString *mode, int shots, Rng rng) {
    int jam = malfunction > 0 ? malfunction : 100, count = MAX(1, shots);
    NSArray *levels = @[@"regular", @"hard", @"extreme"];
    NSMutableArray *volleys = [NSMutableArray new];
    __block int normal = 0, impale = 0, used = 0;
    __block BOOL jammed = NO;
    // 掷一次；half 大于 0 时为连发，极难成功有一半贯穿
    void (^fire)(NSString *, int, int, int) = ^(NSString *d, int b, int bullets, int half) {
        OD *roll = DicePercentile(Clamp(b, -2, 2), rng);
        BOOL ok, stuck = jint(roll, @"value") >= jam;
        NSString *level = Judge(jint(roll, @"value"), skill, d, &ok);
        if (stuck) {
            ok = NO;
            if (!IS(level, "fumble")) level = @"fail";
        }
        BOOL best = ok && (IS(level, "extreme") || IS(level, "critical"));
        int hits = half ?: 1, imp = best ? hits : 0, nor = !ok ? 0 : best ? bullets - hits : hits;
        normal += nor;
        impale += imp;
        used += bullets;
        jammed = stuck;
        OD *check = Obj(@"roll", roll, @"skill", @(skill), @"difficulty", d, @"target", @(TargetFor(skill, d)), @"level", level, @"success", Bool(ok), nil);
        [volleys addObject:Obj(@"check", check, @"bullets", @(bullets), @"normalHits", @(nor), @"impaleHits", @(imp), @"malfunctioned", Bool(stuck), @"impossible", @NO, nil)];
    };
    if (IS(mode, "multi")) for (int i = 0; i < count && !jammed; i++) fire(difficulty, bonus - 1, 1, 0);
    else if (IS(mode, "auto")) {
        int size = MAX(3, skill / 10), left = count, base = MAX(0, (int)[levels indexOfObject:difficulty]);
        for (int i = 0; left > 0 && !jammed; i++) {
            int bullets = MIN(size, left), b = bonus - i, step = base + (b < -2 ? -2 - b : 0);
            left -= bullets;
            if (step < 3) { fire(levels[step], b, bullets, MAX(1, bullets / 2)); continue; }
            used += bullets;
            OD *none = Obj(@"value", @0, @"units", @0, @"tens", @[], @"bonus", @0, nil);
            [volleys addObject:Obj(@"check", Obj(@"roll", none, @"skill", @(skill), @"difficulty", @"extreme", @"target", @(TargetFor(skill, @"extreme")), @"level", @"fail", @"success", @NO, nil),
                @"bullets", @(bullets), @"normalHits", @0, @"impaleHits", @0, @"malfunctioned", @NO, @"impossible", @YES, nil)];
        }
    } else fire(difficulty, bonus, 1, 0);
    return Obj(@"volleys", volleys, @"normalHits", @(normal), @"impaleHits", @(impale), @"ammoUsed", @(used), @"malfunctioned", Bool(jammed), nil);
}

OD *RollMadness(Rng rng) {
    rng = rng ?: CryptoRng;
    NSArray *table = jarr(RuleTables(), @"madnessSymptoms");
    int n = (int)table.count, roll = rng(MAX(1, n));
    OD *s = n ? table[Clamp(roll - 1, 0, n - 1)] : nil;
    int rounds = rng(10);
    return Obj(@"symptomRoll", @(roll), @"symptom", jtext(s, @"name") ?: @"失控", @"description", jtext(s, @"desc") ?: @"陷入短暂的疯狂状态。", @"rounds", @(rounds), nil);
}

OD *TickConditions(NSArray *conditions, NSDictionary *rounds) {
    NSMutableArray *expired = [NSMutableArray new];
    OD *next = [OD new];
    for (NSString *k in rounds) {
        if (jint(rounds, k) <= 1) [expired addObject:k];
        else next[k] = @(jint(rounds, k) - 1);
    }
    return Obj(@"conditions", Where(conditions, ^BOOL(id c) { return ![expired containsObject:c]; }), @"rounds", next.count ? next : nil, @"expired", expired, nil);
}

NSString *ParseCondition(NSString *raw, int *rounds) {
    NSString *s = raw.trimmed;
    NSArray *g = [s fullGroups:@"(.+?)\\s*[:：]\\s*([0-9]{1,9})\\s*"];
    if (!g || ![g[2] intValue]) g = [s fullGroups:@"(.+?)\\s*[（(]\\s*(?:剩\\s*)?([0-9]{1,9})\\s*轮\\s*[）)]\\s*"];
    int n = g ? [g[2] intValue] : 0;
    if (rounds) *rounds = n;
    return n > 0 ? [g[1] trimmed] : s;
}
NSString *FormatCondition(NSString *name, NSDictionary *rounds) { return jint(rounds, name) > 0 ? F(@"%@（剩 %d 轮）", name, jint(rounds, name)) : name; }

OD *PublicCombat(NSDictionary *c, NSString *viewer) {
    if (!c || IS(viewer, "kp")) return (OD *)c;
    return With(c, @"order", Each(jarr(c, @"order"), ^id(OD *x) {
        if (jtext(x, @"seatId") || !(jnum(x, @"hp") || jnum(x, @"hpMax") || jnum(x, @"armor") || jnum(x, @"headArmor"))) return x;
        NSString *injury = jnum(x, @"hp") && jint(x, @"hpMax") > 0 ? EnemyInjury(jint(x, @"hp"), jint(x, @"hpMax")) : jtext(x, @"injury");
        return With(x, @"hp", nil, @"hpMax", nil, @"armor", nil, @"headArmor", nil, @"injury", injury, nil);
    }), nil);
}
