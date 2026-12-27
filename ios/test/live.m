// 存储、备份、会话、模型接口与联机的实机测试。电脑一侧由 windows/AiCoc.LanHost 提供房间和模拟的模型接口，
// 经 ssh -R 转发到手机本机的端口。用法：AICOC_DATA=数据目录 live 工作目录 [控制端口 房间端口]
#import "Ai.h"
#import "AutoBackup.h"
#import "Actions.h"
#import "Bag.h"
#import "Battle.h"
#import "Coc.h"
#import "Fight.h"
#import "Events.h"
#import "Files.h"
#import "Llm.h"
#import "Prompts.h"
#import "Rpg.h"
#import "RuleBook.h"
#import "Table.h"

static int passed, failed;
static void ok(BOOL good, NSString *what, NSString *detail) {
    if (good) passed++; else failed++;
    printf("%s %s%s\n", good ? "  ok" : "FAIL", what.UTF8String, good || !detail ? "" : F(@" —— %@", detail).UTF8String);
    fflush(stdout);
}
static BOOL until(double seconds, BOOL (^f)(void)) {
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
    while (!f()) { if (CFAbsoluteTimeGetCurrent() > end) return NO; usleep(50000); }
    return YES;
}
static int control;
static NSData *http(NSString *path, NSData *body) {
    NSMutableData *out = [NSMutableData new];
    __block int code = 0;
    HttpSend(F(@"http://127.0.0.1:%d%@", control, path), @{}, body, nil, ^(int status, NSData *d) { code = status; [out appendData:d]; });
    if (code != 200) Fail(@"%@ 返回 %d", path, code);
    return out;
}
static Store *fresh(NSString *dir, NSString *name) {
    NSString *p = [dir stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] removeItemAtPath:p error:NULL];
    return [[Store alloc] initWithPath:p];
}
static NSArray *types(NSArray *log) { return Each(log, ^id(OD *e) { return e[@"type"]; }); }
static NSArray *seats(NSString *system, NSString *second) {
    NSArray *cards = SampleSet(system)[@"characters"];
    return @[SeatFrom(Obj(@"id", KP, @"name", @"KP", @"control", @"ai", nil)), SeatFrom(Obj(@"id", @"p1", @"name", @"玩家", @"control", @"local", @"character", CharacterFrom(cards[0]), nil)),
        SeatFrom(Obj(@"id", @"p2", @"name", @"队友", @"control", second, @"character", CharacterFrom(cards[1]), nil))];
}

static void storage(NSString *dir) {
    OD *d = Obj(@"a", @1, @"b", @2, nil);
    d[@"a"] = nil;
    d[@"c"] = nil;
    ok([JsonString(d) isEqual:@"{\"b\":2}"], @"写入 nil 等于去掉键", JsonString(d));
    Store *a = fresh(dir, @"a.db"), *b = fresh(dir, @"b.db");
    for (NSString *s in @[@"coc7", @"dnd5e", @"cpred", @"custom"]) [a installSamples:s];
    NSUInteger cards = a.characters.count, books = a.books.count;
    [a installSamples:@"coc7"];
    ok(cards >= 6 && books == 4 && a.characters.count == cards, @"载入示例，不重复", F(@"%d 卡 %d 书", (int)cards, (int)books));
    OD *m = BookFrom(SampleSet(@"coc7")[@"module"]);
    [a saveGame:Obj(@"id", @"g", @"title", @"局", @"seats", seats(@"coc7", @"ai"), @"moduleId", m[@"id"], @"bookIds", @[], @"models", @{}, @"house", @"", @"createdAt", @(NowMs()), @"updatedAt", @(NowMs()), nil) updated:NowMs()];
    NSString *e = Try(^{ [a deleteBook:m[@"id"]]; });
    ok([e isEqual:@"还有存档在使用它：局"], @"使用中的模组不能删", e);
    // 多个线程同时追加也不重号
    dispatch_apply(20, dispatch_get_global_queue(0, 0), ^(size_t i) { [a append:@"g" events:@[Event(@"message", @"channel", @"action", @"speaker", @"x", @"text", F(@"第%d句", (int)i), @"vis", @"public", nil)] by:@"p1"]; });
    NSArray *log = [a log:@"g"];
    ok(log.count == 20 && jint(log[0], @"seq") == 1 && jint(log[19], @"seq") == 20, @"并发追加事件", nil);
    e = Try(^{ [a transaction:^{ [a setSetting:@"t" value:@1]; Fail(@"撤销"); }]; });
    ok(e && ![a setting:@"t"], @"事务撤销", nil);
    [a setSetting:@"s" value:@"字“'\n"];
    ok([[a setting:@"s"] isEqual:@"字“'\n"], @"设置存单个字符串", nil);
    [a saveProfile:ProfileFrom(Obj(@"id", @"p", @"name", @"甲", @"baseUrl", @"http://x", @"model", @"m", @"hasKey", @YES, nil))];
    NSData *zip = [a exportBackup:nil];
    OD *r = [b importBackup:zip];
    ok(jint(r, @"added") == (int)(cards + books + 2) && !jint(r, @"skipped"), @"备份导入空库", JsonString(r));
    ok([Each(b.characters, ^id(id x) { return x[@"id"]; }) isEqual:Each(a.characters, ^id(id x) { return x[@"id"]; })] && [[b log:@"g"] isEqual:log], @"导入后内容一致", nil);
    ok(!jbool([b profile:@"p"], @"hasKey"), @"密钥标记不随备份导出", nil);
    r = [b importBackup:zip];
    ok(!jint(r, @"added") && !jint(r, @"copied"), @"再次导入全部跳过", JsonString(r));
    [b saveBook:With([b book:m[@"id"]], @"text", @"改过", nil)];
    [b append:@"g" events:@[Event(@"message", @"channel", @"ooc", @"speaker", @"x", @"text", @"多一句", @"vis", @"public", nil)] by:@"p1"];
    r = [b importBackup:zip];
    OD *copy = First(b.games, ^BOOL(OD *g) { return ![g[@"id"] isEqual:@"g"]; });
    ok(jint(r, @"copied") == 2 && [copy[@"title"] isEqual:@"局（导入）"] && ![copy[@"moduleId"] isEqual:m[@"id"]] && [b log:copy[@"id"]].count == 20, @"内容不同时另存副本", JsonString(r));
    e = Try(^{ [b importBackup:[@"垃圾" dataUsingEncoding:NSUTF8StringEncoding]]; });
    ok([e isEqual:@"这不是本软件导出的备份，或文件已损坏"], @"拒绝无关文件", e);
    // 与 Windows 端互通
    r = [b importBackup:http(@"/backup", nil)];
    ok(jint(r, @"added") > 0, @"导入 Windows 导出的备份", JsonString(r));
    r = JsonParse(http(@"/import", zip));
    ok(jint(r, @"added") > 0, @"Windows 导入手机导出的备份", JsonString(r));

    SecretSet(@"test", @"sk-1"); SecretSet(@"test", @"sk-2");
    BOOL kept = [SecretGet(@"test") isEqual:@"sk-2"];
    SecretDelete(@"test");
    ok(kept && !SecretGet(@"test"), @"钥匙串存取与删除", nil);
}

