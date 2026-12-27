// 首页、新开一局、加入房间、载入示例
#import "Play.h"
#import "Coc.h"
#import "Events.h"
#import "Rpg.h"
#import "RuleBook.h"

#define IS(s, x) [(s) isEqual:@x]

static NSString *when(id ms) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"M月d日 HH:mm";
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:[ms doubleValue] / 1000]];
}
static void openGame(NSString *game, Page *from, BOOL replace) {
    __block HostTable *t;
    Work(@"正在打开…", NO, ^(Job *j) { t = [[HostTable alloc] initWithServices:Shared game:game]; }, ^{ if (replace) [from replace:PlayPage(t)]; else [from push:PlayPage(t)]; });
}

// ---------- 新开一局 ----------

@interface NewGame : Page
@end
@implementation NewGame {
    NSString *_system, *_name, *_module, *_house, *_model;
    BOOL _aiKp;
    NSMutableArray *_slots, *_books;
    OD *_extra;
    int _next;
}
- (id)init {
    if (!(self = [super initWithTitle:@"新开一局"])) return nil;
    _system = LastSystem();
    _name = _module = _house = _model = @"";
    _aiKp = YES;
    _books = [NSMutableArray new];
    _slots = [NSMutableArray new];
    _extra = [OD new];
    [self addSlot:NO];
    self.stored = YES;
    return self;
}
- (void)addSlot:(BOOL)ai { [_slots addObject:Obj(@"n", @(++_next), @"ai", Bool(ai), @"name", ai ? @"" : @"我", @"card", @"", nil)]; }
- (void)choose:(NSString *)title of:(NSArray *)books {
    if (!books.count) return;
    [self head:title];
    for (OD *b in books) [self check:b[@"title"] on:[_books containsObject:b[@"id"]] change:^(BOOL on) { if (on) [_books addObject:b[@"id"]]; else [_books removeObject:b[@"id"]]; }];
}
- (void)build {
    __weak NewGame *me = self;
    NSString *pc = SystemPc(_system);
    BOOL custom = IS(_system, "custom");
    NSArray *cards = [self cards], *books = Where(DB.books, ^BOOL(OD *b) { NSString *s = jtext(b, @"system"); return !s || [s isEqual:_system]; }), *profiles = DB.profiles;
    NSArray *(^role)(NSString *) = ^(NSString *r) { return Where(books, ^BOOL(OD *b) { return [b[@"role"] isEqual:r]; }); };

    [self head:@"规则"];
    [self segments:SystemOptions(AllSystems()) value:_system change:^(NSString *v) {
        _system = v;
        SetLastSystem(v);
        for (OD *s in _slots) s[@"card"] = @"";
        _module = @"";
        [_books removeAllObjects];
    }];
    if (custom) [self foot:@"通用规则可以玩任何掷骰方式。选用一本规则书，或在下面“给 AI 的额外要求”里写明：检定用什么骰子、怎样算成功、受伤和恢复怎么处理。"];
    NSArray *rules = role(@"rules");
    [self choose:@"规则书" of:rules];
    if (!rules.count) [self foot:@"可以在“资料库 → 规则书”导入自己的规则书，再到这里选用。"];
    else if (!custom) [self foot:@"规则书在这里作为补充，例如新的法术或房规。内置规则的掷骰计算不变；想完全按自己的书玩，请选“通用规则”。"];

    [self head:@"你的身份"];
    [self segments:@[@[@"ai", F(@"我当%@", pc)], @[@"me", @"我当 KP"]] value:_aiKp ? @"ai" : @"me" change:^(NSString *v) {
        _aiKp = IS(v, "ai");
        if (!_aiKp) for (OD *s in _slots) { s[@"ai"] = @YES; s[@"name"] = @""; }
        else if (!First(_slots, ^BOOL(OD *s) { return !jbool(s, @"ai"); })) { _slots[0][@"ai"] = @NO; _slots[0][@"name"] = @"我"; }
    }];

    NSArray *options = [@[@[@"", @"请选择"]] arrayByAddingObjectsFromArray:Each(cards, ^id(OD *c) { NSString *job = jstr(c, @"occupation"); return @[c[@"id"], job.length ? F(@"%@（%@）", c[@"name"], job) : c[@"name"]]; })];
    if (!cards.count) {
        [self head:pc];
        [self link:F(@"还没有%@的角色卡", SystemShort(_system)) sub:@"点这里去准备一张" tap:^{ SelectTab(1); }];
    }
    for (OD *s in [_slots copy]) {
        [self head:F(@"%@ %d", pc, (int)[_slots indexOfObject:s] + 1)];
        [self segments:@[@[@"me", @"本机玩家"], @[@"ai", @"AI"]] value:jbool(s, @"ai") ? @"ai" : @"me" change:^(NSString *v) { s[@"ai"] = Bool(IS(v, "ai")); }];
        [self pick:@"角色卡" options:options value:s[@"card"] change:^(NSString *v) { s[@"card"] = v; }];
        if (!jbool(s, @"ai")) [self field:@"玩家称呼" value:s[@"name"] hint:@"玩家" max:40 change:^(NSString *v) { s[@"name"] = v; }];
        if (_slots.count > 1) [self button:@"移除这个座位" style:0 tap:^{ [_slots removeObject:s]; [me refresh]; }];
    }
    [self head:nil];
    if (_slots.count < 8) [self button:F(@"再添加一名%@", pc) style:0 tap:^{ [me addSlot:YES]; [me refresh]; }];
    [self foot:@"多名本机玩家可以轮流使用这台手机。局域网开房由 Windows 端负责，手机可以加入。"];

    [self head:@"故事"];
    [self pick:@"模组" options:[@[@[@"", _aiKp ? @"无，由 AI 即兴创作" : @"无"]] arrayByAddingObjectsFromArray:Each(role(@"module"), ^id(OD *b) { return @[b[@"id"], b[@"title"]]; })] value:_module change:^(NSString *v) { _module = v; }];
    [self field:@"存档名称" value:_name hint:@"留空则用模组名" max:60 change:^(NSString *v) { _name = v; }];
    if (profiles.count > 1) [self pick:@"本局模型" options:[@[@[@"", @"按设置"]] arrayByAddingObjectsFromArray:Each(profiles, ^id(OD *p) { return @[p[@"id"], p[@"name"]]; })] value:_model change:^(NSString *v) { _model = v; }];
    [self area:@"给 AI 的额外要求" value:_house hint:custom ? @"例如：检定掷 2D6 加属性，10 以上完全成功，7–9 有代价地成功，6 以下失败。" : @"例如：节奏慢一点；多描写气味；不要出现枪战。" max:4000 change:^(NSString *v) { _house = v; }];
    [self choose:@"故事书" of:role(@"story")];
    SetupRows(self, _extra);

    [self head:nil];
    [self button:@"开始" style:1 tap:^{ [me start:cards books:books]; }];
}
- (NSArray *)cards { return Where(DB.characters, ^BOOL(OD *c) { return [SystemOf(c) isEqual:_system]; }); }
- (void)start:(NSArray *)cards books:(NSArray *)books {
    [self.view endEditing:YES];
    NSMutableArray *seats = [@[SeatFrom(Obj(@"id", KP, @"name", @"KP", @"control", _aiKp ? @"ai" : @"local", nil))] mutableCopy];
    NSMutableSet *names = [NSMutableSet new];
    for (OD *s in _slots) {
        OD *c = First(cards, ^BOOL(OD *x) { return [x[@"id"] isEqual:s[@"card"]]; });
        if (!c) Fail(@"请给每名%@选择角色卡", SystemPc(_system));
        [names addObject:c[@"name"]];
        BOOL ai = jbool(s, @"ai");
        NSString *who = [s[@"name"] trimmed];
        [seats addObject:SeatFrom(Obj(@"id", F(@"p%@", s[@"n"]), @"name", ai ? @"AI" : who.length ? who : @"玩家", @"control", ai ? @"ai" : @"local", @"character", c, nil))];
    }
    if (names.count != _slots.count) Fail(@"%@不能重名，请先改名或换一张卡", SystemPc(_system));
    OD *module = First(books, ^BOOL(OD *b) { return [b[@"id"] isEqual:_module]; });
    long long now = NowMs();
    NSString *(^filled)(NSString *) = ^NSString *(NSString *k) { return jstr(_extra, k).blank ? nil : jstr(_extra, k).trimmed; };
    NSArray *tables = jstrs(_extra, @"tableIds");
    OD *models = With(jmap(_extra, @"models"), @"kp", _model.length ? _model : nil, nil);
    OD *g = Obj(@"id", NewId(), @"title", _name.trimmed.length ? _name.trimmed : module ? module[@"title"] : @"未命名的故事", @"seats", seats, @"moduleId", _module.length ? _module : nil, @"bookIds", [_books copy],
        @"models", models, @"tableIds", tables.count ? tables : nil, @"lines", filled(@"lines"), @"veils", filled(@"veils"), @"house", _house, @"createdAt", @(now), @"updatedAt", @(now), @"system", IS(_system, "coc7") ? nil : _system, nil);
    [DB saveGame:g updated:now];
    openGame(g[@"id"], self, YES);
}
@end

