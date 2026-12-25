#import "Coc.h"
#import "Rpg.h"

// ---------- 骰子 ----------

NSString *AddressText(NSString *s) { return [HalfWidth(s) swap:@"。" to:@"."].trimmed; }
NSString *HalfWidth(NSString *s) {
    NSUInteger n = s.length;
    if (!n) return @"";
    unichar *b = malloc(n * sizeof *b);
    [s getCharacters:b range:NSMakeRange(0, n)];
    for (NSUInteger i = 0; i < n; i++) if (b[i] >= 0xff01 && b[i] <= 0xff5e) b[i] -= 0xfee0;
    return [[NSString alloc] initWithCharactersNoCopy:b length:n freeWhenDone:YES];
}

NSString *DiceNormalize(NSString *expr) {
    return [[[[HalfWidth(expr) replace:@"[×xX]" with:@"*"] replace:@"[－—–−]" with:@"-"] replace:SP @"+" with:@""] uppercaseString];
}

static void badDice(NSString *expr) __attribute__((noreturn));
static void badDice(NSString *expr) { Fail(@"无法识别的骰子表达式：%@", expr); }

/// op：n 数字、d 骰子、~ 取负，或 + - *
typedef struct { char op; int a, b; } Node;
typedef struct { char s[104]; int i, len, dice, count; Node nodes[256]; __unsafe_unretained NSString *source; } Dice;

static int node(Dice *p, char op, int a, int b) {
    if (p->count >= 256) badDice(p->source);
    p->nodes[p->count] = (Node){ op, a, b };
    return p->count++;
}
static int number(Dice *p) {
    int start = p->i, v = 0;
    while (p->i - start < 6 && p->s[p->i] >= '0' && p->s[p->i] <= '9') v = v * 10 + p->s[p->i++] - '0';
    return p->i == start ? -1 : v;
}
static int sum(Dice *p);
static int factor(Dice *p) {
    char c = p->s[p->i];
    if (c == '-') { p->i++; return node(p, '~', factor(p), 0); }
    if (c == '+') { p->i++; return factor(p); }
    if (c == '(') {
        p->i++;
        int in = sum(p);
        if (p->s[p->i] != ')') badDice(p->source);
        p->i++;
        return in;
    }
    int n = number(p);
    if (p->s[p->i] != 'D') {
        if (n < 0) badDice(p->source);
        return node(p, 'n', n, 0);
    }
    p->i++;
    int count = n < 0 ? 1 : n, sides = number(p);
    if (sides < 0) sides = 100;
    p->dice += count;
    if (count < 1 || sides < 1 || sides > 1000 || p->dice > 100) badDice(p->source);
    return node(p, 'd', count, sides);
}
static int product(Dice *p) {
    int a = factor(p);
    while (p->s[p->i] == '*') { p->i++; a = node(p, '*', a, factor(p)); }
    return a;
}
static int sum(Dice *p) {
    int a = product(p);
    while (p->s[p->i] == '+' || p->s[p->i] == '-') {
        char op = p->s[p->i++];
        a = node(p, op, a, product(p));
    }
    return a;
}
static int parseDice(Dice *p, NSString *expr) {
    memset(p, 0, sizeof *p);
    p->source = expr;
    NSString *s = DiceNormalize(expr);
    if (!s.length || s.length > 100 || ![s getCString:p->s maxLength:sizeof p->s encoding:NSASCIIStringEncoding]) badDice(expr);
    p->len = (int)s.length;
    int root = sum(p);
    if (p->i != p->len) badDice(expr);
    return root;
}
static int apply(Dice *p, char op, int a, int b) {
    int r;
    if (op == '+' ? __builtin_add_overflow(a, b, &r) : op == '-' ? __builtin_sub_overflow(a, b, &r) : __builtin_mul_overflow(a, b, &r)) badDice(p->source);
    return r;
}
static int evalRoll(Dice *p, int i, Rng rng, NSMutableArray *groups) {
    Node n = p->nodes[i];
    if (n.op == 'n') return n.a;
    if (n.op == '~') return -evalRoll(p, n.a, rng, groups);
    if (n.op == 'd') {
        NSMutableArray *rolls = [NSMutableArray new];
        int t = 0;
        for (int k = 0; k < n.a; k++) {
            int v = rng(n.b);
            t += v;
            [rolls addObject:@(v)];
        }
        [groups addObject:Obj(@"count", @(n.a), @"sides", @(n.b), @"rolls", rolls, nil)];
        return t;
    }
    int a = evalRoll(p, n.a, rng, groups);
    return apply(p, n.op, a, evalRoll(p, n.b, rng, groups));
}
OD *DiceRoll(NSString *expr, Rng rng) {
    Dice p;
    int root = parseDice(&p, expr);
    NSMutableArray *groups = [NSMutableArray new];
    int total = evalRoll(&p, root, rng ?: CryptoRng, groups);
    return Obj(@"expr", DiceNormalize(expr), @"total", @(total), @"groups", groups, nil);
}

typedef struct { int min, max; } Span;
static Span evalRange(Dice *p, int i) {
    Node n = p->nodes[i];
    if (n.op == 'n') return (Span){ n.a, n.a };
    if (n.op == 'd') return (Span){ n.a, n.a * n.b };
    Span x = evalRange(p, n.a);
    if (n.op == '~') return (Span){ -x.max, -x.min };
    Span y = evalRange(p, n.b);
    if (n.op == '+') return (Span){ apply(p, '+', x.min, y.min), apply(p, '+', x.max, y.max) };
    if (n.op == '-') return (Span){ apply(p, '-', x.min, y.max), apply(p, '-', x.max, y.min) };
    int v[4] = { apply(p, '*', x.min, y.min), apply(p, '*', x.min, y.max), apply(p, '*', x.max, y.min), apply(p, '*', x.max, y.max) };
    Span r = { v[0], v[0] };
    for (int k = 1; k < 4; k++) { r.min = MIN(r.min, v[k]); r.max = MAX(r.max, v[k]); }
    return r;
}
static Span rangeOf(NSString *expr) {
    Dice p;
    int root = parseDice(&p, expr);
    return evalRange(&p, root);
}
OD *DiceRange(NSString *expr) {
    Span r = rangeOf(expr);
    return Obj(@"min", @(r.min), @"max", @(r.max), nil);
}

