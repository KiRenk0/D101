#import "Bag.h"
#import "Coc.h"

#define IS(s, x) [(s) isEqual:@x]
enum { MaxEntries = 100, MaxCount = 9999 };

// ---------- 文字与明细 ----------

static OD *parseItem(NSString *s) {
    NSString *t = s.trimmed;
    NSArray *g = [t fullGroups:@"(.*[^ \t　])(?:[ \t　]*×[ \t　]*|[ \t　]+[xX*][ \t　]*)([1-9][0-9]{0,3})"];
    // 5.56×45 是口径，MP5x2 也不是数量。
    if (g && ![g[1] matches:@"[0-9.]+"]) return Obj(@"name", g[1], @"count", @([g[2] intValue]), nil);
    return Obj(@"name", t, nil);
}
static int qty(id x) { return jintOr(x, @"count", 1); }
NSString *BagFormat(NSDictionary *x) {
    return qty(x) == 1 ? jstr(x, @"name") : F(@"%@×%d", jstr(x, @"name"), qty(x));
}
static NSArray *labels(NSArray *list) { return Each(list, ^id(id x) { return BagFormat(x); }); }
static NSString *names(NSArray *list) { return Join(labels(list), @"、"); }
static id byId(NSArray *list, NSString *key) {
    return First(list, ^BOOL(id x) { return [jstr(x, @"id") isEqual:key]; });
}
static NSString *unique(NSSet *used, NSString *name) {
    NSString *key = name;
    for (int n = 2; [used containsObject:key]; n++) key = F(@"%@#%d", name, n);
    return key;
}
static BOOL kindValid(NSString *kind) {
    return [@[@"other", @"weapon", @"armor", @"consumable", @"tool", @"document", @"valuable"] containsObject:kind];
}
static BOOL validItem(id x) {
    if (!jtext(x, @"id") || jstr(x, @"id").length > 210 || jstr(x, @"name").blank || jstr(x, @"name").trimmed.length > 200) return NO;
    if (jget(x, @"count") && (qty(x) < 1 || qty(x) > MaxCount || jdbl(x, @"count") != qty(x))) return NO;
    if (jget(x, @"kind") && !kindValid(jstr(x, @"kind"))) return NO;
    for (NSString *k in @[@"note", @"inside"]) if (jget(x, k) && ![jget(x, k) isKindOfClass:[NSString class]]) return NO;
    for (NSString *k in @[@"equipped", @"container"]) if (jget(x, k) && !IsBool(jget(x, k))) return NO;
    for (NSString *k in @[@"weight", @"capacity"]) if (jget(x, k) && (!jnum(x, k) || !(jdbl(x, k) >= 0 && jdbl(x, k) <= 9999))) return NO;
    return jstr(x, @"note").length <= 500 && jstr(x, @"inside").length <= 210;
}
BOOL BagValid(id bag) {
    if (!bag) return YES;
    if (![bag isKindOfClass:[NSArray class]] || [bag count] > MaxEntries) return NO;
    NSMutableSet *ids = [NSMutableSet new];
    for (id x in bag) {
        if (!validItem(x) || [ids containsObject:x[@"id"]]) return NO;
        [ids addObject:x[@"id"]];
    }
    return YES;
}
static NSArray *tidy(NSArray *list) {
    NSMutableSet *boxes = [NSMutableSet new];
    for (id x in list) if (jbool(x, @"container")) [boxes addObject:jstr(x, @"id")];
    return Each(list, ^id(id x) {
        return jget(x, @"inside") && (jbool(x, @"container") || ![boxes containsObject:x[@"inside"]]) ? With(x, @"inside", nil, nil) : x;
    });
}
static NSArray *of(NSArray *items, NSArray *bag) {
    // 先对齐原样保留的条目，再按名称匹配改过数量的条目。新编号避开全部保留下来的编号。
    NSArray *details = Where(bag, ^BOOL(id x) { return jtext(x, @"id") && jtext(x, @"name"); });
    if (details.count && [labels(details) isEqual:items]) return details;
    NSMutableArray *left = [details mutableCopy];
    NSMutableDictionary *known = [NSMutableDictionary new];
    NSMutableSet *ids = [NSMutableSet new];
    for (int pass = 0; pass < 2 && left.count; pass++) {
        for (NSUInteger i = 0; i < items.count && left.count; i++) {
            if (known[@(i)]) continue;
            OD *p = pass ? parseItem(items[i]) : nil;
            id match = First(left, ^BOOL(id x) { return pass ? [x[@"name"] isEqual:p[@"name"]] : [BagFormat(x) isEqual:items[i]]; });
            if (!match) continue;
            known[@(i)] = pass ? With(match, @"count", @(qty(p)), nil) : match;
            [ids addObject:match[@"id"]];
            [left removeObjectIdenticalTo:match];
        }
    }
    NSMutableArray *result = [NSMutableArray new];
    for (NSUInteger i = 0; i < items.count; i++) {
        if ([items[i] blank]) continue;
        id x = known[@(i)];
        if (!x) {
            OD *p = parseItem(items[i]);
            NSString *key = unique(ids, p[@"name"]);
            [ids addObject:key];
            x = Obj(@"id", key, @"name", p[@"name"], @"count", @(qty(p)), nil);
        }
        [result addObject:x];
    }
    return tidy(result);
}
NSArray *BagHeld(NSDictionary *status) { return of(jstrs(status, @"items"), jarr(status, @"bag")); }
static OD *writeBag(NSArray *list) {
    NSArray *items = labels(list);
    return Obj(@"items", items, @"bag", [of(items, @[]) isEqual:list] ? nil : list, nil);
}
static OD *carrying(NSDictionary *status, NSArray *list) {
    OD *set = writeBag(list);
    if (!set[@"bag"] && jget(status, @"bag")) set[@"bag"] = @[];
    return set;
}
OD *BagPatch(NSDictionary *status, NSDictionary *patch) {
    OD *next = Copy(status);
    if (jget(patch, @"items")) next[@"items"] = jstrs(patch, @"items");
    if (jget(patch, @"bag") || (jget(patch, @"items") && jget(status, @"bag"))) {
        NSArray *bag = jget(patch, @"bag") ? jarr(patch, @"bag") : writeBag(BagHeld(next))[@"bag"];
        if (bag.count) next[@"bag"] = bag;
        else [next removeObjectForKey:@"bag"];
    }
    return next;
}

