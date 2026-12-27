#import "Store.h"
#import "Coc.h"
#import "Desk.h"
#import "Events.h"
#import "Files.h"
#import "Llm.h"
#import "RuleBook.h"
#import <Security/Security.h>
#import <sqlite3.h>

NSString *const StoreChanged = @"StoreChanged";
static NSString *const FORMAT = @"aicoc-backup", *const FILE_NAME = @"backup.json";

OD *GameFrom(id g) {
    if (!jtext(g, @"id")) Fail(@"存档的格式不正确");
    NSString *system = jtext(g, @"system");
    return Obj(@"id", g[@"id"], @"title", jstr(g, @"title"), @"seats", Each(jarr(g, @"seats"), ^id(id s) { return SeatFrom(s); }), @"moduleId", jtext(g, @"moduleId"), @"bookIds", jstrs(g, @"bookIds"), @"models", jmap(g, @"models"),
        @"house", jstr(g, @"house"), @"createdAt", jnum(g, @"createdAt") ?: @0, @"updatedAt", jnum(g, @"updatedAt") ?: @0, @"system", [system isEqual:@"coc7"] ? nil : system,
        @"tableIds", jstrs(g, @"tableIds").count ? jstrs(g, @"tableIds") : nil, @"lines", jtext(g, @"lines"), @"veils", jtext(g, @"veils"), @"campaignId", jtext(g, @"campaignId"), nil);
}

@implementation DamagedError
@end

@implementation Store {
    sqlite3 *_db;
    NSRecursiveLock *_lock;
    int _depth;
}

- (id)initWithPath:(NSString *)path {
    if (!(self = [super init])) return nil;
    _lock = [NSRecursiveLock new];
    @try {
        if (sqlite3_open(path.fileSystemRepresentation, &_db) != SQLITE_OK) Fail(@"无法打开数据文件：%s", sqlite3_errmsg(_db));
        sqlite3_busy_timeout(_db, 5000);
        // 系统自带的 SQLite 3.7.13 不支持 WITHOUT ROWID
        [self exec:@"CREATE TABLE IF NOT EXISTS docs (kind TEXT NOT NULL, id TEXT NOT NULL, updated INTEGER NOT NULL, json TEXT NOT NULL, UNIQUE (kind, id))" args:@[]];
        [self exec:@"CREATE TABLE IF NOT EXISTS events (game TEXT NOT NULL, seq INTEGER NOT NULL, json TEXT NOT NULL, PRIMARY KEY (game, seq))" args:@[]];
        [self exec:@"CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, json TEXT NOT NULL)" args:@[]];
    } @catch (CocError *e) {
        int code = sqlite3_errcode(_db) & 0xff;
        // 不放开文件，就没法把损坏的数据库移走
        [self close];
        if (code == SQLITE_CORRUPT || code == SQLITE_NOTADB) @throw [[DamagedError alloc] initWithName:@"DamagedError" reason:e.reason userInfo:nil];
        @throw;
    }
    return self;
}
- (void)close { sqlite3_close(_db); _db = NULL; }
- (void)dealloc { [self close]; }

/// 逐行回调；返回受影响的行数
- (int)run:(NSString *)sql args:(NSArray *)args row:(void (^)(sqlite3_stmt *s))row {
    [_lock lock];
    sqlite3_stmt *s = NULL;
    @try {
        if (sqlite3_prepare_v2(_db, sql.UTF8String, -1, &s, NULL) != SQLITE_OK) Fail(@"数据文件出错：%s", sqlite3_errmsg(_db));
        int i = 0;
        for (id a in args) {
            i++;
            if ([a isKindOfClass:[NSNumber class]]) sqlite3_bind_int64(s, i, [a longLongValue]);
            else {
                NSData *d = [a dataUsingEncoding:NSUTF8StringEncoding];
                sqlite3_bind_text(s, i, d.length ? d.bytes : "", (int)d.length, SQLITE_TRANSIENT);
            }
        }
        int r;
        while ((r = sqlite3_step(s)) == SQLITE_ROW) if (row) row(s);
        if (r != SQLITE_DONE) Fail(@"%@", r == SQLITE_FULL ? @"手机存储空间不足，没有保存" : F(@"数据文件出错：%s", sqlite3_errmsg(_db)));
        return sqlite3_changes(_db);
    } @finally {
        sqlite3_finalize(s);
        [_lock unlock];
    }
}
- (int)exec:(NSString *)sql args:(NSArray *)args { return [self run:sql args:args row:nil]; }