OD *DicePercentile(int bonus, Rng rng) {
    rng = rng ?: CryptoRng;
    int n = Clamp(bonus, -3, 3), units = rng(10) % 10, best = 0;
    NSMutableArray *tens = [NSMutableArray new];
    for (int i = 0; i <= abs(n); i++) {
        int t = rng(10) % 10, v = t * 10 + units ?: 100;
        [tens addObject:@(t)];
        best = i == 0 ? v : n > 0 ? MIN(best, v) : MAX(best, v);
    }
    return Obj(@"value", @(best), @"units", @(units), @"tens", tens, @"bonus", @(n), nil);
}

// ---------- 规则 ----------

OD *RuleTables(void) {
    static OD *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = DataJson(@"rules.json"); });
    return t;
}
NSArray *Attrs(void) {
    static NSArray *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ a = @[@"STR", @"CON", @"SIZ", @"DEX", @"APP", @"INT", @"POW", @"EDU"]; });
    return a;
}
NSArray *Levels(void) {
    static NSArray *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ a = @[@"fumble", @"fail", @"regular", @"hard", @"extreme", @"critical"]; });
    return a;
}
NSString *AttrName(NSString *a) { return RuleTables()[@"attrNames"][a]; }
NSString *LevelName(NSString *l) { return RuleTables()[@"levelNames"][l] ?: @""; }
NSString *DifficultyName(NSString *d) { return RuleTables()[@"difficultyNames"][d] ?: @""; }

int TargetFor(int skill, NSString *d) { return skill / ([d isEqual:@"hard"] ? 2 : [d isEqual:@"extreme"] ? 5 : 1); }

NSString *Judge(int roll, int skill, NSString *difficulty, BOOL *success) {
    int target = TargetFor(skill, difficulty);
    BOOL dummy;
    if (!success) success = &dummy;
    if (roll == 1) { *success = YES; return @"critical"; }
    *success = NO;
    // 大失败看“本次需要掷出的目标值”：低于 50 时 96–100，否则仅 100
    if (roll == 100 || (roll >= 96 && target < 50)) return @"fumble";
    *success = roll <= target;
    return roll <= skill / 5 ? @"extreme" : roll <= skill / 2 ? @"hard" : roll <= skill ? @"regular" : @"fail";
}

OD *Check(int skill, NSString *difficulty, int bonus, Rng rng) {
    OD *roll = DicePercentile(bonus, rng);
    BOOL ok;
    NSString *level = Judge(jint(roll, @"value"), skill, difficulty, &ok);
    return Obj(@"roll", roll, @"skill", @(skill), @"difficulty", difficulty, @"target", @(TargetFor(skill, difficulty)), @"level", level, @"success", Bool(ok), nil);
}
int LuckCost(NSDictionary *r) { return !CanPush(r) ? -1 : jint(r[@"roll"], @"value") - jint(r, @"target"); }
BOOL CanPush(NSDictionary *r) { return !jbool(r, @"success") && ![jstr(r, @"level") isEqual:@"fumble"]; }

static int rank(NSString *l) {
    NSUInteger i = [Levels() indexOfObject:l];
    return i == NSNotFound ? 1 : MAX(1, (int)i);
}
NSString *Opposed(int skillA, NSString *a, int skillB, NSString *b) {
    int x = rank(a), y = rank(b);
    if (x != y) return x > y ? @"a" : @"b";
    return x == 1 || skillA == skillB ? @"tie" : skillA > skillB ? @"a" : @"b";
}
NSString *ResolveMelee(NSString *attack, NSString *defend, BOOL dodge) {
    int a = rank(attack), d = rank(defend);
    if (a == 1 && d == 1) return @"none";
    if (a != d) return a > d ? @"attacker" : @"defender";
    return dodge ? @"defender" : @"attacker";
}

OD *DamageBonus(int str, int siz) {
    int t = str + siz;
    if (t <= 64) return Obj(@"db", @"-2", @"build", @-2, nil);
    if (t <= 84) return Obj(@"db", @"-1", @"build", @-1, nil);
    if (t <= 124) return Obj(@"db", @"0", @"build", @0, nil);
    if (t <= 164) return Obj(@"db", @"1D4", @"build", @1, nil);
    int n = MAX(1, (int)ceil((t - 204) / 80.0) + 1);
    return Obj(@"db", F(@"%dD6", n), @"build", @(n + 1), nil);
}

#define A(k) jintOr(a, k, 50)
OD *Derive(NSDictionary *a, int age) {
    int str = A(@"STR"), siz = A(@"SIZ"), dex = A(@"DEX");
    int mov = str < siz && dex < siz ? 7 : str > siz && dex > siz ? 9 : 8;
    if (age >= 40) mov -= MIN(5, age / 10 - 3);
    OD *b = DamageBonus(str, siz);
    return Obj(@"hpMax", @((A(@"CON") + siz) / 10), @"mpMax", @(A(@"POW") / 5), @"sanStart", @(A(@"POW")), @"mov", @(mov), @"build", b[@"build"], @"db", b[@"db"], nil);
}

OD *AgeRule(int age) {
    if (age < 15 || age > 89) Fail(@"调查员年龄须在 15–89 岁之间");
    int checks = 0, edu = 0, app = 0, deduct = 5;
    if (age < 20) edu = 5;
    else if (age < 40) { checks = 1; deduct = 0; }
    else if (age < 50) { checks = 2; app = 5; }
    else if (age < 60) { checks = 3; deduct = 10; app = 10; }
    else if (age < 70) { checks = 4; deduct = 20; app = 15; }
    else if (age < 80) { checks = 4; deduct = 40; app = 20; }
    else { checks = 4; deduct = 80; app = 25; }
    NSArray *from = age < 20 ? @[@"STR", @"SIZ"] : deduct ? @[@"STR", @"CON", @"DEX"] : @[];
    return Obj(@"eduChecks", @(checks), @"eduPenalty", @(edu), @"appPenalty", @(app), @"deduct", @(deduct), @"deductFrom", from, @"luckTwice", Bool(age < 20), nil);
}

