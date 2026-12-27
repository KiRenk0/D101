#import "BattlePrivate.h"

// 每行四格共用一个十六进制字符，最左格在高位。空串表示全部。
BOOL BattleHas(NSString *set, int width, int x, int y) {
    if (width < 1 || width > BSide || x < 0 || x >= width || y < 0 || y >= BSide) return NO;
    if (!set.length) return YES;
    int i = y*((width+3)/4) + x/4;
    if (i >= set.length) return NO;
    unichar c = [set characterAtIndex:i];
    int n = c >= '0' && c <= '9' ? c-'0' : c >= 'a' && c <= 'f' ? c-'a'+10 : 0;
    return (n & (8 >> (x%4))) != 0;
}
NSString *bEncode(int w, int h, BOOL (^has)(int x, int y)) {
    if (w < 1 || w > BSide || h < 1 || h > BSide) Fail(@"地图的大小不合要求");
    char digits[BCount/4]; int n = 0;
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x += 4) {
        int bits = 0;
        for (int k = 0; k < 4 && x+k < w; k++) if (has(x+k,y)) bits |= 8 >> k;
        digits[n++] = "0123456789abcdef"[bits];
    }
    return [[NSString alloc] initWithBytes:digits length:n encoding:NSASCIIStringEncoding];
}

OD *BattleApply(NSDictionary *old, NSDictionary *event) {
    OD *s = old ? Copy(old) : Obj(@"map",@{},@"tokens",@[],@"tiles",@{},@"tileHead",@"",@"explored",@"",@"visible",@"",nil);
    if (jget(event,@"map")) {
        NSDictionary *map = jmap(event,@"map");
        BGrid g; bGrid(&g,map,NO);
        s[@"map"] = map;
    }
    if (jget(event,@"tokens")) {
        NSArray *tokens = jarr(event,@"tokens");
        for (id t in tokens) if (!jtext(t,@"id") || ![jget(t,@"name") isKindOfClass:[NSString class]]) Fail(@"地图的棋子数据不正确");
        s[@"tokens"] = tokens;
    }
    for (NSString *k in @[@"visible",@"explored"]) if (jget(event,k)) {
        if (![event[k] isKindOfClass:[NSString class]]) Fail(@"地图的迷雾数据不正确");
        s[k] = event[k];
    }
    if (jget(event,@"tileHead") && ![event[@"tileHead"] isEqual:s[@"tileHead"]]) {
        s[@"tileHead"] = jstr(event,@"tileHead"); s[@"tiles"] = @{};
    }
    if (jget(event,@"tiles")) {
        NSDictionary *more = jmap(event,@"tiles");
        if (![s[@"tiles"] count]) s[@"tiles"] = more;
        else if (more.count) {
            OD *tiles = Copy(s[@"tiles"]); [tiles addEntriesFromDictionary:more]; s[@"tiles"] = tiles;
        }
    }
    return s;
}

// 只在执行动作时计算视野，重放时直接采用事件中的快照。
void bLook(OD *s, NSDictionary *walker, NSArray *via) {
    NSDictionary *map = s[@"map"];
    NSString *fog = map[@"fog"], *known = s[@"explored"];
    if ([fog isEqual:@"manual"]) { s[@"visible"] = known; return; }
    if (![fog isEqual:@"sight"]) { s[@"visible"] = @""; s[@"explored"] = @""; return; }
    BGrid g; bGrid(&g,map,NO);
    int w = g.w, h = g.h;
    unsigned char view[BCount] = {0}, *flags = view;
    for (id t in s[@"tokens"]) if (jtext(t,@"seatId")) bView(&g,bAt(t),bSize(t),jintOr(t,@"sight",BAny),flags);
    s[@"visible"] = bEncode(w,h,^BOOL(int x,int y) { return flags[y*w+x]; });
    if (walker) for (NSString *cell in via) bView(&g,bCell(cell),bSize(walker),jintOr(walker,@"sight",BAny),flags);
    s[@"explored"] = bEncode(w,h,^BOOL(int x,int y) { return flags[y*w+x] || BattleHas(known,w,x,y); });
}
OD *bSince(NSDictionary *old, NSDictionary *s, NSString *note, NSString *detail, BOOL active) {
    OD *e = Event(@"map",@"mapId",s[@"map"][@"id"],@"vis",KP,nil);
    for (NSString *k in @[@"map",@"tokens",@"explored",@"visible"]) if (![s[k] isEqual:old[k]]) e[k] = s[k];
    if (![s[@"tileHead"] isEqual:jstr(old,@"tileHead")]) e[@"tileHead"] = s[@"tileHead"];
    if ([s[@"tiles"] count] && ![s[@"tiles"] isEqual:old[@"tiles"]]) e[@"tiles"] = s[@"tiles"];
    if (active) e[@"active"] = @YES;
    if (note) e[@"note"] = note;
    if (detail) e[@"detail"] = detail;
    return e;
}

