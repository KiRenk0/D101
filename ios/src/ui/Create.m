// 手动车卡：第七版分步进行，D&D 与赛博朋克从推荐配置开始改
#import "Cards.h"
#import "Coc.h"
#import "Rpg.h"

#define IS(s, x) [(s) isEqual:@x]

/// 把数值 v 换给 k，原来持有它的属性拿走旧值
static OD *swapIn(OD *all, NSArray *keys, NSString *k, int v) {
    int old = jint(all, k);
    if (v == old) return all;
    NSString *other = First(keys, ^BOOL(NSString *x) { return ![x isEqual:k] && jint(all, x) == v; });
    return With(all, other, @(old), k, @(v), nil);
}
static NSArray *choices(NSArray *pool) { return Each([NSOrderedSet orderedSetWithArray:pool], ^id(NSNumber *n) { return @[n.stringValue, n.stringValue]; }); }
static void finish(Page *from, OD *card) {
    [DB saveCharacter:card];
    // 车卡的几步一起收掉，换成编辑页
    UINavigationController *nav = from.navigationController;
    [nav setViewControllers:@[nav.viewControllers[0], [[CardPage alloc] initWithCard:[DB character:card[@"id"]]]] animated:YES];
    Say(@"角色卡已保存");
}

// ---------- 第七版：职业与技能 ----------

@interface CocState : NSObject
@property (nonatomic, strong) OD *attrs, *job, *occ, *hobby;
@property (nonatomic, strong) NSArray *extra;
@property (nonatomic) int age, luck;
@property (nonatomic, copy) NSString *edu;
@property (nonatomic, readonly) OD *alloc;
@end
@implementation CocState
- (OD *)alloc { return Obj(@"occupation", _occ, @"interest", _hobby, nil); }
@end

@interface CocSkills : Page
@property (nonatomic, strong) CocState *state;
@end
@implementation CocSkills { NSString *_find; }
- (void)viewDidLoad {
    [self searchBar:@"查找技能" change:^(NSString *s) { _find = s; }];
    __weak CocSkills *me = self;
    self.navigationItem.rightBarButtonItem = BarIcon(UIBarButtonSystemItemAdd, ^{ [me add]; });
    [super viewDidLoad];
}
- (void)add {
    CocState *s = _state;
    __weak CocSkills *me = self;
    Prompt(@"添加专精", @"如 外语:法语", @"", @"添加", ^(NSString *t) {
        NSString *n = SkillNormalize(Cut(t, 40));
        if (!SkillKnown(n)) Fail(@"没有“%@”这个技能。专精写作“大类:名称”，如 外语:法语", n);
        if (![s.extra containsObject:n]) s.extra = [@[n] arrayByAddingObjectsFromArray:s.extra];
        [me refresh];
    });
}
/// 标题栏始终显示剩余点数
- (void)update {
    [super update];
    OD *r = CheckAllocation(_state.attrs, _state.job, _state.alloc);
    self.navigationItem.title = F(@"职业 %d · 兴趣 %d", jint(r, @"occupationLeft"), jint(r, @"interestLeft"));
}
- (void)build {
    CocState *s = _state;
    NSArray *fixed = Where(s.job[@"skills"], ^BOOL(NSString *k) { return ![k hasSuffix:@":*"]; });
    NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSetWithObject:CREDIT];
    [names addObjectsFromArray:fixed];
    [names addObjectsFromArray:s.extra];
    [names addObjectsFromArray:AllSkills()];
    [names removeObject:MYTHOS];
    [self head:nil];
    for (NSString *k in names) {
        if (_find.length && ![k has:_find]) continue;
        [self duo:[fixed containsObject:k] ? [k stringByAppendingString:@" ※"] : k first:jint(s.occ, k) second:jint(s.hobby, k) max:999 change:^(int a, int b) {
            s.occ = With(s.occ, k, a ? @(a) : nil, nil);
            s.hobby = With(s.hobby, k, b ? @(b) : nil, nil);
        }].live = ^{ return F(@"= %d", SkillBase(k, s.attrs) + jint(s.occ, k) + jint(s.hobby, k)); };
    }
    [self foot:@"※ 为固定的本职技能。右上角可以添加专精。"];
    [self update];
}
@end

