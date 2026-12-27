#import "Desk.h"
#import "Coc.h"

#define IS(s, x) [(s) isEqual:@x]

// ---------- 随机表与牌堆 ----------

int DeskCards(NSDictionary *table) {
    NSArray *rows = jarr(table, @"rows");
    long long n = (long long)jint(rows.lastObject, @"to") - jint(rows.firstObject, @"from") + 1;
    return rows.count && n > 0 && n <= 1000 ? (int)n : 0;
}

OD *DeskChecked(NSDictionary *table) {
    NSArray *rows = jarr(table, @"rows");
    if (!jtext(table, @"id") || (jget(table, @"deck") && !IsBool(table[@"deck"]))) Fail(@"随机表的格式不正确");
    if (!rows.count || rows.count > 1000) Fail(@"每行应为 1–500 字");
    int last = 0, first = jint(rows.firstObject, @"from"), i = 0;
    NSMutableArray *clean = [NSMutableArray new];
    for (id r in rows) {
        NSString *text = jstr(r, @"text");
        int lo = jint(r, @"from"), hi = jint(r, @"to");
        if (!jnum(r, @"from") || !jnum(r, @"to") || jdbl(r, @"from") != lo || jdbl(r, @"to") != hi)
            Fail(@"第 %d 行的编号应为整数", i + 1);
        if (text.blank || text.trimmed.length > 500 || hi < lo) Fail(@"每行应为 1–500 字");
        if (i && lo != (long long)last + 1) Fail(@"第 %d 行的编号接不上前一行", i + 1);
        if ((long long)hi - first >= 1000) Fail(@"总数不能超过 1000");
        [clean addObject:Obj(@"from", @(lo), @"to", @(hi), @"text", text, nil)];
        last = hi;
        i++;
    }
    BOOL deck = jbool(table, @"deck");
    NSString *dice = deck ? @"" : jstr(table, @"dice");
    if (!deck) {
        OD *range = DiceRange(dice);
        int low = jint(range, @"min"), high = jint(range, @"max");
        if (low != first || high != last) Fail(@"%@ 会掷出 %d–%d，编号却是 %d–%d", dice, low, high, first, last);
    }
    return Obj(@"id", table[@"id"], @"title", jstr(table, @"title"), @"deck", Bool(deck), @"dice", dice, @"rows", clean, @"createdAt", jnum(table, @"createdAt") ?: @0, nil);
}

static NSString *unquote(NSString *s) {
    if (s.length > 1 && [s hasPrefix:@"\""] && [s hasSuffix:@"\""])
        return [[s substringWithRange:NSMakeRange(1, s.length - 2)] swap:@"\"\"" to:@"\""];
    return s;
}
static int rowNumber(NSString *s) { return IS(s, "00") ? 100 : s.intValue; }

