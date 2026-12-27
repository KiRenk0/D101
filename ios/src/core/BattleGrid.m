#import "BattlePrivate.h"

NSString *BattleCell(int x, int y) {
    return x < 26 ? F(@"%c%d", 'A'+x, y+1) : F(@"%c%c%d", 'A'+x/26-1, 'A'+x%26, y+1);
}
BCell bCell(NSString *text) {
    BCell c;
    if (!bParse(text,&c)) Fail(@"“%@”不是格子坐标，写法例如 C5",text);
    return c;
}
BCell bInMap(NSString *text, int w, int h) {
    BCell c = bCell(text);
    if (c.x >= w || c.y >= h) Fail(@"%@ 超出了地图，右下角是 %@",bName(c),BattleCell(w-1,h-1));
    return c;
}
void bGrid(BGrid *g, NSDictionary *map, BOOL openDoors) {
    memset(g,0,sizeof(*g));
    g->w = jint(map,@"width"); g->h = jint(map,@"height");
    NSArray *rows = jarr(map,@"rows");
    if (g->w < 1 || g->w > BSide || g->h < 1 || g->h > BSide || rows.count != g->h) Fail(@"地图的大小与内容不一致");
    for (int y = 0; y < g->h; y++) {
        NSString *line = rows[y];
        if (![line isKindOfClass:[NSString class]] || [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] != g->w) Fail(@"地图的地形不合要求");
        memcpy(g->ground + g->w*y,line.UTF8String,g->w);
    }
    for (id e in jarr(map,@"edges")) {
        NSString *kind = jstr(e,@"kind");
        if ([kind isEqual:@"door"] && (openDoors || jbool(e,@"open"))) continue;
        bWall(g,jint(e,@"x"),jint(e,@"y"),[jstr(e,@"side") isEqual:@"n"],![kind isEqual:@"window"]);
    }
}
int BattleDistance(NSString *a, NSString *b, int sizeA, int sizeB) {
    return bDist(bCell(a),bCell(b),Clamp(sizeA,1,BSide),Clamp(sizeB,1,BSide));
}
BOOL BattleSees(NSDictionary *map, NSString *a, NSString *b) {
    BGrid grid; bGrid(&grid,map,NO);
    return bSees(&grid,bCell(a),bCell(b));
}
NSArray *BattleArea(NSDictionary *map, NSString *shape, NSString *origin, int length, NSString *toward) {
    BGrid g; bGrid(&g,map,NO);
    BCell a = bCell(origin), dir = a;
    if (!bInside(&g,a.x,a.y)) Fail(@"%@ 不在地图里",bName(a));
    if (length < 0) Fail(@"范围不能是负数");
    NSUInteger form = [@[@"circle",@"square",@"cone",@"line"] indexOfObject:shape];
    if (form == NSNotFound) Fail(@"范围形状只能是 circle、square、cone 或 line");
    if (form == BCone || form == BLine) {
        if (toward) dir = bCell(toward);
        if (bEqual(dir,a)) Fail(@"锥形和直线需要指明朝向哪一格");
    }
    NSMutableArray *out = [NSMutableArray new];
    for (int y = 0; y < g.h; y++) for (int x = 0; x < g.w; x++) {
        if (bHit(&g,form,a,(BCell){x,y},MIN(1000,length),dir)) [out addObject:BattleCell(x,y)];
    }
    return out;
}