// ---------- 加入房间 ----------

@interface JoinRoom : Page
@end
@implementation JoinRoom {
    GuestTable *_table;
    NSString *_addr, *_code, *_name, *_card;
    OD *_last;
}
- (id)initWithLink:(NSDictionary *)link {
    if (!(self = [super initWithTitle:@"加入房间"])) return nil;
    id last = [DB setting:@"lastRoom"];
    _last = [last isKindOfClass:[NSDictionary class]] ? last : nil;
    OD *from = link ? Copy(link) : _last;
    _addr = from ? F(@"%@:%d", jstr(from, @"host"), jint(from, @"port")) : @"";
    _code = jstr(from, @"code");
    _name = jstr(_last, @"name");
    _card = @"";
    return self;
}
- (void)closed { [_table close]; _table = nil; }
- (void)disconnect {
    [_table close];
    _table = nil;
    self.title = @"加入房间";
    [self refresh];
}
- (void)join {
    [self.view endEditing:YES];
    NSArray *m = [AddressText(_addr) fullGroups:@"(?:ws://)?([A-Za-z0-9_.-]+)(?::([0-9]{1,5}))?/?"];
    int port = [m[2] length] ? [m[2] intValue] : ROOM_PORT;
    if (!m || port < 1 || port > 65535) Fail(@"房间地址的格式类似 192.168.1.5:%d", ROOM_PORT);
    if (_name.blank || _code.blank) Fail(@"请填写称呼和房间码");
    OD *info = Obj(@"host", m[1], @"port", @(port), @"code", AddressText(_code), @"name", _name.trimmed, nil);
    // 同一个房间沿用上次的身份，直接回到原座位
    if (jtext(_last, @"token") && [_last[@"host"] isEqual:info[@"host"]] && jint(_last, @"port") == port && [_last[@"code"] isEqual:info[@"code"]]) info[@"token"] = _last[@"token"];
    GuestTable *t = _table = [[GuestTable alloc] initWithServices:Shared info:info];
    __weak JoinRoom *me = self;
    __weak GuestTable *w = t;
    t.onNotice = ^(NSString *s) { Say(s); };
    t.onChanged = ^{ [me changed:w]; };
    [self refresh];
}
- (void)changed:(GuestTable *)t {
    if (!t || _table != t) return;
    if (IS(t.guest.status, "playing")) {
        // 连接交给跑团页，本页不再管理
        _table = nil;
        t.onChanged = nil;
        [self replace:PlayPage(t)];
        return;
    }
    if (t.title.length) self.title = t.title;
    [self refresh];
}
- (void)build {
    __weak JoinRoom *me = self;
    RoomGuest *g = _table.guest;
    NSString *status = g.status;
    if (!g) {
        [self head:nil];
        [self field:@"房间地址" value:_addr hint:F(@"192.168.1.5:%d", ROOM_PORT) max:200 change:^(NSString *s) { _addr = s; }];
        [self field:@"房间码" value:_code hint:@"房主屏幕上的数字" max:20 change:^(NSString *s) { _code = s; }];
        [self field:@"你的称呼" value:_name hint:@"必填" max:40 change:^(NSString *s) { _name = s; }];
        [self foot:@"地址和房间码显示在房主的电脑屏幕上。需要与房主在同一个 WiFi 或 Tailscale 网络里。"];
        [self head:nil];
        [self button:@"加入" style:1 tap:^{ [me join]; }];
        return;
    }
    if (IS(status, "denied")) {
        [self empty:g.reason];
        [self button:@"返回" style:1 tap:^{ [me disconnect]; }];
        return;
    }
    if (!IS(status, "lobby")) {
        UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:DarkTheme() ? UIActivityIndicatorViewStyleWhiteLarge : UIActivityIndicatorViewStyleGray];
        spin.center = CGPointMake(150, 40);
        [spin startAnimating];
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 300, 60)];
        [box addSubview:spin];
        [self view:box height:60 plain:YES];
        [self empty:IS(status, "waiting") ? @"已连接，等待房主同意…" : IS(status, "offline") ? @"连不上房主，正在重试。请确认地址正确、在同一网络，且房主电脑的防火墙允许本软件。" : @"正在连接…"];
        [self button:@"取消" style:1 tap:^{ [me disconnect]; }];
        return;
    }
    NSString *system = _table.system;
    NSArray *open = g.open, *cards = Where(DB.characters, ^BOOL(OD *c) { return [SystemOf(c) isEqual:system]; });
    [self head:@"选择座位"];
    [self value:@"规则" value:SystemShort(system) tap:nil];
    if (!open.count) [self foot:@"没有空座位了，请让房主添加或释放一个。"];
    if (First(open, ^BOOL(OD *s) { return !jget(s, @"character"); })) {
        if (!cards.count) [self foot:F(@"你还没有%@的角色卡，请先到“角色卡”页准备一张。", SystemShort(system))];
        else [self pick:@"自带的角色卡" options:[@[@[@"", @"请选择"]] arrayByAddingObjectsFromArray:Each(cards, ^id(OD *c) { return @[c[@"id"], c[@"name"]]; })] value:_card change:^(NSString *v) { _card = v; }];
    }
    [self head:nil];
    for (OD *s in open) {
        OD *own = jget(s, @"character");
        [self link:jtext(own, @"name") ?: jstr(s, @"name") sub:own ? F(@"%@　点这里坐下", jstr(own, @"occupation")) : @"自带角色卡，点这里坐下" tap:^{
            OD *c = own ? nil : First(cards, ^BOOL(OD *x) { return [x[@"id"] isEqual:_card]; });
            if (!own && !c) Fail(@"请先选择自带的角色卡");
            [g sit:s[@"id"] character:c];
        }];
    }
    [self head:nil];
    [self buttons:@[@[@"只旁观", @0, ^{ [g spectate]; }], @[@"离开", @0, ^{ [me disconnect]; }]]];
    [self foot:@"旁观时只能看到公开内容，不占座位。"];
}
@end
UIViewController *JoinPage(NSDictionary *link) { return [[JoinRoom alloc] initWithLink:link]; }

