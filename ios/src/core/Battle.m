#import "BattlePrivate.h"

// 参数遵循 Actions 的宽松数字规则。可选数字传空文字表示清空，省略则保留原值。
static NSString *arg(NSDictionary *a, NSString *key, NSString *fallback) {
    id v = jget(a,key);
    if (!v) {
        if (fallback) return fallback;
        Fail(@"参数不正确：%@ 不能为空",key);
    }
    if ([v isKindOfClass:[NSString class]]) return v;
    if (jnum(a,key)) return [v stringValue];
    Fail(@"参数不正确：%@ 应为文字",key);
}
static BOOL flag(NSDictionary *a, NSString *key) {
    if (jget(a,key) && !IsBool(a[key])) Fail(@"参数不正确：%@ 应为 true 或 false",key);
    return jbool(a,key);
}
static NSNumber *number(NSDictionary *a, NSString *key, NSNumber *fallback) {
    if (!jget(a,key)) return fallback;
    NSString *s = arg(a,key,nil).trimmed;
    if (!s.length) return nil;
    if (![s matches:@"[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?"] || !isfinite(s.doubleValue)) Fail(@"参数不正确：%@ 应为数字",key);
    return @(s.doubleValue);
}
static int integer(NSDictionary *a, NSString *key, int lo, int hi, int fallback) {
    if (!jget(a,key)) return fallback;
    NSNumber *v = number(a,key,nil);
    if (!v || floor(v.doubleValue) != v.doubleValue) Fail(@"参数不正确：%@ 应为整数",key);
    if (v.doubleValue < lo || v.doubleValue > hi) Fail(@"参数不正确：%@ 须在 %d–%d 之间",key,lo,hi);
    return v.intValue;
}
static OD *seatFor(GameState *game, NSString *name) {
    return First(game.investigators,^BOOL(id seat) { return [SeatName(seat) isEqual:name] || [seat[@"id"] isEqual:name]; });
}
static BCell spot(NSDictionary *s, NSString *text) {
    id t = bFind(s,text);
    return t ? bAt(t) : bInMap(text,jint(s[@"map"],@"width"),jint(s[@"map"],@"height"));
}
static void checkPlace(NSDictionary *s, NSDictionary *t, BCell at) {
    BGrid g; bGrid(&g,s[@"map"],NO);
    for (id other in s[@"tokens"]) if (![other[@"id"] isEqual:t[@"id"]]) bOccupy(&g,other,NO);
    if (!bStop(&g,at,bSize(t))) Fail(@"%@不能放在 %@：那里有墙、障碍或别的棋子",t[@"name"],bName(at));
}
static NSString *initialFog(NSDictionary *map, BOOL all) {
    if (![map[@"fog"] isEqual:@"sight"] && ![map[@"fog"] isEqual:@"manual"]) return @"";
    return bEncode(jint(map,@"width"),jint(map,@"height"),^BOOL(int x,int y) { return all; });
}
static NSString *opened(NSDictionary *s) { return F(@"展开地图《%@》",s[@"map"][@"title"]); }
static NSString *draw(ActionContext *ctx, GameState *game, NSDictionary *a) {
    BOOL dnd = [ctx.system isEqual:@"dnd5e"], cp = [ctx.system isEqual:@"cpred"], coc = [ctx.system isEqual:@"coc7"];
    OD *m = bPlan(a,nil);
    m[@"id"] = NewId(); m[@"title"] = [m[@"title"] trimmed];
    m[@"cellSize"] = number(a,@"cell_size",nil) ?: @(dnd ? 5 : cp || coc ? 2 : 1);
    m[@"unit"] = arg(a,@"unit",dnd ? @"尺" : cp ? @"米" : coc ? @"码" : @"格");
    m[@"fog"] = arg(a,@"fog",@"sight");
    if (![@[@"sight",@"manual",@"off"] containsObject:m[@"fog"]]) Fail(@"参数不正确：fog 只能是 sight、manual、off");
    m = bChecked(m);
    OD *s = BattleApply(nil,@{@"map":m,@"explored":initialFog(m,NO)});
    if (jget(a,@"tokens") && ![a[@"tokens"] isKindOfClass:[NSArray class]]) Fail(@"参数不正确：tokens 应为列表");
    for (id spec in jarr(a,@"tokens")) {
        NSString *name = arg(spec,@"name",nil).trimmed;
        if (!name.length || name.length > 60) Fail(@"棋子的名字应为 1–60 字");
        BCell at = spot(s,arg(spec,@"at",nil));
        OD *seat = seatFor(game,name);
        if (seat && bToken(s,seat[@"id"])) Fail(@"%@的棋子已在地图上",SeatName(seat));
        OD *t = bNewToken(s,seat,name,at);
        int size = integer(spec,@"size",1,4,1);
        if (size > 1) t[@"size"] = @(size);
        if (flag(spec,@"hidden") && !seat) t[@"hidden"] = @YES;
        checkPlace(s,t,at);
        s[@"tokens"] = [s[@"tokens"] arrayByAddingObject:t];
    }
    bPlaceParty(s,game); bLook(s,nil,nil);
    NSString *describe = BattleDescribe(s,YES);
    ctx.emit(@[bSince(nil,s,opened(s),nil,YES)]);
    return F(@"地图已画好。\n%@",describe);
}