OD *DeskParse(NSString *text, BOOL deck, NSString *tid, NSString *title) {
    NSMutableArray *lines = [NSMutableArray new];
    for (NSString *line in [[text swap:@"\r" to:@"\n"] split:@"\n"]) {
        if (!line.blank) [lines addObject:line.trimmed];
        if (lines.count > 1001) Fail(@"最多 1000 行");
    }
    NSString *dice = @"";
    NSArray *header = [lines.firstObject fullGroups:@"(?i)(?:骰子|dice)" SP @"*[:：]" SP @"*(.+)"];
    if (header) { dice = DiceNormalize(header[1]); [lines removeObjectAtIndex:0]; }
    if (!lines.count) Fail(@"还没有内容，每行写一条");
    if (lines.count > 1000) Fail(@"最多 1000 行");
    NSMutableArray *rows = [NSMutableArray new];
    int gap = 0;
    BOOL loose = NO;
    for (NSString *l in lines) {
        NSArray *m = [l fullGroups:@"([0-9]{1,3})(?:" SP @"*[-–—~～至]" SP @"*([0-9]{1,3}))?(" SP @"*[:：.、,，|)）]" SP @"*|" SP @"+)([^" WS @"].*)"];
        if (!m) { [rows removeAllObjects]; break; }
        int lo = rowNumber(m[1]), hi = [m[2] length] ? rowNumber(m[2]) : lo;
        if (!gap && (hi < lo || (rows.count && lo != jint(rows.lastObject, @"to") + 1))) gap = (int)rows.count + 1;
        if ([m[3] blank]) loose = YES;
        [rows addObject:Obj(@"from", @(lo), @"to", @(hi), @"text", unquote(m[4]), nil)];
    }
    // “3 个哥布林”里的 3 未必是编号。只用空格且接不上时，逐行当作文字。
    if (rows.count && gap) {
        if (!loose) Fail(@"第 %d 行的编号接不上前一行", gap);
        [rows removeAllObjects];
    }
    if (!rows.count) {
        int next = 1;
        for (NSString *l in lines) {
            NSArray *m = [l fullGroups:@"([^" WS @"].*?)" SP @"*[×xX*]" SP @"*([0-9]{1,3})"];
            int n = m ? MAX(1, [m[2] intValue]) : 1;
            [rows addObject:Obj(@"from", @(next), @"to", @(next + n - 1), @"text", unquote(m ? m[1] : l), nil)];
            next += n;
        }
    }
    if (!deck && !dice.length) {
        int first = jint(rows.firstObject, @"from"), last = jint(rows.lastObject, @"to");
        if (first <= 0 || last % first) Fail(@"编号从 %d 到 %d，看不出用什么骰子。请在第一行写明，例如“骰子：2D6”", first, last);
        dice = F(@"%dD%d", first, last / first);
    }
    return DeskChecked(Obj(@"id", tid ?: NewId(), @"title", title, @"deck", Bool(deck), @"rows", rows, @"dice", dice, nil));
}

NSString *DeskToText(NSDictionary *table) {
    NSArray *rows = jarr(table, @"rows");
    BOOL deck = jbool(table, @"deck");
    int first = jint(rows.firstObject, @"from"), last = jint(rows.lastObject, @"to");
    NSString *dice = jstr(table, @"dice");
    NSString *body = Join(Each(rows, ^id(OD *row) {
        int a = jint(row, @"from"), b = jint(row, @"to");
        NSString *text = jstr(row, @"text");
        if (deck) return b > a ? F(@"%@×%d", text, b - a + 1) : text;
        return b > a ? F(@"%d-%d：%@", a, b, text) : F(@"%d：%@", a, text);
    }), @"\n");
    if (deck || (first > 0 && !(last % first) && [dice isEqual:F(@"%dD%d", first, last / first)])) return body;
    return F(@"骰子：%@\n%@", dice, body);
}

static NSArray *drawn(NSArray *live, NSString *tid) {
    NSMutableArray *out = [NSMutableArray new];
    for (OD *e in live) if (IS(e[@"type"], "draw") && [e[@"tableId"] isEqual:tid]) {
        if (jbool(e, @"shuffled")) [out removeAllObjects];
        if (jtext(e, @"text")) [out addObject:e[@"text"]];
    }
    return out;
}

// 同名的牌只去掉抽过的张数。改过牌堆后，已删掉的旧牌不影响其余。
static NSMutableArray *left(NSDictionary *t, NSArray *past) {
    NSMutableArray *cards = [NSMutableArray new];
    NSCountedSet *used = [[NSCountedSet alloc] initWithArray:past];
    for (OD *r in jarr(t, @"rows")) {
        NSString *text = jstr(r, @"text");
        long long n = (long long)jint(r, @"to") - jint(r, @"from") + 1;
        if (n > 1000 || n < 1) Fail(@"牌堆的张数不正确");
        for (int i = 0; i < n; i++) {
            if ([used containsObject:text]) [used removeObject:text];
            else [cards addObject:text];
        }
    }
    return cards;
}
int DeskRemaining(NSDictionary *t, NSArray *live) { return (int)left(t, drawn(live, t[@"id"])).count; }