OD *BattlePublic(NSDictionary *state) {
    if (!state) return nil;
    OD *m = Copy(state[@"map"]);
    int w = jint(m,@"width"), h = jint(m,@"height");
    NSString *explored = jstr(state,@"explored"), *visible = jstr(state,@"visible");
    BOOL (^known)(int,int) = ^BOOL(int x,int y) { return y < h && BattleHas(explored,w,x,y); };
    NSArray *rows = jarr(m,@"rows");
    if (w < 1 || w > BSide || h < 1 || h > BSide || rows.count != h) return nil;
    NSMutableArray *shown = [NSMutableArray new];
    for (int y = 0; y < h; y++) {
        NSString *row = rows[y];
        if (![row isKindOfClass:[NSString class]] || row.length != w) return nil;
        unichar line[BSide];
        for (int x = 0; x < w; x++) line[x] = known(x,y) ? [row characterAtIndex:x] : '?';
        [shown addObject:[NSString stringWithCharacters:line length:w]];
    }
    m[@"rows"] = shown;
    m[@"edges"] = Each(jarr(m,@"edges"),^id(id e) {
        BCell c = bAt(e); BOOL north = [jstr(e,@"side") isEqual:@"n"];
        if (!known(c.x,c.y) && !(north ? known(c.x,c.y-1) : known(c.x-1,c.y))) return nil;
        return jbool(e,@"secret") ? bEdge(c,north ? @"n" : @"w",@"wall") : e;
    });
    m[@"labels"] = Where(jarr(m,@"labels"),^BOOL(id l) {
        return !jbool(l,@"secret") && known(jint(l,@"x"),jint(l,@"y"));
    });
    m[@"areas"] = Where(jarr(m,@"areas"),^BOOL(id area) {
        BCell a,b;
        if (!bParse(jstr(area,@"from"),&a) || !bParse(jstr(area,@"to"),&b)) return NO;
        BCell p = bMin(a,b), q = bMax(a,b);
        for (int y = p.y; y <= q.y; y++) for (int x = p.x; x <= q.x; x++) if (!known(x,y)) return NO;
        return YES;
    });
    NSArray *tokens = Each(jarr(state,@"tokens"),^id(id t) {
        if (jbool(t,@"hidden")) return nil;
        if (jtext(t,@"seatId")) return t;
        BCell c = bAt(t); int n = bSize(t);
        for (int y = c.y; y < c.y+n; y++) for (int x = c.x; x < c.x+n; x++)
            if (y < h && BattleHas(visible,w,x,y)) return With(t,@"sight",nil,@"speed",nil,@"moved",nil,@"turn",nil,nil);
        return nil;
    });
    return With(state,@"map",m,@"tokens",tokens,@"tiles",@{},nil);
}

