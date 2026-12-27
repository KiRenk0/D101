// 角色卡：列表、AI 车卡、导入与核对、编辑
#import "Kit.h"
#import "Coc.h"
#import "Import.h"
#import "Rpg.h"
#import "RuleBook.h"
#import "Cards.h"
#import "Bag.h"
#import "BagUi.h"

#define IS(s, x) [(s) isEqual:@x]

@implementation Box
- (void)set:(NSString *)key to:(id)v { _c = With(_c, key, v, nil); }
- (OD *)rpg { return jget(_c, @"rpg"); }
- (void)setRpg:(NSString *)key to:(id)v { _c = With(_c, @"rpg", With(self.rpg, key, v, nil), nil); }
- (NSString *)system { return SystemOf(_c); }
@end

/// 通用规则能用的规则书
static NSArray *freeBooks(void) { return Where(DB.books, ^BOOL(OD *b) { NSString *s = jtext(b, @"system"); return IS(b[@"role"], "rules") && (!s || IS(s, "custom")); }); }
static NSArray *without(NSArray *a, NSUInteger i) { NSMutableArray *m = [a mutableCopy]; [m removeObjectAtIndex:i]; return m; }
static NSArray *swapped(NSArray *a, NSUInteger i, id x) { NSMutableArray *m = [a mutableCopy]; m[i] = x; return m; }

// ---------- 属性与状态 ----------

@interface StatsPage : Page
@property (nonatomic, strong) Box *box;
@end
@implementation StatsPage
- (void)build {
    Box *b = _box;
    OD *r = b.rpg;
    NSString *system = b.system;
    BOOL dnd = IS(system, "dnd5e"), cp = IS(system, "cpred"), custom = IS(system, "custom");
    [self head:@"属性"];
    if (!r) {
        for (NSString *k in Attrs()) [self number:AttrName(k) value:jint(b.c[@"attrs"], k) min:0 max:999 change:^(int n) { [b set:@"attrs" to:With(b.c[@"attrs"], k, @(n), nil)]; }].live = ^{ return HalfFifth(jint(b.c[@"attrs"], k)); };
        [self number:@"幸运" value:jint(b.c, @"luck") min:0 max:99 change:^(int n) { [b set:@"luck" to:@(n)]; }].live = ^{ return HalfFifth(jint(b.c, @"luck")); };
        [self foot:@"右侧为半值和五分之一值。"];
        [self head:@"当前状态"];
        for (NSArray *x in @[@[@"hp", @"生命", @"hpMax"], @[@"san", @"理智", @"sanMax"], @[@"mp", @"魔法", @"mpMax"]])
            [self number:x[1] value:jint(b.c, x[0]) min:0 max:999 change:^(int n) { [b set:x[0] to:@(n)]; }].live = ^{ return F(@"/ %d", jint(DerivedOf(b.c), x[2])); };
        [self liveText:^{ OD *d = DerivedOf(b.c); return F(@"移动 %d　体格 %d　伤害加值 %@", jint(d, @"mov"), jint(d, @"build"), d[@"db"]); }];
        return;
    }
    OD *stats = r[@"stats"];
    if (custom) {
        [self pairs:stats key:@"stats" name:@"属性"];
    } else {
        for (NSString *k in RpgSystemOf(system)[@"stats"]) {
            Row *x = [self number:k value:jint(stats, k) min:0 max:dnd ? 30 : 20 change:^(int n) { [b setRpg:@"stats" to:With(b.rpg[@"stats"], k, @(n), nil)]; }];
            if (dnd) x.live = ^{ return Signed(Mod(jint(b.rpg[@"stats"], k))); };
        }
        if (dnd) {
            [self foot:@"右侧为调整值。"];
            [self head:@"熟练的豁免"];
            for (NSString *k in RpgSystemOf(system)[@"stats"]) [self check:[k stringByAppendingString:@"豁免"] on:[r[@"saves"] containsObject:k] change:^(BOOL on) {
                NSArray *rest = Where(b.rpg[@"saves"], ^BOOL(NSString *s) { return ![s isEqual:k]; });
                [b setRpg:@"saves" to:on ? [rest arrayByAddingObject:k] : rest];
            }];
        }
    }
    [self head:@"状态"];
    [self number:@"当前生命" value:jint(b.c, @"hp") min:0 max:999 change:^(int n) { [b set:@"hp" to:@(n)]; }];
    [self number:@"生命上限" value:jint(DerivedOf(b.c), @"hpMax") min:1 max:999 change:^(int n) { [b set:@"hpMax" to:@(n)]; }];
    [self number:dnd ? @"护甲等级" : cp ? @"躯干护甲" : @"护甲" value:jint(r, @"armor") min:0 max:999 change:^(int n) { [b setRpg:@"armor" to:@(n)]; }];
    if (cp) {
        [self number:@"头部护甲" value:jint(r, @"headArmor") min:0 max:999 change:^(int n) { [b setRpg:@"headArmor" to:@(n)]; }];
        [self number:@"当前幸运" value:jint(b.c, @"luck") min:0 max:999 change:^(int n) { [b set:@"luck" to:@(n)]; }];
    }
    if (RpgSummary(b.c).count) [self liveText:^{ return Flow(RpgSummary(b.c)); }];
}
/// 通用规则的属性与技能：名称和数值都可以自己定
- (void)pairs:(OD *)all key:(NSString *)key name:(NSString *)name {
    Box *b = _box;
    __weak StatsPage *me = self;
    for (NSString *k in all) [self number:k value:jint(all, k) min:-999 max:999 change:^(int n) { [b setRpg:key to:With(b.rpg[key], k, @(n), nil)]; }].remove = ^{ [b setRpg:key to:With(b.rpg[key], k, nil, nil)]; [me refresh]; };
    [self button:F(@"添加%@", name) style:0 tap:^{
        Prompt(F(@"添加%@", name), nil, @"", @"添加", ^(NSString *s) {
            NSString *n = RpgCanonical(b.system, Cut(s, 40));
            if (n.length && !b.rpg[key][n]) [b setRpg:key to:With(b.rpg[key], n, @0, nil)];
            [me refresh];
        });
    }];
    if (all.count) [self foot:F(@"向左滑动可以删除%@。", name)];
}
@end

