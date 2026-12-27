#import "BattlePrivate.h"

OD *bEdge(BCell c, NSString *side, NSString *kind) {
    if ([side isEqual:@"s"]) { c.y++; side = @"n"; }
    else if ([side isEqual:@"e"]) { c.x++; side = @"w"; }
    else if (![side isEqual:@"n"] && ![side isEqual:@"w"]) Fail(@"“%@”不是方向，只能是 n、e、s、w",side);
    return Obj(@"x",@(c.x),@"y",@(c.y),@"side",side,@"kind",kind,nil);
}
static NSNumber *edgeKey(NSDictionary *edge) {
    int i = jint(edge,@"y")*(BSide+1) + jint(edge,@"x");
    return @(2*i + [edge[@"side"] isEqual:@"w"]);
}
static void wall(NSMutableDictionary *edges, BCell c, NSString *side) {
    OD *e = bEdge(c,side,@"wall"); edges[edgeKey(e)] = e;
}
static void wrong(void) __attribute__((noreturn));
static void wrong(void) {
    Fail(@"地图的写法不正确：房间写作 {\"name\":\"前厅\",\"from\":\"A1\",\"to\":\"D4\"}，门写作 {\"at\":\"D2\",\"side\":\"e\"}");
}
static NSString *text(id a, NSString *key) {
    if (jget(a,key) && ![a[key] isKindOfClass:[NSString class]]) wrong();
    return jstr(a,key);
}
static BOOL flag(id a, NSString *key) {
    if (jget(a,key) && !IsBool(a[key])) wrong();
    return jbool(a,key);
}
static int dimension(id a, NSString *key) {
    id v = jget(a,key);
    if (!v) return 0;
    if ([v isKindOfClass:[NSString class]]) {
        if (![[v trimmed] matches:@"[+-]?[0-9]+(?:\\.0+)?"]) wrong();
    } else if (!jnum(a,key)) wrong();
    double d = [v doubleValue];
    if (fabs(d) >= 1e6 || d != floor(d)) wrong();
    return (int)d;
}
static void box(id part, int w, int h, BCell *p, BCell *q) {
    BCell a = bInMap(text(part,@"from"),w,h), b = bInMap(text(part,@"to"),w,h);
    *p = bMin(a,b); *q = bMax(a,b);
}

// 打开所有门，从第一间房能站立的格子检查连通性。窗仍然挡路。
static void connected(NSDictionary *map, NSArray *rooms, const int *owner) {
    if (rooms.count < 2) return;
    BGrid g; bGrid(&g,map,YES);
    int first = -1;
    for (int i = 0; i < g.w*g.h; i++) if (!owner[i] && bPass(g.ground[i])) { first = i; break; }
    NSString *name = jstr(rooms[0],@"name");
    if (first < 0) Fail(@"“%@”里没有可以站立的格子",name);
    BWalk r; bWalk(&g,(BCell){first%g.w,first/g.w},1,BAny,-1,&r);
    NSMutableIndexSet *seen = [NSMutableIndexSet new];
    for (int i = 0; i < g.w*g.h; i++) if (owner[i] >= 0 && r.cost[i] >= 0) [seen addIndex:owner[i]];
    NSMutableArray *lost = [NSMutableArray new];
    for (int i = 0; i < rooms.count; i++) if (![seen containsIndex:i]) [lost addObject:jstr(rooms[i],@"name")];
    if (lost.count) Fail(@"从“%@”走不到：%@。请用门把相邻的房间连起来",name,Join(lost,@"、"));
}