@interface CocPerson : Page
@property (nonatomic, strong) CocState *state;
@end
@implementation CocPerson { NSString *_name, *_story; }
- (void)viewDidLoad {
    _name = _story = @"";
    self.leaving = ^NSString *{ return @"回到上一步？年龄修正和幸运会重新掷骰。"; };
    [super viewDidLoad];
}
- (void)build {
    CocState *s = _state;
    __weak CocPerson *me = self;
    OD *a = s.attrs, *d = Derive(a, s.age), *check = CheckAllocation(a, s.job, s.alloc);
    [self head:@"属性"];
    [self text:F(@"%@\n%@%@", Flow([Each(Attrs(), ^id(NSString *k) { return F(@"%@ %d", AttrName(k), jint(a, k)); }) arrayByAddingObject:F(@"幸运 %d", s.luck)]),
        Flow(@[F(@"生命 %d", jint(d, @"hpMax")), F(@"魔法 %d", jint(d, @"mpMax")), F(@"理智 %d", jint(d, @"sanStart")), F(@"移动 %d", jint(d, @"mov")), F(@"伤害加值 %@", d[@"db"])]), s.edu.length ? F(@"\n教育成长：%@", s.edu) : @"")];
    [self head:@"人物"];
    [self field:@"姓名" value:_name hint:@"必填" max:60 change:^(NSString *v) { _name = v; }];
    [self pick:@"职业" options:Each(RuleTables()[@"occupations"], ^id(OD *o) { return @[o[@"name"], o[@"name"]]; }) value:s.job[@"name"] change:^(NSString *v) { s.job = OccupationNamed(v); s.occ = [OD new]; }];
    [self link:@"分配技能点" sub:F(@"剩余职业点 %d/%d，兴趣点 %d/%d", jint(check, @"occupationLeft"), OccupationPoints(s.job, a), jint(check, @"interestLeft"), InterestPoints(a)) tap:^{
        CocSkills *p = [[CocSkills alloc] initWithTitle:@"技能点"];
        p.state = s;
        [me push:p];
    }];
    [self foot:F(@"本职技能：%@。信用评级 %@–%@。", DescribeOccupation(s.job), s.job[@"credit"][0], s.job[@"credit"][1])];
    NSArray *errors = check[@"errors"];
    if (errors.count) { [self head:@"需要调整"]; [self text:Join(errors, @"\n")]; }
    [self head:nil];
    [self area:@"背景故事" value:_story hint:@"可以留空" max:20000 change:^(NSString *v) { _story = v; }];
    [self head:nil];
    [self button:@"保存角色卡" style:1 tap:^{ [me save]; }];
}
- (void)save {
    [self.view endEditing:YES];
    CocState *s = _state;
    OD *check = CheckAllocation(s.attrs, s.job, s.alloc);
    if ([check[@"errors"] count]) Fail(@"%@", Join(check[@"errors"], @"\n"));
    if (_name.blank) Fail(@"请填写姓名");
    int rest = jint(check, @"occupationLeft") + jint(check, @"interestLeft");
    NSString *name = _name.trimmed, *story = _story;
    __weak CocPerson *me = self;
    void (^go)(void) = ^{ finish(me, With(CharacterCreate(name, s.attrs, s.age, SkillValues(s.attrs, s.alloc)), @"occupation", s.job[@"name"], @"luck", @(s.luck), @"backstory", story, nil)); };
    if (rest > 0) Confirm(F(@"还有 %d 点没有分配", rest), @"仍要保存吗？", @"保存", NO, go);
    else go();
}
@end

// ---------- 第七版：属性 ----------