// ---------- 技能 ----------

@interface SkillsPage : StatsPage
@end
@implementation SkillsPage {
    NSArray *_names;
    NSString *_find;
}
- (void)viewDidLoad {
    Box *b = self.box;
    OD *mine = b.rpg ? b.rpg[@"skills"] : b.c[@"skills"];
    NSArray *base = b.rpg ? Each(RpgSystemOf(b.system)[@"skills"], ^id(id k) { return k; }) : AllSkills(), *own = Each(mine, ^id(id k) { return k; });
    NSArray *all = [NSOrderedSet orderedSetWithArray:[base arrayByAddingObjectsFromArray:own]].array;
    NSLocale *zh = [[NSLocale alloc] initWithLocaleIdentifier:@"zh_CN"];
    // 学过的在前，其余按拼音；编辑时顺序不变
    _names = Sorted(all, ^NSComparisonResult(NSString *x, NSString *y) {
        int p = b.rpg ? jint(mine, x) : mine[x] != nil, q = b.rpg ? jint(mine, y) : mine[y] != nil;
        return p != q ? (p > q ? NSOrderedAscending : NSOrderedDescending) : [x compare:y options:0 range:NSMakeRange(0, x.length) locale:zh];
    });
    if (!IS(b.system, "custom")) [self searchBar:@"查找技能" change:^(NSString *s) { _find = s; }];
    [super viewDidLoad];
}
- (void)addSkill:(NSString *)hint {
    Box *b = self.box;
    __weak SkillsPage *me = self;
    Prompt(IS(b.system, "dnd5e") ? @"添加其他熟练项" : @"添加专精", hint, @"", @"添加", ^(NSString *s) {
        NSString *k = b.rpg ? RpgCanonical(b.system, Cut(s, 40)) : SkillNormalize(Cut(s, 40));
        if (!k.length) return;
        [me insert:k];
        if (b.rpg) { if (!jint(b.rpg[@"skills"], k)) [me setSkill:k to:1]; }
        else if (!b.c[@"skills"][k]) [b set:@"skills" to:With(b.c[@"skills"], k, @(SkillBase(k, b.c[@"attrs"])), nil)];
        [me refresh];
    });
}
- (void)insert:(NSString *)k { if (![_names containsObject:k]) _names = [@[k] arrayByAddingObjectsFromArray:_names]; }
- (void)setSkill:(NSString *)k to:(int)v {
    Box *b = self.box;
    if (b.rpg) [b setRpg:@"skills" to:With(b.rpg[@"skills"], k, v == 0 && RpgSystemOf(b.system)[@"skills"][k] ? nil : @(v), nil)];
    else {
        int base = SkillBase(k, b.c[@"attrs"]);
        if (jintOr(b.c[@"skills"], k, base) != v) [b set:@"skills" to:With(b.c[@"skills"], k, v == base && [AllSkills() containsObject:k] ? nil : @(v), nil)];
    }
}
- (void)build {
    Box *b = self.box;
    NSString *system = b.system;
    __weak SkillsPage *me = self;
    [self head:nil];
    if (IS(system, "custom")) { [self pairs:b.rpg[@"skills"] key:@"skills" name:@"技能"]; return; }
    BOOL dnd = IS(system, "dnd5e");
    if (!_find.length) {
        [self button:dnd ? @"添加其他熟练项" : @"添加专精" style:0 tap:^{ [me addSkill:dnd ? @"如 盗贼工具" : b.rpg ? @"如 语言:日语" : @"如 技艺:摄影、外语:法语"]; }];
        [self head:nil];
    }
    OD *defs = RpgSystemOf(system)[@"skills"];
    for (NSString *k in _names) {
        if (_find.length && ![k has:_find]) continue;
        if (!b.rpg) {
            [self number:k value:jintOr(b.c[@"skills"], k, SkillBase(k, b.c[@"attrs"])) min:0 max:999 change:^(int n) { [me setSkill:k to:n]; }].live = ^{ return HalfFifth(jintOr(b.c[@"skills"], k, SkillBase(k, b.c[@"attrs"]))); };
            continue;
        }
        NSString *stat = jstr(defs[SkillGroup(k)], @"stat");
        NSString *(^total)(void) = ^{ if (!stat.length && !b.rpg[@"skills"][k]) return @""; int m = jint(RpgResolve(b.c, k, nil), @"modifier"); return dnd ? Signed(m) : F(@"= %d", m); };
        if (!dnd) { [self number:stat.length ? F(@"%@（%@）", k, stat) : k value:jint(b.rpg[@"skills"], k) min:0 max:20 change:^(int n) { [me setSkill:k to:n]; }].live = total; continue; }
        int v = Clamp(jint(b.rpg[@"skills"], k), 0, 2);
        [self value:stat.length ? F(@"%@（%@）", k, stat) : k value:F(@"%@　%@", @[@"", @"熟练", @"专精"][v], total()) tap:^{
            NSMutableArray *items = [NSMutableArray new];
            for (int i = 0; i < 3; i++) [items addObject:@[@[@"未熟练", @"熟练", @"专精"][i], ^{ [me setSkill:k to:i]; [me refresh]; }]];
            Menu(k, items, -1);
        }];
    }
    [self foot:dnd ? @"点技能可以改熟练程度。" : b.rpg ? @"填技能等级，右侧为加上属性后的数值。" : @"填成功率，右侧为半值和五分之一值。"];
}
@end