static OD *oneDraw(NSDictionary *t, NSMutableArray *cards, Rng rng, id vis) {
    OD *d = Event(@"draw", @"tableId", t[@"id"], @"title", jstr(t, @"title"), @"vis", vis, nil);
    if (jbool(t, @"deck")) {
        BOOL shuffle = !cards.count;
        if (shuffle) [cards addObjectsFromArray:left(t, @[])];
        if (!cards.count) Fail(@"牌堆里还没有牌");
        int i = (rng ?: CryptoRng)((int)cards.count) - 1;
        d[@"text"] = cards[i];
        [cards removeObjectAtIndex:i];
        d[@"left"] = @(cards.count);
        d[@"shuffled"] = Bool(shuffle);
    } else {
        OD *roll = DiceRoll(jstr(t, @"dice"), rng);
        int total = jint(roll, @"total");
        OD *row = First(jarr(t, @"rows"), ^BOOL(OD *r) { return jint(r, @"from") <= total && total <= jint(r, @"to"); });
        if (!row) Fail(@"随机表的编号与骰子对不上");
        d[@"roll"] = roll;
        d[@"text"] = row[@"text"];
    }
    return d;
}

// ---------- 动作参数 ----------

static NSString *arg(NSDictionary *a, NSString *key, NSString *fallback) {
    id v = jget(a, key);
    if (!v && fallback) return fallback;
    if (!v) Fail(@"参数不正确：%@ 不能为空", key);
    if (jnum(a, key)) return [v stringValue];
    if (![v isKindOfClass:[NSString class]]) Fail(@"参数不正确：%@ 应为文字", key);
    return v;
}
static int numberArg(NSDictionary *a, NSString *key, int low, int high, int fallback) {
    if (!jget(a, key)) return fallback;
    NSString *v = arg(a, key, nil).trimmed;
    double n = v.doubleValue;
    if (![v matches:@"[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?"] || n != floor(n)) Fail(@"参数不正确：%@ 应为整数", key);
    if (n < low || n > high) Fail(@"参数不正确：%@ 须在 %d–%d 之间", key, low, high);
    return (int)n;
}
static BOOL flag(NSDictionary *a, NSString *key) {
    if (jget(a, key) && !IsBool(a[key])) Fail(@"参数不正确：%@ 应为 true 或 false", key);
    return jbool(a, key);
}
static NSString *limited(NSDictionary *a, NSString *key, NSDictionary *old, int max) {
    NSString *s = arg(a, key, jstr(old, key)).trimmed;
    if (s.length > max) Fail(@"最多 %d 字", max);
    return s;
}
static NSString *choice(NSDictionary *a, NSArray *choices) {
    NSString *action = jstr(a, @"action");
    if (![choices containsObject:action]) Fail(@"参数不正确：action 只能是 %@", Join(choices, @"、"));
    return action;
}
static NSString *names(NSArray *items, NSString *key) {
    return items.count ? Join(Each(items, ^id(OD *e) { return jstr(key ? e[key] : e, @"title"); }), @"、") : @"无";
}

// ---------- 进度钟 ----------

