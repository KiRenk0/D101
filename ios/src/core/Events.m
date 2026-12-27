#import "Events.h"
#import "Bag.h"
#import "Battle.h"
#import "Coc.h"
#import "Fight.h"
#import "Rpg.h"

NSString *const KP = @"kp";

OD *SeatFrom(id x) {
    if (!jtext(x, @"id")) Fail(@"座位的格式不正确");
    return Obj(@"id", x[@"id"], @"name", jstr(x, @"name"), @"control", jtext(x, @"control") ?: @"local", @"character", jget(x, @"character") ? CharacterFrom(x[@"character"]) : nil, nil);
}
NSString *SeatName(NSDictionary *s) { return jtext(jget(s, @"character"), @"name") ?: jstr(s, @"name"); }

BOOL CanSee(id vis, NSString *viewer) {
    if ([viewer isEqual:KP] || !vis || [vis isEqual:@"public"]) return YES;
    return [jarr(vis, @"seats") containsObject:viewer];
}

OD *Event(NSString *type, id key, ...) {
    OD *o = Obj(@"type", type, nil);
    va_list a;
    va_start(a, key);
    while (key) {
        id v = va_arg(a, id);
        if (v) o[key] = v;
        key = va_arg(a, id);
    }
    va_end(a);
    return o;
}

@implementation GameState
- (OD *)seat:(NSString *)id { return First(_seats, ^BOOL(OD *s) { return [s[@"id"] isEqual:id]; }); }
- (OD *)board { return _activeMap.length ? jget(_maps, _activeMap) : nil; }
- (NSArray *)investigators { return Where(_seats, ^BOOL(OD *s) { return ![s[@"id"] isEqual:KP] && jget(s, @"character"); }); }
- (OD *)turn {
    NSArray *order = jarr(_combat, @"order");
    int i = jint(_combat, @"turn");
    return i >= 0 && i < (int)order.count ? order[i] : nil;
}
@end

/// 换掉编号相同的一条，位置不变；没有时加在末尾。gone 时去掉
static void put(NSMutableArray *list, OD *e, NSString *key, BOOL gone) {
    NSString *id = jstr(jget(e, key), @"id");
    NSUInteger i = [list indexOfObjectPassingTest:^BOOL(OD *x, NSUInteger n, BOOL *stop) { return [jstr(x[key], @"id") isEqual:id]; }];
    if (gone) { if (i != NSNotFound) [list removeObjectAtIndex:i]; }
    else if (i != NSNotFound) list[i] = e;
    else [list addObject:e];
}

static BOOL is(NSDictionary *e, NSString *type) { return [jstr(e, @"type") isEqual:type]; }

NSArray *LiveEvents(NSArray *log) {
    NSMutableArray *out = [NSMutableArray new];
    for (OD *e in log) {
        if (!is(e, @"retract")) { [out addObject:e]; continue; }
        int from = jint(e, @"fromSeq");
        while (out.count && jint(out.lastObject, @"seq") >= from) [out removeLastObject];
    }
    return out;
}

