#import "BagUi.h"
#import "Bag.h"
#import "Cards.h"
#import "Coc.h"

#define IS(s, x) [(s) isEqual:@x]

static NSArray *kinds(void) {
    return @[@[@"other", @"其他"], @[@"weapon", @"武器"], @[@"armor", @"护甲"], @[@"consumable", @"消耗品"],
        @[@"tool", @"工具"], @[@"document", @"文书"], @[@"valuable", @"贵重物品"]];
}
static NSString *kindName(NSString *kind) {
    return First(kinds(), ^BOOL(NSArray *p) { return [p[0] isEqual:kind]; })[1] ?: @"其他";
}
static NSString *unit(NSString *system) { return IS(system, "dnd5e") ? @"磅" : @"千克"; }
static NSNumber *decimal(NSString *raw, NSString *label, int max) {
    NSString *s = [HalfWidth(raw) swap:@"。" to:@"."].trimmed;
    if (!s.length) return nil;
    if (![s matches:@"([0-9]+\\.?[0-9]*|\\.[0-9]+)"] || s.doubleValue > max) Fail(@"%@应在 0 到 %d 之间，留空可恢复默认值。", label, max);
    return @(s.doubleValue);
}
static NSString *summary(NSString *system, NSDictionary *x, NSArray *list) {
    NSMutableArray *parts = [NSMutableArray new];
    if (jbool(x, @"equipped")) [parts addObject:@"装备中"];
    [parts addObject:kindName(BagKind(system, x))];
    double weight = BagWeight(system, x);
    if (weight || jnum(x, @"weight")) [parts addObject:F(@"%@ %@", BagNumber(weight * jintOr(x, @"count", 1)), unit(system))];
    if (jbool(x, @"container")) {
        double load = 0;
        int count = 0;
        for (id item in list) if ([jtext(item, @"inside") isEqual:x[@"id"]]) {
            load += BagWeight(system, item) * jintOr(item, @"count", 1);
            count++;
        }
        [parts addObject:count ? F(@"内有 %d 种", count) : @"空容器"];
        if (jnum(x, @"capacity")) [parts addObject:F(@"已装 %@ / %@ %@", BagNumber(load), BagNumber(jdbl(x, @"capacity")), unit(system))];
    }
    if (jtext(x, @"note")) [parts addObject:Cut(jstr(x, @"note"), 60)];
    return Join(parts, @"　");
}

@interface BagListPage : Panel
@property (nonatomic, strong) Box *box;
@property (nonatomic, copy) NSString *seat, *query, *kind;
@property (nonatomic) BOOL shared, sending;
- (void)sendItem:(OD *)args from:(Page *)page;
- (NSArray *)currentItems;
@end

/// 不覆盖联机期间改过的名称、数量和备注。
@interface BagDetailPage : Page
@property (nonatomic, weak) BagListPage *owner;
@property (nonatomic, strong) OD *original, *draft;
@property (nonatomic, copy) NSString *system;
@property (nonatomic) BOOL full;
@end
@implementation BagDetailPage
- (void)build {
    __weak BagDetailPage *me = self;
    OD *d = _draft;
    self.navigationItem.rightBarButtonItem = BarButton(@"存储", YES, ^{ [me saveItem]; });
    [self head:nil];
    if (_full) {
        [self field:@"名称" value:d[@"name"] hint:@"物品名称" max:200 change:^(NSString *v) { d[@"name"] = v; }];
        [self number:@"数量" value:jintOr(d, @"count", 1) min:1 max:9999 change:^(int n) { d[@"count"] = @(n); }];
    } else [self text:BagFormat(d)];
    NSMutableArray *options = [kinds() mutableCopy];
    options[0] = @[@"other", @"自动分类"];
    [self pick:@"分类" options:options value:jtext(d, @"kind") ?: @"other" change:^(NSString *v) { d[@"kind"] = v; }];
    [self area:@"说明" value:jstr(d, @"note") hint:@"来历、用途或使用限制" max:500 change:^(NSString *v) { d[@"note"] = v; }];
    NSString *u = unit(_system);
    [self head:F(@"重量（%@）", u)];
    [self field:@"单件重量" value:[d[@"weight"] description] ?: @"" hint:@"按名称估算" max:16 change:^(NSString *v) { d[@"weight"] = v; }];
    [self toggle:@"作为容器" sub:nil on:jbool(d, @"container") change:^(BOOL on) { d[@"container"] = Bool(on); [me refresh]; }];
    if (jbool(d, @"container")) [self field:@"容量" value:[d[@"capacity"] description] ?: @"" hint:@"不限" max:16 change:^(NSString *v) { d[@"capacity"] = v; }];
    [self foot:jbool(d, @"container") ? F(@"容量按内装物品的总重计算，单位为%@。容器不能放进其他容器。", u) : @"未填写重量的物品按名称估算，查不到时按零计算。"];
}
- (void)saveItem {
    [self.view endEditing:YES];
    OD *x = _original, *d = _draft;
    if (![[_owner currentItems] containsObject:x]) Fail(@"物品已经变动，请返回背包重新打开。");
    NSString *name = jstr(d, @"name").trimmed, *note = jstr(d, @"note").trimmed;
    if (!name.length) Fail(@"请填写物品名称");
    BOOL box = jbool(d, @"container");
    NSNumber *weight = jnum(d, @"weight") ?: decimal(jstr(d, @"weight"), @"重量", 9999);
    NSNumber *capacity = !box ? nil : jnum(d, @"capacity") ?: decimal(jstr(d, @"capacity"), @"容量", 9999);
    OD *detail = With(x, @"name", name, @"count", @(jintOr(d, @"count", 1)), @"kind", IS(d[@"kind"], "other") ? nil : d[@"kind"],
        @"note", note.length ? note : nil, @"weight", weight, @"container", box ? @YES : nil,
        @"capacity", capacity, @"inside", box ? nil : x[@"inside"], nil);
    [_owner sendItem:Obj(@"action", @"edit", @"item", x[@"id"], @"detail", detail, nil) from:self];
}
@end