// ---------- 取放与叠放 ----------

static id findItem(NSArray *list, NSString *text) {
    NSString *t = text.trimmed, *name = parseItem(t)[@"name"];
    id exact = byId(list, t) ?: First(list, ^BOOL(id x) { return [BagFormat(x) isEqual:t]; }) ?: First(list, ^BOOL(id x) { return [x[@"name"] isEqual:name]; });
    if (exact) return exact;
    NSArray *near = Where(list, ^BOOL(id x) { return name.length && ([jstr(x, @"name") has:name] || [name has:jstr(x, @"name")]); });
    if (near.count == 1) return near[0];
    Fail(@"没有“%@”。现有物品：%@", t, list.count ? names(list) : @"无");
}
static NSArray *inside(NSArray *list, NSString *key) {
    return Where(list, ^BOOL(id x) { return [jget(x, @"inside") isEqual:key]; });
}
/// 传入的是局部副本，整件取出容器时一同取走内容物。
static NSArray *takeItems(NSMutableArray *list, NSDictionary *item, NSNumber *count) {
    int n = count ? count.intValue : qty(item);
    if (n < 1) Fail(@"数量至少为 1");
    if (n > qty(item)) Fail(@"%@只有 %d 件", item[@"name"], qty(item));
    OD *taken = With(item, @"count", @(n), @"inside", nil, @"equipped", nil, nil);
    NSUInteger i = [list indexOfObjectIdenticalTo:item];
    if (i == NSNotFound) Fail(@"这件物品已经不在背包里了");
    if (n < qty(item)) {
        list[i] = With(item, @"count", @(qty(item) - n), nil);
        return @[taken];
    }
    [list removeObjectAtIndex:i];
    NSArray *inner = jbool(item, @"container") ? inside(list, item[@"id"]) : @[];
    [list removeObjectsInArray:inner];
    return [@[taken] arrayByAddingObjectsFromArray:inner];
}
static BOOL stacks(id x, id y) {
    return !jbool(x, @"container") && !jbool(y, @"container") && [x[@"name"] isEqual:y[@"name"]] &&
        [With(x, @"id", nil, @"count", nil, nil) isEqual:With(y, @"id", nil, @"count", nil, nil)];
}
static void pack(NSMutableArray *list, NSArray *added, BOOL settling) {
    NSMutableSet *ids = [NSMutableSet setWithArray:Each(list, ^id(id x) { return jget(x, @"id"); })];
    OD *renamed = [OD new];
    for (id raw in added) {
        NSString *box = jtext(raw, @"inside");
        id x = box && renamed[box] ? With(raw, @"inside", renamed[box], nil) : raw;
        id same = First(list, ^BOOL(id y) { return stacks(x, y) && (!settling || qty(y) + qty(x) <= MaxCount); });
        if (same) {
            int n = qty(x) + qty(same);
            if (n > MaxCount) Fail(@"%@最多放 %d 件", x[@"name"], MaxCount);
            list[[list indexOfObjectIdenticalTo:same]] = With(same, @"count", @(n), nil);
        } else {
            NSString *key = jstr(x, @"id");
            if (!key.length || [ids containsObject:key]) key = unique(ids, x[@"name"]);
            renamed[jstr(x, @"id")] = key;
            [ids addObject:key];
            [list addObject:With(x, @"id", key, nil)];
        }
    }
    if (!settling && list.count > MaxEntries) Fail(@"物品最多 %d 种，请先整理", MaxEntries);
}
static void addItems(NSMutableArray *list, NSArray *texts) {
    for (NSString *t in texts) {
        if (t.blank) continue;
        OD *p = parseItem(t);
        NSString *name = p[@"name"];
        if (name.length > 200) Fail(@"物品名称不能超过 200 字");
        id same = First(list, ^BOOL(id x) { return [x[@"name"] isEqual:name] && !jbool(x, @"container") && !jbool(x, @"equipped"); });
        if (same && qty(same) + qty(p) <= MaxCount) list[[list indexOfObjectIdenticalTo:same]] = With(same, @"count", @(qty(same) + qty(p)), nil);
        else pack(list, @[With(p, @"count", @(qty(p)), nil)], NO);
    }
}
static int totalFor(NSArray *list, NSString *name) {
    int total = 0;
    for (id x in list) if ([x[@"name"] isEqual:name]) total += qty(x);
    return total;
}
static NSArray *removeItems(NSMutableArray *list, NSArray *texts) {
    NSMutableArray *removed = [NSMutableArray new];
    for (NSString *t in texts) {
        if (t.blank) continue;
        id found = findItem(list, t);
        NSString *name = found[@"name"];
        int has = totalFor(list, name), left = jintOr(parseItem(t), @"count", has);
        if (left > has) Fail(@"%@只有 %d 件", name, has);
        [removed addObject:BagFormat(With(found, @"count", @(left), nil))];
        while (left > 0) {
            id x = First(list, ^BOOL(id y) { return [y[@"name"] isEqual:name]; });
            if (!x) break;
            int n = MIN(left, qty(x));
            NSArray *taken = takeItems(list, x, @(n));
            left -= n;
            for (NSUInteger i = 1; i < taken.count; i++) {
                [removed addObject:BagFormat(taken[i])];
                if ([taken[i][@"name"] isEqual:name]) left -= qty(taken[i]);
            }
        }
    }
    return removed;
}
OD *BagChangeNotes(NSDictionary *status, NSArray *add, NSArray *remove, NSMutableArray *notes) {
    if (!add.count && !remove.count) return [OD new];
    NSMutableArray *list = [BagHeld(status) mutableCopy];
    NSArray *removed = removeItems(list, remove);
    addItems(list, add);
    if (add.count) [notes addObject:F(@"获得：%@", Join(add, @"、"))];
    if (removed.count) [notes addObject:F(@"失去：%@", Join(removed, @"、"))];
    return carrying(status, list);
}
OD *BagChange(NSDictionary *status, NSArray *add, NSArray *remove) { return BagChangeNotes(status, add, remove, nil); }