static void backups(NSString *root) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [root stringByAppendingPathComponent:@"backups"], *db = [root stringByAppendingPathComponent:@"bad.db"];
    [fm removeItemAtPath:dir error:NULL];
    for (NSString *n in [fm contentsOfDirectoryAtPath:root error:NULL]) if ([n hasPrefix:@"bad.db"]) [fm removeItemAtPath:[root stringByAppendingPathComponent:n] error:NULL];
    ok(!AutoBackup(fresh(root, @"empty.db"), dir, @"2026-12-25"), @"没有内容时不备份", nil);
    Store *s = fresh(root, @"auto.db");
    [s installSamples:@"coc7"];
    [s saveGame:Obj(@"id", @"g", @"title", @"局", @"seats", seats(@"coc7", @"ai"), @"bookIds", @[], @"models", @{}, @"house", @"", @"createdAt", @1, @"updatedAt", @1, nil) updated:1];
    [s append:@"g" events:@[Event(@"message", @"channel", @"narration", @"speaker", @"KP", @"text", @"起雾了", @"vis", @"public", nil)] by:KP];
    [s saveProfile:ProfileFrom(Obj(@"id", @"autotest", @"name", @"甲", @"baseUrl", @"http://x", @"model", @"m", @"hasKey", @YES, nil))];
    NSArray *days = @[@"2026-12-24", @"2026-12-25", @"2026-12-26", @"2026-12-27", @"2026-12-28", @"2026-12-29", @"2026-12-30", @"2026-12-31", @"2027-01-01"];
    BOOL each = YES;
    for (NSString *d in days) each = each && AutoBackup(s, dir, d);
    NSArray *all = AutoBackups(dir);
    ok(each && !AutoBackup(s, dir, days.lastObject) && [Each(all, ^id(OD *x) { return x[@"day"]; }) isEqual:Take(days.reverseObjectEnumerator.allObjects, 7)] && [DayLabel(all[0][@"day"]) isEqual:@"1月1日"], @"一天一份，留最近七份", JsonString(all));
    // 上次备份到一半被系统关掉，当天不再试，第二天照常
    NSString *mark = [dir stringByAppendingPathComponent:@"trying"];
    [@"2027-01-02" writeToFile:mark atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    ok(!AutoBackup(s, dir, @"2027-01-02") && AutoBackup(s, dir, @"2027-01-03") && ![fm fileExistsAtPath:mark], @"中断过的当天不再试", nil);
    NSString *newest = AutoBackups(dir)[0][@"path"];
    // 误删后找回；改过的默认不动，要求时才另存旧版本
    SecretSet(SecretId([s profile:@"autotest"]), @"k");
    OD *card = s.characters[0], *gone = s.characters[1];
    [s append:@"g" events:@[Event(@"message", @"channel", @"narration", @"speaker", @"KP", @"text", @"新进度", @"vis", @"public", nil)] by:KP];
    [s saveCharacter:With(card, @"backstory", @"改过", nil)];
    [s deleteCharacter:gone[@"id"]];
    [s deleteProfile:@"autotest"];
    OD *r = AutoRestore(s, newest, NO);
    ok(jint(r, @"added") == 2 && !jint(r, @"copied") && [[s character:gone[@"id"]] isEqual:gone] && [[s character:card[@"id"]][@"backstory"] isEqual:@"改过"] && s.games.count == 1, @"只找回没有的", JsonString(r));
    ok(jbool([s profile:@"autotest"], @"hasKey"), @"找回的接口仍能用已存的密钥", nil);
    SecretDelete(SecretId([s profile:@"autotest"]));
    r = AutoRestore(s, newest, YES);
    ok(!jint(r, @"added") && jint(r, @"copied") == 2, @"要求时另存旧版本", JsonString(r));

    // 数据库损坏
    NSData *bad = [[@"" stringByPaddingToLength:9000 withString:@"坏" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding];
    [bad writeToFile:db atomically:YES];
    BOOL damaged = NO;
    @try { [[[Store alloc] initWithPath:db] close]; } @catch (DamagedError *e) { damaged = YES; } @catch (CocError *e) {}
    ok(damaged, @"认出损坏的数据库", nil);
    NSString *none = RebuildStore(db, [root stringByAppendingPathComponent:@"nowhere"]);
    ok(!none && [[NSData dataWithContentsOfFile:db] isEqual:bad], @"没有备份时不碰原来的文件", none);
    [[@"读不了的备份" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[dir stringByAppendingPathComponent:@"auto-2027-01-04.zip"] atomically:YES];
    NSString *said = RebuildStore(db, dir), *kept = First([fm contentsOfDirectoryAtPath:root error:NULL], ^BOOL(NSString *n) { return [n hasPrefix:@"bad.db.damaged-"]; });
    Store *again = [[Store alloc] initWithPath:db];
    ok([said has:@"1月3日"] && [again log:@"g"].count == 1 && again.characters.count == 2, @"用最新一份能读的备份重建", said);
    ok(kept && [[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:kept]] isEqual:bad] && ![fm fileExistsAtPath:[db stringByAppendingString:@".new"]], @"损坏的文件改名留下", kept);
    [again close];

    // 没发出的内容
    [s saveGame:Obj(@"id", @"h", @"title", @"别的局", @"seats", seats(@"coc7", @"ai"), @"bookIds", @[], @"models", @{}, @"house", @"", @"createdAt", @1, @"updatedAt", @1, nil) updated:1];
    Services *v = [[Services alloc] initWithStore:s];
    OD *text = Obj(@"text", @"还没发出的话", @"seat", @"p1", @"mode", @"say", @"to", @"public", @"npc", @"", @"secret", @YES, nil);
    [[HostTable alloc] initWithServices:v game:@"g"].unsent = text;
    ok([[[HostTable alloc] initWithServices:v game:@"g"].unsent isEqual:text] && ![[HostTable alloc] initWithServices:v game:@"h"].unsent, @"没发出的内容跟着各自的存档", nil);
    Store *other = fresh(root, @"other.db");
    [other importBackup:[s exportBackup:nil]];
    [s deleteGame:@"g"];
    ok(![other setting:@"unsent:g"] && ![s setting:@"unsent:g"], @"不进备份，随存档删除", nil);
}

static OD *reply(NSString *text) { return Obj(@"text", text, @"toolCalls", @[], @"stop", @"end", nil); }
static Ask script(NSArray *lines, NSMutableArray *asked) {
    __block NSUInteger i = 0;
    return ^OD *(NSDictionary *r) { [asked addObject:r]; return reply(lines[MIN(i++, lines.count - 1)]); };
}
static void ai(void) {
    NSMutableArray *asked = [NSMutableArray new];
    // 先给一个不存在的职业，应当被退回重写；技能始终分配不合格，应当由程序调整
    Ask ask = script(@[@"{\"name\":\"林\",\"age\":30,\"occupation\":\"宇航员\"}", F(@"好的\n```json\n{\"name\":\"林秋\",\"age\":\"72\",\"occupation\":\"%@\",\"backstory\":\"记者\",\"items\":[\"相机\",3]}\n```", RuleTables()[@"occupations"][0][@"name"]),
        @"{\"occupation\":{\"图书馆使用\":500},\"interest\":{\"聆听\":10}}"], asked);
    __block OD *r;
    NSString *e = Try(^{ r = AiCreateCard(ask, Obj(@"concept", @"记者", nil), nil, nil); });
    OD *c = jget(r, @"character");
    ok(!e && asked.count == 5 && [c[@"name"] isEqual:@"林秋"] && jint(c, @"age") == 72 && [jarr(r, @"notes") count] == 2 && !Try(^{ Validated(c); }), @"AI 车卡：第七版", e ?: JsonString(jget(r, @"notes")));
    for (NSString *s in @[@"dnd5e", @"cpred", @"custom"]) {
        OD *d = RpgSystemOf(s);
        asked = [NSMutableArray new];
        NSString *job = [d[@"classes"] count] ? d[@"classes"][0][@"name"] : @"", *from = [d[@"origins"] count] ? d[@"origins"][0][@"name"] : @"";
        ask = script(@[F(@"{\"name\":\"阿罗\",\"age\":25,\"class\":\"%@\",\"origin\":\"%@\",\"hp\":12,\"stats\":{\"力量\":14},\"skills\":{\"身手\":3}}", job, from), @"{\"stats\":{\"力量\":3},\"skills\":{},\"weapons\":[]}"], asked);
        e = Try(^{ r = AiCreateCard(ask, Obj(@"system", s, @"level", @3, nil), nil, nil); });
        ok(!e && !Try(^{ Validated(r[@"character"]); }), F(@"AI 车卡：%@", s), e);
    }
    ask = script(@[@"{\"name\":\"王\",\"occupation\":\"医生\",\"attrs\":{\"STR\":50,\"CON\":60},\"skills\":{\"急救\":70},\"hp\":11}"], asked);
    e = Try(^{ r = AiExtractCard(ask, @"乱七八糟的文字", @"txt"); });
    ok(!e && jint(jmap(r, @"attrs"), @"STR") == 50 && jint(jmap(r, @"skills"), @"急救") == 70, @"AI 整理第七版卡", e ?: JsonString(r));
    ask = script(@[@"{\"name\":\"索林\",\"class\":\"战士\",\"level\":3,\"hp\":28,\"stats\":{\"力量\":16},\"skills\":{\"运动\":5},\"saves\":[\"力量\"]}"], asked);
    e = Try(^{ r = AiExtractRpgCard(ask, @"dnd5e", @"文字", @"txt"); });
    ok(!e && jint(r[@"character"][@"rpg"][@"skills"], @"运动") == 2 && [r[@"character"][@"rpg"][@"resources"] count], @"AI 整理 D&D 卡", e ?: JsonString(r));
    OD *book = RulePackSample();
    ask = script(@[@"{\"dice\":\"2D6\",\"low\":false,\"target\":8,\"hp\":10,\"stats\":{\"体魄\":2},\"resources\":[{\"name\":\"法力\",\"max\":5,\"rest\":\"long\"}],\"summary\":\"掷 2D6\"}"], asked);
    e = Try(^{ r = AiReadRules(ask, With(book, @"text", @"检定掷 2D6，达到 8 成功。", nil)); });
    ok(!e && [r[@"dice"] isEqual:@"2D6"] && jint(r, @"target") == 8, @"AI 整理规则要点", e);
    ask = script(@[@"{\"scenes\":[{\"name\":\"码头\",\"note\":\"雾\"}],\"npcs\":[],\"clues\":[{\"name\":\"信\",\"note\":\"湿的\"}]}"], asked);
    e = Try(^{ r = AiIndexModule(ask, SplitChunks(jstr(SampleSet(@"coc7")[@"module"], @"text"), 800), ^(int a, int b) {}); });
    ok(!e && [r[@"scenes"] count] == 1 && [r[@"clues"][0][@"note"] isEqual:@"湿的"], @"AI 模组索引", e ?: JsonString(r));
    e = Try(^{ AiIndexModule(script(@[@"没有"], asked), SplitChunks(@"一段文字", 800), ^(int a, int b) {}); });
    ok([e has:@"模型连续 3 次没有给出合格的结果"], @"始终不合格时报错", e);
}

static void play(NSString *dir, NSString *rules) {
    Store *store = fresh(dir, @"play.db");
    Services *s = [[Services alloc] initWithStore:store];
    NSString *e = Try(^{ [s profileFor:@"kp" game:nil]; });
    ok([e has:@"还没有配置模型"], @"没有接口时提示", e);
    OD *p = ProfileFrom(Obj(@"id", @"mock", @"name", @"模拟", @"baseUrl", F(@"http://127.0.0.1:%d/v1", control), @"model", @"mock-1", @"hasKey", @YES, nil));
    [store saveProfile:p];
    SecretSet(SecretId(p), @"sk-live");
    __block id v;
    e = Try(^{ v = LlmModels(p, @"sk-live", nil); });
    ok([v isEqual:(@[@"mock-1", @"mock-2"])], @"获取模型列表", e ?: JsonString(v));
    e = Try(^{ v = LlmTest(p, @"sk-live", nil); });
    ok(jbool(v, @"tools"), @"测试连接与工具调用", e ?: JsonString(v));
    e = Try(^{ LlmModels(With(p, @"baseUrl", @"http://127.0.0.1:9", nil), nil, nil); });
    ok(e != nil, @"连不上时报错", nil);
    printf("       %s\n", e.UTF8String);

    for (NSString *system in @[rules]) {
        [store saveGame:Obj(@"id", system, @"title", @"局", @"seats", seats(system, @"ai"), @"bookIds", @[], @"models", @{}, @"house", @"", @"createdAt", @0, @"updatedAt", @0, @"system", system, nil) updated:NowMs()];
        HostTable *t = [[HostTable alloc] initWithServices:s game:system];
        __weak HostTable *w = t;
        __block int drafts = 0, changes = 0;
        t.onChanged = ^{ changes++; if (w.draft) drafts++; };
        __block NSString *err = nil;
        __block BOOL done = NO;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ err = Try(^{ [t say:@"p1" channel:@"action" text:@"我走上栈桥" secret:NO]; }); done = YES; });
        BOOL gate = until(20, ^BOOL { return t.gates.count > 0 || done; }) && t.gates.count;
        ok(gate && [t.gates[0][@"seatId"] isEqual:@"p1"] && t.busy, F(@"%@：轮到真人时等待掷骰", system), err ?: JsonString(types(t.session.log)));
        e = Try(^{ [t advance]; });
        ok([e isEqual:@"上一轮还在进行中"], @"进行中不能再推进", e);
        // 骰子没过时还会问要不要花幸运，一律不花
        until(30, ^BOOL { for (OD *g in t.gates) [t answer:g[@"id"] ok:[g[@"kind"] isEqual:@"roll"]]; return done; });
        NSArray *ty = types(t.session.log);
        ok(done && !err && !t.busy && [ty.lastObject isEqual:@"message"] && [ty containsObject:@"scene"] && [t.session.log.lastObject[@"text"] has:@"铁锈"], F(@"%@：完成一轮", system), err ?: JsonString(ty));
        ok(drafts > 3, @"逐字显示", F(@"草稿 %d 次，刷新 %d 次", drafts, changes));
        ok([[store log:system] isEqual:t.session.log], @"存储与内存一致", nil);
        ok(t.view.log.count == LogWithMaps(t.session.log, @"p1", 0).count, @"玩家只看到可见内容", F(@"%d", (int)t.view.log.count));

        // 等待掷骰时停止
        done = NO;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ err = Try(^{ [t advance]; }); done = YES; });
        until(20, ^BOOL { return t.gates.count > 0 || done; });
        CFAbsoluteTime at = CFAbsoluteTimeGetCurrent();
        [t stop];
        until(10, ^BOOL { return done; });
        ok(done && [err isEqual:@"已停止生成"] && !t.gates.count && !t.busy && CFAbsoluteTimeGetCurrent() - at < 1.5, @"等待掷骰时停止", err);
        // 文字输出途中停止
        done = NO;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ err = Try(^{ [t mateTurn:@"p2"]; }); done = YES; });
        until(20, ^BOOL { return t.draft != nil || done; });
        [t stop];
        until(10, ^BOOL { return done; });
        ok([err isEqual:@"已停止生成"] && [t.session.log.lastObject[@"by"] isEqual:@"p2"], @"输出途中停止，保留已写出的文字", err);
        NSUInteger n = t.session.log.count;
        __block int gates = 0;
        done = NO;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ err = Try(^{ [t regenerate]; }); done = YES; });
        until(40, ^BOOL { for (OD *g in t.gates) { gates++; [t answer:g[@"id"] ok:[g[@"kind"] isEqual:@"roll"]]; } return done; });
        ok(done && !err && t.session.log.count > n && gates, @"重新生成", err);
        [t close];
    }
    SecretDelete(SecretId(p));
}