// ---------- 首页 ----------

@interface Home : Page
@end
@implementation Home
- (void)build {
    __weak Home *me = self;
    NSArray *games = DB.games;
    [self buttons:@[@[@"新开一局", @1, ^{ [me push:[NewGame new]]; }], @[@"加入房间", @0, ^{ [me push:JoinPage(nil)]; }]]];
    if (!DB.profiles.count) {
        [self head:nil];
        [self link:@"还没有配置 LLM 接口" sub:@"AI 暂时不能参与，点这里去设置" tap:^{ SelectTab(3); }];
    }
    if (!games.count) {
        [self head:nil];
        if (DB.characters.count) [self empty:@"还没有存档。角色卡已经有了，可以新开一局。"];
        else {
            [self empty:@"还没有存档。准备好角色卡，就可以新开一局。"];
            [self button:@"载入示例模组和角色" style:0 tap:^{ [me push:SamplesPage()]; }];
        }
        return;
    }
    [self head:@"存档"];
    for (OD *g in games) {
        OD *kp = First(g[@"seats"], ^BOOL(OD *s) { return [s[@"id"] isEqual:KP]; });
        NSString *who = Join(Each(g[@"seats"], ^id(OD *s) { return jget(s, @"character") ? SeatName(s) : nil; }), @"、"), *title = g[@"title"], *key = g[@"id"];
        void (^erase)(void) = ^{ Confirm(F(@"删除存档“%@”？", title), @"这一局的全部记录会被删除，无法恢复。", @"删除", YES, ^{ [DB deleteGame:key]; }); };
        Row *r = [self link:title sub:F(@"%@ · %@ · %@\n%@", SystemShort(jtext(g, @"system") ?: @"coc7"), IS(kp[@"control"], "ai") ? @"AI 主持" : @"我主持", who.length ? who : @"等待玩家", when(g[@"updatedAt"])) tap:^{ openGame(key, me, NO); }];
        r.remove = erase;
        r.more = ^{
            Menu(title, @[@[@"删除存档", erase], @[@"改名", ^{
                Prompt(@"修改存档名称", nil, title, @"保存", ^(NSString *s) {
                    if (s.blank) Fail(@"名称不能为空");
                    OD *now = [DB game:key];
                    [DB saveGame:With(now, @"title", Cut(s.trimmed, 60), nil) updated:jnum(now, @"updatedAt").longLongValue];
                });
            }], @[@"导出这一局", ^{
                __block NSData *d;
                Work(@"正在打包…", NO, ^(Job *j) { d = [DB exportBackup:key]; }, ^{ ExportFile([title stringByAppendingString:@".zip"], d); });
            }]], 0);
        };
    }
    [self foot:@"点蓝色箭头可以改名、导出或删除。"];
}
@end
UIViewController *HomePage(void) { Home *h = [[Home alloc] initWithTitle:@"跑团"]; h.stored = YES; return h; }