static NSString *fraction(OD *c) {
    int n = jint(c, @"filled"), size = jint(c, @"size");
    return F(@"%d/%d%@", n, size, n >= size ? @"，已满" : @"");
}
static OD *clockEvent(OD *c, id vis, BOOL removed, NSString *note) {
    return Event(@"clock", @"clock", c, @"removed", Bool(removed), @"vis", vis, @"note", note, nil);
}
static NSString *clockAction(ActionContext *ctx, NSDictionary *a) {
    NSString *action = choice(a, @[@"start", @"advance", @"edit", @"remove"]), *title = arg(a, @"title", nil).trimmed;
    if (!title.length || title.length > 60) Fail(@"进度钟的名字应为 1–60 字");
    NSArray *clocks = ctx.state().clocks;
    OD *old = First(clocks, ^BOOL(OD *e) { return [e[@"clock"][@"id"] isEqual:title] || [e[@"clock"][@"title"] isEqual:title]; });
    OD *c = old[@"clock"];
    id before = old[@"vis"] ?: @"public";
    if (IS(action, "start")) {
        if (old) Fail(@"已经有叫“%@”的进度钟，用 advance 推进", title);
        if (clocks.count >= 30) Fail(@"进度钟太多了，先移除用不到的");
        int size = numberArg(a, @"size", 2, 24, 6), n = numberArg(a, @"by", 0, 24, 0);
        OD *made = Obj(@"id", NewId(), @"title", title, @"size", @(size), @"filled", @(MIN(n, size)), @"eachRound", @(numberArg(a, @"each_round", 0, 24, 0)), nil);
        NSString *text = F(@"进度钟“%@”开始，%@", title, fraction(made));
        ctx.emit(@[clockEvent(made, flag(a, @"hidden") ? KP : @"public", NO, text)]);
        return text;
    }
    if (!old) Fail(@"没有叫“%@”的进度钟。现有：%@", title, names(clocks, @"clock"));
    if (IS(action, "remove")) {
        NSString *text = F(@"进度钟“%@”已移除", c[@"title"]);
        ctx.emit(@[clockEvent(c, before, YES, text)]);
        return text;
    }
    id vis = jget(a, @"hidden") ? (flag(a, @"hidden") ? KP : @"public") : before;
    int filled = jint(c, @"filled"), n = filled;
    if (IS(action, "advance")) {
        long long total = (long long)filled + numberArg(a, @"by", -24, 24, 1);
        n = (int)MAX(0LL, MIN(total, jint(c, @"size")));
    }
    int size = numberArg(a, @"size", 2, 24, jint(c, @"size")), each = numberArg(a, @"each_round", 0, 24, jint(c, @"eachRound"));
    n = Clamp(n, 0, size);
    OD *next = With(c, @"size", @(size), @"filled", @(n), @"eachRound", @(each), nil);
    NSString *text = F(@"“%@”%@ %@", c[@"title"], n == filled ? @"现在" : n > filled ? @"推进到" : @"退回到", fraction(next));
    BOOL quiet = n == filled && [before isEqual:vis];
    if (quiet && jint(c, @"size") == size && jint(c, @"eachRound") == each) return text;
    // 转为暗钟时，玩家先收到公开的移除，不能包含新的进度。
    if (IS(before, "public") && [vis isEqual:KP]) ctx.emit(@[clockEvent(c, before, YES, @""), clockEvent(next, vis, NO, @"")]);
    else ctx.emit(@[clockEvent(next, vis, NO, quiet ? @"" : text)]);
    return text;
}

NSArray *DeskTick(GameState *s) {
    return Each(s.clocks, ^id(OD *e) {
        OD *c = e[@"clock"];
        int each = jint(c, @"eachRound"), n = jint(c, @"filled"), size = jint(c, @"size");
        if (each <= 0 || n >= size) return nil;
        OD *next = With(c, @"filled", @(MIN((long long)n + each, size)), nil);
        return clockEvent(next, e[@"vis"] ?: @"public", NO, F(@"“%@”推进到 %@", c[@"title"], fraction(next)));
    });
}

// ---------- 抽取 ----------