- (void)transaction:(void (^)(void))run {
    [_lock lock];
    @try {
        if (_depth) { run(); return; }
        [self exec:@"BEGIN IMMEDIATE" args:@[]];
        _depth++;
        @try {
            run();
            [self exec:@"COMMIT" args:@[]];
        } @catch (id e) {
            sqlite3_exec(_db, "ROLLBACK", NULL, NULL, NULL);
            @throw;
        } @finally {
            _depth--;
        }
    } @finally {
        [_lock unlock];
    }
}

// ---------- 文档 ----------

static NSData *column(sqlite3_stmt *s, int i) { return [NSData dataWithBytes:sqlite3_column_text(s, i) length:sqlite3_column_bytes(s, i)]; }
- (void)changed { dispatch_async(dispatch_get_main_queue(), ^{ [[NSNotificationCenter defaultCenter] postNotificationName:StoreChanged object:self]; }); }

- (void)put:(NSString *)kind doc:(NSDictionary *)d updated:(long long)updated {
    [self transaction:^{
        NSString *text = JsonString(d);
        // 先更新再插入，保住原来的排列顺序
        if (![self exec:@"UPDATE docs SET updated = ?, json = ? WHERE kind = ? AND id = ?" args:@[@(updated), text, kind, d[@"id"]]])
            [self exec:@"INSERT INTO docs (kind, id, updated, json) VALUES (?, ?, ?, ?)" args:@[kind, d[@"id"], @(updated), text]];
    }];
    [self changed];
}
/// [[文档, 更新时间]]
- (NSArray *)rows:(NSString *)kind id:(NSString *)key order:(NSString *)order {
    NSMutableArray *raw = [NSMutableArray new];
    [self run:F(@"SELECT json, updated FROM docs WHERE kind = ?%@ ORDER BY %@", key ? @" AND id = ?" : @"", order) args:key ? @[kind, key] : @[kind] row:^(sqlite3_stmt *s) { [raw addObject:@[column(s, 0), @(sqlite3_column_int64(s, 1))]]; }];
    return Each(raw, ^id(NSArray *r) {
        id v = JsonParse(r[0]);
        return @[[kind isEqual:@"character"] ? CharacterFrom(v) : [kind isEqual:@"book"] ? BookFrom(v) : [kind isEqual:@"game"] ? With(GameFrom(v), @"updatedAt", r[1], nil) : [kind isEqual:@"profile"] ? ProfileFrom(v) : v, r[1]];
    });
}
- (NSArray *)all:(NSString *)kind order:(NSString *)order { return Each([self rows:kind id:nil order:order], ^id(NSArray *r) { return r[0]; }); }
- (OD *)one:(NSString *)kind id:(NSString *)id {
    NSArray *r = id ? [self rows:kind id:id order:@"rowid"] : nil;
    return r.count ? r[0][0] : nil;
}
- (void)remove:(NSString *)kind id:(NSString *)id {
    [self exec:@"DELETE FROM docs WHERE kind = ? AND id = ?" args:@[kind, id]];
    [self changed];
}

- (NSArray *)characters { return [self all:@"character" order:@"updated DESC, rowid DESC"]; }
- (OD *)character:(NSString *)id { return [self one:@"character" id:id]; }
- (void)saveCharacter:(NSDictionary *)c { [self put:@"character" doc:Validated(c) updated:NowMs()]; }
- (void)deleteCharacter:(NSString *)id { [self remove:@"character" id:id]; }