/// 物品操作页。只有按件数取放的动作才带数量；装备和修改始终指整叠。
@interface BagOpsPage : Page
@property (nonatomic, weak) BagListPage *owner;
@property (nonatomic, strong) OD *item;
@property (nonatomic, copy) NSString *system, *to, *into;
@property (nonatomic) int amount;
@property (nonatomic) BOOL secret;
@end
@implementation BagOpsPage
- (void)performItem:(NSString *)action {
    [self.view endEditing:YES];
    if (![[_owner currentItems] containsObject:_item]) Fail(@"物品已经变动，请返回背包重新打开。");
    OD *args = Obj(@"action", action, @"item", _item[@"id"], nil);
    if (!IS(action, "equip") && !IS(action, "unequip")) args[@"count"] = @(_amount);
    if (IS(action, "give")) {
        if (![_owner.room.t.view.state seat:_to][@"character"]) Fail(@"对方已经离场，请重新选择角色。");
        args[@"to"] = _to;
        args[@"secret"] = Bool(_secret);
    }
    if (IS(action, "store") && _into.length) {
        if (!First([_owner currentItems], ^BOOL(id x) { return [x[@"id"] isEqual:_into] && jbool(x, @"container"); })) Fail(@"容器已经变动，请返回背包重新打开。");
        args[@"container"] = _into;
    }
    [_owner sendItem:args from:self];
}
- (void)editItem {
    BagDetailPage *page = [[BagDetailPage alloc] initWithTitle:@"修改物品"];
    page.original = _item;
    page.draft = Copy(_item);
    page.system = _system;
    page.owner = _owner;
    page.full = _owner.box || _owner.room.host;
    [self push:page];
}
- (void)build {
    __weak BagOpsPage *me = self;
    BagListPage *owner = _owner;
    OD *x = _item;
    NSArray *list = [owner currentItems];
    if (![list containsObject:x]) { [self empty:@"物品已经变动，请返回背包重新打开。"]; return; }
    BOOL shared = owner.shared, card = owner.box != nil;
    int count = jintOr(x, @"count", 1);
    [self head:BagFormat(x)];
    [self text:summary(_system, With(x, @"note", nil, nil), list)];
    if (jtext(x, @"note")) [self text:x[@"note"]];
    if (jbool(x, @"container")) {
        NSArray *inner = Each(list, ^id(id y) { return [jtext(y, @"inside") isEqual:x[@"id"]] ? BagFormat(y) : nil; });
        if (inner.count) [self foot:F(@"内有%@。整件移走容器时，里面的物品会一起移走。", Join(inner, @"、"))];
    }
    if (!shared) self.navigationItem.rightBarButtonItem = BarButton(@"编辑", NO, ^{ [me editItem]; });
    [self head:nil];
    if (count > 1) [self number:@"本次数量" value:_amount min:1 max:count change:^(int n) { me.amount = n; }];
    if (shared) {
        [self button:@"取到随身背包" style:1 tap:^{ [me performItem:@"take"]; }];
        if (!owner.room.host) return;
    } else {
        BOOL on = jbool(x, @"equipped");
        if (!card) [self button:IS(BagKind(_system, x), "consumable") ? @"使用并扣除" : @"使用" style:1 tap:^{ [me performItem:@"use"]; }];
        [self button:on ? @"收起装备" : @"装备" style:0 tap:^{ [me performItem:on ? @"unequip" : @"equip"]; }];
        if (!jbool(x, @"container")) {
            NSArray *boxes = Each(list, ^id(id y) {
                return jbool(y, @"container") && ![y[@"id"] isEqual:x[@"inside"]] ? @[y[@"id"], BagFormat(y)] : nil;
            });
            if (jtext(x, @"inside")) boxes = [@[@[@"", @"取出容器"]] arrayByAddingObjectsFromArray:boxes];
            if (boxes.count) {
                if (!_into) _into = boxes[0][0];
                [self head:@"整理"];
                if (boxes.count > 1) [self pick:@"去处" options:boxes value:_into change:^(NSString *v) { me.into = v; }];
                id dest = First(boxes, ^BOOL(id pair) { return [pair[0] isEqual:me.into]; });
                if (dest) [self button:_into.length ? F(@"放进%@", Cut(dest[1], 12)) : @"从容器取出" style:0 tap:^{ [me performItem:@"store"]; }];
            }
        }
        if (!card) {
            [self head:@"与队友共享"];
            [self button:@"放入公共物品" style:0 tap:^{ [me performItem:@"stash"]; }];
            [self foot:@"公共物品的说明和容器内容也会公开。"];
            NSArray *others = Each(owner.room.t.view.state.investigators, ^id(OD *s) { return [s[@"id"] isEqual:owner.seat] ? nil : @[s[@"id"], SeatName(s)]; });
            if (others.count) {
                if (!_to) _to = others[0][0];
                [self head:@"转交"];
                [self pick:@"交给" options:others value:_to change:^(NSString *v) { me.to = v; }];
                [self toggle:@"秘密转交" sub:@"仅双方和 KP 可见" on:_secret change:^(BOOL on) { me.secret = on; }];
                [self button:@"确认转交" style:1 tap:^{ [me performItem:@"give"]; }];
            }
        }
    }
    [self head:nil];
    NSString *verb = shared ? @"从公共物品移除" : card ? @"移除" : @"丢弃";
    [self button:verb style:2 tap:^{
        NSString *what = BagFormat(With(x, @"count", @(me.amount), nil));
        Confirm(F(@"%@“%@”？", verb, what), jbool(x, @"container") && me.amount == count ? @"里面的东西也会一并移除。" : nil,
            verb, YES, ^{ [me performItem:shared ? @"discard" : @"drop"]; });
    }];
}
@end

