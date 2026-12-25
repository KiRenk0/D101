#import "Events.h"
#import "Coc.h"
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
- (NSArray *)investigators { return Where(_seats, ^BOOL(OD *s) { return ![s[@"id"] isEqual:KP] && jget(s, @"character"); }); }
- (OD *)turn {
    NSArray *order = jarr(_combat, @"order");
    int i = jint(_combat, @"turn");
    return i >= 0 && i < (int)order.count ? order[i] : nil;
}
@end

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
    NSMutableArray *seats = [base mutableCopy], *clues = [NSMutableArray new];
    OD *status = [OD new];
    for (OD *s in seats) if (jget(s, @"character")) status[s[@"id"]] = InitialStatus(s[@"character"]);
    g.events = LiveEvents(log);
    for (OD *e in g.events) {
        NSString *type = jstr(e, @"type");
        if ([type isEqual:@"message"] || [type isEqual:@"check"]) continue;
        if ([type isEqual:@"status"]) {
            NSString *id = jstr(e, @"seatId");
            if (!status[id]) continue;
            OD *next = Copy(status[id]), *set = jmap(e, @"set");
            for (NSString *k in set) next[k] = set[k];
            status[id] = next;
        } else if ([type isEqual:@"scene"]) g.scene = Obj(@"title", jstr(e, @"title"), @"description", jstr(e, @"description"), @"time", jtext(e, @"time"), nil);
        else if ([type isEqual:@"clue"]) {
            [clues filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OD *c, NSDictionary *b) { return ![jstr(c, @"clueId") isEqual:jstr(e, @"clueId")]; }]];
            [clues addObject:e];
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
    g.lastSeq = jint(log.lastObject, @"seq");
    return g;
}

/// 摘要和 AI 助理对话可能含模组内幕，不论标记为何，一律只给 KP
static BOOL inner(NSDictionary *e) { return is(e, @"summary") || is(e, @"assistant"); }

NSArray *VisibleLog(NSArray *log, NSString *viewer) {
    if ([viewer isEqual:KP]) return log;
    return Where(log, ^BOOL(OD *e) { return !inner(e) && CanSee(jget(e, @"vis"), viewer); });
}

OD *StampEvent(int lastSeq, NSDictionary *body, NSString *by, id vis) {
    return With(body, @"vis", inner(body) ? @"kp" : vis ?: jget(body, @"vis") ?: @"public", @"by", by, @"id", NewId(), @"seq", @(lastSeq + 1), @"ts", @(NowMs()), nil);
}

NSArray *LogForDevice(NSArray *log, NSString *viewer, int after) {
    return Each(VisibleLog(log, viewer), ^id(OD *e) {
        if (jint(e, @"seq") <= after) return nil;
        if (is(e, @"seat")) {
            OD *s = e[@"seat"], *c = jget(s, @"character");
            if (!c || [s[@"id"] isEqual:viewer]) return e;
            OD *r = jget(c, @"rpg");
            if (r) r = RpgSheetFrom(Obj(@"origin", r[@"origin"], @"level", r[@"level"], @"armor", r[@"armor"], @"headArmor", r[@"headArmor"], nil));
            return With(e, @"seat", With(s, @"character", With(c, @"playerName", @"", @"residence", @"", @"birthplace", @"", @"skills", @{}, @"weapons", @[], @"items", @[], @"cash", @"", @"backstory", @"", @"settled", nil, @"rpg", r, nil), nil), nil);
        }
        if (is(e, @"status") && ![e[@"seatId"] isEqual:viewer]) {
            OD *set = e[@"set"], *r = jget(set, @"rpg");
            return With(e, @"set", With(set, @"ticked", nil, @"skills", nil, @"items", nil, @"rpg", r ? With(r, @"resources", @{}, nil) : nil, nil), nil);
        }
        return e;
    });
}