GameState *Replay(NSArray *base, NSArray *log) {
    GameState *g = [GameState new];
    NSMutableArray *seats = [base mutableCopy], *clues = [NSMutableArray new], *handouts = [NSMutableArray new], *clocks = [NSMutableArray new], *pins = [NSMutableArray new], *links = [NSMutableArray new];
    OD *status = [OD new], *maps = [OD new];
    g.stash = @[];
    g.activeMap = @"";
    for (OD *s in seats) if (jget(s, @"character")) status[s[@"id"]] = InitialStatus(s[@"character"]);
    g.events = LiveEvents(log);
    for (OD *e in g.events) {
        NSString *type = jstr(e, @"type");
        if ([type isEqual:@"message"] || [type isEqual:@"check"]) continue;
        if ([type isEqual:@"status"]) {
            NSString *id = jstr(e, @"seatId");
            if (!status[id]) continue;
            OD *set = jmap(e, @"set"), *next = Copy(BagPatch(status[id], set));
            for (NSString *k in set) {
                if ([k isEqual:@"items"] || [k isEqual:@"bag"]) continue;
                // 空表表示已经没有限时状态或弹药记录
                if (([k isEqual:@"conditionRounds"] || [k isEqual:@"ammo"]) && ![jmap(set, k) count]) [next removeObjectForKey:k];
                else next[k] = set[k];
            }
            status[id] = next;
        } else if ([type isEqual:@"scene"]) g.scene = Obj(@"title", jstr(e, @"title"), @"description", jstr(e, @"description"), @"time", jtext(e, @"time"), nil);
        else if ([type isEqual:@"clue"]) {
            [clues filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OD *c, NSDictionary *b) { return ![jstr(c, @"clueId") isEqual:jstr(e, @"clueId")]; }]];
            [clues addObject:e];
        } else if ([type isEqual:@"handout"]) {
            [handouts filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OD *h, NSDictionary *b) { return ![jstr(h, @"handoutId") isEqual:jstr(e, @"handoutId")]; }]];
            [handouts addObject:e];
        } else if ([type isEqual:@"stash"]) g.stash = jarr(e, @"items");
        else if ([type isEqual:@"map"]) {
            NSString *id = jstr(e, @"mapId");
            // 坏掉的地图事件跳过，不能让整局打不开
            if (id.length && Try(^{ maps[id] = BattleApply(maps[id], e); })) continue;
            if (jbool(e, @"active") || !id.length) g.activeMap = id;
        } else if ([type isEqual:@"clock"]) put(clocks, e, @"clock", jbool(e, @"removed"));
        else if ([type isEqual:@"wall"]) {
            NSString *gone = jtext(e, @"removed");
            if (jget(e, @"pin")) put(pins, e, @"pin", NO);
            else if (jget(e, @"link")) put(links, e, @"link", NO);
            else if (gone) {
                [pins filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OD *x, NSDictionary *b) { return ![jstr(x[@"pin"], @"id") isEqual:gone]; }]];
                // 拿掉卡时，连着它的线一并消失
                [links filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OD *x, NSDictionary *b) {
                    OD *l = x[@"link"];
                    return ![jstr(l, @"id") isEqual:gone] && ![jstr(l, @"from") isEqual:gone] && ![jstr(l, @"to") isEqual:gone];
                }]];
            }
        } else if ([type isEqual:@"safety"]) {
            NSString *kind = jstr(e, @"kind");
            if ([kind isEqual:@"pause"] || [kind isEqual:@"resume"]) g.paused = [kind isEqual:@"pause"];
        } else if ([type isEqual:@"vote"]) {
            if (!jget(e, @"counts") && !jbool(e, @"cancelled")) g.vote = e;
            else if ([jstr(g.vote, @"voteId") isEqual:jstr(e, @"voteId")]) g.vote = nil;
        } else if ([type isEqual:@"combat"]) g.combat = jget(e, @"combat");
        else if ([type isEqual:@"summary"]) g.summary = Obj(@"upToSeq", @(jint(e, @"upToSeq")), @"text", jstr(e, @"text"), nil);
        else if ([type isEqual:@"seat"]) {
            OD *seat = jget(e, @"seat");
            NSString *id = jstr(seat, @"id");
            NSUInteger i = [seats indexOfObjectPassingTest:^BOOL(OD *s, NSUInteger n, BOOL *stop) { return [s[@"id"] isEqual:id]; }];
            if (jbool(e, @"removed")) {
                if (i != NSNotFound) [seats removeObjectAtIndex:i];
                continue;
            }
            OD *old = i == NSNotFound ? nil : seats[i], *card = jget(seat, @"character");
            if (old) seats[i] = seat; else if (id.length) [seats addObject:seat];
            if (card && ![jget(jget(old, @"character"), @"id") isEqual:jget(card, @"id")]) status[id] = InitialStatus(card);
        }
    }
    g.seats = seats;
    g.status = status;
    g.clues = clues;
    g.handouts = handouts;
    g.maps = maps;
    g.clocks = clocks;
    g.pins = pins;
    g.links = links;
    g.lastSeq = jint(log.lastObject, @"seq");
    return g;
}

/// 摘要和 AI 助理对话可能含模组内幕，不论标记为何，一律只给 KP
static BOOL inner(NSDictionary *e) { return is(e, @"summary") || is(e, @"assistant"); }

NSArray *VisibleLog(NSArray *log, NSString *viewer) {
    if ([viewer isEqual:KP]) return log;
    return Where(log, ^BOOL(OD *e) { return !inner(e) && CanSee(jget(e, @"vis"), viewer); });
}

NSArray *LogWithMaps(NSArray *log, NSString *viewer, int after) {
    NSArray *seen = Where(VisibleLog(log, viewer), ^BOOL(OD *e) { return jint(e, @"seq") > after; });
    if ([viewer isEqual:KP]) return seen;
    NSArray *maps = BattleParty(log, after);
    return maps.count ? Sorted([seen arrayByAddingObjectsFromArray:maps], ^NSComparisonResult(id a, id b) { return [a[@"seq"] compare:b[@"seq"]]; }) : seen;
}

OD *StampEvent(int lastSeq, NSDictionary *body, NSString *by, id vis) {
    return With(body, @"vis", inner(body) || is(body, @"map") ? @"kp" : vis ?: jget(body, @"vis") ?: @"public", @"by", by, @"id", NewId(), @"seq", @(lastSeq + 1), @"ts", @(NowMs()), nil);
}

NSArray *LogForDevice(NSArray *log, NSString *viewer, int after) {
    return Each(LogWithMaps(log, viewer, after), ^id(OD *e) {
        if (is(e, @"combat") && jget(e, @"combat")) return With(e, @"combat", PublicCombat(e[@"combat"], viewer), nil);
        if (is(e, @"seat")) {
            OD *s = e[@"seat"], *c = jget(s, @"character");
            if (!c || [s[@"id"] isEqual:viewer]) return e;
            OD *r = jget(c, @"rpg");
            if (r) r = RpgSheetFrom(Obj(@"origin", r[@"origin"], @"level", r[@"level"], @"armor", r[@"armor"], @"headArmor", r[@"headArmor"], nil));
            return With(e, @"seat", With(s, @"character", With(c, @"playerName", @"", @"residence", @"", @"birthplace", @"", @"skills", @{}, @"weapons", @[], @"items", @[], @"bag", nil, @"carryMax", nil, @"cash", @"", @"backstory", @"", @"settled", nil, @"rpg", r, nil), nil), nil);
        }
        if (is(e, @"status") && ![e[@"seatId"] isEqual:viewer]) {
            OD *set = e[@"set"], *r = jget(set, @"rpg");
            return With(e, @"set", With(set, @"ticked", nil, @"skills", nil, @"items", nil, @"bag", nil, @"ammo", nil, @"rpg", r ? With(r, @"resources", @{}, nil) : nil, nil), nil);
        }
        return e;
    });
}