@interface CocAttrs : Page
@end
@implementation CocAttrs {
    NSString *_method;
    OD *_base, *_split;
    int _age;
}
- (void)viewDidLoad {
    _method = @"roll";
    _base = RollAttrs(CryptoRng);
    _age = 28;
    _split = [OD new];
    [super viewDidLoad];
}
- (OD *)rule { __block OD *r; Try(^{ r = AgeRule(_age); }); return r; }
- (int)used { int n = 0; for (NSString *k in _split) n += jint(_split, k); return n; }
- (void)build {
    __weak CocAttrs *me = self;
    OD *t = RuleTables(), *buy = t[@"pointBuy"];
    NSArray *quick = t[@"quickArray"];
    [self head:@"规则"];
    [self segments:SystemOptions(AllSystems()) value:@"coc7" change:^(NSString *v) { SetLastSystem(v); if (!IS(v, "coc7")) [me replace:CreatePage(v)]; }];
    [self head:@"属性"];
    [self segments:@[@[@"roll", @"掷骰"], @[@"buy", @"购点"], @[@"quick", @"快速分配"]] value:_method change:^(NSString *v) {
        _method = v;
        _split = [OD new];
        if (IS(v, "roll")) _base = RollAttrs(CryptoRng);
        else {
            _base = [OD new];
            NSArray *even = @[@55, @55, @60, @55, @55, @60, @60, @60];
            for (NSUInteger i = 0; i < 8; i++) _base[Attrs()[i]] = IS(v, "quick") ? quick[i] : even[i];
        }
    }];
    if (IS(_method, "roll")) {
        [self grid:Each(Attrs(), ^id(NSString *k) { return Obj(@"label", AttrName(k), @"value", F(@"%d", jint(_base, k)), @"foot", HalfFifth(jint(_base, k)), nil); }) columns:4];
        [self button:@"重新掷骰" style:0 tap:^{ [me reroll]; }];
        [self foot:@"按规则掷出八项属性，不满意可以重掷。"];
    } else if (IS(_method, "buy")) {
        for (NSString *k in Attrs()) [self number:AttrName(k) value:jint(_base, k) min:0 max:99 change:^(int n) { _base = With(_base, k, @(n), nil); }];
        [self liveText:^{ return F(@"合计 %d / %@", [me sum], buy[@"total"]); }];
        [self foot:F(@"把 %@ 点分给八项属性，每项 %@–%@。", buy[@"total"], buy[@"min"], buy[@"max"])];
    } else {
        for (NSString *k in Attrs()) [self pick:AttrName(k) options:choices(quick) value:F(@"%d", jint(_base, k)) change:^(NSString *v) { _base = swapIn(_base, Attrs(), k, v.intValue); }];
        [self foot:F(@"把 %@ 分给八项属性。选一个值时会与原来持有它的属性对调。", Join(quick, @"、"))];
    }
    [self head:@"年龄"];
    [self number:@"年龄（15–89）" value:_age min:0 max:99 change:^(int n) { [me aged:n]; }];
    OD *rule = [self rule];
    if (rule) {
        int deduct = jint(rule, @"deduct");
        NSMutableArray *e = [NSMutableArray new];
        if (deduct) [e addObject:F(@"需扣减 %d 点", deduct)];
        if (jint(rule, @"appPenalty")) [e addObject:F(@"外貌 −%d", jint(rule, @"appPenalty"))];
        if (jint(rule, @"eduPenalty")) [e addObject:F(@"教育 −%d", jint(rule, @"eduPenalty"))];
        if (jint(rule, @"eduChecks")) [e addObject:F(@"教育成长检定 %d 次", jint(rule, @"eduChecks"))];
        if (jbool(rule, @"luckTwice")) [e addObject:@"幸运掷两次取高"];
        [self foot:Join(e, @"；")];
        if (deduct) {
            [self head:F(@"年龄扣减（共 %d 点）", deduct)];
            for (NSString *k in rule[@"deductFrom"]) [self number:AttrName(k) value:jint(_split, k) min:0 max:99 change:^(int n) { _split = With(_split, k, @(n), nil); }].live = ^{ return F(@"→ %d", [me left:k]); };
            [self button:@"自动分摊" style:0 tap:^{ [me share]; }];
        }
    }
    [self head:nil];
    [self button:@"确定属性，下一步" style:1 tap:^{ [me next]; }];
}
- (void)reroll { _base = RollAttrs(CryptoRng); _split = [OD new]; [self refresh]; }
- (int)sum { int n = 0; for (NSString *k in Attrs()) n += jint(_base, k); return n; }
- (int)left:(NSString *)k { return jint(_base, k) - jint(_split, k); }
- (void)aged:(int)n {
    if (n == _age) return;
    _age = n;
    _split = [OD new];
    // 输完两位数再刷新下面的说明
    if (n >= 10) dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
}
- (void)share {
    OD *s = AutoAgeSplit(_base, _age);
    if (!s) Fail(@"属性太低，扣不出这么多点，请调整属性或年龄");
    _split = s;
    [self refresh];
}
- (void)next {
    [self.view endEditing:YES];
    OD *rule = AgeRule(_age);
    NSArray *problems = IS(_method, "buy") ? CheckPointBuy(_base) : @[];
    if (problems.count) Fail(@"%@", Join(problems, @"\n"));
    if (self.used != jint(rule, @"deduct")) Fail(@"年龄扣减须正好 %d 点，当前 %d 点", jint(rule, @"deduct"), self.used);
    OD *r = ApplyAge(_base, _age, _split, CryptoRng);
    CocState *s = [CocState new];
    s.attrs = r[@"attrs"];
    s.age = _age;
    s.luck = RollLuck(_age, CryptoRng);
    s.edu = Join(Each(r[@"eduRolls"], ^id(OD *x) { return jint(x, @"gain") > 0 ? F(@"掷 %d，教育 +%d", jint(x, @"roll"), jint(x, @"gain")) : F(@"掷 %d，未成长", jint(x, @"roll")); }), @"；");
    s.job = OccupationNamed(@"记者");
    s.occ = [OD new];
    s.hobby = [OD new];
    s.extra = @[];
    CocPerson *p = [[CocPerson alloc] initWithTitle:@"职业与技能"];
    p.state = s;
    [self push:p];
}
@end