static NSString *edit(ActionContext *ctx, GameState *game, NSDictionary *a) {
    OD *m = bChecked(jget(a,@"map"));
    if (!jtext(m,@"id")) m[@"id"] = NewId();
    OD *old = game.maps[m[@"id"]], *s = BattleApply(old,@{@"map":m});
    int w = jint(m,@"width"), h = jint(m,@"height");
    BOOL resized = !old || w != jint(old[@"map"],@"width") || h != jint(old[@"map"],@"height");
    if (resized) {
        s[@"explored"] = initialFog(m,NO);
        s[@"tokens"] = Where(s[@"tokens"],^BOOL(id t) {
            BCell c = bAt(t); int n = bSize(t);
            return c.x >= 0 && c.y >= 0 && c.x+n <= w && c.y+n <= h;
        });
    } else if (!jtext(s,@"explored")) s[@"explored"] = initialFog(m,YES);
    NSDictionary *tiles = jget(a,@"tiles");
    if (tiles) {
        if (![tiles isKindOfClass:[NSDictionary class]]) Fail(@"地图数据不正确");
        for (NSString *key in tiles) {
            BCell c;
            if (!bParse(key,&c) || c.x >= w || c.y >= h || ![tiles[key] isKindOfClass:[NSString class]]) Fail(@"地图小图数据不正确");
        }
        s[@"tileHead"] = arg(a,@"tile_head",@""); s[@"tiles"] = tiles;
    }
    BOOL show = !old || ![game.activeMap isEqual:m[@"id"]];
    if (show) bPlaceParty(s,game);
    bLook(s,nil,nil);
    ctx.emit(@[bSince(old,s,show ? opened(s) : nil,@"修改地图",show)]);
    return @"地图已保存";
}
static NSString *switchMap(ActionContext *ctx, GameState *game, NSDictionary *a) {
    NSString *title = arg(a,@"title",@"").trimmed;
    if (!title.length) {
        if (game.activeMap.length) ctx.emit(@[Event(@"map",@"mapId",@"",@"note",@"收起地图",@"vis",KP,nil)]);
        return @"已收起地图";
    }
    OD *old = nil;
    for (id s in game.maps.allValues) if ([s[@"map"][@"id"] isEqual:title] || [s[@"map"][@"title"] isEqual:title]) old = s;
    if (!old) {
        NSArray *all = Each(game.maps.allValues,^id(id s) { return s[@"map"][@"title"]; });
        Fail(@"没有叫“%@”的地图。已有：%@",title,all.count ? Join(all,@"、") : @"无");
    }
    OD *s = Copy(old); bPlaceParty(s,game); bLook(s,nil,nil);
    ctx.emit(@[bSince(old,s,opened(s),nil,YES)]);
    return F(@"已切换到地图《%@》",s[@"map"][@"title"]);
}