static NSString *drawText(NSDictionary *d) {
    if (!jtext(d, @"text")) return F(@"“%@”重新洗牌", jstr(d, @"title"));
    OD *roll = jget(d, @"roll");
    return F(@"%@：%@%@%@", jstr(d, @"title"), d[@"text"], roll ? F(@"（%@ = %d）", jstr(roll, @"expr"), jint(roll, @"total")) : @"", jbool(d, @"shuffled") ? @"（抽完后重新洗牌）" : @"");
}
static NSString *drawAction(ActionContext *ctx, NSDictionary *a) {
    NSString *name = arg(a, @"table", nil).trimmed;
    OD *t = First(ctx.tables, ^BOOL(OD *item) { return [item[@"id"] isEqual:name] || [item[@"title"] isEqual:name]; });
    if (!t && name.length > 1) {
        NSArray *near = Where(ctx.tables, ^BOOL(OD *item) { return [item[@"title"] has:name] || [name has:item[@"title"]]; });
        if (near.count == 1) t = near[0];
    }
    if (!t) Fail(@"桌上没有叫“%@”的随机表或牌堆。现有：%@", name, names(ctx.tables, nil));
    int count = numberArg(a, @"count", 0, 10, 1);
    id vis = flag(a, @"hidden") ? KP : @"public";
    BOOL deck = jbool(t, @"deck"), shuffle = flag(a, @"shuffle") && deck;
    if (!count && !shuffle) Fail(@"参数不正确：count 须在 1–10 之间");
    NSMutableArray *made = [NSMutableArray new];
    NSMutableArray *cards = deck ? left(t, shuffle ? @[] : drawn(ctx.state().events, t[@"id"])) : nil;
    if (shuffle) [made addObject:Event(@"draw", @"tableId", t[@"id"], @"title", t[@"title"], @"text", @"", @"shuffled", @YES, @"left", @(cards.count), @"vis", vis, nil)];
    for (int i = 0; i < count; i++) [made addObject:oneDraw(t, cards, ctx.rng, vis)];
    ctx.emit(made);
    NSString *text = Join(Each(made, ^id(OD *d) { return drawText(d); }), @"\n");
    return deck ? F(@"%@\n还剩 %d 张", text, (int)cards.count) : text;
}

// ---------- 线索墙 ----------

