// 存储、备份、会话、模型接口与联机的实机测试。电脑一侧由 windows/AiCoc.LanHost 提供房间和模拟的模型接口，
// 经 ssh -R 转发到手机本机的端口。用法：AICOC_DATA=数据目录 live 工作目录 [控制端口 房间端口]
#import "Ai.h"
#import "AutoBackup.h"
#import "Coc.h"
#import "Events.h"
#import "Files.h"
#import "Llm.h"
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
        ok(t.view.log.count == Where(t.session.log, ^BOOL(OD *x) { return CanSee(x[@"vis"], @"p1"); }).count, @"玩家只看到可见内容", F(@"%d", (int)t.view.log.count));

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
    NSUInteger n = t.view.log.count;
    http(@"/close", nil);
    ok(until(10, ^BOOL { return t.offline || [g.status isEqual:@"denied"]; }), @"房主关房后显示掉线", g.status);
    http(@"/open", nil);
    ok(until(25, ^BOOL { return [g.status isEqual:@"playing"]; }) && t.view.log.count >= n, @"自动重连并回到座位", F(@"%@ %@", g.status, g.reason));
    NSArray *seqs = Each(g.log, ^id(OD *x) { return x[@"seq"]; });
    ok([NSSet setWithArray:seqs].count == seqs.count, @"重连后没有重复事件", nil);
    [t close];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = @(argv[1]), *only = argc > 4 ? @(argv[4]) : @"";
        control = argc > 2 ? atoi(argv[2]) : 38990;
        int port = argc > 3 ? atoi(argv[3]) : ROOM_PORT;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            NSDictionary *parts = @{ @"1 存储": ^{ storage(dir); backups(dir); }, @"2 AI 辅助": ^{ ai(); }, @"3 主持": ^{ play(dir, argc > 5 ? @(argv[5]) : @"coc7"); }, @"4 联机": ^{ room(dir, port); } };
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