// ---------- 武器与资源 ----------

@interface ListPage : Page
@property (nonatomic, strong) Box *box;
@property (nonatomic) BOOL weapons;
@end
@interface ItemPage : Page
@property (nonatomic, strong) Box *box;
@property (nonatomic) BOOL weapons;
@property (nonatomic) NSUInteger at;
@end
static NSArray *listOf(Box *b, BOOL weapons) { return weapons ? b.c[@"weapons"] : b.rpg[@"resources"]; }
static void setList(Box *b, BOOL weapons, NSArray *a) { if (weapons) [b set:@"weapons" to:a]; else [b setRpg:@"resources" to:a]; }
static NSString *restName(NSString *r) { return IS(r, "short") ? @"短休恢复" : IS(r, "long") ? @"长休恢复" : @"不自动恢复"; }

@implementation ListPage
- (void)build {
    Box *b = _box;
    BOOL w = _weapons, dnd = IS(b.system, "dnd5e"), cp = IS(b.system, "cpred");
    __weak ListPage *me = self;
    NSArray *all = listOf(b, w);
    for (NSUInteger i = 0; i < all.count; i++) {
        OD *x = all[i];
        NSString *sub = w ? Join(Where(@[jstr(x, @"skill"), jstr(x, @"damage"), jstr(x, @"range")], ^BOOL(NSString *s) { return s.length > 0; }), @" · ") : F(@"%d / %d · %@", jint(x, @"cur"), jint(x, @"max"), restName(x[@"rest"]));
        [self link:[x[@"name"] length] ? x[@"name"] : @"（没有名称）" sub:sub tap:^{ [me open:i]; }].remove = ^{ setList(b, w, without(listOf(b, w), i)); [me refresh]; };
    }
    if (w && all.count < 30) [self button:@"添加武器" style:0 tap:^{
        setList(b, YES, [listOf(b, YES) arrayByAddingObject:WeaponFrom(!b.rpg ? Obj(@"name", @"新武器", @"damage", @"1D3+DB", nil) : Obj(@"name", @"新武器", @"skill", dnd ? @"力量" : cp ? @"手枪" : @"", @"damage", dnd ? @"1D8" : cp ? @"3D6" : @"1D6", nil))]);
        [me open:listOf(b, YES).count - 1];
    }];
    if (!w && all.count < 50) [self button:@"添加资源" style:0 tap:^{
        NSString *n = @"新资源";
        for (int i = 2; First(listOf(b, NO), ^BOOL(OD *x) { return [x[@"name"] isEqual:n]; }); i++) n = F(@"新资源 %d", i);
        setList(b, NO, [listOf(b, NO) arrayByAddingObject:Obj(@"name", n, @"cur", @1, @"max", @1, @"rest", @"long", nil)]);
        [me open:listOf(b, NO).count - 1];
    }];
    [self foot:!w ? @"法术位、法力、人性等都可以记在这里。" : !b.rpg ? @"徒手格斗按 1D3+DB 计算，不用填写。" : dnd ? @"技能栏写攻击所用的属性：力量、敏捷，或“灵巧”取较高的一项；魔法武器写“力量+1”。伤害只写骰子，属性加值会自动加上。"
        : cp ? @"技能栏写攻击所用的技能，精良武器可以写“手枪+1”。" : @"伤害写成骰子，如 1D8+2。"];
}
- (void)open:(NSUInteger)i {
    ItemPage *p = [[ItemPage alloc] initWithTitle:_weapons ? @"武器" : @"资源"];
    p.box = _box;
    p.weapons = _weapons;
    p.at = i;
    [self push:p];
}
@end
@implementation ItemPage
- (void)build {
    Box *b = _box;
    BOOL w = _weapons;
    NSUInteger i = _at;
    if (i >= listOf(b, w).count) return;
    OD *x = listOf(b, w)[i];
    __weak ItemPage *me = self;
    void (^put)(NSString *, id) = ^(NSString *k, id v) { NSArray *a = listOf(b, w); setList(b, w, swapped(a, i, With(a[i], k, v, nil))); };
    [self head:nil];
    [self field:@"名称" value:x[@"name"] hint:@"" max:w ? 60 : 40 change:^(NSString *s) { put(@"name", s); }];
    if (w) {
        [self field:IS(b.system, "dnd5e") ? @"攻击属性" : IS(b.system, "custom") ? @"技能或属性" : @"技能" value:jstr(x, @"skill") hint:@"" max:40 change:^(NSString *s) { put(@"skill", s); }];
        [self field:@"伤害" value:jstr(x, @"damage") hint:@"1D6" max:60 change:^(NSString *s) { put(@"damage", s); }];
        [self field:@"射程" value:jstr(x, @"range") hint:@"" max:30 change:^(NSString *s) { put(@"range", s); }];
    } else {
        [self number:@"当前" value:jint(x, @"cur") min:0 max:9999 change:^(int n) { put(@"cur", @(n)); }];
        [self number:@"上限" value:jint(x, @"max") min:0 max:9999 change:^(int n) { put(@"max", @(n)); }];
        [self pick:@"恢复" options:Each(@[@"none", @"short", @"long"], ^id(NSString *r) { return @[r, restName(r)]; }) value:x[@"rest"] change:^(NSString *v) { put(@"rest", v); }];
    }
    [self head:nil];
    [self button:w ? @"删除这件武器" : @"删除这项资源" style:2 tap:^{ setList(b, w, without(listOf(b, w), i)); me.at = NSNotFound; [me.navigationController popViewControllerAnimated:YES]; }];
}
@end