// ---------- 分类、负重和容器 ----------

static double rounded(double n) { return floor(n * 100 + 0.5) / 100; }
NSString *BagNumber(double n) { return [[F(@"%.2f", rounded(n)) trimEnd:@"0"] trimEnd:@"."]; }
static NSString *unit(NSString *system) { return IS(system, "dnd5e") ? @"磅" : @"千克"; }
static OD *knownGear(NSString *system, NSString *name) {
    static OD *gear;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gear = DataJson(@"items.json"); });
    OD *best = nil;
    for (OD *g in gear[IS(system, "dnd5e") ? @"dnd5e" : @"common"]) {
        NSString *s = g[@"name"];
        if ([name isEqual:s]) return g;
        if (s.length > jstr(best, @"name").length && [name has:s]) best = g;
    }
    return best;
}
NSString *BagKind(NSString *system, NSDictionary *x) {
    NSString *kind = jtext(x, @"kind");
    if (kind && !IS(kind, "other")) return kind;
    return knownGear(system, jstr(x, @"name"))[@"kind"] ?: @"other";
}
double BagWeight(NSString *system, NSDictionary *x) {
    return jnum(x, @"weight") ? jdbl(x, @"weight") : jdbl(knownGear(system, jstr(x, @"name")), @"weight");
}
OD *BagLoad(NSDictionary *card, NSArray *list) {
    NSString *system = SystemOf(card);
    double total = 0;
    for (id x in list) total += BagWeight(system, x) * qty(x);
    for (id w in jarr(card, @"weapons")) total += jdbl(knownGear(system, jstr(w, @"name")), @"weight");
    total = rounded(total);
    NSNumber *limit = jnum(card, @"carryMax"), *str = jnum(jget(jget(card, @"rpg"), @"stats"), @"力量");
    if (!limit && IS(system, "dnd5e") && str) limit = @(str.doubleValue * 15);
    return Obj(@"weight", @(total), @"limit", limit, @"unit", unit(system), @"over", Bool(limit && total > limit.doubleValue), nil);
}
static void storeItem(NSString *system, NSMutableArray *list, NSDictionary *item, NSString *box, NSNumber *count) {
    NSString *old = jtext(item, @"inside");
    if (old == box || [old isEqual:box]) return;
    if (box) {
        id into = byId(list, box);
        if (!jbool(into, @"container")) Fail(@"只能放进容器");
        if (jbool(item, @"container")) Fail(@"容器不能放进另一个容器");
        if (jnum(into, @"capacity")) {
            double max = jdbl(into, @"capacity"), load = BagWeight(system, item) * (count ? count.intValue : qty(item));
            for (id x in inside(list, box)) load += BagWeight(system, x) * qty(x);
            if (rounded(load) > max) Fail(@"%@装不下，最多 %@ %@", into[@"name"], BagNumber(max), unit(system));
        }
    }
    id moved = takeItems(list, item, count)[0];
    pack(list, @[With(moved, @"inside", box, nil)], NO);
}
static NSString *describe(NSArray *list) {
    return Join(Each(list, ^id(id x) {
        if (jtext(x, @"inside")) return nil;
        NSString *inner = jbool(x, @"container") ? names(inside(list, x[@"id"])) : @"";
        return F(@"%@%@%@", BagFormat(x), jbool(x, @"equipped") ? @"（装备中）" : @"", inner.length ? F(@"〔内有 %@〕", inner) : @"");
    }), @"、");
}
NSString *BagDescribe(NSDictionary *status) { return describe(BagHeld(status)); }

