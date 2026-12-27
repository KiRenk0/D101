// 跑团时的资料页：角色、线索、主持工具、模组与规则、助理、结团
#import "Play.h"
#import "Bag.h"
#import "BagUi.h"
#import "Coc.h"
#import "Fight.h"
#import "Prompts.h"
#import "Rpg.h"

#define IS(s, x) [(s) isEqual:@x]

@implementation Panel
- (id)initWithTitle:(NSString *)title room:(PlayRoom *)room {
    if (!(self = [super initWithTitle:title])) return nil;
    _room = room;
    return self;
}
- (void)tableChanged:(BOOL)logChanged { if (logChanged) [self refill]; }
@end

// ---------- 角色 ----------

/// 通用规则主动检定前选骰子
@interface FreeCheck : Page
@property (nonatomic, copy) NSString *dice;
@property (nonatomic) BOOL low;
@property (nonatomic, copy) void (^go)(OD *extra);
@end
@implementation FreeCheck
- (void)build {
    __weak FreeCheck *me = self;
    [self head:nil];
    [self field:@"检定骰" value:_dice hint:@"1D20" max:40 change:^(NSString *s) { me.dice = s; }];
    [self segments:@[@[@"0", @"掷高"], @[@"1", @"掷低于数值"]] value:_low ? @"1" : @"0" change:^(NSString *v) { me.low = IS(v, "1"); }];
    [self foot:@"通常由 KP 要求检定，主动检定的结果 KP 也会看到。"];
    [self head:nil];
    [self button:@"发起检定" style:1 tap:^{
        [me.view endEditing:YES];
        DiceRange(me.dice);
        me.go(Obj(@"dice", me.dice, @"low", Bool(me.low), nil));
    }];
}
@end