static id meet(id a, id b) {
    if (!a || IS(a, "public")) return b ?: @"public";
    if (!b || IS(b, "public")) return a;
    if (IS(a, "kp") || IS(b, "kp")) return KP;
    NSArray *seats = Where(jstrs(a, @"seats"), ^BOOL(NSString *s) { return CanSee(b, s); });
    return seats.count ? Obj(@"seats", seats, nil) : nil;
}
static OD *source(GameState *s, NSString *seat, NSString *kind, NSString *ref) {
    if (!ref) return nil;
    BOOL clue = IS(kind, "clue");
    return First(clue ? s.clues : s.handouts, ^BOOL(OD *e) { return [e[clue ? @"clueId" : @"handoutId"] isEqual:ref] && CanSee(e[@"vis"], seat); });
}
static OD *wallCard(GameState *s, NSString *seat, NSString *pid) {
    OD *e = First(s.pins, ^BOOL(OD *item) { return [item[@"pin"][@"id"] isEqual:pid] && CanSee(item[@"vis"], seat); });
    if (!e) Fail(@"这张卡已经不在墙上了");
    return e;
}
static OD *wallEvent(NSString *key, id value, id vis) { return Event(@"wall", key, value, @"vis", vis ?: @"public", nil); }
static OD *writePin(NSDictionary *a, OD *old) {
    NSString *title = limited(a, @"title", old, 80), *text = limited(a, @"text", old, 500);
    if (!title.length && !text.length) Fail(@"请先写点内容");
    return With(old, @"title", title, @"text", text, nil);
}
static OD *pinAction(GameState *s, NSString *seat, NSDictionary *a) {
    if (s.pins.count >= DeskMaxPins) Fail(@"墙上最多 %d 张卡", DeskMaxPins);
    NSString *kind = arg(a, @"kind", nil).lowercaseString;
    if (![@[@"clue", @"handout", @"note", @"place", @"person"] containsObject:kind]) Fail(@"没有这种卡片");
    int x = numberArg(a, @"x", 0, DeskWallWidth, 0), y = numberArg(a, @"y", 0, DeskWallHeight, 0);
    OD *pin = Obj(@"id", NewId(), @"kind", kind, @"x", @(x), @"y", @(y), @"text", @"", nil);
    if (IS(kind, "clue") || IS(kind, "handout")) {
        NSString *ref = arg(a, @"ref", nil);
        OD *src = source(s, seat, kind, ref);
        if (!src) Fail(@"找不到这条线索或手书");
        OD *old = First(s.pins, ^BOOL(OD *e) { return [e[@"pin"][@"ref"] isEqual:ref] && [e[@"pin"][@"kind"] isEqual:kind]; });
        if (old && CanSee(old[@"vis"], seat)) Fail(@"“%@”已经在墙上了", src[@"title"]);
        // 线索后来公开时沿用原卡编号，保留已有连线。
        if (old) pin[@"id"] = old[@"pin"][@"id"];
        pin[@"ref"] = ref;
        pin[@"title"] = jstr(src, @"title");
        return wallEvent(@"pin", pin, src[@"vis"]);
    }
    id vis = !flag(a, @"secret") ? @"public" : [seat isEqual:KP] ? KP : (id)Obj(@"seats", @[seat], nil);
    return wallEvent(@"pin", writePin(a, pin), vis);
}
static OD *linkAction(GameState *s, NSString *seat, NSDictionary *a) {
    NSString *p = arg(a, @"from", nil), *q = arg(a, @"to", nil);
    OD *from = wallCard(s, seat, p), *to = wallCard(s, seat, q);
    if ([p isEqual:q]) Fail(@"不能和自己相连");
    for (OD *e in s.links) if (CanSee(e[@"vis"], seat)) {
        OD *link = e[@"link"];
        if (([link[@"from"] isEqual:p] && [link[@"to"] isEqual:q]) || ([link[@"from"] isEqual:q] && [link[@"to"] isEqual:p])) Fail(@"这两张已经连好了");
    }
    if (s.links.count >= DeskMaxPins * 2) Fail(@"连线太多了");
    id vis = meet(from[@"vis"], to[@"vis"]);
    if (!vis) Fail(@"这两条线索分别只给了不同的玩家，连起来会泄露给对方");
    return wallEvent(@"link", Obj(@"id", NewId(), @"from", p, @"to", q, @"text", limited(a, @"text", nil, 200), nil), vis);
}
static OD *wallAction(GameState *s, NSString *seat, NSDictionary *a) {
    NSString *action = choice(a, @[@"pin", @"move", @"edit", @"remove", @"link"]);
    if (IS(action, "pin")) return pinAction(s, seat, a);
    if (IS(action, "link")) return linkAction(s, seat, a);
    NSString *pid = arg(a, @"id", nil);
    OD *l = First(s.links, ^BOOL(OD *e) { return [e[@"link"][@"id"] isEqual:pid] && CanSee(e[@"vis"], seat); });
    if (IS(action, "remove")) return wallEvent(@"removed", pid, (l ?: wallCard(s, seat, pid))[@"vis"]);
    if (IS(action, "edit") && l) return wallEvent(@"link", With(l[@"link"], @"text", limited(a, @"text", l[@"link"], 200), nil), l[@"vis"]);
    OD *e = wallCard(s, seat, pid), *old = e[@"pin"], *pin;
    id vis = e[@"vis"] ?: @"public";
    if (IS(action, "edit")) {
        if (IS(old[@"kind"], "clue") || IS(old[@"kind"], "handout")) Fail(@"线索和手书的内容不能在墙上修改");
        pin = writePin(a, old);
    } else {
        int x = numberArg(a, @"x", 0, DeskWallWidth, jint(old, @"x")), y = numberArg(a, @"y", 0, DeskWallHeight, jint(old, @"y"));
        pin = With(old, @"x", @(x), @"y", @(y), nil);
        OD *src = source(s, seat, old[@"kind"], jtext(old, @"ref"));
        if (src) vis = src[@"vis"] ?: @"public";
    }
    if ([pin isEqual:old] && [vis isEqual:e[@"vis"]]) return nil;
    return wallEvent(@"pin", pin, vis);
}

NSString *DeskAction(ActionContext *ctx, NSString *name, NSDictionary *a) {
    if (IS(name, "clock")) return clockAction(ctx, a);
    if (IS(name, "draw_table")) return drawAction(ctx, a);
    if (!IS(name, "wall") || ctx.fromModel) Fail(@"未知的动作：%@", name);
    NSString *seat = ctx.by ?: arg(a, @"seat", nil);
    OD *e = wallAction(ctx.state(), seat, a);
    if (e) ctx.emit(@[e]);
    return @"";
}

// ---------- 桌面记录与提示词 ----------

