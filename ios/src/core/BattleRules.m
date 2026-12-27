#import "BattlePrivate.h"
#import "Coc.h"
#import "Rpg.h"
#import "Bag.h"

NSString *bTurn(GameState *game) {
    return game.combat ? F(@"%d-%d",jint(game.combat,@"round"),jint(game.combat,@"turn")) : nil;
}
static NSNumber *speedOf(NSDictionary *card) {
    if (!card) return nil;
    NSString *system = SystemOf(card);
    NSDictionary *rpg = card[@"rpg"];
    if ([system isEqual:@"coc7"]) return @(5 * jint(DerivedOf(card),@"mov"));
    if ([system isEqual:@"dnd5e"]) {
        int v = jint(RpgOrigin(system,jstr(rpg,@"origin")),@"speed");
        return @(v > 0 ? v : 30);
    }
    if ([system isEqual:@"cpred"] && jnum(rpg[@"stats"],@"移动")) return @(2 * jdbl(rpg[@"stats"],@"移动"));
    return nil;
}
NSNumber *BattleLeft(GameState *game, NSDictionary *token) {
    NSString *turn = bTurn(game);
    if (!turn) return nil;
    NSString *seat = jtext(token,@"seatId");
    NSNumber *speed = jnum(token,@"speed") ?: (seat ? speedOf([game seat:seat][@"character"]) : nil);
    double scale = jdbl(game.board[@"map"],@"cellSize");
    if (!speed || scale <= 0) return nil;
    double moved = [turn isEqual:token[@"turn"]] ? jint(token,@"moved") : 0;
    double left = floor(speed.doubleValue/scale + 1e-9) - moved;
    return @(left <= 0 ? 0 : left >= INT_MAX ? INT_MAX : (int)left);
}
NSString *BattleLength(NSDictionary *map, int cells) {
    NSString *unit = jstr(map,@"unit");
    if (!unit.length || [unit isEqual:@"格"]) return F(@"%d 格",cells);
    return F(@"%d 格（%@ %@）",cells,BagNumber(cells*jdbl(map,@"cellSize")),unit);
}

OD *bToken(NSDictionary *s, NSString *key) {
    return First(s[@"tokens"],^BOOL(id t) { return [t[@"id"] isEqual:key]; });
}
OD *bFind(NSDictionary *s, NSString *text) {
    NSString *n = text.trimmed;
    OD *exact = First(s[@"tokens"],^BOOL(id t) { return [t[@"id"] isEqual:n] || [t[@"name"] isEqual:n]; });
    if (exact || n.length <= 1) return exact;
    NSArray *near = Where(s[@"tokens"],^BOOL(id t) { return [t[@"name"] has:n] || [n has:t[@"name"]]; });
    return near.count == 1 ? near[0] : nil;
}
OD *bNewToken(NSDictionary *s, NSDictionary *seat, NSString *name, BCell at) {
    NSString *key = seat[@"id"] ?: name;
    if (!seat) for (int n = 2; bToken(s,key); n++) key = F(@"%@#%d",name,n);
    return Obj(@"id",key,@"name",seat ? SeatName(seat) : name,@"x",@(at.x),@"y",@(at.y),@"seatId",seat[@"id"],nil);
}
static BOOL sees(const BGrid *g, id a, id b) {
    BCell base = bAt(b); int n = bSize(b);
    for (int y = base.y; y < base.y+n; y++) for (int x = base.x; x < base.x+n; x++)
        if (bCanSee(g,bAt(a),bSize(a),(BCell){x,y})) return YES;
    return NO;
}
static int distance(id a, id b) { return bDist(bAt(a),bAt(b),bSize(a),bSize(b)); }
NSString *BattleRange(GameState *game, NSString *fromId, NSString *toId) {
    NSDictionary *s = game.board;
    OD *a = bFind(s,fromId), *b = bFind(s,toId);
    if (!a || !b || [a[@"id"] isEqual:b[@"id"]]) return @"";
    BGrid g; bGrid(&g,s[@"map"],NO);
    return F(@"\n地图：%@与%@相距 %@%@",a[@"name"],b[@"name"],BattleLength(s[@"map"],distance(a,b)),sees(&g,a,b) ? @"" : @"，视线被挡住，请判断是否合理");
}