@interface Sheet : Panel
@property (nonatomic, copy) NSString *seat;
@end
@implementation Sheet { NSString *_find; }
- (void)viewDidLoad {
    [self searchBar:@"查找技能" change:^(NSString *s) { _find = s; }];
    [super viewDidLoad];
}
- (void)tableChanged:(BOOL)logChanged { [self refill]; }
/// 装弹的武器显示剩余发数
- (NSString *)ammo:(OD *)w status:(OD *)st {
    int max = WeaponInt(jstr(w, @"ammo"), 0);
    return max > 0 ? F(@"弹药 %d/%d", jintOr(jmap(st, @"ammo"), w[@"name"], max), max) : @"";
}
- (void)go:(NSString *)seat skill:(NSString *)skill extra:(OD *)x {
    PlayRoom *room = self.room;
    Table *t = room.t;
    [room talk];
    [room run:^{ [t check:seat skill:skill extra:x]; } done:nil];
}
/// 主动检定前的选择：D&D 选优势劣势，赛博朋克选花费幸运，通用规则选骰子
- (void)roll:(OD *)seat skill:(NSString *)skill {
    static NSString *const why = @"通常由 KP 要求检定，主动检定的结果 KP 也会看到。";
    __weak Sheet *me = self;
    [self.view endEditing:YES];
    NSString *system = SystemOf(seat[@"character"]), *key = seat[@"id"];
    int left = jint(self.room.t.view.state.status[key], @"luck");
    if (IS(system, "dnd5e")) {
        Menu(F(@"%@检定\n%@", skill, why), Each(@[@[@"普通", @0], @[@"优势", @1], @[@"劣势", @-1]], ^id(NSArray *o) { return @[o[0], ^{ [me go:key skill:skill extra:Obj(@"advantage", o[1], nil)]; }]; }), -1);
    } else if (IS(system, "cpred") && left > 0) {
        Prompt(F(@"%@检定", skill), F(@"花费幸运（剩余 %d），不花就填 0。", left), @"0", @"发起检定", ^(NSString *s) {
            if (![s.trimmed matches:@"[0-9]{0,2}"] || s.intValue > MIN(10, left)) Fail(@"幸运只能花费 0–%d 点", MIN(10, left));
            [me go:key skill:skill extra:Obj(@"luck", @(s.intValue), nil)];
        });
    } else if (IS(system, "custom")) {
        OD *def = self.room.t.defaultCheck;
        FreeCheck *p = [[FreeCheck alloc] initWithTitle:F(@"%@检定", skill)];
        p.dice = jtext(def, @"dice") ?: @"1D20";
        p.low = jbool(def, @"low");
        p.go = ^(OD *x) { [me go:key skill:skill extra:x]; };
        [self push:p];
    } else Confirm(F(@"为%@进行%@检定？", SeatName(seat), skill), why, @"发起检定", NO, ^{ [me go:key skill:skill extra:nil]; });
}
- (void)build {
    __weak Sheet *me = self;
    PlayRoom *room = self.room;
    Table *t = room.t;
    GameState *state = t.view.state;
    NSArray *mine = t.mine, *all = Where(state.seats, ^BOOL(OD *s) { return jget(s, @"character") && (t.isKp || [mine containsObject:s[@"id"]]); });
    OD *seat = First(all, ^BOOL(OD *s) { return [s[@"id"] isEqual:_seat]; }) ?: (all.count ? all[0] : nil);
    if (!seat) { [self empty:@"没有可以查看的角色卡。"]; return; }
    OD *c = seat[@"character"], *st = state.status[seat[@"id"]], *r = jget(c, @"rpg"), *d = DerivedOf(c);
    NSString *system = SystemOf(c), *flags = Join(StatusFlags(st), @"、"), *key = seat[@"id"];
    BOOL dnd = IS(system, "dnd5e"), cp = IS(system, "cpred");
    if (!_find.length) {
        if (all.count > 1) { [self head:nil]; [self pick:@"角色" options:Each(all, ^id(OD *s) { return @[s[@"id"], SeatName(s)]; }) value:key change:^(NSString *v) { me.seat = v; }]; }
        [self head:nil];
        [self link:c[@"name"] sub:r ? Subtitle(c) : Join(Where(@[jstr(c, @"occupation"), F(@"%d 岁", jint(c, @"age"))], ^BOOL(NSString *s) { return s.length > 0; }), @" · ") image:Face(c, 52) tap:nil];
        HostTable *host = room.host;
        if (host && t.isKp && IS(seat[@"control"], "ai")) [self button:F(@"让%@行动", SeatName(seat)) style:1 tap:^{
            if (host.busy) Fail(@"上一轮还在进行中");
            [me.room talk];
            [me.room run:^{ [host mateTurn:key]; } done:nil];
        }];

        [self head:nil];
        NSMutableArray *cells = [NSMutableArray new];
        void (^cell)(NSString *, NSString *, NSString *, BOOL) = ^(NSString *label, NSString *value, NSString *foot, BOOL roll) {
            [cells addObject:Obj(@"label", label, @"value", value, @"foot", foot ?: @"", @"tap", roll ? [^{ [me roll:seat skill:label]; } copy] : nil, nil)];
        };
        if (!r) {
            cell(@"生命", F(@"%d", jint(st, @"hp")), F(@"/ %d", jint(d, @"hpMax")), NO);
            cell(@"理智", F(@"%d", jint(st, @"san")), F(@"/ %d", SanMax(c)), NO);
            cell(@"魔法", F(@"%d", jint(st, @"mp")), F(@"/ %d", jint(d, @"mpMax")), NO);
            cell(@"幸运", F(@"%d", jint(st, @"luck")), @"检定", YES);
            for (NSString *k in Attrs()) cell(AttrName(k), F(@"%d", jint(c[@"attrs"], k)), HalfFifth(jint(c[@"attrs"], k)), YES);
        } else {
            OD *now = jmap(st, @"rpg");
            int temp = jint(now, @"tempHp");
            cell(@"生命", F(@"%d", jint(st, @"hp")), F(@"/ %d%@", jint(d, @"hpMax"), temp > 0 ? F(@" +%d", temp) : @""), NO);
            if (cp) {
                cell(@"躯干护甲", F(@"%d", ArmorOf(c, st, NO)), F(@"/ %d", jint(r, @"armor")), NO);
                cell(@"头部护甲", F(@"%d", ArmorOf(c, st, YES)), F(@"/ %d", jint(r, @"headArmor")), NO);
            } else if (dnd || jint(r, @"armor")) cell(dnd ? @"护甲等级" : @"护甲", F(@"%d", jint(r, @"armor")), nil, NO);
            for (NSString *k in r[@"stats"]) {
                int v = jint(r[@"stats"], k);
                // 幸运会花掉，显示剩余
                if (cp && IS(k, "幸运")) cell(k, F(@"%d", jint(st, @"luck")), F(@"/ %d", v), NO);
                else cell(k, F(@"%d", v), dnd ? Signed(Mod(v)) : cp ? @"检定" : nil, YES);
            }
        }
        [self grid:cells columns:4];
        [self foot:r ? Flow(Where(RpgSummary(c), ^BOOL(NSString *s) { return ![s hasPrefix:@"护甲"]; })) : F(@"移动 %d　体格 %d　伤害加值 %@", jint(d, @"mov"), jint(d, @"build"), d[@"db"])];
        [self foot:flags];
        NSArray *res = r[@"resources"];
        if (res.count) {
            [self head:@"资源"];
            OD *now = jmap(jget(st, @"rpg"), @"resources");
            for (OD *x in res) [self value:x[@"name"] value:F(@"%d / %d", jintOr(now, x[@"name"], jint(x, @"cur")), jint(x, @"max")) tap:nil];
        }
        if (IS(st[@"life"], "dying") && (dnd || cp) && host && t.isKp) {
            [self head:nil];
            [self button:@"死亡豁免" style:2 tap:^{ [me.room talk]; [me.room run:^{ [host.session act:@"death_save" args:Obj(@"character", key, nil)]; } done:nil]; }];
        }
    }

    [self head:@"技能"];
    NSArray *ticked = jstrs(st, @"ticked");
    if (!r) {
        NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSetWithArray:Each(c[@"skills"], ^id(id k) { return k; })];
        [names addObjectsFromArray:Each(jmap(st, @"skills"), ^id(id k) { return k; })];
        if (_find.length) [names addObjectsFromArray:AllSkills()];
        NSArray *list = Each(names, ^id(NSString *k) { return !_find.length || [k has:_find] ? @[k, @(jint(ResolveValue(c, k, st), @"value"))] : nil; });
        list = [list sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) { return [b[1] compare:a[1]]; }];
        for (NSArray *x in list) [self value:[ticked containsObject:x[0]] ? [x[0] stringByAppendingString:@" ✓"] : x[0] value:F(@"%@　%@", x[1], HalfFifth([x[1] intValue])) tap:^{ [me roll:seat skill:x[0]]; }];
        [self foot:@"点技能可以检定。未列出的技能按初始值计算，搜索可以找到全部技能。✓ 表示本局成功用过，结团时可以成长。"];
    } else {
        OD *def = RpgSystemOf(system);
        NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSetWithArray:Each(r[@"skills"], ^id(id k) { return k; })];
        if (dnd || _find.length) [names addObjectsFromArray:Each(def[@"skills"], ^id(id k) { return k; })];
        if (dnd) [names addObjectsFromArray:Each(def[@"stats"], ^id(NSString *k) { return [k stringByAppendingString:@"豁免"]; })];
        NSArray *list = Each(names, ^id(NSString *k) { return !_find.length || [k has:_find] ? RpgResolve(c, k, st) : nil; });
        list = [list sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) {
            BOOL x = [a[@"name"] hasSuffix:@"豁免"], y = [b[@"name"] hasSuffix:@"豁免"];
            return x != y ? (x ? NSOrderedDescending : NSOrderedAscending) : [b[@"modifier"] compare:a[@"modifier"]];
        }];
        for (OD *x in list) [self value:x[@"name"] value:dnd ? Signed(jint(x, @"modifier")) : F(@"%d", jint(x, @"modifier")) tap:^{ [me roll:seat skill:x[@"name"]]; }];
        [self foot:cp ? @"点技能或属性可以检定。数值为属性加技能等级，没列出的技能等级为 0，可以搜索。" : @"点技能或属性可以检定。"];
    }
    if (_find.length) return;
    NSArray *arms = c[@"weapons"];
    if (arms.count) {
        [self head:@"武器"];
        for (OD *w in arms) [self link:w[@"name"] sub:Join(Where(r ? @[WeaponLine(c, w), jstr(w, @"range")] : @[jstr(w, @"skill"), jstr(w, @"damage"), jstr(w, @"range"), [self ammo:w status:st]], ^BOOL(NSString *s) { return s.length > 0; }), @" · ") tap:nil];
    }
    [self head:@"物品"];
    [self link:@"打开背包" sub:[jarr(st, @"items") count] ? Cut(Join(st[@"items"], @"、"), 120) : @"没有随身物品" tap:^{ [me push:BagPage(room, key)]; }];
    if (jtext(r, @"features")) { [self head:@"能力与特性"]; [self text:Cut(r[@"features"], 4000)]; }
    if (jtext(c, @"backstory")) { [self head:@"背景"]; [self text:Cut(c[@"backstory"], 4000)]; }
}
@end
UIViewController *SheetPage(PlayRoom *room, NSString *seat) { Sheet *s = [[Sheet alloc] initWithTitle:@"角色" room:room]; s.seat = seat ?: @""; return s; }