OD *ApplyAge(NSDictionary *start, int age, NSDictionary *split, Rng rng) {
    rng = rng ?: CryptoRng;
    OD *rule = AgeRule(age), *a = Copy(start);
    int used = 0;
    for (NSString *k in Attrs()) {
        int v = jint(split, k);
        if (!v) continue;
        if (v < 0 || ![rule[@"deductFrom"] containsObject:k]) Fail(@"该年龄段不能从%@扣点", AttrName(k));
        if (A(k) - v < 1) Fail(@"%@扣减后不能低于 1", AttrName(k));
        a[k] = @(A(k) - v);
        used += v;
    }
    if (used != jint(rule, @"deduct")) Fail(@"该年龄段共需扣减 %d 点，当前分配了 %d 点", jint(rule, @"deduct"), used);
    a[@"APP"] = @(MAX(1, A(@"APP") - jint(rule, @"appPenalty")));
    a[@"EDU"] = @(MAX(1, A(@"EDU") - jint(rule, @"eduPenalty")));
    NSMutableArray *rolls = [NSMutableArray new];
    for (int i = 0; i < jint(rule, @"eduChecks"); i++) {
        int roll = rng(100), before = A(@"EDU");
        if (roll > before) a[@"EDU"] = @(MIN(99, before + rng(10)));
        [rolls addObject:Obj(@"roll", @(roll), @"gain", @(A(@"EDU") - before), nil)];
    }
    return Obj(@"attrs", a, @"eduRolls", rolls, nil);
}

OD *ParseSanLoss(NSString *expr) {
    NSArray *m = [expr fullGroups:SP @"*([^/／]+)[/／]([^/／]+)" SP @"*"];
    if (!m) Fail(@"理智损失格式应为“成功/失败”，例如 1/1D6，收到：%@", expr);
    rangeOf(m[1]);
    rangeOf(m[2]);
    return Obj(@"success", [m[1] trimmed], @"fail", [m[2] trimmed], nil);
}

OD *SanCheck(int san, int dayStartSan, int lostToday, NSString *loss, int bonus, Rng rng) {
    OD *parsed = ParseSanLoss(loss), *roll = DicePercentile(bonus, rng);
    BOOL ok;
    BOOL fumble = [Judge(jint(roll, @"value"), san, @"regular", &ok) isEqual:@"fumble"];
    OD *lossRoll = fumble ? nil : DiceRoll(parsed[ok ? @"success" : @"fail"], rng);
    int amount = MIN(san, MAX(0, lossRoll ? jint(lossRoll, @"total") : rangeOf(parsed[@"fail"]).max)), after = san - amount;
    return Obj(@"roll", roll, @"success", Bool(ok), @"fumble", Bool(fumble), @"loss", @(amount), @"lossRoll", lossRoll, @"before", @(san), @"after", @(after),
        @"needsIntCheck", Bool(amount >= 5 && after > 0), @"indefinite", Bool(amount > 0 && after > 0 && lostToday + amount >= MAX(1, dayStartSan / 5)), @"permanent", Bool(after == 0), nil);
}

OD *ApplyDamage(int hp, int hpMax, BOOL majorWound, int damage, int armor) {
    int dmg = MAX(0, damage - MAX(0, armor)), left = MAX(0, hp - dmg);
    BOOL fresh = dmg > 0 && dmg * 2 >= hpMax, major = majorWound || fresh;
    NSString *life = dmg > hpMax ? @"dead" : left > 0 ? @"ok" : major ? @"dying" : @"unconscious";
    return Obj(@"damage", @(dmg), @"hp", @(left), @"hpMax", @(hpMax), @"majorWound", Bool(major), @"life", life, @"newMajorWound", Bool(fresh),
        @"needsConCheck", Bool(fresh && [life isEqual:@"ok"]), nil);
}

OD *ImproveSkill(int value, Rng rng) {
    rng = rng ?: CryptoRng;
    int roll = rng(100), gain = roll > value || roll > 95 ? rng(10) : 0, next = value + gain, san = 0;
    if (value < 90 && next >= 90) { san = rng(6); san += rng(6); }
    return Obj(@"roll", @(roll), @"gain", @(gain), @"value", @(next), @"sanGain", @(san), nil);
}

// ---------- 技能 ----------

NSString *const CREDIT = @"信用评级", *const MYTHOS = @"克苏鲁神话", *const BRAWL = @"格斗:斗殴";

NSString *SkillGroup(NSString *name) { return [name before:@":"]; }

NSString *SkillNormalize(NSString *raw) {
    OD *t = RuleTables();
    NSString *s = [[HalfWidth(raw.trimmed) replace:SP @"+" with:@""] replace:@"[★☆●○*Ω]" with:@""];
    NSArray *m = [s groups:@"[（(【\\[]([^）)】\\]]*)[）)】\\]]?\\z"];
    if (m) {
        s = [s substringToIndex:s.length - [m[0] length]];
        if ([m[1] length]) s = F(@"%@:%@", s, m[1]);
    }
    s = [s trimEnd:@":"];
    if ([s.lowercaseString isEqual:@"cm"]) s = @"CM";
    NSString *alias = t[@"aliases"][s];
    if (alias) return alias;
    if (![s has:@":"]) return s;
    NSString *group = [s before:@":"], *full = F(@"%@:%@", t[@"groupAliases"][group] ?: group, [s after:@":"]);
    return t[@"aliases"][full] ?: full;
}

int SkillBase(NSString *name, NSDictionary *a) {
    OD *t = RuleTables();
    id b = t[@"skills"][name];
    if ([b isKindOfClass:[NSNumber class]]) return [b intValue];
    if (b) return [b isEqual:@"EDU"] ? A(@"EDU") : A(@"DEX") / 2;
    return [(t[@"specialBase"][name] ?: t[@"skillGroups"][SkillGroup(name)]) intValue];
}

NSArray *AllSkills(void) { return Each(RuleTables()[@"skills"], ^id(NSString *k) { return k; }); }

BOOL SkillKnown(NSString *name) {
    OD *t = RuleTables();
    return t[@"skills"][name] || t[@"specialBase"][name] || ([name has:@":"] && t[@"skillGroups"][SkillGroup(name)]);
}

NSString *SkillAttr(NSString *name) { return RuleTables()[@"attrAliases"][name.trimmed.uppercaseString]; }

NSString *CleanLabel(NSString *raw) {
    NSString *s = [[HalfWidth(raw) replace:SP @"+" with:@""] trimEnd:@":="], *zh, *en;
    NSArray *m = [s fullGroups:@"([一-鿿]+)[(/]?([A-Za-z]{2,4})\\)?"];
    if (m) { zh = m[1]; en = m[2]; }
    else if ((m = [s fullGroups:@"([A-Za-z]{2,4})[(/]?([一-鿿]+)\\)?"])) { zh = m[2]; en = m[1]; }
    else return s;
    NSString *a = SkillAttr(zh);
    if (a && [a isEqual:SkillAttr(en)]) return zh;
    OD *v = RuleTables()[@"vitals"];
    return v[zh] && [v[zh] isEqual:v[en.uppercaseString]] ? zh : s;
}