OD *bPlan(NSDictionary *a, NSMutableArray *notes) {
    int w = dimension(a,@"width"), h = dimension(a,@"height");
    if (w < 3 || w > BSide || h < 3 || h > BSide) Fail(@"地图的宽和高应在 3–60 格之间");
    NSArray *rooms = jarr(a,@"rooms");
    char cells[BCount]; int owner[BCount];
    memset(cells,rooms.count ? '#' : '.',sizeof(cells)); memset(owner,-1,sizeof(owner));
    NSMutableDictionary *edges = [NSMutableDictionary new];
    NSMutableArray *labels = [NSMutableArray new], *areas = [NSMutableArray new];
    // 草稿中的单个错误不阻止其余房间、门和标注成图。
    for (NSString *key in @[@"rooms",@"walls",@"terrain",@"doors",@"labels"]) {
        if (jget(a,key) && ![a[key] isKindOfClass:[NSArray class]]) wrong();
        NSArray *parts = jarr(a,key);
        for (int r = 0; r < parts.count; r++) @try {
            id part = parts[r]; BCell p, q;
            if (![part isKindOfClass:[NSDictionary class]]) wrong();
            if ([key isEqual:@"rooms"]) {
                NSString *name = text(part,@"name");
                box(part,w,h,&p,&q);
                // 先检查整个矩形，避免跳过重叠的草稿时留下半间房。
                for (int y = p.y; y <= q.y; y++) for (int x = p.x; x <= q.x; x++) {
                    int other = owner[y*w+x];
                    if (other >= 0) Fail(@"“%@”和“%@”在 %@ 重叠了，请让房间互不相交",name,jstr(rooms[other],@"name"),BattleCell(x,y));
                }
                for (int y = p.y; y <= q.y; y++) for (int x = p.x; x <= q.x; x++) {
                    owner[y*w+x] = r; cells[y*w+x] = '.';
                    BCell c = {x,y};
                    if (x == p.x) wall(edges,c,@"w");
                    if (x == q.x) wall(edges,c,@"e");
                    if (y == p.y) wall(edges,c,@"n");
                    if (y == q.y) wall(edges,c,@"s");
                }
                if (name.length) [areas addObject:Obj(@"name",name,@"from",part[@"from"],@"to",part[@"to"],nil)];
            } else if ([key isEqual:@"walls"]) {
                box(part,w,h,&p,&q);
                if (p.x != q.x && p.y != q.y) Fail(@"墙 %@–%@ 必须在同一行或同一列",part[@"from"],part[@"to"]);
                NSString *side = text(part,@"side");
                for (int y = p.y; y <= q.y; y++) for (int x = p.x; x <= q.x; x++) wall(edges,(BCell){x,y},side);
            } else if ([key isEqual:@"terrain"]) {
                NSString *kind = text(part,@"kind");
                NSUInteger k = [@[@"floor",@"rough",@"obstacle",@"solid"] indexOfObject:kind];
                if (k == NSNotFound) Fail(@"“%@”不是地形，只能是 floor、rough、obstacle、solid",kind);
                box(part,w,h,&p,&q);
                for (int y = p.y; y <= q.y; y++) for (int x = p.x; x <= q.x; x++) cells[y*w+x] = ".~o#"[k];
            } else if ([key isEqual:@"doors"]) {
                NSString *kind = text(part,@"kind").lowercaseString;
                if (!kind.length) kind = @"door";
                if (![@[@"door",@"window",@"wall"] containsObject:kind]) wrong();
                OD *e = bEdge(bInMap(text(part,@"at"),w,h),text(part,@"side"),kind);
                NSNumber *index = edgeKey(e);
                if (!edges[index]) Fail(@"%@ 的 %@ 边没有墙，门窗要开在墙上",part[@"at"],part[@"side"]);
                if (flag(part,@"open") && [kind isEqual:@"door"]) e[@"open"] = @YES;
                if (flag(part,@"secret")) e[@"secret"] = @YES;
                edges[index] = e;
            } else {
                BCell c = bInMap(text(part,@"at"),w,h);
                NSString *label = text(part,@"text");
                if (!label.trimmed.length || label.trimmed.length > 80) Fail(@"%@ 的标注应为 1–80 字",bName(c));
                [labels addObject:Obj(@"x",@(c.x),@"y",@(c.y),@"text",label,@"secret",flag(part,@"secret") ? @YES : nil,nil)];
            }
        } @catch (CocError *e) {
            if (!notes) @throw;
            [notes addObject:e.reason];
        }
    }
    NSMutableArray *rows = [NSMutableArray new];
    for (int y = 0; y < h; y++) [rows addObject:[[NSString alloc] initWithBytes:cells+y*w length:w encoding:NSASCIIStringEncoding]];
    NSArray *ordered = Each([edges.allKeys sortedArrayUsingSelector:@selector(compare:)],^id(id i) { return edges[i]; });
    OD *map = Obj(@"id",@"",@"title",text(a,@"title"),@"width",@(w),@"height",@(h),@"cellSize",@1,@"unit",@"",@"rows",rows,@"edges",ordered,@"labels",labels,@"areas",areas,nil);
    if (!notes) connected(map,rooms,owner);
    return map;
}
OD *BattleDraft(NSDictionary *plan, int width, int height, NSMutableArray *notes) {
    return bPlan(With(plan,@"width",@(width),@"height",@(height),nil),notes ?: [NSMutableArray new]);
}