// ---------- 线索 ----------

@interface Clues : Panel
@end
@implementation Clues
- (void)build {
    Table *t = self.room.t;
    NSArray *all = t.view.state.clues;
    BOOL shared = !t.isKp && t.mine.count > 1;
    __weak Clues *me = self;
    NSArray *papers = t.view.state.handouts;
    if (!all.count && !papers.count) [self empty:@"还没有发现线索。"];
    if (papers.count) [self head:@"手书"];
    for (OD *h in papers.reverseObjectEnumerator) {
        BOOL secret = shared && [jget(h, @"vis") isKindOfClass:[NSDictionary class]];
        [self link:secret ? @"私人手书" : h[@"title"] sub:secret ? @"请在对话中由本人查看" : jstr(h, @"caption") tap:secret ? nil : ^{ [me push:HandoutPage(h)]; }];
    }
    for (OD *c in all.reverseObjectEnumerator) {
        id vis = jget(c, @"vis");
        BOOL open = !vis || IS(vis, "public");
        [self head:shared && !open ? @"私人线索" : c[@"title"]];
        if (shared && !open) [self text:@"这是私人线索，请在对话中由本人查看。"]; else [self story:jtext(c, @"text") ?: @"（没有内容）"];
        if (t.isKp && !open) [self foot:@"并非所有人可见"];
    }
}
@end
UIViewController *CluesPage(PlayRoom *room) { return [[Clues alloc] initWithTitle:@"线索" room:room]; }

// ---------- 主持工具 ----------

// 各规则的主持表单，字段名与 AI 使用的工具参数一致
// 每个字段：{key, label, kind, def, hint, options, need}
static OD *field(NSString *key, NSString *label, NSString *kind, NSString *def, BOOL need, NSString *hint) { return Obj(@"key", key, @"label", label, @"kind", kind, @"def", def ?: @"", @"need", Bool(need), @"hint", hint, nil); }
#define TEXT(k, l, d, n) field(k, l, @"text", d, n, nil)
#define NUM(k, l, d, n, h) field(k, l, @"num", d, n, h)
#define FLAG(k, l, on) field(k, l, @"bool", on ? @"1" : @"", NO, nil)
#define LIST(k, l) field(k, l, @"list", nil, NO, @"多项用逗号分隔")
static OD *choose(NSString *key, NSString *label, NSArray *options) { return With(field(key, label, @"select", options[0][0], NO, nil), @"options", options, nil); }
static OD *form(NSString *name, NSString *label, NSString *go, NSArray *fields) { return Obj(@"name", name, @"label", label, @"go", go, @"fields", fields, nil); }