// ---------- 角色卡 ----------

OD *DefaultAttrs(void) {
    OD *a = [OD new];
    for (NSString *k in Attrs()) a[k] = @50;
    return a;
}
NSString *SystemOf(NSDictionary *c) { return jtext(c, @"system") ?: @"coc7"; }

OD *WeaponFrom(id w) {
    return Obj(@"name", jstr(w, @"name"), @"skill", jget(w, @"skill") ? jstr(w, @"skill") : BRAWL, @"damage", jstr(w, @"damage"), @"range", jstr(w, @"range"),
        @"attacks", jget(w, @"attacks") ? jstr(w, @"attacks") : @"1", @"ammo", jstr(w, @"ammo"), @"malfunction", jstr(w, @"malfunction"), nil);
}

static OD *ints(id d, NSString *key) {
    OD *o = [OD new], *m = jmap(d, key);
    for (NSString *k in m) if (jnum(m, k)) o[k] = @(jint(m, k));
    return o;
}

OD *CharacterFrom(id x) {
    if (![x isKindOfClass:[NSDictionary class]] || !jget(x, @"id") || !jget(x, @"name") || ![jget(x, @"attrs") isKindOfClass:[NSDictionary class]]) Fail(@"角色卡的格式不正确");
    OD *a = [OD new];
    for (NSString *k in Attrs()) a[k] = @(jintOr(x[@"attrs"], k, 50));
    NSString *system = SystemOf(x);
    if (![@[@"coc7", @"dnd5e", @"cpred", @"custom"] containsObject:system]) Fail(@"角色卡使用了不认识的规则，请先更新程序");
    return Obj(@"id", jstr(x, @"id"), @"name", jstr(x, @"name"), @"playerName", jstr(x, @"playerName"), @"occupation", jstr(x, @"occupation"), @"age", @(jintOr(x, @"age", 25)),
        @"gender", jstr(x, @"gender"), @"residence", jstr(x, @"residence"), @"birthplace", jstr(x, @"birthplace"), @"era", jget(x, @"era") ? jstr(x, @"era") : @"1920s",
        @"attrs", a, @"luck", @(jintOr(x, @"luck", 50)), @"hp", @(jint(x, @"hp")), @"mp", @(jint(x, @"mp")), @"san", @(jint(x, @"san")),
        @"hpMax", jnum(x, @"hpMax"), @"mpMax", jnum(x, @"mpMax"), @"skills", ints(x, @"skills"), @"weapons", Each(jarr(x, @"weapons"), ^id(id w) { return WeaponFrom(w); }),
        @"items", jstrs(x, @"items"), @"cash", jstr(x, @"cash"), @"backstory", jstr(x, @"backstory"), @"avatar", jtext(x, @"avatar"), @"source", jtext(x, @"source") ?: @"manual",
        @"system", [system isEqual:@"coc7"] ? nil : system, @"rpg", jget(x, @"rpg") ? RpgSheetFrom(x[@"rpg"]) : nil,
        @"settled", jget(x, @"settled") ? Each(jarr(x, @"settled"), ^id(id r) {
            NSArray *lines = Each(jarr(r, @"lines"), ^id(id l) { return Obj(@"skill", jstr(l, @"skill"), @"roll", @(jint(l, @"roll")), @"before", @(jint(l, @"before")), @"after", @(jint(l, @"after")), nil); });
            return Obj(@"game", jstr(r, @"game"), @"status", StatusFrom(jget(r, @"status")), @"lines", lines.count ? lines : nil, nil);
        }) : nil, nil);
}

OD *Validated(NSDictionary *x) {
    OD *c = CharacterFrom(x);
    void (^need)(BOOL, NSString *) = ^(BOOL ok, NSString *what) { if (!ok) Fail(@"角色卡的%@不合要求", what); };
    BOOL (^text)(NSString *, NSUInteger) = ^BOOL(NSString *k, NSUInteger max) { return jstr(c, k).length <= max; };
    BOOL (^score)(id, NSString *) = ^BOOL(id d, NSString *k) { return !jget(d, k) || (jint(d, k) >= 0 && jint(d, k) <= 999); };
    need(jstr(c, @"id").length >= 1 && text(@"id", 100), @"编号");
    need(jstr(c, @"name").length >= 1 && text(@"name", 60), @"姓名");
    need(text(@"playerName", 60) && text(@"occupation", 60) && text(@"gender", 20) && text(@"residence", 100) && text(@"birthplace", 100) && text(@"era", 30), @"基本信息");
    need(jint(c, @"age") >= 1 && jint(c, @"age") <= 999, @"年龄");
    for (NSString *k in Attrs()) need(score(c[@"attrs"], k), @"属性");
    need(score(c, @"luck") && score(c, @"hp") && score(c, @"mp") && score(c, @"san") && score(c, @"hpMax") && score(c, @"mpMax"), @"当前状态");
    OD *skills = c[@"skills"];
    need(skills.count <= 300, @"技能");
    for (NSString *k in skills) need(k.length >= 1 && k.length <= 60 && score(skills, k), @"技能");
    need([c[@"weapons"] count] <= 30, @"武器");
    for (OD *w in c[@"weapons"]) need(jstr(w, @"name").length <= 60 && jstr(w, @"skill").length <= 40 && jstr(w, @"damage").length <= 60 && jstr(w, @"range").length <= 30 &&
        jstr(w, @"attacks").length <= 20 && jstr(w, @"ammo").length <= 20 && jstr(w, @"malfunction").length <= 10, @"武器");
    need([c[@"items"] count] <= 100 && text(@"cash", 200), @"物品");
    for (NSString *s in c[@"items"]) need(s.length <= 200, @"物品");
    need(text(@"backstory", 20000), @"背景");
    need([SystemOf(c) isEqual:@"coc7"] ? !c[@"rpg"] : c[@"rpg"] && jint(c, @"hpMax") > 0 && RpgSheetValid(c[@"rpg"]), @"规则数据");
    need(text(@"avatar", 400000), @"头像");
    need(jarr(c, @"settled").count <= SETTLED_KEEP, @"结算记录");
    for (OD *r in jarr(c, @"settled")) need(jstr(r, @"game").length >= 1 && jstr(r, @"game").length <= 100 && jarr(r, @"lines").count <= 500, @"结算记录");
    return c;
}