void bOccupy(BGrid *g, NSDictionary *t, BOOL block) {
    int n = bSize(t); BCell a = bAt(t);
    for (int y = a.y; y < a.y+n; y++) for (int x = a.x; x < a.x+n; x++)
        if (bInside(g,x,y)) (block ? g->blocked : g->occupied)[y*g->w+x] = 1;
}
static void movement(BGrid *g, GameState *game, NSDictionary *token, BOOL player) {
    // 玩家只能按自己知道的情况走，不能用寻路探查隐藏敌人。
    NSDictionary *s = player ? BattlePublic(game.board) : game.board;
    bGrid(g,s[@"map"],NO);
    NSMutableSet *foes = [NSMutableSet new];
    for (id x in jarr(game.combat,@"order"))
        if (!jtext(x,@"seatId") && jintOr(x,@"hp",1) != 0) [foes addObject:jstr(x,@"name")];
    for (id t in s[@"tokens"]) if (![t[@"id"] isEqual:token[@"id"]]) {
        BOOL foe = jtext(token,@"seatId") ? [foes containsObject:t[@"name"]] : jtext(t,@"seatId") != nil;
        bOccupy(g,t,foe);
    }
}
static OD *path(const BGrid *g, BCell start, BCell goal, int size) {
    if (!bStop(g,goal,size)) return nil;
    BWalk r; int end = goal.y*g->w + goal.x;
    bWalk(g,start,size,BAny,end,&r);
    if (r.cost[end] < 0) return nil;
    NSMutableArray *reverse = [NSMutableArray new];
    for (int i = end; r.from[i] >= 0; i = r.from[i]) [reverse addObject:BattleCell(i%g->w,i/g->w)];
    return Obj(@"cost",@(r.cost[end]/BUnit),@"cells",reverse.reverseObjectEnumerator.allObjects,nil);
}
static NSArray *reach(const BGrid *g, BCell start, int size, int budget) {
    BWalk r; bWalk(g,start,size,budget,-1,&r);
    NSMutableArray *out = [NSMutableArray new];
    for (int i = 0; i < g->w*g->h; i++) {
        BCell c = {i%g->w,i/g->w};
        if (r.cost[i] > 0 && bStop(g,c,size)) [out addObject:bName(c)];
    }
    return out;
}
OD *BattlePath(GameState *game, NSDictionary *token, NSString *to, BOOL player) {
    BGrid g; movement(&g,game,token,player);
    return path(&g,bAt(token),bCell(to),bSize(token));
}
NSArray *BattleReach(GameState *game, NSDictionary *token, int budget, BOOL player) {
    BGrid g; movement(&g,game,token,player);
    return reach(&g,bAt(token),bSize(token),budget);
}

id BattleSpec(NSString *fn, id x, Rng rng) {
    if ([fn isEqual:@"mapCell"]) {
        BCell c = bCell(x);
        return Obj(@"x",@(c.x),@"y",@(c.y),@"name",bName(c),nil);
    }
    if ([fn isEqual:@"mapDistance"]) return @(BattleDistance(x[@"a"],x[@"b"],jintOr(x,@"sizeA",1),jintOr(x,@"sizeB",1)));
    if ([fn isEqual:@"mapPlan"]) return bPlan(x,nil);
    if ([fn isEqual:@"mapArea"]) return BattleArea(x[@"map"],x[@"shape"],x[@"origin"],jint(x,@"length"),x[@"toward"]);
    if ([fn isEqual:@"mapSees"]) return Bool(BattleSees(x[@"map"],x[@"a"],x[@"b"]));
    BGrid g; bGrid(&g,x[@"map"],NO);
    if ([fn isEqual:@"mapView"]) {
        unsigned char seen[BCount] = {0};
        bView(&g,bCell(x[@"at"]),bSize(x),jintOr(x,@"range",BAny),seen);
        NSMutableArray *out = [NSMutableArray new];
        for (int i = 0; i < g.w*g.h; i++) if (seen[i]) [out addObject:BattleCell(i%g.w,i/g.w)];
        return out;
    }
    for (NSString *k in @[@"blocked",@"occupied"]) for (NSString *name in jstrs(x,k)) {
        BCell c = bCell(name);
        if (bInside(&g,c.x,c.y)) ([k isEqual:@"blocked"] ? g.blocked : g.occupied)[c.y*g.w+c.x] = 1;
    }
    if ([fn isEqual:@"mapReach"]) return reach(&g,bCell(x[@"from"]),bSize(x),jint(x,@"budget"));
    if ([fn isEqual:@"mapPath"]) return path(&g,bCell(x[@"from"]),bCell(x[@"to"]),bSize(x));
    Fail(@"未知的地图用例 %@",fn);
}