static NSArray *formsFor(NSString *system, OD *sheet) {
    OD *why = TEXT(@"reason", @"原因（玩家可见）", nil, NO), *npc = TEXT(@"npc", @"对手", nil, YES), *hidden = FLAG(@"hidden", @"暗骰，只有我知道结果", NO), *secret = FLAG(@"hidden", @"暗骰", YES);
    OD *roll = form(@"roll_dice", @"掷骰", @"掷骰", @[TEXT(@"expr", @"骰子", @"1D100", YES), TEXT(@"label", @"说明", @"KP 掷骰", NO), secret]);
    OD *clue = form(@"give_clue", @"线索", @"发放线索", @[TEXT(@"title", @"标题", nil, YES), field(@"text", @"内容", @"area", nil, YES, nil), field(@"to", @"给谁", @"to", nil, NO, nil)]);
    OD *scene = form(@"set_scene", @"场景", @"切换场景", @[TEXT(@"title", @"地点", nil, YES), TEXT(@"time", @"时间", nil, NO), field(@"description", @"描述（玩家可见）", @"area", nil, NO, nil)]);
    if (IS(system, "coc7")) {
        OD *who = field(@"investigator", @"调查员", @"seat", nil, NO, nil);
        OD *hard = choose(@"difficulty", @"难度", @[@[@"regular", @"普通"], @[@"hard", @"困难"], @[@"extreme", @"极难"]]);
        OD *bonus = choose(@"bonus", @"奖惩骰", @[@[@"0", @"无"], @[@"1", @"奖励 1"], @[@"2", @"奖励 2"], @[@"-1", @"惩罚 1"], @[@"-2", @"惩罚 2"]]);
        return @[
            form(@"request_check", @"检定", @"要求检定", @[who, TEXT(@"skill", @"技能或属性", @"侦查", YES), hard, bonus, why, hidden]),
            form(@"san_check", @"理智", @"理智检定", @[who, TEXT(@"loss", @"损失（成功/失败）", @"0/1D3", YES), why]),
            form(@"apply_damage", @"伤害", @"造成伤害", @[who, TEXT(@"damage", @"伤害", @"1D6", YES), NUM(@"armor", @"护甲", @"0", NO, nil), why]),
            form(@"attack", @"调查员攻击", @"攻击", @[who, field(@"weapon", @"武器", @"weapon", nil, NO, nil), field(@"target", @"目标", @"enemy", nil, NO, nil),
                choose(@"mode", @"方式", @[@[@"", @"按武器"], @[@"single", @"单发"], @[@"multi", @"速射"], @[@"auto", @"全自动"], @[@"melee", @"近战"]]), NUM(@"shots", @"发数", nil, NO, nil), hard, bonus,
                choose(@"defense", @"近战时对手", @[@[@"none", @"不防守"], @[@"dodge", @"闪避"], @[@"fightback", @"反击"]]), NUM(@"npc_value", @"对手技能值", nil, NO, nil), NUM(@"armor", @"目标护甲", nil, NO, @"登记过可留空"), FLAG(@"reload", @"只装填弹药", NO)]),
            form(@"opposed_check", @"对抗与近战", @"判定", @[who, TEXT(@"skill", @"调查员技能", @"闪避", YES), npc, TEXT(@"npc_skill", @"对手技能", @"格斗", YES), NUM(@"npc_value", @"对手技能值", @"50", NO, nil),
                choose(@"kind", @"类型", @[@[@"melee", @"近战攻防"], @[@"opposed", @"一般对抗"]]), choose(@"attacker", @"近战攻击方", @[@[@"npc", @"对手"], @[@"investigator", @"调查员"]]),
                choose(@"defense", @"近战防守方式", @[@[@"dodge", @"闪避"], @[@"fightback", @"反击"]]), bonus]),
            form(@"npc_check", @"NPC 检定", @"掷骰", @[TEXT(@"npc", @"NPC", nil, YES), TEXT(@"skill", @"技能", nil, YES), NUM(@"value", @"技能值", @"50", NO, nil), hard, bonus, secret]),
            roll,
            form(@"update_status", @"调整状态", @"应用", @[who, NUM(@"hp", @"生命增减", nil, NO, @"可以填负数"), NUM(@"mp", @"魔法增减", nil, NO, nil), NUM(@"san", @"理智增减", nil, NO, nil), NUM(@"luck", @"幸运增减", nil, NO, nil),
                NUM(@"mythos", @"克苏鲁神话增加", nil, NO, nil), LIST(@"add_items", @"获得物品"), LIST(@"remove_items", @"失去物品"), LIST(@"add_conditions", @"添加状态"), LIST(@"remove_conditions", @"移除状态"),
                FLAG(@"heal_major_wound", @"重伤痊愈", NO), FLAG(@"recover_sanity", @"恢复神智", NO), why]),
            clue, scene,
            With(form(@"combat", @"开始战斗", @"开始战斗", @[field(@"npcs", @"敌人、敏捷、生命、护甲", @"npcs", nil, NO, @"每行一个，例如：食尸鬼 65 13 1")]), @"action", @"start", nil),
        ];
    }
    OD *pc = field(@"character", @"角色", @"seat", nil, NO, nil), *target = field(@"character", @"目标角色", @"seat", nil, NO, nil);
    OD *edge = choose(@"advantage", @"优势", @[@[@"0", @"普通"], @[@"1", @"优势"], @[@"-1", @"劣势"]]), *extra = NUM(@"modifier", @"临时调整", nil, NO, @"可以填负数"), *luck = NUM(@"luck", @"花费幸运", nil, NO, nil);
    OD *arms = field(@"weapon", @"武器", @"weapon", nil, NO, nil), *heal = NUM(@"hp", @"生命增减", nil, NO, @"治疗填正数");
    NSArray *(^change)(NSString *) = ^(NSString *hint) { return @[field(@"resources", @"资源增减", @"map", nil, NO, hint), LIST(@"add_items", @"获得物品"), LIST(@"remove_items", @"失去物品"), LIST(@"add_conditions", @"添加状态"), LIST(@"remove_conditions", @"移除状态"), why]; };
    OD *(^fight)(NSString *) = ^(NSString *hint) { return With(form(@"combat", @"开始战斗", @"掷先攻", @[field(@"npcs", IS(system, "cpred") ? @"敌人、先攻加值、生命、护甲值" : IS(system, "dnd5e") ? @"敌人、先攻加值、生命、护甲等级" : @"敌人、先攻加值、生命、护甲", @"npcs", nil, NO, hint)]), @"action", @"start", nil); };
    if (IS(system, "dnd5e")) return @[
        form(@"request_check", @"检定", @"要求检定", @[pc, TEXT(@"name", @"技能、属性或豁免", @"察觉", YES), NUM(@"dc", @"难度 DC", @"15", YES, nil), edge, extra, why, hidden]),
        form(@"attack", @"角色攻击", @"攻击", @[pc, arms, field(@"target", @"目标", @"enemy", nil, NO, nil), NUM(@"target_ac", @"目标护甲等级", nil, NO, @"登记过可留空"), edge, extra]),
        form(@"npc_attack", @"敌人攻击", @"攻击", @[npc, TEXT(@"attack", @"招式", @"攻击", NO), NUM(@"to_hit", @"命中加值", @"4", YES, nil), TEXT(@"damage", @"伤害", @"1D6+2", YES), target, edge]),
        form(@"apply_damage", @"伤害", @"造成伤害", @[pc, TEXT(@"damage", @"伤害", @"2D6", YES), FLAG(@"half", @"豁免成功，减半", NO), why]),
        form(@"update_status", @"调整状态", @"应用", [@[pc, heal, NUM(@"temp_hp", @"临时生命", nil, NO, nil)] arrayByAddingObjectsFromArray:change(@"如 1环法术位 -1，生命骰 +1")]),
        form(@"rest", @"休息", @"全队休息", @[choose(@"kind", @"类型", @[@[@"short", @"短休"], @[@"long", @"长休"]]), NUM(@"hit_dice", @"每人花费生命骰", @"1", NO, @"只对短休有效")]),
        form(@"opposed_check", @"对抗", @"判定", @[pc, TEXT(@"name", @"角色的技能", @"运动", YES), npc, TEXT(@"npc_name", @"对手的技能", @"运动", YES), NUM(@"npc_modifier", @"对手加值", @"0", NO, nil), edge]),
        form(@"npc_check", @"NPC 检定", @"掷骰", @[TEXT(@"npc", @"NPC", nil, YES), TEXT(@"name", @"技能", nil, YES), NUM(@"modifier", @"加值", @"0", NO, nil), NUM(@"dc", @"难度 DC", @"15", NO, nil), edge, secret]),
        roll, clue, scene, fight(@"每行一个，例如：地精 +2 7 15"),
    ];
    if (IS(system, "cpred")) return @[
        form(@"request_check", @"检定", @"要求检定", @[pc, TEXT(@"name", @"技能或属性", @"察觉", YES), NUM(@"dv", @"难度 DV", @"13", YES, nil), extra, luck, why, hidden]),
        form(@"attack", @"角色攻击", @"攻击", @[pc, arms, field(@"target", @"目标", @"enemy", nil, NO, nil), NUM(@"dv", @"射击难度 DV", nil, NO, @"按距离：近处 13–15，远处 20 以上"),
            NUM(@"defense_base", @"目标闪避基础值", nil, NO, @"近战或目标能闪避时填，填了就不用 DV"), NUM(@"target_sp", @"目标护甲值", nil, NO, @"登记过可留空"), luck, extra, FLAG(@"head", @"瞄准头部（-8，穿透伤害翻倍）", NO)]),
        form(@"npc_attack", @"敌人攻击", @"攻击", @[npc, TEXT(@"attack", @"武器", @"手枪", NO), NUM(@"base", @"攻击基础值", @"10", YES, nil), TEXT(@"damage", @"伤害", @"3D6", YES), target,
            NUM(@"dv", @"射击难度 DV", nil, NO, @"留空则由目标闪避"), FLAG(@"melee", @"近战武器（护甲减半）", NO), FLAG(@"head", @"瞄准头部", NO)]),
        form(@"apply_damage", @"伤害", @"造成伤害", @[pc, TEXT(@"damage", @"伤害", @"2D6", YES), FLAG(@"head", @"命中头部", NO), FLAG(@"ignore_armor", @"无视护甲", NO), why]),
        form(@"update_status", @"调整状态", @"应用", [@[pc, heal, NUM(@"luck", @"幸运增减", nil, NO, nil), FLAG(@"repair_armor", @"修好护甲", NO)] arrayByAddingObjectsFromArray:change(@"如 人性 -3")]),
        form(@"rest", @"休整", @"应用", @[choose(@"kind", @"类型", @[@[@"day", @"休养一天，恢复生命"], @[@"session", @"新的一场，恢复幸运"]])]),
        form(@"opposed_check", @"对抗", @"判定", @[pc, TEXT(@"name", @"角色的技能", @"隐匿", YES), npc, TEXT(@"npc_name", @"对手的技能", @"察觉", YES), NUM(@"npc_base", @"对手基础值", @"10", NO, nil),
            choose(@"attacker", @"主动方", @[@[@"character", @"角色"], @[@"npc", @"对手"]]), luck]),
        form(@"npc_check", @"NPC 检定", @"掷骰", @[TEXT(@"npc", @"NPC", nil, YES), TEXT(@"name", @"技能", nil, YES), NUM(@"base", @"基础值", @"10", NO, nil), NUM(@"dv", @"难度 DV", @"13", NO, nil), secret]),
        roll, clue, scene, fight(@"每行一个，例如：安保 +6 30 7"),
    ];
    // 有规则书时，检定骰、成功条件和目标值按书里的填好
    OD *dice = TEXT(@"dice", @"检定骰", jtext(sheet, @"dice") ?: @"1D20", YES), *way = choose(@"compare", @"成功条件", @[@[@"at_least", @"总值不低于目标"], @[@"at_most", @"骰子不高于数值"]]);
    if (jbool(sheet, @"low")) way = With(way, @"def", @"at_most", nil);
    OD *goal = NUM(@"target", @"目标值", jnum(sheet, @"target") ? [sheet[@"target"] stringValue] : @"15", NO, nil);
    return @[
        form(@"request_check", @"检定", @"要求检定", @[pc, TEXT(@"name", @"技能或属性", nil, YES), dice, way, goal, extra, why, hidden]),
        form(@"apply_damage", @"伤害", @"造成伤害", @[pc, TEXT(@"damage", @"伤害", @"1D6", YES), NUM(@"armor", @"减去护甲", @"0", NO, nil), why]),
        form(@"update_status", @"调整状态", @"应用", [@[pc, heal] arrayByAddingObjectsFromArray:change(@"如 法力 -3")]),
        form(@"rest", @"休息", @"全队充分休息", @[]),
        form(@"npc_check", @"NPC 检定", @"掷骰", @[TEXT(@"npc", @"NPC", nil, YES), TEXT(@"name", @"技能", nil, YES), NUM(@"value", @"数值", @"0", NO, nil), dice, way, goal, secret]),
        roll, clue, scene, fight(@"每行一个，例如：守卫 +2 12 1"),
    ];
}
/// 执行后保留的常用设置，其余一次性文字清空
static BOOL sticks(NSString *key) {
    static NSSet *all;
    if (!all) all = [NSSet setWithArray:[@"character name dc dv weapon target target_ac target_sp defense_base attack to_hit base npc_name npc_modifier npc_base dice compare hit_dice investigator skill difficulty npc npc_skill npc_value value hidden expr label kind attacker defense loss damage bonus" split:@" "]];
    return [all containsObject:key];
}