- (NSArray *)books { return [self all:@"book" order:@"rowid DESC"]; }
- (OD *)book:(NSString *)id { return [self one:@"book" id:id]; }
- (void)saveBook:(NSDictionary *)b { [self put:@"book" doc:b updated:NowMs()]; }
- (void)deleteBook:(NSString *)book {
    NSArray *used = Where(self.games, ^BOOL(OD *g) { return [jstr(g, @"moduleId") isEqual:book] || [g[@"bookIds"] containsObject:book]; });
    if (used.count) Fail(@"还有存档在使用它：%@", Join(Each(used, ^id(OD *g) { return g[@"title"]; }), @"、"));
    [self remove:@"book" id:book];
}

- (NSArray *)tables { return [self all:@"table" order:@"rowid DESC"]; }
- (OD *)table:(NSString *)id { return [self one:@"table" id:id]; }
- (void)saveTable:(NSDictionary *)t { [self put:@"table" doc:t updated:NowMs()]; }
- (void)deleteTable:(NSString *)table {
    NSArray *used = Where(self.games, ^BOOL(OD *g) { return [jstrs(g, @"tableIds") containsObject:table]; });
    if (used.count) Fail(@"还有存档在使用它：%@", Join(Each(used, ^id(OD *g) { return g[@"title"]; }), @"、"));
    [self remove:@"table" id:table];
}

- (NSArray *)games { return [self all:@"game" order:@"updated DESC, rowid DESC"]; }
- (OD *)game:(NSString *)id { return [self one:@"game" id:id]; }
- (void)saveGame:(NSDictionary *)g updated:(long long)updated { [self put:@"game" doc:g updated:updated]; }
- (void)deleteGame:(NSString *)id {
    [self transaction:^{
        [self exec:@"DELETE FROM events WHERE game = ?" args:@[id]];
        for (NSString *k in @[@"unsent:", @"notes:", @"world:"]) [self removeSetting:[k stringByAppendingString:id]];
        [self remove:@"game" id:id];
    }];
}

- (NSArray *)profiles { return [self all:@"profile" order:@"rowid"]; }
- (OD *)profile:(NSString *)id { return [self one:@"profile" id:id]; }
- (void)saveProfile:(NSDictionary *)p { [self put:@"profile" doc:p updated:NowMs()]; }
- (void)deleteProfile:(NSString *)id { [self remove:@"profile" id:id]; }

// ---------- 事件 ----------

- (NSArray *)log:(NSString *)gameId {
    NSMutableArray *a = [NSMutableArray new];
    [self run:@"SELECT json FROM events WHERE game = ? ORDER BY seq" args:@[gameId] row:^(sqlite3_stmt *s) { @autoreleasepool { id v = JsonParse(column(s, 0)); if (v) [a addObject:v]; } }];
    return a;
}
- (void)addRaw:(NSString *)gameId events:(NSArray *)events {
    for (OD *e in events) [self exec:@"INSERT INTO events (game, seq, json) VALUES (?, ?, ?)" args:@[gameId, @(jint(e, @"seq")), JsonString(e)]];
}
- (NSArray *)append:(NSString *)gameId events:(NSArray *)items by:(NSString *)by {
    NSMutableArray *added = [NSMutableArray new];
    [self transaction:^{
        __block int last = 0;
        [self run:@"SELECT COALESCE(MAX(seq), 0) FROM events WHERE game = ?" args:@[gameId] row:^(sqlite3_stmt *s) { last = sqlite3_column_int(s, 0); }];
        for (OD *e in items) [added addObject:StampEvent(last++, e, by, nil)];
        [self addRaw:gameId events:added];
        [self exec:@"UPDATE docs SET updated = ? WHERE kind = 'game' AND id = ?" args:@[@(NowMs()), gameId]];
    }];
    return added;
}

// ---------- 设置 ----------