// ---------- 编辑与核对 ----------

@implementation CardPage {
    Box *_box;
    OD *_saved, *_import;
    NSArray *_notes;
    NSString *_book;
    BOOL _new, _blank, _more;
}
- (id)initWithCard:(NSDictionary *)c {
    if (!(self = [super initWithTitle:c[@"name"]])) return nil;
    _box = [Box new];
    _box.c = _saved = Copy(c);
    _book = @"";
    __weak CardPage *me = self;
    self.leaving = ^{ return [me question]; };
    self.navigationItem.rightBarButtonItem = BarButton(@"存储", YES, ^{ [me save]; });
    return self;
}
- (id)initReview:(NSDictionary *)c notes:(NSArray *)notes import:(NSDictionary *)file {
    if (!(self = [self initWithCard:c])) return nil;
    self.title = @"核对角色卡";
    _notes = notes;
    _import = file ? Copy(file) : nil;
    _new = YES;
    return self;
}
- (id)initBlank {
    if (!(self = [self initReview:RpgBlank(@"custom", nil) notes:@[@"通用规则没有固定的车卡步骤，请按你们的规则填写属性、技能和生命"] import:nil])) return nil;
    self.title = @"手动车卡";
    _blank = YES;
    return self;
}
- (BOOL)dirty { return ![_box.c isEqual:_saved]; }
- (NSString *)question { return _new ? (_blank && !self.dirty ? nil : @"这张卡还没有保存，离开后需要重新导入或生成。") : self.dirty ? @"放弃未保存的修改？" : nil; }
- (OD *)result {
    [self.view endEditing:YES];
    OD *c = _box.c;
    NSString *name = [c[@"name"] trimmed];
    if (!name.length) Fail(@"请填写姓名");
    if (jget(c, @"rpg") && jint(c, @"hp") > jint(DerivedOf(c), @"hpMax")) Fail(@"当前生命不能超过上限");
    return Validated(With(c, @"name", name, nil));
}
- (void)save {
    OD *c = [self result];
    [DB saveCharacter:c];
    _box.c = _saved = c;
    Say(_new ? @"角色卡已保存" : @"已保存");
    if (_new) { _new = NO; [self.navigationController popViewControllerAnimated:YES]; return; }
    self.title = c[@"name"];
    [self refresh];
}
- (void)put:(NSDictionary *)c notes:(NSArray *)notes {
    _box.c = _saved = Copy(c);
    _notes = notes;
    [self refresh];
}
/// 按指定规则解读导入的文件
static OD *interpret(NSDictionary *file, NSString *system) {
    if (!IS(system, "coc7")) { OD *x = RpgFromImport(system, file); return Obj(@"card", x[@"character"], @"notes", x[@"warnings"], @"needsAi", x[@"needsAi"], nil); }
    return Obj(@"card", DraftToCharacter(file[@"draft"]), @"notes", DraftReview(file[@"draft"]), @"needsAi", file[@"needsAi"], nil);
}
UIViewController *ReviewPage(NSDictionary *file) {
    OD *x = interpret(file, RpgGuess(file[@"text"]));
    return [[CardPage alloc] initReview:x[@"card"] notes:x[@"notes"] import:file];
}