@interface KpForm : Panel
@property (nonatomic, strong) OD *form;
@end
@implementation KpForm
- (void)tableChanged:(BOOL)logChanged {}
- (NSString *)path:(NSString *)key { return F(@"%@.%@", _form[@"name"], key); }
- (NSArray *)people { return self.room.t.view.state.investigators; }
- (NSArray *)arms {
    NSString *key = self.room.forms[[self path:@"character"]];
    if (!key) key = self.room.forms[[self path:@"investigator"]];
    OD *who = First(self.people, ^BOOL(OD *s) { return [s[@"id"] isEqual:key]; }) ?: self.people[0];
    return [NSOrderedSet orderedSetWithArray:[Each(who[@"character"][@"weapons"], ^id(OD *w) { return w[@"name"]; }) arrayByAddingObject:@"徒手"]].array;
}
- (NSArray *)enemies { return Each(jarr(self.room.t.view.state.combat, @"order"), ^id(OD *c) { return jtext(c, @"seatId") ? nil : c[@"name"]; }); }
- (NSString *)get:(OD *)f {
    NSArray *foes = IS(f[@"kind"], "enemy") ? self.enemies : nil;
    if (foes.count) { NSString *v = self.room.forms[[self path:f[@"key"]]]; return [foes containsObject:v] ? v : foes[0]; }
    return self.room.forms[[self path:f[@"key"]]] ?: (IS(f[@"kind"], "seat") ? self.people[0][@"id"] : IS(f[@"kind"], "weapon") ? self.arms[0] : f[@"def"]);
}
- (void)build {
    __weak KpForm *me = self;
    [self head:nil];
    if (!self.people.count) { [self empty:F(@"还没有%@。", SystemPc(self.room.t.system))]; return; }
    NSArray *seats = Each(self.people, ^id(OD *s) { return @[s[@"id"], SeatName(s)]; });
    for (OD *f in _form[@"fields"]) {
        NSString *kind = f[@"kind"], *v = [self get:f], *label = f[@"label"], *path = [self path:f[@"key"]], *hint = jstr(f, @"hint");
        OnText set = ^(NSString *x) {
            me.room.forms[path] = x;
            // 换人后武器列表也要换
            if (IS(kind, "seat")) [me.room.forms removeObjectForKey:[me path:@"weapon"]];
        };
        if (IS(kind, "bool")) [self toggle:label sub:nil on:IS(v, "1") change:^(BOOL on) { set(on ? @"1" : @"0"); }];
        else if (IS(kind, "seat")) [self pick:label options:seats value:v change:set];
        else if (IS(kind, "to")) [self pick:label options:[@[@[@"", @"所有人"]] arrayByAddingObjectsFromArray:seats] value:v change:set];
        else if (IS(kind, "select")) [self pick:label options:f[@"options"] value:v change:set];
        else if (IS(kind, "weapon")) [self pick:label options:Each(self.arms, ^id(NSString *a) { return @[a, a]; }) value:v change:set];
        else if (IS(kind, "enemy") && self.enemies.count) [self pick:label options:Each(self.enemies, ^id(NSString *a) { return @[a, a]; }) value:v change:set];
        else if (IS(kind, "area") || IS(kind, "npcs") || IS(kind, "list") || IS(kind, "map")) [self area:label value:v hint:hint max:4000 change:set];
        else {
            [self field:label value:v hint:hint.length > 9 || !hint.length ? (jbool(f, @"need") ? @"必填" : @"") : hint max:4000 change:set];
            if (hint.length > 9) [self foot:F(@"%@：%@。", label, hint)];
        }
    }
    [self head:nil];
    [self button:_form[@"go"] style:1 tap:^{ [me submit]; }];
}
- (OD *)enemy:(NSString *)line {
    NSString *system = self.room.t.system, *gap = @"[ \\t:：,，/]+";
    // 名字后面依次是先攻或敏捷、生命、护甲，后两项可以不写
    NSArray *g = [line fullGroups:F(@"(.+?)%@([+-]?[0-9]{1,3})(?:%@([0-9]{1,4}))?(?:%@([0-9]{1,3}))?", gap, gap, gap)];
    BOOL coc = IS(system, "coc7");
    if (!g && coc) Fail(@"“%@”缺少敏捷，写法例如：食尸鬼 65 13 1", line);
    if (!g) return Obj(@"name", line, @"initiative", @0, nil);
    return Obj(@"name", g[1], coc ? @"dex" : @"initiative", @([g[2] intValue]), @"hp", [g[3] length] ? g[3] : nil, IS(system, "dnd5e") ? @"ac" : IS(system, "cpred") ? @"sp" : @"armor", [g[4] length] ? g[4] : nil, nil);
}
- (void)submit {
    [self.view endEditing:YES];
    OD *args = [OD new];
    if (jtext(_form, @"action")) args[@"action"] = _form[@"action"];
    for (OD *f in _form[@"fields"]) {
        NSString *v = [self get:f].trimmed, *kind = f[@"kind"], *key = f[@"key"];
        if (jbool(f, @"need") && !v.length) Fail(@"请填写%@", f[@"label"]);
        if (IS(kind, "bool")) args[key] = Bool(IS(v, "1"));
        else if (IS(kind, "to")) args[key] = v.length ? @[v] : @[];
        else if (IS(kind, "list")) args[key] = [self parts:v];
        else if (IS(kind, "npcs")) args[key] = Each(Lines(v), ^id(NSString *l) { return [self enemy:l]; });
        else if (IS(kind, "map")) {
            OD *m = [OD new];
            for (NSString *p in [self parts:v]) {
                NSArray *g = [p fullGroups:@"(.+?)[ \\t]*([+-]?[0-9]{1,4})"];
                if (!g) Fail(@"“%@”看不懂，写法例如：生命骰 -1", p);
                m[g[1]] = @([g[2] intValue]);
            }
            args[key] = m;
        } else if (v.length) args[key] = v;
    }
    if (IS(_form[@"name"], "attack") && !jbool(args, @"reload") && !jtext(args, @"target")) Fail(@"请填写目标");
    PlayRoom *room = self.room;
    HostTable *host = room.host;
    NSString *name = _form[@"name"];
    NSArray *once = Each(_form[@"fields"], ^id(OD *f) { return sticks(f[@"key"]) ? nil : [self path:f[@"key"]]; });
    [room talk];
    [room run:^{ [host.session act:name args:args]; } done:^(BOOL ok) { if (ok) [room.forms removeObjectsForKeys:once]; }];
}
- (NSArray *)parts:(NSString *)v { return Each([v componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",，、\n"]], ^id(NSString *s) { return s.blank ? nil : s.trimmed; }); }
@end