static void need(BOOL ok, NSString *what) { if (!ok) Fail(@"地图的%@不合要求",what); }
OD *bChecked(NSDictionary *m) {
    if (![m isKindOfClass:[NSDictionary class]]) Fail(@"地图数据不正确");
    int w = jint(m,@"width"), h = jint(m,@"height");
    need(w >= 3 && w <= BSide && h >= 3 && h <= BSide && jdbl(m,@"width") == w && jdbl(m,@"height") == h,@"大小");
    NSString *title = jstr(m,@"title"), *unit = jstr(m,@"unit"), *fog = jtext(m,@"fog") ?: @"off";
    double scale = jget(m,@"cellSize") ? jdbl(m,@"cellSize") : 1;
    need(title.trimmed.length && title.trimmed.length <= 60 && unit.length <= 6 && scale > 0 && scale <= 1000,@"名称或比例");
    need([@[@"off",@"manual",@"sight"] containsObject:fog],@"迷雾");
    for (NSString *k in @[@"edges",@"labels",@"areas"]) if (jget(m,k) && ![m[k] isKindOfClass:[NSArray class]]) Fail(@"地图数据不正确");
    NSArray *rows = jarr(m,@"rows"), *edges = jarr(m,@"edges"), *labels = jarr(m,@"labels"), *areas = jarr(m,@"areas");
    need(rows.count == h,@"地形");
    for (NSString *r in rows) need([r isKindOfClass:[NSString class]] && r.length == w && [r matches:@"[.~o#]+"],@"地形");
    need(edges.count <= 8000,@"墙和门");
    for (id e in edges) {
        int x = jintOr(e,@"x",-1), y = jintOr(e,@"y",-1);
        need(x >= 0 && x <= w && y >= 0 && y <= h && [@[@"n",@"w"] containsObject:jstr(e,@"side")] && [@[@"wall",@"door",@"window"] containsObject:jstr(e,@"kind")],@"墙和门");
    }
    need(labels.count <= 200,@"标注");
    for (id l in labels) {
        int x = jintOr(l,@"x",-1), y = jintOr(l,@"y",-1);
        need(x >= 0 && x < w && y >= 0 && y < h && jstr(l,@"text").length && jstr(l,@"text").length <= 80,@"标注");
    }
    need(areas.count <= 100,@"区域");
    for (id a in areas) {
        need(jstr(a,@"name").length <= 60,@"区域");
        bInMap(jstr(a,@"from"),w,h); bInMap(jstr(a,@"to"),w,h);
    }
    return Obj(@"id",jstr(m,@"id"),@"title",title,@"width",@(w),@"height",@(h),@"cellSize",@(scale),@"unit",unit,@"rows",rows,@"edges",edges,@"labels",labels,@"areas",areas,@"fog",[fog isEqual:@"off"] ? nil : fog,nil);
}