NSArray *DeskKept(NSArray *live, int from) {
    NSMutableSet *sources = [NSMutableSet new];
    for (OD *e in live) if (jint(e, @"seq") < from) {
        if (IS(e[@"type"], "clue")) [sources addObject:jstr(e, @"clueId")];
        if (IS(e[@"type"], "handout")) [sources addObject:jstr(e, @"handoutId")];
    }
    return Where(live, ^BOOL(OD *e) {
        if (jint(e, @"seq") < from) return NO;
        if (!IS(e[@"type"], "wall")) return IS(e[@"type"], "vote") || IS(e[@"type"], "safety");
        NSString *ref = jtext(e[@"pin"], @"ref");
        return !ref || [sources containsObject:ref];
    });
}
static NSString *limitLine(NSString *s) {
    return Join(Each([[s replace:@"[、，,;；]" with:@"\n"] split:@"\n"], ^id(NSString *v) { return v.blank ? nil : v.trimmed; }), @"、");
}
NSString *DeskLimits(NSDictionary *game) {
    NSString *l = limitLine(jstr(game, @"lines")), *v = limitLine(jstr(game, @"veils"));
    if (!l.length && !v.length) return @"";
    NSMutableString *out = [@"# 安全边界\n这是玩家事先约定的，优先于模组和其他要求，不要在故事里提起这些约定。" mutableCopy];
    if (l.length) [out appendFormat:@"\n- 绝不出现，也不要暗示：%@", l];
    if (v.length) [out appendFormat:@"\n- 只能淡化处理，一笔带过、不写细节：%@", v];
    return out;
}
static NSString *voteText(NSDictionary *e) {
    NSString *title = jstr(e, @"title");
    if (jbool(e, @"cancelled")) return F(@"投票“%@”已取消", title);
    NSArray *options = jstrs(e, @"options"), *counts = jarr(e, @"counts");
    if (!jget(e, @"counts")) return F(@"开始投票“%@”：%@", title, Join(options, @"、"));
    NSMutableArray *parts = [NSMutableArray new];
    for (NSUInteger i = 0; i < options.count; i++) {
        int n = i < counts.count && [counts[i] isKindOfClass:[NSNumber class]] ? [counts[i] intValue] : 0;
        [parts addObject:F(@"%@ %d 票", options[i], n)];
    }
    return F(@"投票“%@”结果：%@", title, Join(parts, @"、"));
}
NSString *DeskEventText(NSDictionary *e, BOOL forKp) {
    NSString *type = jstr(e, @"type"), *tag, *text;
    if (IS(type, "clock")) { tag = @"进度钟"; text = jstr(e, @"note"); }
    else if (IS(type, "draw")) { tag = @"抽取"; text = drawText(e); }
    else if (IS(type, "vote")) { tag = @"投票"; text = voteText(e); }
    else if (IS(type, "safety")) {
        tag = @"安全牌";
        NSString *kind = jstr(e, @"kind");
        if (IS(kind, "pause")) text = forKp ? @"有人需要暂停，先停下来" : @"暂停";
        else if (IS(kind, "resume")) text = forKp ? @"可以继续了。不要提起或追问刚才为什么暂停" : @"继续";
        else if (IS(kind, "skip")) text = forKp ? @"跳过当前这段内容：立刻换到之后的场景，不再描述它，也不要提起或追问原因" : @"跳过";
        else if (IS(kind, "soften")) text = forKp ? @"淡化当前这段内容：一两句话带过，不写细节，之后也照此处理，不要提起或追问原因" : @"淡化";
        else return @"";
    } else return @"";
    if (!forKp || !text.length) return text;
    return F(@"%@[%@] %@", IS(e[@"vis"], "kp") ? @"（仅KP可见）" : @"", tag, text);
}