@interface Tools : Panel
@end
@implementation Tools
- (void)act:(NSString *)name args:(OD *)args {
    HostTable *host = self.room.host;
    PlayRoom *room = self.room;
    [room talk];
    [room run:^{ [host.session act:name args:args]; } done:nil];
}
- (void)enemy:(OD *)c {
    __weak Tools *me = self;
    NSString *who = c[@"id"], *name = c[@"name"];
    void (^go)(NSString *, id) = ^(NSString *key, id v) { [me act:@"combat" args:Obj(@"action", @"update", @"target", who, key, v, nil)]; };
    NSMutableArray *a = [NSMutableArray new];
    if (jnum(c, @"hp")) [a addObject:@[@"调整生命", ^{
        Prompt(name, @"受伤填负数，恢复填正数。直接改动，不算护甲。", @"-1", @"应用", ^(NSString *s) {
            if (![s.trimmed matches:@"[+-]?[0-9]{1,3}"]) Fail(@"请填写整数，例如 -3");
            go(@"hp", @(s.trimmed.intValue));
        });
    }]];
    [a addObject:@[@"添加状态", ^{ Prompt(name, @"可以带轮数，例如：眩晕:2", @"", @"添加", ^(NSString *s) { if (!s.blank) go(@"add_conditions", @[Cut(s.trimmed, 40)]); }); }]];
    for (NSString *s in jstrs(c, @"conditions")) [a addObject:@[F(@"解除“%@”", s), ^{ go(@"remove_conditions", @[s]); }]];
    Menu(name, a, -1);
}
- (void)build {
    __weak Tools *me = self;
    HostTable *host = self.room.host;
    BOOL fighting = host.view.state.combat != nil, coc = IS(host.system, "coc7");
    if (fighting) {
        [self head:@"战斗"];
        [self buttons:@[@[@"下一位", @1, ^{ [me act:@"combat" args:Obj(@"action", @"next", nil)]; }], @[@"结束战斗", @0, ^{ [me act:@"combat" args:Obj(@"action", @"end", nil)]; }]]];
    }
    if (fighting) {
        for (OD *c in host.view.state.combat[@"order"]) {
            if (jtext(c, @"seatId")) continue;
            NSString *name = c[@"name"], *marks = Join(Each(jarr(c, @"conditions"), ^id(NSString *s) { return FormatCondition(s, jget(c, @"conditionRounds")); }), @"、");
            NSNumber *hp = jnum(c, @"hp");
            [self link:name sub:Join(Where(@[hp ? F(@"生命 %@/%@", hp, jnum(c, @"hpMax")) : @"没有登记生命", jnum(c, @"armor") ? F(@"护甲 %@", c[@"armor"]) : @"", jstr(c, @"injury"), marks], ^BOOL(NSString *s) { return s.length > 0; }), @" · ")
                tap:^{ [me enemy:c]; }];
        }
        [self foot:@"点敌人可以调整生命或状态。玩家只看到伤势，看不到具体数字。"];
        [self button:@"敌人加入战斗" style:0 tap:^{
            OD *f = First(formsFor(host.system, host.library.check), ^BOOL(OD *x) { return IS(x[@"name"], "combat"); });
            KpForm *p = [[KpForm alloc] initWithTitle:@"敌人加入" room:me.room];
            p.form = With(f, @"action", @"add", @"go", @"加入战斗", nil);
            [me push:p];
        }];
    }
    [self head:nil];
    for (OD *f in formsFor(host.system, host.library.check)) [self link:f[@"label"] sub:nil tap:^{
        KpForm *p = [[KpForm alloc] initWithTitle:f[@"label"] room:me.room];
        p.form = f;
        [me push:p];
    }];
    [self foot:@"与 AI KP 使用同一组动作，规则完全一致。结果显示在对话里。"];
    [self head:nil];
    [self link:@"本局设置" sub:@"随机表、安全边界、读图模型" tap:^{ [me push:SetupPage(me.room)]; }];
    if (coc) { [self head:nil]; [self button:@"新的一天" style:0 tap:^{ [me act:@"new_day" args:[OD new]]; }]; }
}
@end
UIViewController *ToolsPage(PlayRoom *room) { return [[Tools alloc] initWithTitle:@"主持工具" room:room]; }