// ---------- 结团 ----------

static NSArray *mergeBags(NSArray *latest, NSArray *before, NSArray *now) {
    if ([latest isEqual:before]) return now;
    NSMutableArray *result = [latest mutableCopy];
    NSArray *all = Each([before arrayByAddingObjectsFromArray:now], ^id(id x) { return x[@"name"]; });
    for (NSString *name in [NSOrderedSet orderedSetWithArray:all]) {
        int delta = totalFor(now, name) - totalFor(before, name);
        BOOL (^same)(id) = ^BOOL(id x) { return [x[@"name"] isEqual:name]; };
        // 只扣容器本身，里面的物品各自结算。超出单叠或总条目上限也要保留。
        while (delta < 0) {
            id x = First(result, same);
            if (!x) break;
            NSUInteger index = [result indexOfObjectIdenticalTo:x];
            int n = MIN(-delta, qty(x));
            if (n == qty(x)) [result removeObjectAtIndex:index];
            else result[index] = With(x, @"count", @(qty(x) - n), nil);
            delta += n;
        }
        while (delta > 0) {
            int n = MIN(delta, MaxCount);
            pack(result, @[With(First(now, same), @"count", @(n), @"inside", nil, @"equipped", nil, nil)], YES);
            delta -= n;
        }
    }
    // 同一件物品的备注等在局外改过时，以最新角色卡为准。
    for (id x in now) {
        id b = byId(before, x[@"id"]), y = byId(result, x[@"id"]);
        if (!b || !y || ![x[@"name"] isEqual:b[@"name"]] || [With(x, @"count", b[@"count"], nil) isEqual:b]) continue;
        if ([With(y, @"count", b[@"count"], nil) isEqual:b]) result[[result indexOfObjectIdenticalTo:y]] = With(x, @"count", @(qty(y)), nil);
    }
    return tidy(result);
}
OD *BagSettle(NSDictionary *latest, NSDictionary *before, NSDictionary *now) {
    OD *items = writeBag(mergeBags(BagHeld(latest), BagHeld(before), BagHeld(now)));
    return With(latest, @"items", items[@"items"], @"bag", items[@"bag"], nil);
}