// 取与目标距离最接近的空位，距离相同时按行列顺序。
static BOOL freeCell(NSDictionary *s, BCell near, int distance, BCell *out) {
    BGrid g; bGrid(&g,s[@"map"],NO);
    for (id t in s[@"tokens"]) bOccupy(&g,t,NO);
    if (!bInside(&g,near.x,near.y)) {
        for (int i = 0; i < g.w*g.h; i++) {
            BCell c = {i%g.w,i/g.w};
            if (bStop(&g,c,1)) { *out = c; return YES; }
        }
        return NO;
    }
    BWalk r; bWalk(&g,near,1,BAny,-1,&r);
    int best = INT_MAX;
    for (int i = 0; i < g.w*g.h; i++) {
        BCell c = {i%g.w,i/g.w};
        if (r.cost[i] < 0 || !bStop(&g,c,1)) continue;
        int d = abs(bDist(near,c,1,1)-distance);
        if (d < best) { best = d; *out = c; }
    }
    return best != INT_MAX;
}
static OD *lead(NSDictionary *s) { return First(s[@"tokens"],^BOOL(id t) { return jtext(t,@"seatId") != nil; }); }
void bPlaceParty(OD *s, GameState *game) {
    NSDictionary *m = s[@"map"];
    for (id seat in game.investigators) {
        NSString *key = seat[@"id"];
        if (bToken(s,key) || [game.status[key][@"life"] isEqual:@"dead"]) continue;
        id anchor = lead(s) ?: First(m[@"labels"],^BOOL(id l) { return [jstr(l,@"text") has:@"入口"]; });
        BCell near = {-1,-1}, at;
        if (anchor) near = bAt(anchor);
        else {
            id first = jarr(m,@"areas").count ? m[@"areas"][0] : nil; BCell a,b;
            if (bParse(jstr(first,@"from"),&a) && bParse(jstr(first,@"to"),&b)) near = bMin(a,b);
        }
        if (freeCell(s,near,0,&at)) s[@"tokens"] = [s[@"tokens"] arrayByAddingObject:bNewToken(s,seat,nil,at)];
    }
}
OD *BattlePlace(GameState *game, NSDictionary *combat) {
    OD *old = game.board;
    if (!old) return nil;
    OD *s = Copy(old); bPlaceParty(s,game);
    OD *first = lead(s);
    if (first) for (id x in jarr(combat,@"order")) {
        NSString *name = jstr(x,@"name"); BCell at;
        if (jtext(x,@"seatId") || bFind(s,name) || !freeCell(s,bAt(first),6,&at)) continue;
        s[@"tokens"] = [s[@"tokens"] arrayByAddingObject:bNewToken(s,nil,name,at)];
    }
    if ([s[@"tokens"] isEqual:old[@"tokens"]]) return nil;
    bLook(s,nil,nil);
    return bSince(old,s,nil,nil,NO);
}
NSString *BattlePlaceText(GameState *game, NSDictionary *event) {
    NSArray *placed = Each(event[@"tokens"],^id(id t) {
        if (jtext(t,@"seatId") || bToken(game.board,t[@"id"])) return nil;
        return F(@"%@ %@",t[@"name"],bName(bAt(t)));
    });
    return placed.count ? F(@"。棋子暂放在：%@，位置不对请用 move_token 调整",Join(placed,@"、")) : @"";
}

NSString *BattleDescribe(NSDictionary *state, BOOL kp) {
    NSDictionary *s = kp ? state : BattlePublic(state);
    if (!s) return @"";
    NSDictionary *m = s[@"map"]; BGrid g; bGrid(&g,m,NO);
    NSString *head = F(@"地图《%@》：%d×%d 格，每格 %@ %@，左上角 A1，右下角 %@",m[@"title"],g.w,g.h,BagNumber(jdbl(m,@"cellSize")),jtext(m,@"unit") ?: @"格",BattleCell(g.w-1,g.h-1));
    NSMutableArray *lines = [NSMutableArray arrayWithObject:head];
    void (^line)(NSString *,NSArray *) = ^(NSString *label, NSArray *list) {
        if (list.count) [lines addObject:F(@"%@：%@",label,Join(list,@"；"))];
    };
    line(@"区域",Each(m[@"areas"],^id(id a) { return F(@"%@ %@–%@",a[@"name"],a[@"from"],a[@"to"]); }));
    NSArray *tokens = s[@"tokens"];
    line(@"棋子",Each(Take(tokens,30),^id(id t) {
        int n = bSize(t);
        return F(@"%@ %@%@%@",t[@"name"],bName(bAt(t)),n > 1 ? F(@"（占 %d×%d）",n,n) : @"",kp && jbool(t,@"hidden") ? @"（隐藏）" : @"");
    }));
    // 只保留最近的十二对，距离相同的按棋子顺序排列。
    NSMutableArray *pairs = [NSMutableArray new];
    for (id a in tokens) if (jtext(a,@"seatId")) for (id b in tokens) if (!jtext(b,@"seatId")) {
        int d = distance(a,b), i = pairs.count;
        while (i > 0 && [pairs[i-1][0] intValue] > d) i--;
        if (i < 12) {
            [pairs insertObject:@[@(d),a,b] atIndex:i];
            if (pairs.count > 12) [pairs removeLastObject];
        }
    }
    NSMutableArray *distances = [NSMutableArray new];
    for (NSArray *p in pairs) {
        NSString *far = BattleLength(m,[p[0] intValue]);
        [distances addObject:F(@"%@–%@ %@%@",p[1][@"name"],p[2][@"name"],far,sees(&g,p[1],p[2]) ? @"" : @"，视线被挡")];
    }
    line(@"距离",distances);
    NSArray *doors = Where(m[@"edges"],^BOOL(id e) { return [jstr(e,@"kind") isEqual:@"door"]; });
    line(@"门",Each(Take(doors,20),^id(id e) {
        return F(@"%@ %@%@%@",bName(bAt(e)),[e[@"side"] isEqual:@"n"] ? @"上边" : @"左边",jbool(e,@"open") ? @"开着" : @"关着",kp && jbool(e,@"secret") ? @"，暗门" : @"");
    }));
    line(@"标注",Each(Take(m[@"labels"],30),^id(id l) {
        return F(@"%@ %@%@",bName(bAt(l)),l[@"text"],kp && jbool(l,@"secret") ? @"（仅KP）" : @"");
    }));
    return Join(lines,@"\n");
}