// 玩家和 KP 走路共用同一条路线和计费规则，只有玩家使用已过滤的地图。
static OD *walk(GameState *game, OD *t, BCell at, BOOL player) {
    NSString *to = bName(at);
    OD *path = BattlePath(game,t,to,player);
    if (!path) Fail(@"%@走不到 %@：中间有墙、关着的门、障碍或别的棋子",t[@"name"],to);
    NSNumber *left = BattleLeft(game,t); int cost = jint(path,@"cost");
    if (left && left.intValue < cost) {
        if (player) Fail(@"这一轮还能走 %@ 格，到 %@ 需要 %d 格。想疾跑请告诉主持人",left,to,cost);
        Fail(@"%@这一轮还能走 %@ 格，到 %@ 需要 %d 格。换近一些的格子；疾跑或有特殊能力时加上 force",t[@"name"],left,to,cost);
    }
    NSString *turn = bTurn(game);
    int used = [turn isEqual:t[@"turn"]] ? Clamp(jint(t,@"moved"),0,INT_MAX-cost) : 0;
    if (turn) { t[@"turn"] = turn; t[@"moved"] = @(used+cost); }
    else { [t removeObjectForKey:@"turn"]; [t removeObjectForKey:@"moved"]; }
    return path;
}
static OD *withToken(NSDictionary *old, OD *t, BOOL add, NSDictionary *path) {
    NSArray *tokens = add ? [old[@"tokens"] arrayByAddingObject:t] : Each(old[@"tokens"],^id(id x) {
        return [x[@"id"] isEqual:t[@"id"]] ? t : x;
    });
    OD *s = With(old,@"tokens",tokens,nil);
    bLook(s,path && jtext(t,@"seatId") ? t : nil,path[@"cells"]);
    return s;
}
static NSString *step(ActionContext *ctx, GameState *game, NSDictionary *a) {
    OD *seat = FindSeat(game,arg(a,@"character",nil)), *old = game.board;
    NSString *key = seat[@"id"], *me = SeatName(seat);
    if (ctx.by.length && ![ctx.by isEqual:KP] && ![ctx.by isEqual:key]) Fail(@"只能移动自己的棋子");
    OD *found = bToken(old,key);
    if (!found) Fail(@"你的棋子不在这张地图上");
    if (![game.status[key][@"life"] isEqual:@"ok"]) Fail(@"%@现在无法移动",me);
    OD *now = game.turn;
    if (now && ![now[@"seatId"] isEqual:key]) Fail(@"现在轮到 %@，还不能移动",now[@"name"]);
    BCell at = bCell(arg(a,@"to",nil));
    if (bEqual(at,bAt(found))) return @"";
    if (at.y >= jint(old[@"map"],@"height") || !BattleHas(old[@"explored"],jint(old[@"map"],@"width"),at.x,at.y)) Fail(@"那里还没有探索过");
    OD *t = Copy(found), *path = walk(game,t,at,YES);
    t[@"x"] = @(at.x); t[@"y"] = @(at.y);
    OD *s = withToken(old,t,NO,path);
    NSString *detail = F(@"%@ %@ → %@，走了 %@",me,bName(bAt(found)),bName(at),BattleLength(old[@"map"],jint(path,@"cost")));
    ctx.emit(@[bSince(old,s,nil,detail,NO)]);
    return F(@"%@移动到 %@",me,bName(at));
}
static NSString *move(ActionContext *ctx, GameState *game, NSDictionary *a) {
    NSString *name = arg(a,@"token",nil).trimmed, *to = arg(a,@"to",@"").trimmed;
    if (!name.length || name.length > 60) Fail(@"棋子的名字应为 1–60 字");
    OD *old = game.board, *found = bFind(old,name);
    BOOL force = flag(a,@"force");
    int n = integer(a,@"size",1,4,bSize(found)), sight = integer(a,@"sight",0,60,-1);
    if (flag(a,@"remove")) {
        if (!found) Fail(@"地图上没有“%@”",name);
        NSArray *tokens = Where(old[@"tokens"],^BOOL(id x) { return ![x[@"id"] isEqual:found[@"id"]]; });
        OD *s = With(old,@"tokens",tokens,nil); bLook(s,nil,nil);
        ctx.emit(@[bSince(old,s,nil,F(@"移除 %@",found[@"name"]),NO)]);
        return F(@"已移除%@的棋子",found[@"name"]);
    }
    if (!found && !to.length) Fail(@"地图上没有“%@”，要放置请用 to 指明格子",name);
    OD *t = found ? Copy(found) : bNewToken(old,seatFor(game,name),name,(BCell){0,0});
    if (n > 1) t[@"size"] = @(n); else [t removeObjectForKey:@"size"];
    if (jget(a,@"hidden")) {
        if (flag(a,@"hidden") && !jtext(t,@"seatId")) t[@"hidden"] = @YES;
        else [t removeObjectForKey:@"hidden"];
    }
    if (sight >= 0) t[@"sight"] = @(sight);
    NSNumber *speed = number(a,@"speed",jnum(t,@"speed"));
    if (speed) t[@"speed"] = speed; else [t removeObjectForKey:@"speed"];
    OD *path = nil;
    BCell at = to.length ? spot(old,to) : bAt(t);
    if (to.length || n != bSize(found)) checkPlace(old,t,at);
    if (found && !bEqual(at,bAt(found)) && game.combat && !force) path = walk(game,t,at,NO);
    t[@"x"] = @(at.x); t[@"y"] = @(at.y);
    OD *s = withToken(old,t,!found,path);
    NSString *cost = path ? F(@"，走了 %@",BattleLength(s[@"map"],jint(path,@"cost"))) : @"";
    NSString *detail = !found ? F(@"放置 %@ %@",t[@"name"],bName(at)) : bEqual(at,bAt(found)) ? F(@"调整 %@",t[@"name"]) : F(@"%@ %@ → %@%@",t[@"name"],bName(bAt(found)),bName(at),cost);
    ctx.emit(@[bSince(old,s,nil,detail,NO)]);
    return F(@"%@在 %@%@%@",t[@"name"],bName(at),cost,jbool(t,@"hidden") ? @"（隐藏，玩家看不到）" : @"");
}