// ---------- D&D 与赛博朋克 ----------

@interface Spec : NSObject
@property (nonatomic, strong) OD *x;
@end
@implementation Spec
@end

@interface RpgSkills : Page
@property (nonatomic, strong) Spec *spec;
@end
@implementation RpgSkills { NSArray *_names; NSString *_find; }
- (void)viewDidLoad {
    OD *x = _spec.x, *def = RpgSystemOf(x[@"system"]);
    NSArray *mine = RpgJob(x[@"system"], x[@"class"])[@"skills"], *need = jarr(def, @"required");
    NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSetWithArray:Each(def[@"skills"], ^id(id k) { return k; })];
    [all addObjectsFromArray:Each(x[@"skills"], ^id(id k) { return k; })];
    // 职业常用的在前，必修其次，编辑时顺序不变
    int (^rank)(NSString *) = ^(NSString *k) { return [mine containsObject:k] ? 0 : [need containsObject:k] ? 1 : 2; };
    _names = [all.array sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) { return [@(rank(a)) compare:@(rank(b))]; }];
    if (IS(x[@"system"], "cpred")) [self searchBar:@"查找技能" change:^(NSString *s) { _find = s; }];
    [super viewDidLoad];
}
- (void)update {
    [super update];
    OD *x = _spec.x;
    NSString *s = x[@"system"];
    self.navigationItem.title = IS(s, "cpred") ? F(@"技能点 %d / %d", SkillCost(s, x[@"skills"]), jint(RpgSystemOf(s), @"skillPoints")) : F(@"熟练技能 %d / %d", (int)[x[@"skills"] count], SkillPicks(x));
}
- (void)build {
    Spec *spec = _spec;
    OD *x = spec.x, *def = RpgSystemOf(x[@"system"]), *job = RpgJob(x[@"system"], x[@"class"]), *own = RpgOrigin(x[@"system"], x[@"origin"]);
    BOOL dnd = IS(x[@"system"], "dnd5e");
    NSArray *mine = job[@"skills"], *given = jarr(own, @"skills");
    int spare = jint(own, @"freeSkills");
    [self head:nil];
    for (NSString *k in _names) {
        BOOL common = [mine containsObject:k];
        if (_find.length && ![k has:_find]) continue;
        if (dnd) {
            if ([given containsObject:k] || (!spare && !common)) continue;
            [self check:common ? [k stringByAppendingString:@" ※"] : k on:x[@"skills"][k] != nil change:^(BOOL on) { spec.x = With(spec.x, @"skills", With(spec.x[@"skills"], k, on ? @1 : nil, nil), nil); }];
            continue;
        }
        OD *d = def[@"skills"][SkillGroup(k)];
        [self number:F(@"%@%@%@", k, jint(d, @"cost") > 1 ? @" ×2" : @"", common ? @" ※" : @"") value:jint(x[@"skills"], k) min:0 max:jint(def, @"skillMax") change:^(int n) {
            spec.x = With(spec.x, @"skills", With(spec.x[@"skills"], k, n ? @(n) : nil, nil), nil);
        }].live = ^{ return F(@"%@ %d", d[@"stat"], jint(spec.x[@"stats"], d[@"stat"]) + jint(spec.x[@"skills"], k)); };
    }
    [self foot:dnd ? F(@"※ 为%@可选的技能。%@%@", job[@"name"], spare ? F(@"%@另有 %d 项不限。", own[@"name"], spare) : @"", given.count ? F(@"%@自带%@。", own[@"name"], Join(given, @"、")) : @"")
        : F(@"正好用完 %d 点，每项最高 %d，标 ×2 的花费加倍。※ 为职业常用技能。%@至少为 2。右侧为加上属性后的数值。", jint(def, @"skillPoints"), jint(def, @"skillMax"), Join(def[@"required"], @"、"))];
    [self update];
}
@end