NSString *DeskStateText(GameState *s, NSArray *tables, BOOL kp) {
    NSMutableArray *lines = [NSMutableArray new];
    NSArray *clocks = Each(s.clocks, ^id(OD *e) {
        OD *c = e[@"clock"];
        int n = jint(c, @"filled"), size = jint(c, @"size");
        return F(@"%@ %d/%d%@%@", jstr(c, @"title"), n, size, n >= size ? @"（已满）" : @"", kp && IS(e[@"vis"], "kp") ? @"（仅KP）" : @"");
    });
    if (clocks.count) [lines addObject:F(@"进度钟：%@", Join(clocks, @"、"))];
    if (kp && tables.count) {
        NSArray *items = Each(tables, ^id(OD *t) {
            return jbool(t, @"deck") ? F(@"%@（牌堆，剩 %d 张）", t[@"title"], DeskRemaining(t, s.events)) : F(@"%@（%@）", t[@"title"], t[@"dice"]);
        });
        [lines addObject:F(@"桌上的随机表和牌堆：%@", Join(items, @"、"))];
    }
    NSMutableDictionary *titles = [NSMutableDictionary new];
    NSMutableArray *notes = [NSMutableArray new];
    for (OD *e in s.pins) {
        OD *p = e[@"pin"];
        NSString *title = jstr(p, @"title");
        titles[jstr(p, @"id")] = title;
        if (IS(p[@"kind"], "note") && jtext(p, @"text")) [notes addObject:title.length ? F(@"- %@：%@", title, p[@"text"]) : F(@"- %@", p[@"text"])];
    }
    for (OD *e in s.links) {
        OD *l = e[@"link"];
        if (jtext(l, @"text")) [notes addObject:F(@"- %@ — %@：%@", jstr(titles, l[@"from"]), jstr(titles, l[@"to"]), l[@"text"])];
    }
    if (notes.count) {
        [lines addObject:kp ? @"线索墙上玩家自己的推理（不要直接证实或否定）：" : @"线索墙上的推理："];
        if (notes.count > 20) [notes removeObjectsInRange:NSMakeRange(0, notes.count - 20)];
        [lines addObjectsFromArray:notes];
    }
    return Join(lines, @"\n");
}

// ---------- 跨端标准用例 ----------

id DeskSpec(NSString *fn, id x, Rng rng) {
    if (IS(fn, "deskLimits")) return DeskLimits(x);
    if (IS(fn, "deskMeet")) return meet(x[@"a"], x[@"b"]) ?: [NSNull null];
    if (IS(fn, "deskKept")) return Each(DeskKept(x[@"log"], jint(x, @"from")), ^id(OD *e) { return e[@"seq"]; });
    if (IS(fn, "deskDrawn")) return drawn(x[@"log"], x[@"table"]);
    if (IS(fn, "deskState")) {
        GameState *s = Replay(@[], VisibleLog(x[@"log"], x[@"viewer"]));
        NSArray *clocks = Each(s.clocks, ^id(OD *e) {
            OD *c = e[@"clock"];
            return F(@"%@ %d/%d%@", c[@"title"], jint(c, @"filled"), jint(c, @"size"), IS(e[@"vis"], "kp") ? @" kp" : @"");
        });
        return Obj(@"clocks", clocks, @"pins", Each(s.pins, ^id(OD *e) { return e[@"pin"][@"id"]; }), @"links", Each(s.links, ^id(OD *e) { return e[@"link"][@"id"]; }), @"paused", Bool(s.paused), @"vote", s.vote[@"voteId"] ?: [NSNull null], nil);
    }
    if (IS(fn, "deskTable") || IS(fn, "deskDraw")) {
        OD *t = DeskParse(jstr(x, @"text"), jbool(x, @"deck"), @"test", @"");
        if (IS(fn, "deskTable")) return Obj(@"dice", t[@"dice"], @"rows", t[@"rows"], @"text", DeskToText(t), nil);
        OD *d = oneDraw(t, left(t, jstrs(x, @"drawn")), rng, @"public");
        return Obj(@"shuffled", Bool(jbool(d, @"shuffled")), @"text", d[@"text"], @"left", d[@"left"], @"total", d[@"roll"][@"total"], nil);
    }
    Fail(@"未知的桌面工具用例：%@", fn);
}