/// 背包、地图、战斗与桌面工具。不用模型，由真人 KP 操作
static void desk(NSString *dir) {
    Store *store = fresh(dir, @"desk.db");
    Services *s = [[Services alloc] initWithStore:store];
    s.prefs = With(s.prefs, @"manualRoll", @NO, nil);
    for (OD *x in DataJson(@"tables.json")) [store saveTable:x];
    NSArray *all = Each(seats(@"coc7", @"ai"), ^id(OD *x) { return [x[@"id"] isEqual:KP] ? With(x, @"control", @"local", nil) : x; });
    [store saveGame:Obj(@"id", @"d", @"title", @"桌面", @"seats", all, @"bookIds", @[], @"tableIds", @[@"sample-poker"], @"lines", @"虐待动物", @"models", @{}, @"house", @"", @"createdAt", @1, @"updatedAt", @1, nil) updated:1];
    HostTable *t = [[HostTable alloc] initWithServices:s game:@"d"];
    GameState *(^now)(void) = ^{ return t.session.state; };
    NSString *(^kp)(NSString *, OD *) = ^NSString *(NSString *name, OD *a) { return [t.session act:name args:a]; };
    NSString *me = SeatName([now() seat:@"p1"]);

    // 背包：转交前后总数不变，别人的设备收不到物品
    int (^count)(NSString *) = ^int(NSString *seat) { OD *x = First(BagHeld(now().status[seat]), ^BOOL(OD *i) { return [i[@"name"] isEqual:@"绷带"]; }); return x ? jintOr(x, @"count", 1) : 0; };
    kp(@"update_status", Obj(@"investigator", @"p1", @"add_items", @[@"绷带×5"], nil));
    [t item:@"p1" args:Obj(@"action", @"use", @"item", @"绷带", @"count", @1, nil)];
    [t item:@"p1" args:Obj(@"action", @"give", @"item", @"绷带", @"count", @2, @"to", @"p2", nil)];
    ok(count(@"p1") == 2 && count(@"p2") == 2, @"使用与转交物品", F(@"%d %d", count(@"p1"), count(@"p2")));
    [t item:@"p1" args:Obj(@"action", @"stash", @"item", @"绷带", @"count", @1, nil)];
    ok(count(@"p1") == 1 && now().stash.count == 1, @"放进公共物品", JsonString(now().stash));
    NSString *e = Try(^{ [t item:@"p1" args:Obj(@"action", @"give", @"item", @"绷带", @"count", @9, @"to", @"p2", nil)]; });
    ok(e && count(@"p1") + count(@"p2") == 3, @"数量不够时不转交", e);
    ok(!First(LogForDevice(t.session.log, @"p2", 0), ^BOOL(OD *x) { return [x[@"type"] isEqual:@"status"] && [x[@"seatId"] isEqual:@"p1"] && (jget(x[@"set"], @"items") || jget(x[@"set"], @"bag")); }), @"别人的设备收不到背包", nil);

    // 地图：隐藏的敌人不发给玩家
    kp(@"draw_map", Obj(@"title", @"仓库", @"width", @12, @"height", @10, @"rooms", @[Obj(@"name", @"前厅", @"from", @"A1", @"to", @"F5", nil)], @"tokens", @[Obj(@"name", me, @"at", @"B2", nil), Obj(@"name", @"食尸鬼", @"at", @"L10", @"hidden", @YES, nil)], nil));
    ok(jarr(now().board, @"tokens").count >= 2, @"画地图并放棋子", JsonString(jget(now().board, @"tokens")));
    ok(![JsonString(LogForDevice(t.session.log, @"p1", 0)) has:@"食尸鬼"] && Replay(all, LogForDevice(t.session.log, @"p1", 0)).board, @"隐藏的敌人不外传", nil);
    [t stepToken:@"p1" to:@"C3"];
    OD *mine = First(jarr(now().board, @"tokens"), ^BOOL(OD *x) { return [x[@"seatId"] isEqual:@"p1"]; });
    ok(jint(mine, @"x") == 2 && jint(mine, @"y") == 2, @"移动自己的棋子", JsonString(mine ?: @{}));

    // 战斗：登记生命、扣血、玩家只见伤势
    ActionContext *x = [ActionContext new];
    x.state = now; x.system = @"coc7"; x.fromModel = YES; x.rng = CryptoRng;
    e = Try(^{ RunAction(x, @"attack", Obj(@"investigator", @"p1", @"weapon", @"徒手", @"target", @"食尸鬼", nil)); });
    ok([e hasPrefix:@"尚未掷骰。请先用 combat start"], @"模型漏登记敌人时先退回", e);
    kp(@"clock", Obj(@"action", @"start", @"title", @"SECRET", @"size", @3, @"each_round", @1, @"hidden", @YES, nil));
    kp(@"combat", Obj(@"action", @"start", @"npcs", @[Obj(@"name", @"食尸鬼", @"dex", @65, @"hp", @13, @"armor", @1, nil)], nil));
    NSString *said = kp(@"apply_damage", Obj(@"investigator", @"食尸鬼", @"damage", @"4", nil));
    OD *ghoul = First(now().combat[@"order"], ^BOOL(OD *c) { return [c[@"name"] isEqual:@"食尸鬼"]; }), *shown = First(PublicCombat(now().combat, @"p1")[@"order"], ^BOOL(OD *c) { return [c[@"name"] isEqual:@"食尸鬼"]; });
    ok(jint(ghoul, @"hp") == 10 && !jnum(shown, @"hp") && [shown[@"injury"] isEqual:@"轻伤"], @"敌人扣血，玩家只见伤势", said);
    kp(@"combat", Obj(@"action", @"update", @"target", @"食尸鬼", @"add_conditions", @[@"眩晕:1"], nil));
    for (NSUInteger i = 0; i < 6 && jint(now().combat, @"round") < 2; i++) said = kp(@"combat", Obj(@"action", @"next", nil));
    ok(jint(now().clocks[0][@"clock"], @"filled") == 1 && [said has:@"眩晕"], @"跨轮推进进度钟，限时状态到期", said);
    ok(![JsonString(LogForDevice(t.session.log, @"p1", 0)) has:@"SECRET"], @"暗钟不外传", nil);
    kp(@"combat", Obj(@"action", @"end", nil));

    // 坏掉的地图事件跳过，存档仍能打开
    NSArray *broken = [t.session.log arrayByAddingObject:Obj(@"type", @"map", @"mapId", now().activeMap, @"tokens", @[@{}], @"seq", @9999, @"id", @"bad", @"vis", @"kp", nil)];
    e = Try(^{ ok(Replay(all, broken).board != nil && BattleParty(broken, 0).count == BattleParty(t.session.log, 0).count, @"坏掉的地图事件不影响打开", nil); });
    if (e) ok(NO, @"坏掉的地图事件不影响打开", e);
    // 增量计算与从头计算一致
    BattleFeed *feed = [BattleFeed new];
    for (NSUInteger i = 1; i <= t.session.log.count; i++) [feed party:[t.session.log subarrayWithRange:NSMakeRange(0, i)] after:0];
    ok([[feed party:t.session.log after:0] isEqual:BattleParty(t.session.log, 0)], @"逐步计算的玩家地图与从头计算一致", nil);

    // 撤回的地图内容不再告诉 AI 队友
    int before = t.session.state.lastSeq;
    kp(@"move_token", Obj(@"token", @"食尸鬼", @"to", @"D4", @"hidden", @NO, @"force", @YES, nil));
    NSString *(^told)(void) = ^NSString *{ return JsonString(PlayerPrompt(all, t.session.log, @"p2", @"", (Limits){ 32000, 4000 }, @"coc7")); };
    BOOL seen = [told() has:@"食尸鬼 D4"] || [told() has:@"D4"];
    [t.session retractFrom:before + 1];
    ok(seen && ![told() has:@"D4"], @"撤回后队友看不到撤回的地图内容", nil);

    // 牌堆抽完之前不重复
    NSMutableSet *cards = [NSMutableSet new];
    for (int i = 0; i < 54; i++) { kp(@"draw_table", Obj(@"table", @"扑克牌", nil)); [cards addObject:jstr(t.session.log.lastObject, @"text")]; }
    kp(@"draw_table", Obj(@"table", @"扑克牌", nil));
    ok(cards.count == 54 && jbool(t.session.log.lastObject, @"shuffled"), @"牌堆不重复，抽完重洗", F(@"%d", (int)cards.count));

    // 线索墙、投票、安全牌；撤回后仍保留
    [t wall:@"p1" args:Obj(@"action", @"pin", @"kind", @"note", @"title", @"疑点", @"text", @"钟为什么停了", @"x", @100, @"y", @100, nil)];
    ok(now().pins.count == 1, @"贴便签", JsonString(t.session.log.lastObject));
    [t startVote:@"先去哪" options:@[@"码头", @"教堂"]];
    // 能投的只有 p1 一人，投完就公布
    [t cast:@"p1" vote:now().vote[@"voteId"] option:1];
    ok(!now().vote && [jarr(t.session.log.lastObject, @"counts") isEqual:(@[@0, @1])], @"投票到齐后公布", JsonString(t.session.log.lastObject));
    [t safety:@"pause"];
    e = Try(^{ [t advance]; });
    ok([e hasPrefix:@"现在是暂停状态"] && [t.session.log.lastObject[@"by"] isEqual:@"table"], @"暂停后不能推进，不记是谁", e);
    [t safety:@"resume"];
    [t.session retractFrom:1];
    ok(!now().paused && now().pins.count == 1 && !now().board && !now().clocks.count && !now().stash.count, @"撤回剧情，墙上的便签保留", nil);
    [t startTimer:@"涨潮" seconds:90];
    ok(jint(t.timer, @"total") == 90, @"倒计时", nil);

    Store *other = fresh(dir, @"desk2.db");
    [other importBackup:[store exportBackup:@"d"]];
    ok([other table:@"sample-poker"] && [[other game:@"d"][@"tableIds"] isEqual:(@[@"sample-poker"])] && [[other game:@"d"][@"lines"] isEqual:@"虐待动物"] && [[other log:@"d"] isEqual:t.session.log], @"随机表与安全边界随备份保留", nil);
    [t close];
}