- (void)build {
    Box *b = _box;
    OD *c = b.c, *r = b.rpg;
    NSString *system = b.system;
    BOOL dnd = IS(system, "dnd5e"), cp = IS(system, "cpred");
    OD *def = r ? RpgSystemOf(system) : nil;
    __weak CardPage *me = self;
    OnText (^text)(NSString *) = ^OnText (NSString *k) { return ^(NSString *s) { [b set:k to:s]; }; };

    if (_blank) {
        [self head:@"规则"];
        [self segments:SystemOptions(AllSystems()) value:system change:^(NSString *v) { SetLastSystem(v); if (!IS(v, "custom")) [me replace:CreatePage(v)]; }];
        NSArray *books = Where(freeBooks(), ^BOOL(OD *x) { return jget(x, @"sheet") != nil; });
        if (books.count) {
            [self pick:@"按规则书建卡" options:[@[@[@"", @"不使用"]] arrayByAddingObjectsFromArray:Each(books, ^id(OD *x) { return @[x[@"id"], x[@"title"]]; })] value:_book change:^(NSString *v) { [me useBook:v from:books]; }];
            [self foot:@"属性、技能、资源和生命会按书里的要点填好，再自行调整。"];
        }
    }
    if (_notes.count) {
        [self head:@"请留意"];
        [self text:Join(Each(_notes, ^id(NSString *s) { return [@"· " stringByAppendingString:s]; }), @"\n")];
    }
    if (_import) [self source];

    [self head:nil];
    [self link:[c[@"name"] length] ? c[@"name"] : @"未命名" sub:F(@"%@\n%@", SystemLabel(system), Subtitle(c)) image:Face(c, 64) tap:^{
        NSMutableArray *items = [@[@[@"从相册选头像", ^{ PickPhoto(me, ^(UIImage *i) { [b set:@"avatar" to:MakeAvatar(i)]; [me refresh]; }); }]] mutableCopy];
        if (jtext(b.c, @"avatar")) [items addObject:@[@"移除头像", ^{ [b set:@"avatar" to:nil]; [me refresh]; }]];
        Menu(nil, items, -1);
    }];
    [self head:@"基本信息"];
    [self field:@"姓名" value:c[@"name"] hint:@"必填" max:60 change:text(@"name")];
    [self field:r ? def[@"className"] : @"职业" value:jstr(c, @"occupation") hint:@"" max:60 change:text(@"occupation")];
    if (r) {
        [self field:def[@"originName"] value:jstr(r, @"origin") hint:@"" max:60 change:^(NSString *s) { [b setRpg:@"origin" to:s]; }];
        [self number:def[@"levelName"] value:jint(r, @"level") min:0 max:99 change:^(int n) { [b setRpg:@"level" to:@(n)]; }];
    }
    [self number:@"年龄" value:jint(c, @"age") min:1 max:999 change:^(int n) { [b set:@"age" to:@(n)]; }];
    [self field:@"性别" value:jstr(c, @"gender") hint:@"" max:20 change:text(@"gender")];
    if (_more || r) [self field:@"玩家" value:jstr(c, @"playerName") hint:@"" max:60 change:text(@"playerName")];
    if (_more && !r) {
        [self field:@"住地" value:jstr(c, @"residence") hint:@"" max:100 change:text(@"residence")];
        [self field:@"故乡" value:jstr(c, @"birthplace") hint:@"" max:100 change:text(@"birthplace")];
        [self field:@"时代" value:jstr(c, @"era") hint:@"1920s" max:30 change:text(@"era")];
    } else if (!r) [self button:@"更多信息" style:0 tap:^{ [me showMore]; }];
    if (dnd) [self button:@"升一级" style:0 tap:^{
        [me.view endEditing:YES];
        OD *x = RpgLevelUp(b.c);
        b.c = x[@"card"];
        [me refresh];
        Tell(@"已升级", x[@"note"]);
    }];

    [self head:@"数值"];
    Page *(^sub)(Class, NSString *) = ^(Class k, NSString *title) { Page *p = [[k alloc] initWithTitle:title]; [(StatsPage *)p setBox:b]; return p; };
    NSString *brief = r ? Flow(Each(r[@"stats"], ^id(NSString *k) { return F(@"%@ %d", k, jint(r[@"stats"], k)); })) : Flow(Each(Attrs(), ^id(NSString *k) { return F(@"%@ %d", AttrName(k), jint(c[@"attrs"], k)); }));
    [self link:@"属性与状态" sub:brief.length ? brief : @"还没有填写" tap:^{ [me push:sub([StatsPage class], @"属性与状态")]; }];
    OD *skills = r ? r[@"skills"] : c[@"skills"];
    NSArray *top = Take(Sorted(Each(skills, ^id(NSString *k) { return @[k, @(jint(skills, k))]; }), ^NSComparisonResult(id x, id y) { return [y[1] compare:x[1]]; }), 5);
    [self link:@"技能" sub:top.count ? Flow([Each(top, ^id(NSArray *x) { return dnd ? x[0] : F(@"%@ %@", x[0], x[1]); }) arrayByAddingObjectsFromArray:skills.count > 5 ? @[F(@"等 %d 项", (int)skills.count)] : @[]]) : @"还没有填写" tap:^{ [me push:sub([SkillsPage class], @"技能")]; }];
    NSArray *arms = c[@"weapons"];
    [self link:@"武器" sub:arms.count ? Join(Each(arms, ^id(OD *w) { return w[@"name"]; }), @"、") : @"没有武器" tap:^{ ListPage *p = (ListPage *)sub([ListPage class], @"武器"); p.weapons = YES; [me push:p]; }];
    if (r) [self link:@"资源" sub:[r[@"resources"] count] ? Flow(Each(r[@"resources"], ^id(OD *x) { return F(@"%@ %d/%d", x[@"name"], jint(x, @"cur"), jint(x, @"max")); })) : @"没有资源" tap:^{ [me push:sub([ListPage class], @"资源")]; }];

    [self head:@"物品与背景"];
    if (r) [self area:dnd ? @"能力、专长与法术" : cp ? @"义体、装备与人脉" : @"能力与特性" value:jstr(r, @"features") hint:@"AI 主持时会读到这里，写清效果会更准确。" max:20000 change:^(NSString *s) { [b setRpg:@"features" to:s]; }];
    NSString *items = BagDescribe(c);
    [self link:@"背包" sub:items.length ? Cut(items, 100) : @"添加物品、整理容器或设置负重" tap:^{ [me push:CardBagPage(b)]; }];
    [self area:@"随身物品" value:Join(c[@"items"], @"\n") hint:@"每行一件，可写“绷带×3”。同名物品保留说明和重量。" max:20000 change:^(NSString *s) {
        NSArray *lines = Lines(s);
        if (![lines isEqual:b.c[@"items"]]) b.c = BagPatch(b.c, @{@"items":lines});
    }];
    [self field:@"现金与资产" value:jstr(c, @"cash") hint:@"" max:200 change:text(@"cash")];
    [self area:@"背景故事" value:jstr(c, @"backstory") hint:@"" max:20000 change:text(@"backstory")];

    if (_new) return;
    [self head:nil];
    [self button:@"复制一张" style:0 tap:^{
        OD *x = [me result];
        [DB saveCharacter:With(x, @"id", NewId(), @"name", Cut([x[@"name"] stringByAppendingString:@"（副本）"], 60), nil)];
        Say(@"已复制");
    }];
    [self head:nil];
    [self button:@"删除角色卡" style:2 tap:^{
        Confirm(F(@"删除“%@”？", b.c[@"name"]), @"已经开局的存档不受影响。", @"删除", YES, ^{
            [DB deleteCharacter:b.c[@"id"]];
            [me.navigationController popViewControllerAnimated:YES];
        });
    }];
}
- (void)showMore { _more = YES; [self refresh]; }
- (void)useBook:(NSString *)key from:(NSArray *)books {
    __weak CardPage *me = self;
    void (^go)(void) = ^{
        OD *x = First(books, ^BOOL(OD *y) { return [y[@"id"] isEqual:key]; });
        [me chosen:key];
        [me put:x ? RuleSheetNewCard(x[@"sheet"], nil) : RpgBlank(@"custom", nil) notes:nil];
    };
    if (self.dirty) Confirm(@"换一本规则书？", @"已经填写的内容会被清空。", @"清空并更换", YES, go);
    else go();
}
- (void)chosen:(NSString *)key { _book = key; }