int SanMax(NSDictionary *c) { return MAX(0, 99 - jint(jget(c, @"skills"), MYTHOS)); }

OD *DerivedOf(NSDictionary *c) {
    OD *d = Derive(c[@"attrs"], jint(c, @"age"));
    if (jnum(c, @"hpMax")) d[@"hpMax"] = c[@"hpMax"];
    if (jnum(c, @"mpMax")) d[@"mpMax"] = c[@"mpMax"];
    d[@"sanMax"] = @(SanMax(c));
    return d;
}

OD *CharacterCreate(NSString *name, NSDictionary *attrs, int age, NSDictionary *skills) {
    OD *d = Derive(attrs, age);
    OD *c = CharacterFrom(Obj(@"id", NewId(), @"name", name, @"attrs", attrs, @"age", @(age), @"skills", skills ?: @{}, @"hp", d[@"hpMax"], @"mp", d[@"mpMax"], nil));
    c[@"san"] = @(MIN(jint(d, @"sanStart"), SanMax(c)));
    return c;
}

OD *StatusFrom(id s) {
    return Obj(@"hp", @(jint(s, @"hp")), @"mp", @(jint(s, @"mp")), @"san", @(jint(s, @"san")), @"luck", @(jint(s, @"luck")), @"majorWound", Bool(jbool(s, @"majorWound")),
        @"life", jtext(s, @"life") ?: @"ok", @"sanity", jtext(s, @"sanity") ?: @"ok", @"dayStartSan", @(jint(s, @"dayStartSan")), @"sanLostToday", @(jint(s, @"sanLostToday")),
        @"conditions", jstrs(s, @"conditions"), @"skills", ints(s, @"skills"), @"ticked", jstrs(s, @"ticked"), @"items", jstrs(s, @"items"),
        @"rpg", jget(s, @"rpg") ? RpgStateFrom(s[@"rpg"]) : nil, nil);
}

OD *InitialStatus(NSDictionary *c) {
    NSString *system = SystemOf(c);
    int hp = jint(c, @"hp");
    OD *rpg = nil;
    if (jget(c, @"rpg")) {
        OD *res = [OD new];
        for (id r in jarr(c[@"rpg"], @"resources")) res[jstr(r, @"name")] = @(jint(r, @"cur"));
        rpg = RpgStateFrom(Obj(@"resources", res, nil));
    }
    return StatusFrom(Obj(@"hp", @(hp), @"mp", @(jint(c, @"mp")), @"san", @(jint(c, @"san")), @"luck", @(jint(c, @"luck")), @"dayStartSan", @(jint(c, @"san")), @"items", jarr(c, @"items"),
        @"majorWound", Bool([system isEqual:@"cpred"] && hp > 0 && hp * 2 < jint(DerivedOf(c), @"hpMax")),
        @"life", ![system isEqual:@"coc7"] && hp == 0 ? @"unconscious" : @"ok", @"rpg", rpg, nil));
}

OD *ResolveValue(NSDictionary *c, NSString *raw, NSDictionary *s) {
    NSString *a = SkillAttr(raw);
    if ([a isEqual:@"LUCK"]) return Obj(@"name", @"幸运", @"value", @(jint(s ?: c, @"luck")), @"kind", @"luck", nil);
    if ([a isEqual:@"SAN"]) return Obj(@"name", @"理智", @"value", @(jint(s ?: c, @"san")), @"kind", @"san", nil);
    if (a) return Obj(@"name", raw.trimmed, @"value", @(jintOr(c[@"attrs"], a, 50)), @"kind", @"attr", nil);
    NSString *n = SkillNormalize(raw);
    NSNumber *v = jnum(jget(s, @"skills"), n) ?: jnum(jget(c, @"skills"), n) ?: @(SkillBase(n, c[@"attrs"]));
    return Obj(@"name", n, @"value", @(v.intValue), @"kind", @"skill", nil);
}

NSString *WeaponDamage(NSDictionary *c, NSString *damage) {
    NSString *db = DerivedOf(c)[@"db"];
    NSString *s = [damage replace:@"(?i)([+\\-])?" SP @"*(?:DB|伤害加值)" by:^NSString *(NSArray *g) { return [db isEqual:@"0"] ? @"" : F(@"%@(%@)", g[1], db); }].trimmed;
    return s.length ? s : @"0";
}

/// 把 before 到 now 的变化加到 latest 上。只有一边改过时，结果就是改过的那个值。
static int merge(int latest, int before, int now, int max) {
    return now == before ? latest : latest == before ? now : Clamp(latest + now - before, 0, MAX(max, MAX(latest, now)));
}
static NSArray *mergeItems(NSArray *latest, NSArray *before, NSArray *now) {
    if ([latest isEqual:before]) return now;
    NSMutableArray *result = [latest mutableCopy], *gained = [now mutableCopy];
    for (NSString *x in before) {
        NSUInteger i = [gained indexOfObject:x], j = [result indexOfObject:x];
        if (i != NSNotFound) [gained removeObjectAtIndex:i];
        else if (j != NSNotFound) [result removeObjectAtIndex:j];
    }
    return [result arrayByAddingObjectsFromArray:gained];
}

/// 卡上这一局的结算记录
static OD *settledIn(NSDictionary *c, NSString *game) { return game.length ? First(jarr(c, @"settled"), ^BOOL(OD *x) { return [x[@"game"] isEqual:game]; }) : nil; }