// ---------- move_item ----------

static NSNumber *numberArg(NSDictionary *a, NSString *key, NSNumber *fallback) {
    if (!jget(a, key)) return fallback;
    NSNumber *v = jnum(a, key);
    if (v) return v;
    NSString *s = jstr(a, key).trimmed;
    if (!s.length && [jget(a, key) isKindOfClass:[NSString class]]) return nil;
    if (![s matches:@"[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?"]) Fail(@"参数不正确：%@ 应为数字", key);
    return @(s.doubleValue);
}
static NSNumber *countArg(NSDictionary *a) {
    if (!jget(a, @"count")) return nil;
    NSNumber *n = numberArg(a, @"count", nil);
    if (!n || n.doubleValue != floor(n.doubleValue)) Fail(@"参数不正确：count 应为整数");
    if (n.doubleValue < 1 || n.doubleValue > MaxCount) Fail(@"参数不正确：count 须在 1–%d 之间", MaxCount);
    return @(n.intValue);
}
static NSString *textArg(NSDictionary *a, NSString *key, NSString *fallback) {
    if (jnum(a, key)) return [a[key] stringValue];
    if (jget(a, key)) {
        if (![a[key] isKindOfClass:[NSString class]]) Fail(@"参数不正确：%@ 应为文字", key);
        return a[key];
    }
    if (!fallback) Fail(@"参数不正确：%@ 不能为空", key);
    return fallback;
}
static BOOL boolArg(NSDictionary *a, NSString *key, BOOL fallback) {
    if (!jget(a, key)) return fallback;
    if (!IsBool(a[key])) Fail(@"参数不正确：%@ 应为 true 或 false", key);
    return jbool(a, key);
}
/// 界面和联机消息传 detail，主持工具也接受逐项传参。装备状态和位置只能用相应动作改变。
static OD *edited(id x, NSDictionary *args) {
    BOOL full = jget(args, @"detail") != nil;
    NSDictionary *a = full ? jmap(args, @"detail") : args;
    if (full && !validItem(a)) Fail(@"物品的名称、数量、重量或说明不合要求");
    NSString *kind = textArg(a, @"kind", full ? @"other" : jtext(x, @"kind") ?: @"other").lowercaseString;
    if (!kindValid(kind)) Fail(@"没有这种物品分类");
    NSString *note = textArg(a, @"note", full ? @"" : jstr(x, @"note")).trimmed;
    BOOL box = boolArg(a, full ? @"container" : @"is_container", !full && jbool(x, @"container"));
    OD *next = With(x, @"name", textArg(a, @"name", x[@"name"]).trimmed, @"count", countArg(a) ?: @(qty(x)),
        @"kind", IS(kind, "other") ? nil : kind, @"note", note.length ? note : nil,
        @"weight", numberArg(a, @"weight", full ? nil : jnum(x, @"weight")), @"capacity", numberArg(a, @"capacity", full ? nil : jnum(x, @"capacity")),
        @"container", box ? @YES : nil, @"inside", box ? nil : jtext(x, @"inside"), nil);
    if (!validItem(next)) Fail(@"物品的名称、数量、重量或说明不合要求");
    return next;
}
static OD *statusEvent(NSString *seat, NSDictionary *state, NSArray *list, NSString *note, id vis) {
    return Event(@"status", @"seatId", seat, @"set", list ? carrying(state, list) : [OD new], @"note", note, @"vis", vis ?: @"public", nil);
}
static OD *stashEvent(NSArray *list, NSString *note) {
    return Event(@"stash", @"items", list, @"note", note, @"vis", @"public", nil);
}
NSString *BagAction(ActionContext *ctx, NSDictionary *a) {
    // 会话在写入锁内调用。所有改动先在副本上算完，一次写入双方的事件。
    GameState *s = ctx.state();
    OD *who = FindSeat(s, textArg(a, jget(a, @"character") ? @"character" : @"investigator", nil));
    NSString *seat = who[@"id"], *me = SeatName(who), *action = textArg(a, @"action", @"");
    NSArray *options = @[@"use", @"drop", @"give", @"stash", @"take", @"equip", @"unequip", @"store", @"add", @"edit", @"discard"];
    if (![options containsObject:action]) Fail(@"参数不正确：action 只能是 %@", Join(options, @"、"));
    NSString *text = textArg(a, @"item", nil), *box = textArg(a, @"container", @"");
    NSNumber *count = countArg(a);
    OD *to = IS(action, "give") ? FindSeat(s, textArg(a, @"to", nil)) : nil;
    if ([to[@"id"] isEqual:seat]) Fail(@"不能转交给自己");
    BOOL secret = boolArg(a, @"secret", NO);
    OD *st = s.status[seat];
    if (!st) Fail(@"%@已经离场", me);
    NSMutableArray *mine = [BagHeld(st) mutableCopy];
    NSString *note = @"", *result;
    if (IS(action, "add")) {
        if (text.blank) Fail(@"物品名称不能为空");
        addItems(mine, @[count ? F(@"%@×%@", text, count) : text]);
        note = F(@"获得：%@", count.intValue > 1 ? F(@"%@×%@", text, count) : text);
        result = F(@"%@获得%@", me, text);
    } else if (IS(action, "edit")) {
        id x = byId(mine, text);
        if (!x) Fail(@"这件物品已经不在背包里了");
        OD *next = edited(x, a);
        mine[[mine indexOfObjectIdenticalTo:x]] = next;
        if (!jbool(next, @"container")) mine = [tidy(mine) mutableCopy];
        if (![x[@"name"] isEqual:next[@"name"]] || qty(x) != qty(next)) note = F(@"（手动修正）%@ 改为 %@", BagFormat(x), BagFormat(next));
        result = F(@"已修改%@", next[@"name"]);
    } else if (IS(action, "take") || IS(action, "discard")) {
        NSMutableArray *stash = [(s.stash ?: @[]) mutableCopy];
        NSArray *taken = takeItems(stash, findItem(stash, text), count);
        NSString *what = names(taken);
        if (IS(action, "discard")) {
            ctx.emit(@[stashEvent(stash, F(@"移除 %@", what))]);
            return F(@"公共物品里的%@已移除", what);
        }
        pack(mine, taken, NO);
        ctx.emit(@[statusEvent(seat, st, mine, @"", nil), stashEvent(stash, F(@"%@取走 %@", me, what))]);
        return F(@"%@从公共物品里取走了%@", me, what);
    } else {
        id x = findItem(mine, text);
        NSString *name = x[@"name"];
        if (IS(action, "equip") || IS(action, "unequip")) {
            BOOL on = IS(action, "equip");
            result = F(@"%@%@%@", me, on ? @"装备了" : @"收起了", name);
            if (jbool(x, @"equipped") == on) return result;
            mine[[mine indexOfObjectIdenticalTo:x]] = With(x, @"equipped", on ? @YES : nil, @"inside", on ? nil : jtext(x, @"inside"), nil);
            note = F(@"%@ %@", on ? @"装备" : @"收起", name);
        } else if (IS(action, "store")) {
            id into = box.length ? findItem(mine, box) : nil;
            storeItem(ctx.system, mine, x, into[@"id"], count);
            result = into ? F(@"%@把%@放进了%@", me, name, into[@"name"]) : F(@"%@取出了%@", me, name);
        } else if (IS(action, "use")) {
            if (!IS(BagKind(ctx.system, x), "consumable")) {
                ctx.emit(@[statusEvent(seat, st, nil, F(@"使用 %@", name), nil)]);
                return F(@"%@使用了%@", me, name);
            }
            NSArray *taken = takeItems(mine, x, count ?: @1);
            int left = qty(x) - qty(taken[0]);
            result = F(@"%@使用了%@，%@", me, names(taken), left ? F(@"还剩 %d", left) : @"已经用完");
            note = F(@"使用 %@（%@）", names(taken), left ? F(@"剩 %d", left) : @"已用完");
        } else {
            NSArray *taken = takeItems(mine, x, count);
            NSString *what = names(taken);
            if (IS(action, "give")) {
                OD *other = s.status[to[@"id"]];
                if (!other) Fail(@"%@已经离场", SeatName(to));
                NSMutableArray *theirs = [BagHeld(other) mutableCopy];
                pack(theirs, taken, NO);
                id vis = secret ? Obj(@"seats", @[seat, to[@"id"]], nil) : nil;
                ctx.emit(@[statusEvent(seat, st, mine, F(@"把 %@ 交给%@", what, SeatName(to)), vis), statusEvent(to[@"id"], other, theirs, @"", vis)]);
                return F(@"%@把%@交给了%@", me, what, SeatName(to));
            }
            if (IS(action, "stash")) {
                NSMutableArray *stash = [(s.stash ?: @[]) mutableCopy];
                pack(stash, taken, NO);
                ctx.emit(@[statusEvent(seat, st, mine, @"", nil), stashEvent(stash, F(@"%@放入 %@", me, what))]);
                return F(@"%@把%@放进了公共物品", me, what);
            }
            note = F(@"丢弃 %@", what);
            result = F(@"%@丢下了%@", me, what);
        }
    }
    ctx.emit(@[statusEvent(seat, st, mine, note, nil)]);
    return result;
}