// ---------- 模组与规则 ----------

static NSArray *paragraphs(NSString *s) { return Each([s split:@"\n"], ^id(NSString *p) { return p.blank ? nil : p.trimmed; }); }

@interface Module : Panel
@end
@implementation Module {
    NSArray *_hits;
    int _turn;
}
- (void)viewDidLoad {
    __weak Module *me = self;
    [self searchBar:self.room.host.library.rules.count ? @"在模组、规则书和资料里查找" : @"在模组和资料里查找" change:^(NSString *s) { [me find:s]; }];
    [super viewDidLoad];
}
- (void)tableChanged:(BOOL)logChanged {}
- (void)find:(NSString *)q {
    int turn = ++_turn;
    if (!q.length) { _hits = nil; return; }
    Library *lib = self.room.host.library;
    __weak Module *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (![me current:turn]) return;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            __block NSArray *a = @[];
            Try(^{ a = paragraphs(Join(@[[lib searchModule:q limit:6] ?: @"", [lib searchRules:q limit:4] ?: @"", [lib searchLore:q limit:3] ?: @""], @"\n")); });
            dispatch_async(dispatch_get_main_queue(), ^{ if ([me current:turn]) [me found:a]; });
        });
    });
}
- (BOOL)current:(int)turn { return turn == _turn; }
- (void)found:(NSArray *)a { _hits = a; [self refill]; }
- (void)read:(NSString *)title text:(NSString *)text { [self push:[[ReadPage alloc] initWithTitle:title text:text]]; }
- (void)build {
    __weak Module *me = self;
    Library *lib = self.room.host.library;
    if (_hits) {
        if (!_hits.count) { [self empty:@"没有找到"]; return; }
        [self head:@"查找结果"];
        for (NSString *p in Take(_hits, 60)) [self text:p];
        return;
    }
    OD *m = lib.module, *index = jget(m, @"index");
    [self head:@"模组"];
    if (m) [self link:m[@"title"] sub:@"阅读全文" tap:^{ [me read:m[@"title"] text:m[@"text"]]; }];
    else [self text:@"这一局没有模组。"];
    for (NSArray *g in @[@[@"scenes", @"场景"], @[@"npcs", @"人物"], @[@"clues", @"线索"]]) {
        NSArray *items = jarr(index, g[0]);
        if (!items.count) continue;
        [self head:F(@"%@（%d）", g[1], (int)items.count)];
        for (OD *i in items) [self link:i[@"name"] sub:jstr(i, @"note") tap:^{ [me look:i[@"name"]]; }];
    }
    if (!lib.rules.count) return;
    [self head:@"规则书"];
    for (OD *r in lib.rules) {
        OD *b = r[@"book"];
        [self link:b[@"title"] sub:jget(b, @"sheet") ? @"要点与正文" : @"正文" tap:^{
            __block NSString *s;
            Work(@"正在打开…", NO, ^(Job *j) {
                s = F(@"%@\n\n%@", jget(b, @"sheet") ? RuleSheetText(b[@"sheet"]) : @"", Join(Each(RuleChunks(b), ^id(OD *c) { return jtext(c, @"heading") ? F(@"# %@\n%@", c[@"heading"], c[@"text"]) : c[@"text"]; }), @"\n"));
            }, ^{ [me read:b[@"title"] text:s]; });
        }];
    }
}
/// 点索引里的名字等于查找它
- (void)look:(NSString *)name {
    UISearchBar *b = (UISearchBar *)self.tableView.tableHeaderView;
    b.text = name;
    self.tableView.contentOffset = CGPointZero;
    [self find:name];
}
@end
UIViewController *ModulePage(PlayRoom *room) { return [[Module alloc] initWithTitle:room.host.library.rules.count ? @"模组与规则" : @"模组" room:room]; }