@interface ArmsPage : Page
@property (nonatomic, strong) Spec *spec;
@end
@implementation ArmsPage
- (void)build {
    Spec *spec = _spec;
    for (OD *w in RpgSystemOf(spec.x[@"system"])[@"weapons"]) [self check:F(@"%@　%@", w[@"name"], w[@"damage"]) on:[spec.x[@"weapons"] containsObject:w[@"name"]] change:^(BOOL on) {
        NSArray *rest = Where(spec.x[@"weapons"], ^BOOL(NSString *n) { return ![n isEqual:w[@"name"]]; });
        spec.x = With(spec.x, @"weapons", on ? [rest arrayByAddingObject:w[@"name"]] : rest, nil);
    }];
}
@end

@interface RpgCreate : Page
@property (nonatomic, copy) NSString *system;
@end
@implementation RpgCreate {
    Spec *_spec;
    OD *_start, *_def;
    NSString *_method, *_story;
    NSArray *_pool;
    BOOL _done;
}
- (void)viewDidLoad {
    _def = RpgSystemOf(_system);
    _method = @"array";
    _story = @"";
    _pool = _def[@"scores"];
    _spec = [Spec new];
    _spec.x = _start = RpgSuggest(_system, IS(_system, "dnd5e") ? @"战士" : _def[@"classes"][0][@"name"], nil, 0, nil);
    __weak RpgCreate *me = self;
    self.leaving = ^NSString *{ return [me dirty] ? @"放弃这张卡？还没有保存。" : nil; };
    [super viewDidLoad];
}
- (BOOL)dirty { return !_done && (![_spec.x isEqual:_start] || _story.length); }
- (OD *)fresh:(NSString *)job origin:(NSString *)origin { return With(RpgSuggest(_system, job, origin, jint(_spec.x, @"level"), IS(_system, "dnd5e") ? _pool : nil), @"name", _spec.x[@"name"], nil); }
- (NSNumber *)cost { return PointCost(Each(_def[@"stats"], ^id(NSString *k) { return @(jint(_spec.x[@"stats"], k)); })); }
- (NSArray *)problems {
    NSArray *a = RpgCheckSpec(_spec.x);
    if (!IS(_method, "buy")) return a;
    NSNumber *cost = [self cost];
    return !cost ? [a arrayByAddingObject:@"购点时每项属性须在 8–15 之间"] : cost.intValue > 27 ? [a arrayByAddingObject:F(@"购点共 27 点，当前花费 %@ 点", cost)] : a;
}
- (NSString *)preview {
    if (self.problems.count) return Join(self.problems, @"\n");
    OD *c = RpgBuild(_spec.x);
    NSMutableArray *a = [@[F(@"生命 %d", jint(DerivedOf(c), @"hpMax"))] mutableCopy];
    [a addObjectsFromArray:RpgSummary(c)];
    if (IS(_system, "cpred")) [a addObject:F(@"幸运 %d", jint(c, @"luck"))];
    return F(@"%@\n%@", Flow(a), Join(Each(c[@"rpg"][@"resources"], ^id(OD *x) { return F(@"%@ %d", x[@"name"], jint(x, @"max")); }), @"；"));
}
- (void)put:(NSString *)k to:(id)v { _spec.x = With(_spec.x, k, v, nil); }
- (void)build {
    __weak RpgCreate *me = self;
    Spec *spec = _spec;
    OD *x = spec.x, *def = _def, *job = RpgJob(_system, x[@"class"]), *own = RpgOrigin(_system, x[@"origin"]);
    BOOL dnd = IS(_system, "dnd5e");
    NSArray *(^names)(NSArray *) = ^(NSArray *a) { return Each(a, ^id(OD *o) { return @[o[@"name"], o[@"name"]]; }); };
    [self head:@"规则"];
    [self segments:SystemOptions(AllSystems()) value:_system change:^(NSString *v) { SetLastSystem(v); if (![v isEqual:me.system]) [me replace:CreatePage(v)]; }];

    [self head:@"人物"];
    [self field:@"姓名" value:x[@"name"] hint:@"必填" max:60 change:^(NSString *s) { [me put:@"name" to:s]; }];
    [self pick:def[@"className"] options:names(def[@"classes"]) value:x[@"class"] change:^(NSString *v) { spec.x = [me fresh:v origin:spec.x[@"origin"]]; }];
    [self pick:def[@"originName"] options:names(def[@"origins"]) value:x[@"origin"] change:^(NSString *v) { spec.x = RpgFit(With(spec.x, @"origin", v, nil)); }];
    [self number:def[@"levelName"] value:jint(x, @"level") min:1 max:dnd ? 20 : 10 change:^(int n) { [me put:@"level" to:@(n)]; }];
    NSString *note = jstr(job, @"note"), *ability = jstr(job, @"ability");
    if (note.length) [self foot:ability.length ? F(@"%@：%@", ability, note) : note];
    [self foot:jstr(own, @"note")];

    if (dnd) {
        [self head:@"属性"];
        [self segments:@[@[@"array", @"标准数列"], @[@"roll", @"掷骰"], @[@"buy", @"购点"]] value:_method change:^(NSString *v) { [me method:v]; }];
        OD *last = self.problems.count ? nil : RpgBuild(x)[@"rpg"][@"stats"];
        for (NSString *k in def[@"stats"]) {
            NSString *label = last ? F(@"%@　最终 %d（%@）", k, jint(last, k), Signed(Mod(jint(last, k)))) : k;
            if (IS(_method, "buy")) [self number:k value:jint(x[@"stats"], k) min:8 max:15 change:^(int n) { [me put:@"stats" to:With(spec.x[@"stats"], k, @(n), nil)]; }];
            else [self pick:label options:choices(_pool) value:F(@"%d", jint(x[@"stats"], k)) change:^(NSString *v) { [me put:@"stats" to:swapIn(spec.x[@"stats"], def[@"stats"], k, v.intValue)]; }];
        }
        if (IS(_method, "roll")) [self button:@"重新掷骰" style:0 tap:^{ [me method:@"roll"]; [me refresh]; }];
        [self foot:IS(_method, "buy") ? F(@"共 27 点，8 分不花点数，15 分花 9 点。") : F(@"把 %@ 分给六项属性，选一个值时会与原来持有它的属性对调。", Join(_pool, @"、"))];
        [self foot:@"最终值包含种族加值，以及等级带来的属性提升（自动加在职业的优先属性上，可在保存后调整）。"];
    } else {
        [self head:F(@"属性（共 %d 点）", jint(def, @"statPoints"))];
        for (NSString *k in def[@"stats"]) [self number:k value:jint(x[@"stats"], k) min:0 max:99 change:^(int n) { [me put:@"stats" to:With(spec.x[@"stats"], k, @(n), nil)]; }];
        [self foot:F(@"把 %d 点分给十项属性，每项 %d–%d。", jint(def, @"statPoints"), jint(def, @"statMin"), jint(def, @"statMax"))];
    }

    [self head:@"技能与装备"];
    [self link:dnd ? @"熟练技能" : @"技能" sub:dnd ? Join(Each(x[@"skills"], ^id(NSString *k) { return k; }), @"、") : F(@"技能点 %d / %d", SkillCost(_system, x[@"skills"]), jint(def, @"skillPoints")) tap:^{ RpgSkills *p = [[RpgSkills alloc] initWithTitle:@"技能"]; p.spec = spec; [me push:p]; }];
    [self link:@"武器" sub:[x[@"weapons"] count] ? Join(x[@"weapons"], @"、") : @"没有武器" tap:^{ ArmsPage *p = [[ArmsPage alloc] initWithTitle:@"武器"]; p.spec = spec; [me push:p]; }];
    [self pick:@"护甲" options:Each(def[@"armors"], ^id(OD *a) { return @[a[@"name"], jint(a, @"value") > 0 ? F(@"%@（%d）", a[@"name"], jint(a, @"value")) : a[@"name"]]; }) value:x[@"armor"] change:^(NSString *v) { [me put:@"armor" to:v]; }];
    if (dnd) [self toggle:@"盾牌" sub:@"护甲等级 +2" on:jbool(x, @"shield") change:^(BOOL on) { [me put:@"shield" to:Bool(on)]; [me update]; }];

    [self head:@"结果"];
    [self liveText:^{ return [me preview]; }];
    [self area:@"背景故事" value:_story hint:@"法术、专长、义体等，保存后可以在角色卡里填写。" max:20000 change:^(NSString *s) { _story = s; }];
    [self head:nil];
    [self button:@"保存角色卡" style:1 tap:^{ [me save]; }];
    [self head:nil];
    [self button:@"恢复推荐配置" style:0 tap:^{ spec.x = [me fresh:spec.x[@"class"] origin:spec.x[@"origin"]]; [me refresh]; }];
}
- (void)method:(NSString *)v {
    _method = v;
    _pool = IS(v, "roll") ? RollScores(CryptoRng) : _def[@"scores"];
    [self put:@"stats" to:[self fresh:_spec.x[@"class"] origin:_spec.x[@"origin"]][@"stats"]];
}
- (void)save {
    [self.view endEditing:YES];
    if (self.problems.count) Fail(@"%@", Join(self.problems, @"\n"));
    if ([_spec.x[@"name"] blank]) Fail(@"请填写姓名");
    OD *c = Validated(With(RpgBuild(_spec.x), @"backstory", _story, nil));
    _done = YES;
    finish(self, c);
}
@end

UIViewController *CreatePage(NSString *system) {
    if (IS(system, "coc7")) return [[CocAttrs alloc] initWithTitle:@"手动车卡"];
    if (IS(system, "custom")) return [[CardPage alloc] initBlank];
    RpgCreate *p = [[RpgCreate alloc] initWithTitle:@"手动车卡"];
    p.system = system;
    return p;
}