@implementation BagListPage
- (NSArray *)currentItems {
    if (_box) return BagHeld(_box.c);
    GameState *s = self.room.t.view.state;
    return _shared ? s.stash ?: @[] : BagHeld(s.status[_seat]);
}
- (void)sendItem:(OD *)args from:(Page *)page {
    if (_sending) return;
    __weak BagListPage *me = self;
    void (^back)(void) = ^{
        if (page == me) [me refresh];
        else if (me.navigationController.topViewController == page) [me.navigationController popToViewController:me animated:YES];
    };
    if (_box) {
        _box.c = BagOnCard(_box.c, args);
        back();
        return;
    }
    PlayRoom *room = self.room;
    Table *t = room.t;
    NSString *seat = _seat;
    if (!seat || (!t.isKp && ![t.mine containsObject:seat]) || !t.view.state.status[seat]) Fail(@"这名角色已经离场。");
    _sending = YES;
    [room run:^{ [t item:seat args:args]; } done:^(BOOL ok) {
        me.sending = NO;
        if (ok) back();
    }];
}
- (void)promptNewItem {
    __weak BagListPage *me = self;
    Prompt(@"添加物品", @"可在名称后写数量，例如“绷带×3”。", @"", @"添加", ^(NSString *s) {
        if (s.blank) Fail(@"请填写物品名称");
        [me sendItem:Obj(@"action", @"add", @"item", s.trimmed, nil) from:me];
    });
}
- (void)showItem:(OD *)x system:(NSString *)system {
    BagOpsPage *page = [[BagOpsPage alloc] initWithTitle:@"物品"];
    page.owner = self;
    page.item = x;
    page.system = system;
    page.amount = 1;
    [self push:page];
}
- (void)build {
    __weak BagListPage *me = self;
    Table *t = self.room.t;
    GameState *state = t.view.state;
    OD *card = _box.c;
    if (!_box) {
        NSArray *all = Where(state.investigators, ^BOOL(OD *s) { return t.isKp || [t.mine containsObject:s[@"id"]]; });
        if (!_seat.length && all.count) _seat = all[0][@"id"];
        OD *seat = First(all, ^BOOL(OD *s) { return [s[@"id"] isEqual:me.seat]; });
        if (!seat) { [self empty:@"没有可以查看的背包。"]; return; }
        card = seat[@"character"];
        [self head:nil];
        if (all.count > 1) [self pick:@"角色" options:Each(all, ^id(OD *s) { return @[s[@"id"], SeatName(s)]; }) value:_seat change:^(NSString *v) { me.seat = v; }];
        [self segments:@[@[@"mine", @"随身物品"], @[@"shared", @"公共物品"]] value:_shared ? @"shared" : @"mine" change:^(NSString *v) { me.shared = IS(v, "shared"); }];
    }
    NSString *system = SystemOf(card);
    NSArray *list = _box ? BagHeld(card) : _shared ? state.stash ?: @[] : BagHeld(state.status[_seat]);
    BOOL add = !_shared && (_box || self.room.host);
    self.navigationItem.rightBarButtonItem = add ? BarIcon(UIBarButtonSystemItemAdd, ^{ [me promptNewItem]; }) : nil;
    [self searchBar:@"查找名称或说明" change:^(NSString *s) { me.query = s; }];
    if (!_shared) {
        [self head:nil];
        OD *load = BagLoad(card, list);
        NSString *weight = BagNumber(jdbl(load, @"weight")), *u = load[@"unit"];
        NSString *text = load[@"limit"] ? F(@"%@ / %@ %@", weight, BagNumber(jdbl(load, @"limit")), u) : F(@"%@ %@", weight, u);
        Box *box = _box;
        [self value:jbool(load, @"over") ? @"负重超限" : @"负重" value:text tap:!box ? nil : ^{
            Prompt(F(@"负重上限（%@）", u), IS(system, "dnd5e") ? @"留空按力量的 15 倍计算。" : @"留空表示不限。", [box.c[@"carryMax"] description] ?: @"", @"确定", ^(NSString *v) {
                [box set:@"carryMax" to:decimal(v, @"负重上限", 99999)];
                [me refresh];
            });
        }];
        [self foot:box ? @"点负重可修改上限。武器栏也计入总重。" : @"武器栏也计入总重。"];
    }
    if (!list.count) {
        [self head:nil];
        [self empty:_shared ? @"还没有公共物品。点开随身物品，可以放到这里供全队取用。" : add ? @"背包是空的。点右上角的加号添加物品。" : @"背包是空的。可以从公共物品里取用。"];
        return;
    }
    [self head:nil];
    [self pick:@"分类" options:[@[@[@"", @"全部"]] arrayByAddingObjectsFromArray:kinds()] value:_kind ?: @"" change:^(NSString *v) { me.kind = v; }];
    // 每一件都能单独点开。公共容器中的物品也能单独取走。
    NSMutableArray *equipped = [NSMutableArray new], *outside = [NSMutableArray new];
    OD *groups = [OD new];
    for (id x in list) {
        if (!jtext(x, @"id") || !jtext(x, @"name")) continue;
        if (_kind.length && ![_kind isEqual:BagKind(system, x)]) continue;
        if (_query.length && ![jstr(x, @"name").lowercaseString has:_query.lowercaseString] && ![jstr(x, @"note").lowercaseString has:_query.lowercaseString]) continue;
        NSString *box = jtext(x, @"inside");
        if (box) {
            if (!groups[box]) groups[box] = [NSMutableArray new];
            [groups[box] addObject:x];
        } else if (jbool(x, @"equipped")) [equipped addObject:x];
        else [outside addObject:x];
    }
    if (!groups.count && !outside.count && !equipped.count) { [self empty:@"没有符合条件的物品，试试更换分类或清空搜索。"]; return; }
    void (^section)(NSString *, NSArray *) = ^(NSString *title, NSArray *items) {
        if (!items.count) return;
        [me head:title];
        for (id x in items) [me link:BagFormat(x) sub:summary(system, x, list) tap:^{ [me showItem:x system:system]; }];
    };
    section(@"装备中", equipped);
    section(_shared ? @"公共物品" : @"随身物品", outside);
    for (NSString *key in groups) {
        id box = First(list, ^BOOL(id y) { return [jstr(y, @"id") isEqual:key]; });
        section(F(@"装在%@里", jtext(box, @"name") ?: key), groups[key]);
    }
}
@end

UIViewController *BagPage(PlayRoom *room, NSString *seat) {
    BagListPage *page = [[BagListPage alloc] initWithTitle:@"背包" room:room];
    page.seat = seat;
    return page;
}
UIViewController *CardBagPage(Box *box) {
    BagListPage *page = [[BagListPage alloc] initWithTitle:@"背包" room:nil];
    page.box = box;
    return page;
}