// 外面包一层数组，才能存单独的字符串
- (id)setting:(NSString *)key {
    __block NSString *raw = nil;
    [self run:@"SELECT json FROM settings WHERE key = ?" args:@[key] row:^(sqlite3_stmt *s) { raw = [[NSString alloc] initWithData:column(s, 0) encoding:NSUTF8StringEncoding]; }];
    return raw ? [JsonFrom(F(@"[%@]", raw)) lastObject] : nil;
}
- (void)setSetting:(NSString *)key value:(id)v {
    NSString *s = JsonString(@[v]);
    [self exec:@"INSERT OR REPLACE INTO settings (key, json) VALUES (?, ?)" args:@[key, [s substringWithRange:NSMakeRange(1, s.length - 2)]]];
}

- (void)removeSetting:(NSString *)key { [self exec:@"DELETE FROM settings WHERE key = ?" args:@[key]]; }

- (BOOL)hasContent {
    __block BOOL any = NO;
    [self run:@"SELECT 1 FROM docs WHERE kind <> 'profile' LIMIT 1" args:@[] row:^(sqlite3_stmt *s) { any = YES; }];
    return any;
}

- (void)installSamples:(NSString *)system {
    [self transaction:^{
        // 通用规则的示例是一本小规则书，其余为短模组和示例卡
        if ([system isEqual:@"custom"]) {
            OD *b = RulePackSample();
            if (![self book:b[@"id"]]) [self saveBook:With(b, @"createdAt", @(NowMs()), nil)];
            return;
        }
        OD *s = SampleSet(system);
        for (id c in s[@"characters"]) if (![self character:c[@"id"]]) [self saveCharacter:CharacterFrom(c)];
        OD *m = BookFrom(s[@"module"]);
        if (![self book:m[@"id"]]) [self saveBook:With(m, @"createdAt", @(NowMs()), nil)];
    }];
}

// ---------- 备份 ----------

- (NSData *)exportBackup:(NSString *)gameId {
    NSArray *games = self.games;
    if (gameId) {
        OD *g = [self game:gameId];
        if (!g) Fail(@"找不到这个存档");
        games = @[g];
    }
    NSMutableSet *needed = [NSMutableSet new];
    OD *notes = [OD new], *worlds = [OD new];
    NSMutableArray *events = [NSMutableArray new];
    for (OD *g in games) {
        [needed addObjectsFromArray:g[@"bookIds"]];
        [needed addObjectsFromArray:jstrs(g, @"tableIds")];
        if (jtext(g, @"campaignId")) [needed addObject:g[@"campaignId"]];
        // 经典版不显示笔记，但从别的设备导入后不能弄丢
        notes[g[@"id"]] = [self setting:[@"notes:" stringByAppendingString:g[@"id"]]];
        worlds[g[@"id"]] = [self setting:[@"world:" stringByAppendingString:g[@"id"]]];
        if (jtext(g, @"moduleId")) [needed addObject:g[@"moduleId"]];
        for (OD *e in [self log:g[@"id"]]) [events addObject:With(e, @"gameId", g[@"id"], nil)];
    }
    NSArray *cards = gameId ? @[] : Each([self rows:@"character" id:nil order:@"updated DESC, rowid DESC"], ^id(NSArray *r) { return Obj(@"id", r[0][@"id"], @"character", r[0], @"updatedAt", r[1], nil); });
    NSArray *(^used)(NSArray *) = ^NSArray *(NSArray *all) { return Where(all, ^BOOL(OD *b) { return !gameId || [needed containsObject:b[@"id"]]; }); };
    OD *data = Obj(@"format", FORMAT, @"version", @2, @"characters", cards, @"books", used(self.books), @"campaigns", used([self all:@"campaign" order:@"rowid DESC"]), @"tables", used(self.tables), @"notes", notes, @"worldNotes", worlds, @"games", games, @"events", events,
        @"profiles", gameId ? @[] : Each(self.profiles, ^id(OD *p) { return With(p, @"hasKey", @NO, nil); }), nil);
    return ZipOne(FILE_NAME, JsonData(data));
}