OD *Settle(NSDictionary *start, NSDictionary *s, Rng rng, NSDictionary *latest, NSString *game) {
    NSDictionary *c = latest && [SystemOf(latest) isEqual:SystemOf(start)] ? latest : start;
    OD *last = settledIn(c, game), *old = last[@"status"];
    OD *from = old ?: InitialStatus(start);
    BOOL dead = [jstr(s, @"life") isEqual:@"dead"], wasDead = [jstr(old, @"life") isEqual:@"dead"];
    int hpMax = jint(DerivedOf(c), @"hpMax"), hp0 = jint(from, @"hp");
    // 活着的角色写回时至少有 1 点生命，比较时也按写回的数算
    int hp = dead ? (wasDead ? jint(c, @"hp") : 0) : MIN(hpMax, MAX(1, merge(jint(c, @"hp"), !old || wasDead ? hp0 : MAX(1, hp0), jint(s, @"hp"), hpMax)));
    NSArray *(^record)(NSArray *) = ^NSArray *(NSArray *added) {
        NSArray *all = jget(c, @"settled");
        if (!game.length) return all;
        NSArray *rest = Where(all, ^BOOL(OD *x) { return ![x[@"game"] isEqual:game]; });
        if (rest.count >= SETTLED_KEEP) rest = [rest subarrayWithRange:NSMakeRange(rest.count - SETTLED_KEEP + 1, SETTLED_KEEP - 1)];
        NSArray *more = Where(jstrs(s, @"ticked"), ^BOOL(NSString *k) { return ![jstrs(from, @"ticked") containsObject:k]; });
        NSArray *lines = [jarr(last, @"lines") arrayByAddingObjectsFromArray:added];
        return [rest arrayByAddingObject:Obj(@"game", game, @"status", StatusFrom(With(s, @"ticked", [jstrs(from, @"ticked") arrayByAddingObjectsFromArray:more], nil)), @"lines", lines.count ? lines : nil, nil)];
    };
    OD *next = With(c, @"hp", @(hp), @"luck", @(merge(jint(c, @"luck"), jint(from, @"luck"), jint(s, @"luck"), 99)),
        @"items", mergeItems(jstrs(c, @"items"), jstrs(from, @"items"), jstrs(s, @"items")), nil);
    if (jget(c, @"rpg")) {
        OD *rpg = c[@"rpg"], *now = jmap(jget(s, @"rpg"), @"resources"), *was = jmap(jget(from, @"rpg"), @"resources");
        NSArray *res = Each(rpg[@"resources"], ^id(OD *r) {
            int cur = jint(r, @"cur"), max = jint(r, @"max"), v = jintOr(now, r[@"name"], cur);
            if (jnum(now, r[@"name"])) cur = merge(cur, jintOr(was, r[@"name"], v), v, max);
            return With(r, @"cur", @(Clamp(cur, 0, max)), nil);
        });
        next[@"rpg"] = With(rpg, @"resources", res, nil);
        next = With(next, @"settled", record(@[]), nil);
        if ([SystemOf(c) isEqual:@"cpred"]) next[@"luck"] = @(jint(rpg[@"stats"], @"幸运"));
        return Obj(@"character", next, @"lines", @[], @"sanGain", @0, nil);
    }
    OD *skills = Copy(jmap(c, @"skills")), *names = Copy(jmap(s, @"skills")), *before0 = jmap(from, @"skills");
    for (id k in before0) names[k] = @0;
    for (NSString *k in names) skills[k] = @(merge(jint(ResolveValue(c, k, nil), @"value"), jint(ResolveValue(start, k, from), @"value"), jint(ResolveValue(start, k, s), @"value"), 99));
    int sanGain = 0;
    NSMutableArray *lines = [NSMutableArray new];
    for (NSString *skill in jstrs(s, @"ticked")) {
        if ([jstrs(from, @"ticked") containsObject:skill]) continue;
        int before = jint(ResolveValue(With(c, @"skills", skills, nil), skill, nil), @"value");
        OD *r = ImproveSkill(before, rng);
        sanGain += jint(r, @"sanGain");
        if (jint(r, @"gain") > 0) skills[skill] = r[@"value"];
        [lines addObject:Obj(@"skill", skill, @"roll", r[@"roll"], @"before", @(before), @"after", r[@"value"], nil)];
    }
    next[@"skills"] = skills;
    next = With(next, @"settled", record(lines), nil);
    int san = merge(jint(c, @"san"), jint(from, @"san"), jint(s, @"san"), 99);
    next[@"mp"] = DerivedOf(next)[@"mpMax"];
    next[@"san"] = @(MIN(SanMax(next), san + (san > 0 ? sanGain : 0)));
    return Obj(@"character", next, @"lines", lines, @"sanGain", @(sanGain), nil);
}

OD *SettleState(NSDictionary *start, NSDictionary *s, NSDictionary *latest, NSString *game) {
    OD *last = latest && [SystemOf(latest) isEqual:SystemOf(start)] ? settledIn(latest, game) : nil;
    NSArray *done = jstrs(jget(last, @"status"), @"ticked");
    NSArray *pending = Where(jstrs(s, @"ticked"), ^BOOL(NSString *k) { return ![done containsObject:k]; });
    // 没有要做的成长检定时，结算不掷骰，可以直接比较结果
    BOOL changed = !last || pending.count || ![With(Settle(start, s, CryptoRng, latest, game)[@"character"], @"settled", nil, nil) isEqual:With(latest, @"settled", nil, nil)];
    return Obj(@"settled", Bool(last != nil), @"lines", jarr(last, @"lines"), @"pending", pending, @"changed", Bool(changed), nil);
}

// ---------- 车卡 ----------

static const int CAP = 90;

OD *OccupationNamed(NSString *name) { return First(RuleTables()[@"occupations"], ^BOOL(OD *o) { return [o[@"name"] isEqual:name.trimmed]; }); }
int OccupationPoints(NSDictionary *o, NSDictionary *a) {
    int best = 0;
    for (NSString *k in jarr(o, @"plus")) best = MAX(best, A(k) * 2);
    return A(@"EDU") * jint(o, @"edu") + best;
}
int InterestPoints(NSDictionary *a) { return A(@"INT") * 2; }

OD *RollAttrs(Rng rng) {
    OD *a = [OD new];
    for (NSString *k in Attrs()) a[k] = DiceRoll(RuleTables()[@"attrDice"][k], rng)[@"total"];
    return a;
}
int RollLuck(int age, Rng rng) {
    int (^once)(void) = ^{ return jint(DiceRoll(RuleTables()[@"attrDice"][@"LUCK"], rng), @"total"); };
    BOOL twice = jbool(AgeRule(age), @"luckTwice");
    int a = once();
    return twice ? MAX(a, once()) : a;
}
NSArray *CheckPointBuy(NSDictionary *a) {
    OD *r = RuleTables()[@"pointBuy"];
    int lo = jint(r, @"min"), hi = jint(r, @"max"), total = 0;
    NSMutableArray *e = [NSMutableArray new];
    for (NSString *k in Attrs()) {
        total += A(k);
        if (A(k) < lo || A(k) > hi) [e addObject:F(@"%@须在 %d–%d 之间", AttrName(k), lo, hi)];
    }
    if (total != jint(r, @"total")) [e addObject:F(@"属性合计须为 %d，当前 %d", jint(r, @"total"), total)];
    return e;
}
OD *AutoAgeSplit(NSDictionary *a, int age) {
    OD *rule = AgeRule(age), *split = [OD new];
    for (int i = 0; i < jint(rule, @"deduct"); i++) {
        NSString *top = nil;
        for (NSString *k in rule[@"deductFrom"]) if (!top || A(k) - jint(split, k) > A(top) - jint(split, top)) top = k;
        if (A(top) - jint(split, top) <= 1) return nil;
        split[top] = @(jint(split, top) + 1);
    }
    return split;
}