// 重新组装玩家事件，只复制事件元数据和可公开说明，避免带出 detail。
static OD *show(NSDictionary *e, NSDictionary *old, NSDictionary *next, NSString *active) {
    OD *out = Event(@"map",@"mapId",jstr(e,@"mapId"),@"vis",@"public",@"by",e[@"by"],@"id",e[@"id"],@"seq",e[@"seq"],@"ts",e[@"ts"],@"note",e[@"note"],nil);
    if (!next) return active.length ? out : nil;
    OD *now = BattlePublic(next);
    if (!now) return nil;
    // 同一个 JPEG 开头也可能属于两张底图，已发送过的格子仍要比较实际内容。
    BOOL same = old && [old[@"tileHead"] isEqual:next[@"tileHead"]] && [old[@"map"][@"id"] isEqual:next[@"map"][@"id"]];
    OD *tiles = [OD new];
    if (!same || old[@"tiles"] != next[@"tiles"] || ![old[@"explored"] isEqual:next[@"explored"]] || ![old[@"map"] isEqual:next[@"map"]]) {
        int w = jint(next[@"map"],@"width"), h = jint(next[@"map"],@"height");
        int ow = jint(old[@"map"],@"width"), oh = jint(old[@"map"],@"height");
        for (NSString *key in next[@"tiles"]) {
            BCell c;
            if (!bParse(key,&c) || c.y >= h || !BattleHas(next[@"explored"],w,c.x,c.y)) continue;
            id v = next[@"tiles"][key];
            if (same && c.y < oh && BattleHas(old[@"explored"],ow,c.x,c.y) && [old[@"tiles"][key] isEqual:v]) continue;
            if ([v isKindOfClass:[NSString class]]) tiles[key] = v;
        }
    }
    if (!tiles.count && !jbool(e,@"active") && !jget(e,@"note") && [now isEqual:BattlePublic(old)]) return nil;
    for (NSString *k in @[@"map",@"tokens",@"explored",@"visible"]) out[k] = now[k];
    if (jtext(now,@"tileHead") || jtext(old,@"tileHead")) out[@"tileHead"] = now[@"tileHead"];
    if (tiles.count) out[@"tiles"] = tiles;
    if (jbool(e,@"active")) out[@"active"] = @YES;
    return out;
}
@implementation BattleFeed {
    // past 保存每次变更前的地图和展开状态，撤回后再次揭开的格子要重新发送
    NSMutableArray *_result, *_past;
    OD *_maps;
    NSString *_active;
    NSUInteger _done;
    id _last;
}
- (void)reset {
    _result = [NSMutableArray new];
    _past = [NSMutableArray new];
    _maps = [OD new];
    _active = @"";
    _done = 0;
}
- (void)take:(NSDictionary *)e after:(int)after {
    if ([jstr(e,@"type") isEqual:@"retract"]) {
        int from = jint(e,@"fromSeq");
        while (_past.count && jint(_past.lastObject,@"seq") >= from) {
            NSDictionary *prev = _past.lastObject;
            NSString *key = prev[@"key"];
            if (key.length) {
                if (prev[@"old"]) _maps[key] = prev[@"old"]; else [_maps removeObjectForKey:key];
            }
            _active = prev[@"active"]; [_past removeLastObject];
        }
        return;
    }
    if (![jstr(e,@"type") isEqual:@"map"]) return;
    NSString *key = jstr(e,@"mapId");
    NSDictionary *old = _maps[key];
    __block NSDictionary *next = nil;
    // 坏掉的地图事件跳过，不影响其余记录
    if (key.length && Try(^{ next = BattleApply(old,e); })) return;
    [_past addObject:Obj(@"seq",e[@"seq"],@"active",_active,@"key",key,@"old",old,nil)];
    if (jint(e,@"seq") > after) {
        OD *event = show(e,old,next,_active);
        if (event) [_result addObject:event];
    }
    if (next) _maps[key] = next;
    if (!key.length || jbool(e,@"active")) _active = key;
}
- (NSArray *)party:(NSArray *)log after:(int)after {
    // 日志只追加。接得上就只算新的部分，接不上从头来
    if (!_result || _done > log.count || (_done && log[_done - 1] != _last)) [self reset];
    for (; _done < log.count; _done++) @autoreleasepool { [self take:log[_done] after:after]; }
    _last = log.lastObject;
    return [_result copy];
}
@end
NSArray *BattleParty(NSArray *log, int after) { return [[BattleFeed new] party:log after:after]; }