- (void)source {
    OD *file = _import, *d = file[@"draft"];
    NSString *system = _box.system;
    __weak CardPage *me = self;
    [self head:@"来源"];
    [self segments:SystemOptions(AllSystems()) value:system change:^(NSString *v) { OD *x = interpret(file, v); [me put:x[@"card"] notes:x[@"notes"]]; }];
    __block OD *made;
    if (IS(d[@"source"], "tavern")) [self button:@"AI 补全数值" style:1 tap:^{
        Work(@"AI 正在补全…", YES, ^(Job *j) {
            OD *keep = d;
            made = AiCreateCard(Asking(@"kp", j), Obj(@"concept", Cut(file[@"text"], 6000), @"keep", keep, @"system", system, nil), nil, ^(NSString *s) { WorkText(F(@"正在%@…", s)); });
        }, ^{ [me put:made[@"character"] notes:made[@"notes"]]; });
    }];
    else [self button:@"用 AI 重新整理" style:jbool(interpret(file, system), @"needsAi") ? 1 : 0 tap:^{
        Work(@"AI 正在整理…", YES, ^(Job *j) {
            if (IS(system, "coc7")) { OD *x = AiExtractCard(Asking(@"kp", j), file[@"text"], d[@"source"]); made = Obj(@"character", DraftToCharacter(x), @"warnings", DraftReview(x), nil); }
            else made = AiExtractRpgCard(Asking(@"kp", j), system, file[@"text"], d[@"source"]);
        }, ^{ [me put:made[@"character"] notes:made[@"warnings"]]; });
    }];
    NSArray *lore = file[@"lore"];
    if (lore.count) [self button:F(@"保存内嵌世界书（%d 条）", (int)lore.count) style:0 tap:^{
        [DB saveBook:BookFrom(Obj(@"id", NewId(), @"role", @"story", @"kind", @"lorebook", @"title", F(@"%@的世界书", jtext(d, @"name") ?: @"角色"), @"entries", lore, @"createdAt", @(NowMs()), nil))];
        Say(@"已存入故事书");
    }];
    [self link:@"查看读取到的原文" sub:nil tap:^{ [me push:[[ReadPage alloc] initWithTitle:@"原文" text:Cut(file[@"text"], 20000)]]; }];
    [self foot:@"这张卡用的规则识别错了可以在这里改，会重新读取原文。"];
}
@end