// ---------- 助理 ----------

@interface Helper : Panel
@end
@implementation Helper {
    NSString *_q;
    CFAbsoluteTime _drawn;
    BOOL _wasBusy;
}
- (void)tableChanged:(BOOL)logChanged {
    // 逐字显示时每秒重排两次就够了
    BOOL busy = self.room.t.busy;
    if (!logChanged && busy == _wasBusy && CFAbsoluteTimeGetCurrent() - _drawn < 0.5) return;
    [self refill];
}
- (void)build {
    _drawn = CFAbsoluteTimeGetCurrent();
    __weak Helper *me = self;
    HostTable *t = self.room.host;
    BOOL busy = _wasBusy = t.busy;
    [self area:@"向助理提问" value:_q ?: @"" hint:@"例如：玩家要撬锁进镇公所，会遇到谁？" max:2000 change:^(NSString *s) { _q = s; }];
    if (busy) [self button:@"停止" style:2 tap:^{ [t stop]; }];
    else [self button:@"提问" style:1 tap:^{ [me ask]; }];
    [self foot:@"只有你能看到。可以查模组、问规则，或让它帮你想 NPC 台词。"];
    OD *d = t.draft;
    if (jbool(d, @"private")) { [self head:@"助理正在回答"]; [self story:[jstr(d, @"text") swap:@"**" to:@""]]; }
    else if (busy) { [self head:nil]; [self text:@"查阅中…"]; }
    NSArray *talk = Where(t.view.state.events, ^BOOL(OD *e) { return IS(e[@"type"], "assistant"); });
    int n = 0;
    for (OD *e in talk.reverseObjectEnumerator) {
        if (n++ >= 40) break;
        [self head:IS(e[@"role"], "user") ? @"你问" : @"助理"];
        [self story:[jstr(e, @"text") swap:@"**" to:@""]];
    }
}
- (void)ask {
    NSString *q = _q.trimmed;
    if (!q.length) Fail(@"请先写下问题");
    _q = @"";
    HostTable *t = self.room.host;
    __weak Helper *me = self;
    [self.room run:^{ [t ask:q]; } done:^(BOOL ok) { if (!ok) [me back:q]; }];
    [self refresh];
}
- (void)back:(NSString *)q { if (!_q.length) _q = q; [self refresh]; }
@end
UIViewController *HelperPage(PlayRoom *room) { return [[Helper alloc] initWithTitle:@"助理" room:room]; }

// ---------- 结团 ----------

@interface Ending : Panel
@end
@implementation Ending
- (void)build {
    __weak Ending *me = self;
    Table *t = self.room.t;
    GameState *s = t.view.state;
    BOOL coc = IS(t.system, "coc7"), host = self.room.host != nil;
    NSArray *mine = t.mine;
    [self head:nil];
    [self text:coc ? @"对这一局成功用过的技能做成长检定，并把生命、理智、幸运、物品写回角色卡。" : F(@"把生命、资源和物品写回角色卡。%@", IS(t.system, "dnd5e") ? @"需要升级时，请到角色卡里点“升一级”。" : @"")];
    [self foot:@"只合并这一局的变化，开局后在角色卡里改过的内容会保留。存档也会保留，可以继续玩；再次结算时只算新增的变化。"];
    for (OD *x in s.investigators) {
        if (![mine containsObject:x[@"id"]] && !(host && IS(x[@"control"], "ai"))) continue;
        // 从角色卡上的记录显示，关掉再打开也不会忘记结算过
        OD *st = s.status[x[@"id"]], *res = jmap(jget(st, @"rpg"), @"resources"), *card = x[@"character"], *now = SettleState(card, st, [DB character:card[@"id"]], t.settleKey);
        NSArray *pending = now[@"pending"], *lines = now[@"lines"];
        BOOL changed = jbool(now, @"changed");
        [self head:SeatName(x)];
        [self text:!coc ? Flow([@[F(@"生命 %d", jint(st, @"hp"))] arrayByAddingObjectsFromArray:Each(res, ^id(NSString *k) { return F(@"%@ %d", k, jint(res, k)); })])
            : F(@"生命 %d　理智 %d　幸运 %d%@", jint(st, @"hp"), jint(st, @"san"), jint(st, @"luck"), pending.count ? F(@"\n可成长：%@", Join(pending, @"、")) : @"")];
        if (!t.settleKey) { [self text:@"这一局还没有开始。"]; continue; }
        if (jbool(now, @"settled")) {
            NSMutableArray *said = [@[F(@"已写回角色卡%@。", coc && !lines.count && !pending.count ? @"，没有需要成长的技能" : @"")] mutableCopy];
            for (OD *l in lines) [said addObject:F(@"%@：掷 %d，%@", l[@"skill"], jint(l, @"roll"), jint(l, @"after") > jint(l, @"before") ? F(@"%d → %d", jint(l, @"before"), jint(l, @"after")) : @"没有提升")];
            if (changed) [said addObject:@"之后又有新的变化，可以再次结算。"];
            [self text:Join(said, @"\n")];
        }
        if (changed) [self button:@"结算" style:1 tap:^{ [me settle:card status:st]; }];
    }
}
- (void)settle:(OD *)card status:(OD *)st {
    [DB saveCharacter:Settle(card, st, CryptoRng, [DB character:card[@"id"]], self.room.t.settleKey)[@"character"]];
    [self refresh];
}
@end
UIViewController *EndPage(PlayRoom *room) { return [[Ending alloc] initWithTitle:IS(room.t.system, "coc7") ? @"结团与幕后成长" : @"结团" room:room]; }