- (OD *)importBackup:(NSData *)file { return [self importBackup:file onlyMissing:NO]; }
- (OD *)importBackup:(NSData *)file onlyMissing:(BOOL)onlyMissing {
    // 第 2 版把手书图片单独放在 handouts/ 里
    NSDictionary *zip = Unzip(file, ^BOOL(NSString *n) { return [n isEqual:FILE_NAME] || [n hasPrefix:@"handouts/"]; });
    id data = JsonParse(zip[FILE_NAME] ?: [NSData data]);
    NSArray *cards, *books, *games, *profiles, *tables, *camps;
    @try {
        if (![jstr(data, @"format") isEqual:FORMAT] || (jint(data, @"version") != 1 && jint(data, @"version") != 2)) Fail(@"格式不符");
        cards = Each(jarr(data, @"characters"), ^id(id r) { return @[Validated(With(CharacterFrom(jget(r, @"character")), @"id", jtext(r, @"id") ?: r[@"character"][@"id"], nil)), jnum(r, @"updatedAt") ?: @0]; });
        books = Each(jarr(data, @"books"), ^id(id b) { return BookFrom(b); });
        tables = Each(jarr(data, @"tables"), ^id(id t) { if (!jtext(t, @"id")) Fail(@"格式不符"); return DeskChecked(t); });
        camps = Where(jarr(data, @"campaigns"), ^BOOL(id c) { return jtext(c, @"id") != nil; });
        games = Each(jarr(data, @"games"), ^id(id g) {
            OD *x = GameFrom(g);
            for (OD *s in x[@"seats"]) if (jget(s, @"character")) Validated(s[@"character"]);
            return x;
        });
        profiles = Each(jarr(data, @"profiles"), ^id(id p) { return ProfileFrom(p); });
    } @catch (CocError *e) {
        Fail(@"这不是本软件导出的备份，或文件已损坏");
    }
    OD *logs = [OD new];
    for (id e in jarr(data, @"events")) {
        NSString *g = jtext(e, @"gameId");
        if (!g || !jtext(e, @"type") || !jnum(e, @"seq")) Fail(@"备份里的游戏记录已损坏");
        NSString *image = jstr(e, @"image"), *path = [image hasPrefix:@"zip:"] ? [image substringFromIndex:4] : nil;
        if (path && zip[path]) {
            NSString *ext = path.pathExtension.lowercaseString, *kind = [@[@"png", @"webp", @"gif"] containsObject:ext] ? ext : @"jpeg";
            image = F(@"data:image/%@;base64,%@", kind, Base64Encode(zip[path]));
        }
        [logs[g] ?: (logs[g] = [NSMutableArray new]) addObject:With(e, @"gameId", nil, @"image", image.length ? image : nil, nil)];
    }
    __block int added = 0, copied = 0, skipped = 0;
    [self transaction:^{
        for (NSArray *r in cards) {
            OD *c = r[0], *old = [self character:c[@"id"]];
            if (old && (onlyMissing || [old isEqual:c])) { skipped++; continue; }
            if (old) { c = With(c, @"id", NewId(), @"name", Cut([c[@"name"] stringByAppendingString:@"（导入）"], 60), nil); copied++; } else added++;
            [self put:@"character" doc:c updated:[r[1] longLongValue]];
        }
        OD *renamed = [OD new];
        for (OD *b in books.reverseObjectEnumerator) {
            OD *old = [self book:b[@"id"]], *n = b;
            // 加入时间不算内容：两台设备各自载入的示例应视为相同
            if (old && (onlyMissing || [With(old, @"createdAt", b[@"createdAt"], nil) isEqual:b])) { skipped++; continue; }
            if (old) {
                n = With(b, @"id", renamed[b[@"id"]] = NewId(), @"title", [b[@"title"] stringByAppendingString:@"（导入）"], nil);
                copied++;
            } else added++;
            [self saveBook:n];
        }
        // 随机表与战役：同一编号内容不同时另存副本
        void (^extra)(NSString *, NSArray *) = ^(NSString *kind, NSArray *list) {
            for (OD *b in list.reverseObjectEnumerator) {
                OD *old = [self one:kind id:b[@"id"]], *n = b;
                if (old && (onlyMissing || [With(old, @"createdAt", jget(b, @"createdAt"), @"updatedAt", jget(b, @"updatedAt"), nil) isEqual:b])) { skipped++; continue; }
                if (old) {
                    n = With(b, @"id", renamed[b[@"id"]] = NewId(), @"title", [jstr(b, @"title") stringByAppendingString:@"（导入）"], nil);
                    copied++;
                } else added++;
                [self put:kind doc:n updated:jnum(b, @"updatedAt").longLongValue ?: NowMs()];
            }
        };
        extra(@"table", tables);
        extra(@"campaign", camps);
        for (OD *g in games) {
            NSArray *log = Sorted(logs[g[@"id"]] ?: @[], ^NSComparisonResult(id a, id b) { return [a[@"seq"] compare:b[@"seq"]]; });
            NSArray *(^ids)(NSArray *) = ^NSArray *(NSArray *l) { return Each(l, ^id(OD *e) { return jstr(e, @"id"); }); };
            BOOL exists = [self game:g[@"id"]] != nil;
            if (exists && (onlyMissing || [ids([self log:g[@"id"]]) isEqual:ids(log)])) { skipped++; continue; }
            NSString *id = exists ? NewId() : g[@"id"], *module = jtext(g, @"moduleId");
            [self saveGame:With(g, @"id", id, @"title", exists ? [g[@"title"] stringByAppendingString:@"（导入）"] : g[@"title"], @"moduleId", module ? renamed[module] ?: module : nil,
                @"bookIds", Each(g[@"bookIds"], ^NSString *(NSString *b) { return renamed[b] ?: b; }),
                @"tableIds", jget(g, @"tableIds") ? Each(g[@"tableIds"], ^NSString *(NSString *t) { return renamed[t] ?: t; }) : nil, @"campaignId", jtext(g, @"campaignId") ? renamed[g[@"campaignId"]] ?: g[@"campaignId"] : nil, nil) updated:jnum(g, @"updatedAt").longLongValue];
            [self addRaw:id events:log];
            for (NSArray *p in @[@[@"notes", @"notes:"], @[@"worldNotes", @"world:"]]) {
                NSObject *v = jget(jmap(data, p[0]), g[@"id"]);
                if (v) [self setSetting:[p[1] stringByAppendingString:id] value:v];
            }
            if (exists) copied++; else added++;
        }
        for (OD *p in profiles) {
            if ([self profile:p[@"id"]]) { skipped++; continue; }
            [self saveProfile:With(p, @"hasKey", @NO, nil)];
            added++;
        }
    }];
    return Obj(@"added", @(added), @"copied", @(copied), @"skipped", @(skipped), nil);
}
@end

// ---------- 密钥 ----------

static NSMutableDictionary *secretQuery(NSString *account) {
    return [@{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService: @"com.aicoc.app", (__bridge id)kSecAttrAccount: account } mutableCopy];
}
NSString *SecretGet(NSString *id) {
    NSMutableDictionary *q = secretQuery(id);
    q[(__bridge NSString *)kSecReturnData] = @YES;
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out)) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(out) encoding:NSUTF8StringEncoding];
}
void SecretDelete(NSString *id) { SecItemDelete((__bridge CFDictionaryRef)secretQuery(id)); }
void SecretSet(NSString *id, NSString *value) {
    SecretDelete(id);
    NSMutableDictionary *q = secretQuery(id);
    q[(__bridge NSString *)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    // 只留在这台手机上，不进入 iTunes 备份的可迁移部分
    q[(__bridge NSString *)kSecAttrAccessible] = (__bridge NSString *)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    OSStatus r = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    if (r) Fail(@"系统的钥匙串不可用（%d），密钥没有保存", (int)r);
}