static BOOL fits(NSString *pattern, NSString *skill) {
    return [pattern isEqual:@"*"] || ([pattern hasSuffix:@":*"] ? [skill hasPrefix:[pattern substringToIndex:pattern.length - 1]] : [pattern isEqual:skill]);
}
static BOOL place(NSString *skill, NSArray *slots, NSMutableDictionary *owner, NSMutableIndexSet *tried) {
    for (NSUInteger i = 0; i < slots.count; i++) {
        if ([tried containsIndex:i] || !First(slots[i], ^BOOL(NSString *p) { return fits(p, skill); })) continue;
        [tried addIndex:i];
        NSString *old = owner[@(i)];
        if (old && !place(old, slots, owner, tried)) continue;
        owner[@(i)] = skill;
        return YES;
    }
    return NO;
}
/// 返回放不进本职技能栏位的技能（二分图匹配，栏位可互相调剂）
NSArray *UnmatchedSkills(NSDictionary *o, NSArray *skills) {
    NSMutableArray *slots = [NSMutableArray new];
    for (NSString *s in jarr(o, @"skills")) [slots addObject:@[s]];
    for (OD *c in jarr(o, @"choices")) for (int i = 0; i < jint(c, @"pick"); i++) [slots addObject:jarr(c, @"from")];
    for (int i = 0; i < jint(o, @"free"); i++) [slots addObject:@[@"*"]];
    NSMutableDictionary *owner = [NSMutableDictionary new];
    return Where(skills, ^BOOL(NSString *s) { return !place(s, slots, owner, [NSMutableIndexSet new]); });
}

NSString *DescribeOccupation(NSDictionary *o) {
    id (^show)(id) = ^id(NSString *s) { return [s swap:@":*" to:@"（任一专精）"]; };
    NSMutableArray *a = [Each(jarr(o, @"skills"), show) mutableCopy];
    for (OD *c in jarr(o, @"choices")) [a addObject:F(@"从[%@]选 %d 项", Join(Each(jarr(c, @"from"), show), @"、"), jint(c, @"pick"))];
    if (jint(o, @"free") > 0) [a addObject:F(@"任意自选 %d 项", jint(o, @"free"))];
    return Join(a, @"；");
}

static int total(NSDictionary *m) {
    int n = 0;
    for (id k in m) n += jint(m, k);
    return n;
}

OD *SkillValues(NSDictionary *a, NSDictionary *x) {
    OD *v = [OD new];
    for (OD *part in @[jmap(x, @"occupation"), jmap(x, @"interest")])
        for (NSString *k in part) if (jint(part, k)) v[k] = @(jintOr(v, k, SkillBase(k, a)) + jint(part, k));
    return v;
}

OD *CheckAllocation(NSDictionary *a, NSDictionary *o, NSDictionary *x) {
    NSMutableOrderedSet *errors = [NSMutableOrderedSet new];
    OD *occ = jmap(x, @"occupation"), *hobby = jmap(x, @"interest");
    for (OD *part in @[occ, hobby]) for (NSString *k in part) {
        if (jint(part, k) < 0) [errors addObject:F(@"%@的点数须为非负整数", k)];
        if ([k isEqual:MYTHOS]) [errors addObject:@"车卡时不能给克苏鲁神话加点"];
        else if (!SkillKnown(k)) [errors addObject:F(@"没有“%@”这个技能", k)];
    }
    NSArray *bad = UnmatchedSkills(o, Where(occ, ^BOOL(NSString *k) { return ![k isEqual:CREDIT] && jint(occ, k) > 0; }));
    if (bad.count) [errors addObject:F(@"职业点不能用于：%@（%@的本职技能为：%@）", Join(bad, @"、"), o[@"name"], DescribeOccupation(o))];
    OD *values = SkillValues(a, x);
    for (NSString *k in values) if (![k isEqual:CREDIT] && jint(values, k) > MAX(CAP, SkillBase(k, a))) [errors addObject:F(@"%@为 %d，超过上限 %d", k, jint(values, k), CAP)];
    int credit = jint(values, CREDIT), lo = [o[@"credit"][0] intValue], hi = [o[@"credit"][1] intValue];
    if (credit < lo || credit > hi) [errors addObject:F(@"信用评级须在 %d–%d 之间，当前 %d", lo, hi, credit)];
    int op = OccupationPoints(o, a), ip = InterestPoints(a), ol = op - total(occ), il = ip - total(hobby);
    if (ol < 0) [errors addObject:F(@"职业点超支 %d 点（上限 %d）", -ol, op)];
    if (il < 0) [errors addObject:F(@"兴趣点超支 %d 点（上限 %d）", -il, ip)];
    return Obj(@"errors", errors.array, @"occupationLeft", @(ol), @"interestLeft", @(il), nil);
}