OD *BagOnCard(NSDictionary *card, NSDictionary *args) {
    GameState *s = [GameState new];
    s.seats = @[Obj(@"id", @"card", @"character", card, nil)];
    s.status = Obj(@"card", InitialStatus(card), nil);
    ActionContext *ctx = [ActionContext new];
    ctx.system = SystemOf(card);
    ctx.state = ^{ return s; };
    __block OD *next = Copy(card);
    ctx.emit = ^(NSArray *events) {
        for (id e in events) if (IS(e[@"type"], "status")) next = BagPatch(next, e[@"set"]);
    };
    BagAction(ctx, With(args, @"character", @"card", nil));
    return next;
}

// ---------- shared/spec/bag.json ----------

id BagSpec(NSString *fn, id x, Rng rng) {
    if (IS(fn, "bagParse")) return parseItem(x);
    if (IS(fn, "bagOf")) return BagHeld(x);
    if (IS(fn, "bagWrite")) return writeBag(x);
    if (IS(fn, "bagKnown")) return knownGear(SystemOf(x), x[@"name"]) ?: [NSNull null];
    if (IS(fn, "bagLoad")) return BagLoad(x, BagHeld(x));
    if (IS(fn, "bagDescribe")) return describe(x);
    if (IS(fn, "bagMerge")) return mergeBags(x[@"latest"], x[@"before"], x[@"now"]);
    if (IS(fn, "bagPatch")) {
        // 与跑团时一样回放状态事件，同时核对背包之外的字段。
        OD *seat = Obj(@"id", @"p1", @"character", @{}, nil);
        OD *start = Event(@"status", @"seatId", @"p1", @"set", x[@"status"], nil);
        OD *change = Event(@"status", @"seatId", @"p1", @"set", x[@"set"], nil);
        return Replay(@[seat], @[start, change]).status[@"p1"];
    }
    if (IS(fn, "bagMove")) {
        NSMutableArray *from = [x[@"from"] mutableCopy], *to = [x[@"to"] mutableCopy];
        pack(to, takeItems(from, findItem(from, x[@"id"]), jnum(x, @"count")), NO);
        return Obj(@"from", from, @"to", to, nil);
    }
    NSMutableArray *list = [jarr(x, @"bag") mutableCopy];
    if (IS(fn, "bagAdd")) addItems(list, x[@"add"]);
    else if (IS(fn, "bagRemove")) {
        NSArray *removed = removeItems(list, x[@"remove"]);
        return Obj(@"list", list, @"removed", removed, nil);
    } else if (IS(fn, "bagStore")) storeItem(SystemOf(x), list, findItem(list, x[@"id"]), jtext(x, @"box"), jnum(x, @"count"));
    else Fail(@"未知背包用例 %@", fn);
    return list;
}