// ---------- AI 车卡 ----------

@interface AiCard : Page
@end
@implementation AiCard {
    NSString *_system, *_concept, *_era, *_book;
    int _level;
}
- (void)viewDidLoad {
    _system = LastSystem();
    _concept = _book = @"";
    _era = @"1920s";
    _level = IS(_system, "cpred") ? 4 : 1;
    [super viewDidLoad];
}
- (void)build {
    __weak AiCard *me = self;
    BOOL custom = IS(_system, "custom"), coc = IS(_system, "coc7");
    NSArray *books = custom ? freeBooks() : nil;
    [self head:@"规则"];
    [self segments:SystemOptions(AllSystems()) value:_system change:^(NSString *v) { _system = v; SetLastSystem(v); _level = IS(v, "cpred") ? 4 : 1; }];
    [self head:nil];
    [self area:@"你想要什么样的角色" value:_concept hint:@"例如：战后归来、嗜酒但枪法很准的前军医。一句话就够，也可以留空让它自由发挥。" max:6000 change:^(NSString *s) { _concept = s; }];
    if (coc) [self field:@"时代" value:_era hint:@"1920s" max:30 change:^(NSString *s) { _era = s; }];
    else if (!custom) [self number:RpgSystemOf(_system)[@"levelName"] value:_level min:1 max:IS(_system, "dnd5e") ? 20 : 10 change:^(int n) { _level = n; }];
    else if (books.count) [self pick:@"规则书" options:[@[@[@"", @"不使用"]] arrayByAddingObjectsFromArray:Each(books, ^id(OD *b) { return @[b[@"id"], b[@"title"]]; })] value:_book change:^(NSString *v) { _book = v; }];
    [self foot:coc ? @"属性由程序掷骰，技能点由程序核对，AI 只负责构思和分配。" : !custom ? @"AI 负责构思和分配，点数、生命和护甲由程序核对与计算。"
        : books.count ? @"选一本规则书，或在设想里写明：有哪些属性和技能、数值范围、检定用什么骰子。" : @"请在设想里写明规则：有哪些属性和技能、数值范围、检定用什么骰子。也可以先到资料库导入规则书。"];
    [self head:nil];
    [self button:@"开始车卡" style:1 tap:^{
        [me.view endEditing:YES];
        OD *options = Obj(@"concept", _concept, @"era", _era, @"system", _system, @"level", @(_level), @"rules", First(books, ^BOOL(OD *b) { return [b[@"id"] isEqual:_book]; }), nil);
        __block OD *r;
        Work(@"正在车卡…", YES, ^(Job *j) { r = AiCreateCard(Asking(@"kp", j), options, nil, ^(NSString *s) { WorkText(F(@"正在%@…", s)); }); },
            ^{ [me replace:[[CardPage alloc] initReview:r[@"character"] notes:r[@"notes"] import:nil]]; });
    }];
}
@end