OD *FitAllocation(NSDictionary *a, NSDictionary *o, NSDictionary *x) {
    NSArray *(^clean)(OD *) = ^NSArray *(OD *r) {
        NSArray *keys = Where(r, ^BOOL(NSString *k) { return ![k isEqual:CREDIT] && ![k isEqual:MYTHOS] && SkillKnown(k) && jint(r, k) > 0; });
        return Each(Sorted(keys, ^NSComparisonResult(id p, id q) { return [r[q] compare:r[p]]; }), ^id(id k) { return @[k, r[k]]; });
    };
    NSMutableDictionary *room = [NSMutableDictionary new];
    OD *(^spread)(NSArray *, int) = ^OD *(NSArray *want, int points) {
        __block int budget = points;
        OD *result = [OD new];
        void (^give)(NSString *, int) = ^(NSString *k, int n) {
            if (!room[k]) room[k] = @(MAX(0, CAP - SkillBase(k, a)));
            int space = [room[k] intValue], g = MIN(MIN(n, space), budget);
            if (g <= 0) return;
            result[k] = @(jint(result, k) + g);
            room[k] = @(space - g);
            budget -= g;
        };
        long long sum = 0;
        for (NSArray *w in want) sum += [w[1] intValue];
        double scale = MIN(1.0, (double)budget / MAX(1LL, sum));
        for (NSArray *w in want) give(w[0], (int)floor([w[1] intValue] * scale));
        for (BOOL moved = YES; budget > 0 && moved;) {
            int before = budget;
            for (NSArray *w in want) give(w[0], 5);
            moved = budget < before;
        }
        return result;
    };
    OD *occ = jmap(x, @"occupation"), *hobby = jmap(x, @"interest");
    NSArray *wanted = clean(occ), *bad = UnmatchedSkills(o, Each(wanted, ^id(NSArray *w) { return w[0]; }));
    NSArray *use = Where(wanted, ^BOOL(NSArray *w) { return ![bad containsObject:w[0]]; });
    // 没有可用技能时，至少给固定本职技能
    if (!use.count) use = Each(jarr(o, @"skills"), ^id(NSString *s) { return [s hasSuffix:@":*"] ? nil : @[s, @1]; });
    int credit = Clamp(jint(occ, CREDIT) + jint(hobby, CREDIT), [o[@"credit"][0] intValue], [o[@"credit"][1] intValue]);
    OD *first = spread(use, OccupationPoints(o, a) - credit);
    if (credit > 0) first[CREDIT] = @(credit);
    NSArray *second = clean(hobby);
    if (!second.count) second = @[@[@"聆听", @1], @[@"侦查", @1], @[@"闪避", @1]];
    return Obj(@"occupation", first, @"interest", spread(second, InterestPoints(a)), nil);
}

// ---------- 检索 ----------

NSArray *SplitChunks(NSString *text, int size) {
    static NSString *const head = @"#{1,6}" SP @"+.+|第[一二三四五六七八九十百0-9]+[章节幕部回].{0,30}|【[^】]{1,30}】|[一二三四五六七八九十]+、.{1,30}|[0-9]+(\\.[0-9]+)*[.、" WS @"]" SP @"*[^" WS @"。，]{1,25}";
    NSMutableArray *out = [NSMutableArray new];
    __block NSString *title = @"";
    NSMutableString *buf = [NSMutableString new];
    void (^flush)(void) = ^{
        NSString *s = buf.trimmed;
        if (s.length) [out addObject:Obj(@"id", Int(out.count), @"heading", title, @"text", s, nil)];
        [buf setString:@""];
    };
    for (NSString *line in [text split:@"\n"]) @autoreleasepool {
        NSString *t = line.trimmed;
        if (t.length && [t matches:head]) {
            flush();
            title = [t replace:@"\\A#+" SP @"*" with:@""];
            continue;
        }
        // 过长的段落按句切开
        NSArray *pieces = @[t];
        if (t.length > size) {
            NSArray *m = Each([t allGroups:@"[^。！？!?]+[。！？!?”」]*"], ^id(NSArray *g) { return g[0]; });
            if (m.count) pieces = m;
        }
        for (NSString *piece in pieces) {
            NSUInteger i = 0;
            do {
                NSString *s = [piece substringWithRange:NSMakeRange(i, MIN(piece.length - i, (NSUInteger)size))];
                if (buf.length + s.length > size) flush();
                [buf appendString:s];
                i += size;
            } while (i < piece.length);
        }
        [buf appendString:@"\n"];
    }
    flush();
    return out;
}

NSArray *Tokenize(NSString *s) {
    NSMutableArray *out = [NSMutableArray new];
    NSString *low = s.lowercaseString;
    [Rx(@"[a-z0-9]+|[\\u3400-\\u9fff]+") enumerateMatchesInString:low options:0 range:NSMakeRange(0, low.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        NSRange r = m.range;
        if (r.length == 1 || [low characterAtIndex:r.location] < 0x80) [out addObject:[low substringWithRange:r]];
        else for (NSUInteger i = 0; i + 1 < r.length; i++) [out addObject:[low substringWithRange:NSMakeRange(r.location + i, 2)]];
    }];
    return out;
}

int EstimateTokens(NSString *s) {
    int cjk = 0;
    NSUInteger n = s.length;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= 0x2e80) cjk++;
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < n && CFStringIsSurrogateLowCharacter([s characterAtIndex:i + 1])) i++;
    }
    return (int)ceil(cjk * 1.1 + ((int)n - cjk) / 3.2);
}

@implementation Bm25 {
    NSArray *_chunks, *_tf, *_len;
    NSCountedSet *_df;
    double _avg;
}
- (id)initWithChunks:(NSArray *)chunks {
    if ((self = [super init])) {
        _chunks = chunks;
        _df = [NSCountedSet new];
        NSMutableArray *tf = [NSMutableArray new], *len = [NSMutableArray new];
        double sum = 0;
        for (OD *c in chunks) @autoreleasepool {
            // 标题计两次，提高命中权重
            NSArray *t = Tokenize(F(@"%@ %@ %@", c[@"heading"], c[@"heading"], c[@"text"]));
            NSCountedSet *set = [NSCountedSet setWithArray:t];
            for (id k in set) [_df addObject:k];
            [tf addObject:set];
            [len addObject:Int(t.count)];
            sum += t.count;
        }
        _tf = tf;
        _len = len;
        _avg = chunks.count && sum > 0 ? sum / chunks.count : 1;
    }
    return self;
}
- (NSArray *)search:(NSString *)query limit:(int)limit {
    NSArray *terms = [NSOrderedSet orderedSetWithArray:Tokenize(query)].array;
    NSMutableArray *hits = [NSMutableArray new];
    double n = _chunks.count;
    for (NSUInteger i = 0; i < _chunks.count; i++) {
        double score = 0;
        for (NSString *t in terms) {
            double f = [_tf[i] countForObject:t], d = [_df countForObject:t];
            if (f > 0) score += log(1 + (n - d + 0.5) / (d + 0.5)) * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * [_len[i] doubleValue] / _avg));
        }
        if (score > 0) [hits addObject:Obj(@"chunk", _chunks[i], @"score", @(score), nil)];
    }
    return Take(Sorted(hits, ^NSComparisonResult(id a, id b) { return [b[@"score"] compare:a[@"score"]]; }), limit);
}
@end