// ---------- 示例 ----------

@interface Samples : Page
@end
@implementation Samples
- (void)build {
    __weak Samples *me = self;
    NSDictionary *about = @{ @"coc7": @"《雾钟》：1925 年的海岛与一口不该停下的钟。", @"dnd5e": @"《磨坊下的灯》：1 级冒险，小镇磨坊底下有什么醒了。", @"cpred": @"《静默频道》：天亮之前，让一家电台重新开口。",
        @"custom": @"《灯火轻规则》：一本两页长的规则书，演示怎样用自己的规则。" };
    for (NSString *s in AllSystems()) {
        [self head:SystemLabel(s)];
        [self text:about[s]];
        [self button:[F(@"载入 %@ 示例", SystemShort(s)) replace:@"(?<=[一-龥]) (?=[一-龥])" with:@""] style:0 tap:^{
            Work(@"正在载入…", NO, ^(Job *j) { [DB installSamples:s]; }, ^{
                SetLastSystem(s);
                Say(IS(s, "custom") ? @"已载入示例规则书，开局时选“通用规则”即可使用" : @"已载入一份短模组和两张示例卡");
                [me.navigationController popViewControllerAnimated:YES];
            });
        }];
    }
    [self foot:@"前三份各有一个短模组和两张角色卡，载入后可以直接开局；最后一份是规则书。"];
}
@end
UIViewController *SamplesPage(void) { return [[Samples alloc] initWithTitle:@"载入示例"]; }