static void room(NSString *dir, int port) {
    Services *s = [[Services alloc] initWithStore:fresh(dir, @"guest.db")];
    OD *link = RoomLinkParse(F(@"aicoc://join?host=127.0.0.1&port=%d&code=%@", port, JsonParse(http(@"/state", nil))[@"code"]));
    ok(jint(link, @"port") == port && !RoomLinkParse(@"http://join?host=a&port=1") && !RoomLinkParse(@"aicoc://join?host=a/b&port=1") && !RoomLinkParse(@"aicoc://join?host=a&port=70000"), @"解析房间链接", JsonString(link ?: @{}));
    GuestTable *bad = [[GuestTable alloc] initWithServices:s info:With(link, @"code", @"错误", @"name", @"乙", nil)];
    ok(until(10, ^BOOL { return [bad.guest.status isEqual:@"denied"]; }) && bad.guest.reason.length, @"房间码错误被拒绝", bad.guest.status);
    [bad close];
    GuestTable *t = [[GuestTable alloc] initWithServices:s info:With(link, @"name", @"手机玩家", nil)];
    RoomGuest *g = t.guest;
    ok(until(10, ^BOOL { return [g.status isEqual:@"lobby"]; }) && g.open.count == 1, @"进入大厅", F(@"%@ %@", g.status, g.reason));
    NSString *e = Try(^{ [t roll:@"1D6"]; });
    ok([e has:@"与房主的连接已断开"], @"入座前不能操作", e);
    OD *card = CharacterFrom(SampleSet(@"coc7")[@"characters"][1]);
    [g sit:g.open.lastObject[@"id"] character:card];
    ok(until(10, ^BOOL { return [g.status isEqual:@"playing"]; }) && [[t.view.state seat:t.mine[0]][@"character"][@"name"] isEqual:card[@"name"]], @"带自己的角色入座", g.status);
    ok(jtext([s.store setting:@"lastRoom"], @"token") != nil, @"保存回座凭证", nil);
    __block int drafts = 0;
    // 模拟的模型一瞬间就写完，界面会合并刷新，所以在收到消息时计数
    __weak RoomGuest *w = g;
    void (^refresh)(void) = g.onChanged;
    g.onChanged = ^{ if (w.draft) drafts++; refresh(); };
    [t say:t.mine[0] channel:@"action" text:@"我也跟上去" secret:NO];
    ok(until(10, ^BOOL { return First(t.view.log, ^BOOL(OD *x) { return [jstr(x, @"text") isEqual:@"我也跟上去"]; }) != nil; }), @"发言同步回来", nil);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ Try(^{ http(@"/advance", nil); }); });
    ok(until(20, ^BOOL { return t.gates.count > 0; }), @"轮到自己时收到掷骰请求", JsonString(types(t.view.log)));
    ok(until(30, ^BOOL { for (OD *x in t.gates) [t answer:x[@"id"] ok:[x[@"kind"] isEqual:@"roll"]]; return !t.busy && [jstr(t.view.log.lastObject, @"text") has:@"铁锈"]; }), @"看完房主的一轮叙述", JsonString(types(t.view.log)));
    ok(drafts > 0, @"收到房主正在生成的文字", F(@"%d", drafts));
    [t roll:@"2D6"];
    ok(until(10, ^BOOL { return [jstr(t.view.log.lastObject, @"type") isEqual:@"roll"]; }), @"自由掷骰", JsonString(types(t.view.log)));
    // v7：背包、地图、投票、倒计时与安全牌
    NSString *seat = t.mine[0];
    void (^host)(NSString *, OD *) = ^(NSString *name, OD *a) { http([@"/act/" stringByAppendingString:name], JsonData(a)); };
    [t item:seat args:Obj(@"action", @"stash", @"item", @"开锁工具", nil)];
    ok(until(10, ^BOOL { return t.view.state.stash.count > 0; }), @"放进公共物品并同步", JsonString(t.view.state.stash));
    host(@"draw_map", Obj(@"title", @"码头", @"width", @12, @"height", @10, @"fog", @"off", @"tokens", @[Obj(@"name", card[@"name"], @"at", @"B2", nil), Obj(@"name", @"HIDDEN", @"at", @"L10", @"hidden", @YES, nil)], nil));
    ok(until(10, ^BOOL { return t.view.state.board != nil; }) && ![JsonString(t.view.log) has:@"HIDDEN"], @"收到地图，看不到隐藏的敌人", nil);
    [t stepToken:seat to:@"C3"];
    ok(until(10, ^BOOL { return First(jarr(t.view.state.board, @"tokens"), ^BOOL(OD *x) { return [x[@"seatId"] isEqual:seat] && jint(x, @"x") == 2; }) != nil; }), @"移动棋子并同步", JsonString(jget(t.view.state.board, @"tokens") ?: @[]));
    [t point:@"D4"];
    ok(until(10, ^BOOL { return [jstr(t.pointed, @"at") isEqual:@"D4"]; }), @"在地图上指一下", nil);
    [t wall:seat args:Obj(@"action", @"pin", @"kind", @"note", @"title", @"疑点", @"text", @"钟", @"x", @100, @"y", @100, nil)];
    ok(until(10, ^BOOL { return t.view.state.pins.count == 1; }), @"线索墙同步", nil);
    host(@"start_vote", Obj(@"title", @"先去哪", @"options", @[@"码头", @"教堂"], nil));
    ok(until(10, ^BOOL { return t.view.state.vote && t.ballots; }) && jint(t.ballots, @"total") == 2, @"收到投票", JsonString(t.ballots ?: @{}));
    [t cast:seat vote:t.view.state.vote[@"voteId"] option:0];
    ok(until(10, ^BOOL { return jint(t.ballots, @"count") == 1; }), @"只显示已投人数", nil);
    host(@"cast", Obj(@"seat", @"p1", @"option", @0, nil));
    ok(until(10, ^BOOL { return !t.view.state.vote; }), @"到齐后公布结果", nil);
    host(@"start_timer", Obj(@"title", @"涨潮", @"seconds", @60, nil));
    ok(until(10, ^BOOL { return jint(t.timer, @"total") == 60; }), @"倒计时同步", nil);
    [t safety:@"pause"];
    ok(until(10, ^BOOL { return t.view.state.paused; }) && [Where(t.view.log, ^BOOL(OD *x) { return [x[@"type"] isEqual:@"safety"]; }).lastObject[@"by"] isEqual:@"table"], @"安全牌同步，不写是谁", nil);
    [t safety:@"resume"];
    until(10, ^BOOL { return !t.view.state.paused; });
    NSUInteger n = t.view.log.count;
    http(@"/close", nil);
    ok(until(10, ^BOOL { return t.offline || [g.status isEqual:@"denied"]; }), @"房主关房后显示掉线", g.status);
    http(@"/open", nil);
    ok(until(25, ^BOOL { return [g.status isEqual:@"playing"]; }) && t.view.log.count >= n, @"自动重连并回到座位", F(@"%@ %@", g.status, g.reason));
    NSArray *seqs = Each(g.log, ^id(OD *x) { return x[@"seq"]; });
    ok([NSSet setWithArray:Each(g.log, ^id(OD *x) { return x[@"id"]; })].count == seqs.count, @"重连后没有重复事件", nil);
    [t close];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = @(argv[1]), *only = argc > 4 ? @(argv[4]) : @"";
        control = argc > 2 ? atoi(argv[2]) : 38990;
        int port = argc > 3 ? atoi(argv[3]) : ROOM_PORT;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            NSDictionary *parts = @{ @"1 存储": ^{ storage(dir); backups(dir); }, @"2 AI 辅助": ^{ ai(); }, @"3 主持": ^{ play(dir, argc > 5 ? @(argv[5]) : @"coc7"); }, @"4 联机": ^{ room(dir, port); }, @"5 桌面": ^{ desk(dir); } };
            for (NSString *k in [parts.allKeys sortedArrayUsingSelector:@selector(compare:)]) if (!only.length || [k hasPrefix:only]) @autoreleasepool {
                printf("== %s\n", k.UTF8String);
                CFAbsoluteTime at = CFAbsoluteTimeGetCurrent();
                NSString *e = Try(parts[k]);
                if (e) ok(NO, k, e);
                printf("   %.1f 秒\n", CFAbsoluteTimeGetCurrent() - at);
            }
            printf("通过 %d，失败 %d\n", passed, failed);
            exit(failed || !passed ? 1 : 0);
        });
        dispatch_main();
    }
}