static NSString *area(NSDictionary *s, NSDictionary *a) {
    NSNumber *length = number(a,@"length",nil);
    if (!length) Fail(@"参数不正确：length 不能为空");
    double cells = floor(length.doubleValue/jdbl(s[@"map"],@"cellSize") + 1e-9);
    if (!isfinite(cells) || fabs(cells) > 1000) Fail(@"参数不正确：length 太大");
    NSString *toward = jget(a,@"toward") ? bName(spot(s,arg(a,@"toward",nil))) : nil;
    NSString *origin = bName(spot(s,arg(a,@"origin",nil)));
    NSSet *covered = [NSSet setWithArray:BattleArea(s[@"map"],arg(a,@"shape",@"circle"),origin,(int)cells,toward)];
    NSArray *hit = Each(s[@"tokens"],^id(id t) {
        BCell c = bAt(t); int n = bSize(t);
        for (int y = c.y; y < c.y+n; y++) for (int x = c.x; x < c.x+n; x++)
            if ([covered containsObject:BattleCell(x,y)]) return F(@"%@%@",t[@"name"],jbool(t,@"hidden") ? @"（隐藏）" : @"");
        return nil;
    });
    return F(@"范围共 %d 格，其中有：%@",(int)covered.count,hit.count ? Join(hit,@"、") : @"没有棋子");
}
static NSString *door(ActionContext *ctx, NSDictionary *old, NSDictionary *a) {
    BCell at = spot(old,arg(a,@"at",nil));
    NSString *side = arg(a,@"side",@"");
    if (![@[@"n",@"e",@"s",@"w"] containsObject:side]) Fail(@"参数不正确：side 只能是 n、e、s、w");
    OD *edge = bEdge(at,side,@"door");
    NSMutableArray *edges = [jarr(old[@"map"],@"edges") mutableCopy];
    NSDictionary *found = First(edges,^BOOL(id e) {
        return bEqual(bAt(e),bAt(edge)) && [e[@"side"] isEqual:edge[@"side"]] && [e[@"kind"] isEqual:@"door"];
    });
    if (!found) Fail(@"%@ 的 %@ 边没有门",bName(at),side);
    BOOL open = jget(a,@"open") ? flag(a,@"open") : jbool(found,@"open");
    BOOL secret = !flag(a,@"reveal") && !jbool(a,@"open") && jbool(found,@"secret");
    NSString *text = F(@"%@ 的门%@%@",bName(at),open ? @"开着" : @"关着",secret ? @"，玩家还没发现" : @"");
    if (open != jbool(found,@"open") || secret != jbool(found,@"secret")) {
        if (open) edge[@"open"] = @YES;
        if (secret) edge[@"secret"] = @YES;
        edges[[edges indexOfObjectIdenticalTo:found]] = edge;
        OD *s = With(old,@"map",With(old[@"map"],@"edges",edges,nil),nil);
        bLook(s,nil,nil); ctx.emit(@[bSince(old,s,nil,text,NO)]);
    }
    return text;
}
static NSString *reveal(ActionContext *ctx, NSDictionary *old, NSDictionary *a) {
    NSDictionary *m = old[@"map"];
    if (!jtext(m,@"fog") || [m[@"fog"] isEqual:@"off"]) Fail(@"这张地图没有迷雾");
    NSString *first = arg(a,@"from",nil);
    BCell from = spot(old,first), to = spot(old,arg(a,@"to",first)), p = bMin(from,to), q = bMax(from,to);
    BOOL hide = flag(a,@"hide"); int w = jint(m,@"width");
    NSString *known = bEncode(w,jint(m,@"height"),^BOOL(int x,int y) {
        return x >= p.x && x <= q.x && y >= p.y && y <= q.y ? !hide : BattleHas(old[@"explored"],w,x,y);
    });
    OD *s = With(old,@"explored",known,nil); bLook(s,nil,nil);
    if (![s isEqual:old]) ctx.emit(@[bSince(old,s,nil,F(@"%@ %@–%@",hide ? @"遮住" : @"揭开",bName(from),bName(to)),NO)]);
    return hide ? @"已遮住" : @"已揭开，玩家可以看到这片区域";
}
NSString *BattleAction(ActionContext *ctx, NSString *name, NSDictionary *a) {
    GameState *game = ctx.state();
    if (ctx.fromModel && ([name isEqual:@"edit_map"] || [name isEqual:@"step_token"])) Fail(@"这个动作只能在地图界面使用");
    if (ctx.by.length && ![ctx.by isEqual:KP] && ![name isEqual:@"step_token"]) Fail(@"只有主持人可以操作地图");
    if ([name isEqual:@"draw_map"]) return draw(ctx,game,a);
    if ([name isEqual:@"edit_map"]) return edit(ctx,game,a);
    if ([name isEqual:@"switch_map"]) return switchMap(ctx,game,a);
    if (!game.board) Fail(@"还没有展开地图，请先用 draw_map 画一张");
    if ([name isEqual:@"move_token"]) return move(ctx,game,a);
    if ([name isEqual:@"step_token"]) return step(ctx,game,a);
    if ([name isEqual:@"map_area"]) return area(game.board,a);
    if ([name isEqual:@"map_door"]) return door(ctx,game.board,a);
    if ([name isEqual:@"reveal_map"]) return reveal(ctx,game.board,a);
    Fail(@"未知的地图动作 %@",name);
}