// ---------- 列表 ----------

@interface Cards : Page
@end
@implementation Cards { NSString *_filter; }
- (void)import:(NSString *)name data:(NSData *)d { ImportFile(name, d, @"card", self.navigationController); }
- (void)build {
    __weak Cards *me = self;
    NSArray *all = DB.characters;
    NSArray *kinds = Where(AllSystems(), ^BOOL(NSString *s) { return First(all, ^BOOL(OD *c) { return [SystemOf(c) isEqual:s]; }) != nil; });
    if (![kinds containsObject:_filter ?: @""]) _filter = @"";
    [self buttons:@[@[@"AI 车卡", @1, ^{ [me push:[[AiCard alloc] initWithTitle:@"AI 车卡"]]; }], @[@"手动", @0, ^{ [me push:CreatePage(LastSystem())]; }], @[@"导入", @0, ^{
        Menu(@"可导入 Excel 半自动卡、.st 文字、酒馆卡（PNG / JSON）、Word 和文字版 PDF", @[
            @[@"从文件", ^{ [me push:FilesPage(^(NSString *n, NSData *d) { [me import:n data:d]; })]; }],
            @[@"粘贴文字", ^{ [me push:[[TextPage alloc] initWithTitle:@"粘贴文字" text:@"" hint:@"把 .st 指令或任意格式的角色卡文字粘贴到这里，点“完成”。" max:200000 done:^(NSString *s) {
                if (!s.blank) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [me import:@"粘贴的文字.txt" data:[s dataUsingEncoding:NSUTF8StringEncoding]]; });
            }]]; }],
        ], -1);
    }]]];
    if (!all.count) { [self head:nil]; [self empty:@"还没有角色卡。导入一张，或让 AI 按你的设想车一张。"]; return; }
    if (kinds.count > 1) { [self head:nil]; [self segments:[@[@[@"", @"全部"]] arrayByAddingObjectsFromArray:SystemOptions(kinds)] value:_filter change:^(NSString *v) { _filter = v; }]; }
    [self head:nil];
    for (OD *c in all) {
        NSString *system = SystemOf(c);
        if (_filter.length && ![system isEqual:_filter]) continue;
        [self link:c[@"name"] sub:kinds.count > 1 ? F(@"%@ · %@", SystemShort(system), Subtitle(c)) : Subtitle(c) image:Face(c, 44) tap:^{ [me push:[[CardPage alloc] initWithCard:c]]; }].remove = ^{
            Confirm(F(@"删除“%@”？", c[@"name"]), @"已经开局的存档不受影响。", @"删除", YES, ^{ [DB deleteCharacter:c[@"id"]]; });
        };
    }
}
@end
UIViewController *CardsPage(void) { Cards *c = [[Cards alloc] initWithTitle:@"角色卡"]; c.stored = YES; return c; }
