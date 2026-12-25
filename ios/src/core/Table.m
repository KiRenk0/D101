#import "Table.h"
#import "Coc.h"
#import "Llm.h"

#define IS(s, x) [(s) isEqual:@x]

@implementation Services {
    OD *_prefs;
}
- (id)initWithStore:(Store *)store {
    if (!(self = [super init])) return nil;
    _store = store;
    _prefs = Obj(@"theme", @"archive", @"mode", @"auto", @"scale", @1, @"manualRoll", @YES, @"autoMates", @YES, @"models", [OD new], @"uiFont", @"", @"textFont", @"", nil);
    id saved = [store setting:@"prefs"];
    if ([saved isKindOfClass:[NSDictionary class]]) [_prefs addEntriesFromDictionary:saved];
    return self;
}
- (OD *)prefs { @synchronized (self) { return _prefs; } }
- (void)setPrefs:(OD *)p {
    @synchronized (self) { _prefs = Copy(p); }
    [_store setSetting:@"prefs" value:p];
}
- (OD *)profileFor:(NSString *)role game:(NSDictionary *)game {
    OD *all = jmap(self.prefs, @"models"), *own = jmap(game, @"models");
    NSString *chosen = jtext(own, role) ?: jtext(all, role) ?: jtext(own, @"kp") ?: jtext(all, @"kp");
    OD *p = chosen ? [_store profile:chosen] : nil;
    if (!p) p = First(_store.profiles, ^BOOL(id x) { return YES; });
    if (!p) Fail(@"还没有配置模型。请先到“设置”里添加一个 LLM 接口");
    return p;
}
- (OD *)chat:(NSString *)role request:(NSDictionary *)r game:(NSDictionary *)game job:(Job *)job onText:(void (^)(NSString *))onText {
    OD *p = [self profileFor:role game:game];
    return LlmChat(p, SecretGet(SecretId(p)), r, job, onText ?: ^(NSString *t) {});
}
@end

@implementation TableView
@end

// ---------- 公共部分 ----------

@implementation Table {
    TableView *_view;
    BOOL _pending;
}
@dynamic title, system, defaultCheck, mine, gates, busy, unsent;

- (BOOL)offline { return NO; }
- (BOOL)isKp { return [self.mine containsObject:KP]; }
- (NSString *)settleKey { NSArray *log = self.view.log; return log.count ? jtext(log[0], @"id") : nil; }
- (TableView *)makeView { return nil; }
- (TableView *)view { @synchronized (self) { return _view ?: (_view = [self makeView]); } }
- (void)bump:(BOOL)logChanged {
    @synchronized (self) {
        if (logChanged) _view = nil;
        if (_pending) return;
        _pending = YES;
    }
    // 流式文字变化很快，合并后再刷新界面
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        @synchronized (self) { _pending = NO; }
        if (_onChanged) _onChanged();
    });
}
- (void)notice:(NSString *)text { dispatch_async(dispatch_get_main_queue(), ^{ if (_onNotice) _onNotice(text); }); }

- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret {}
- (void)check:(NSString *)seatId skill:(NSString *)skill extra:(NSDictionary *)extra {}
- (void)roll:(NSString *)expr {}
- (void)push:(NSString *)checkId how:(NSString *)how {}
- (void)advance {}
- (void)answer:(NSString *)gateId ok:(BOOL)ok {}
- (void)close {}
@end

// ---------- 本机主持 ----------

@implementation HostTable {
    Services *_s;
    NSCondition *_gate;
    NSMutableArray *_waiting;
    NSMutableDictionary *_answers;
    OD *_limits;
    BOOL _working, _closed;
    NSThread *_worker;
}

- (id)initWithServices:(Services *)s game:(NSString *)gameId {
    if (!(self = [super init])) return nil;
    Store *store = s.store;
    OD *game = [store game:gameId];
    if (!game) Fail(@"找不到这个存档");
    _s = s;
    _game = game;
    _gate = [NSCondition new];
    _waiting = [NSMutableArray new];
    _answers = [NSMutableDictionary new];
    _library = [[Library alloc] initWithModule:jtext(game, @"moduleId") ? [store book:game[@"moduleId"]] : nil books:Each(game[@"bookIds"], ^id(NSString *b) { return [store book:b]; })];
    _session = [[Session alloc] initWithSeats:game[@"seats"] log:[store log:gameId] library:_library house:jstr(game, @"house") system:self.system];
    __weak HostTable *me = self;
    _session.append = ^(NSArray *items, NSString *by) { return [store append:gameId events:items by:by]; };
    _session.chat = ^(NSString *role, NSDictionary *r, Job *job, void (^onText)(NSString *)) { return [s chat:role request:r game:game job:job onText:onText]; };
    _session.limits = ^(NSString *role) { return [me limitsFor:role]; };
    _session.onChanged = ^{ [me bump:YES]; };
    _session.onDraft = ^(OD *d) {
        me.draft = d;
        [me bump:NO];
    };
    _session.gates = self;
    return self;
}
- (Limits)limitsFor:(NSString *)role {
    NSArray *l;
    @synchronized (self) { l = _limits[role]; }
    return l ? (Limits){ [l[0] intValue], [l[1] intValue] } : (Limits){ 32000, 4000 };
}

- (NSString *)unsentKey { return F(@"unsent:%@", _game[@"id"]); }
- (OD *)unsent { id x = [_s.store setting:self.unsentKey]; return jtext(x, @"text") ? x : nil; }
- (void)setUnsent:(OD *)x { if (x) [_s.store setSetting:self.unsentKey value:x]; else [_s.store removeSetting:self.unsentKey]; }
- (NSString *)title { return jstr(_game, @"title"); }
- (NSString *)system { return jtext(_game, @"system") ?: @"coc7"; }
- (OD *)defaultCheck {
    OD *c = IS(self.system, "custom") ? _library.check : nil;
    return c ? Obj(@"dice", c[@"dice"], @"low", Bool(jbool(c, @"low")), nil) : nil;
}
- (BOOL)busy { @synchronized (self) { if (_working) return YES; } return _session.busy; }
- (NSArray *)mine { return Each(_session.state.seats, ^id(OD *s) { return IS(s[@"control"], "local") ? s[@"id"] : nil; }); }
- (TableView *)makeView {
    TableView *v = [TableView new];
    NSArray *log = _session.log, *mine = self.mine;
    if ([mine containsObject:KP]) {
        v.log = log;
        v.state = _session.state;
        return v;
    }
    // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层
    NSMutableSet *seen = [NSMutableSet new];
    for (NSString *seat in mine.count ? mine : @[@"-"]) for (OD *e in VisibleLog(log, seat)) [seen addObject:e[@"seq"]];
    v.log = Where(log, ^BOOL(OD *e) { return [seen containsObject:e[@"seq"]]; });
    v.state = Replay(_game[@"seats"], v.log);
    return v;
}

// ---------- 掷骰等待 ----------

- (NSArray *)gates { [_gate lock]; NSArray *a = [_waiting copy]; [_gate unlock]; return a; }
- (BOOL)wait:(NSDictionary *)seat kind:(NSString *)kind text:(NSString *)text cost:(NSNumber *)cost {
    if (!IS(seat[@"control"], "local") || !jbool(_s.prefs, @"manualRoll")) return IS(kind, "roll");
    OD *g = Obj(@"id", NewId(), @"seatId", seat[@"id"], @"kind", kind, @"text", text, @"cost", cost, nil);
    // 只有 AI 回合里的等待才随“停止”结束；玩家自己发起的检定不受影响
    Job *job = _worker == [NSThread currentThread] ? _session.running : nil;
    [_gate lock];
    [_waiting addObject:g];
    [_gate unlock];
    [self bump:NO];
    NSNumber *answer;
    [_gate lock];
    while (!(answer = _answers[g[@"id"]]) && !_closed && !job.stopped) [_gate waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
    [_answers removeObjectForKey:g[@"id"]];
    [_waiting removeObject:g];
    [_gate unlock];
    [self bump:NO];
    if (!answer) LlmFail(@"aborted", @"已停止生成");
    return answer.boolValue;
}
- (void)confirmRoll:(NSDictionary *)seat what:(NSString *)what { [self wait:seat kind:@"roll" text:what cost:nil]; }
- (BOOL)offerLuck:(NSDictionary *)seat result:(NSDictionary *)r cost:(int)cost {
    return [self wait:seat kind:@"luck" text:F(@"掷出 %d，差 %d 点", jint(r[@"roll"], @"value"), cost) cost:@(cost)];
}
- (void)answer:(NSString *)gateId ok:(BOOL)ok {
    [_gate lock];
    if (First(_waiting, ^BOOL(OD *g) { return [g[@"id"] isEqual:gateId]; })) _answers[gateId] = @(ok);
    [_gate broadcast];
    [_gate unlock];
}

// ---------- 操作 ----------

- (BOOL)aiKp { return IS([_session.state seat:KP][@"control"], "ai"); }
/// 只有一名真人玩家时，发言后自动推进；多人则由大家说完再点“KP 继续”
- (BOOL)autoRun { return self.aiKp && !self.busy && Where(_session.state.investigators, ^BOOL(OD *s) { return !IS(s[@"control"], "ai"); }).count == 1; }

/// 占用整桌直到完成，期间其他人不能推进
- (void)work:(void (^)(void))run {
    @synchronized (self) {
        if (_working || _session.busy) Fail(@"上一轮还在进行中");
        _working = YES;
        _worker = [NSThread currentThread];
    }
    [self bump:NO];
    @try {
        OD *limits = [OD new];
        for (NSString *role in @[@"kp", @"player", @"summary"]) {
            OD *p = [_s profileFor:role game:_game];
            int context = jint(p, @"contextTokens");
            limits[role] = @[@(context), @(MIN(jint(p, @"maxTokens"), context / 3))];
        }
        @synchronized (self) { _limits = limits; }
        run();
    } @finally {
        @synchronized (self) {
            _working = NO;
            _worker = nil;
        }
        [self bump:NO];
    }
}

/// AI KP 推进：先让 AI 队友行动，再由 KP 回应
- (void)run:(BOOL)ooc {
    [self work:^{
        NSArray *messages = Where(_session.state.events, ^BOOL(OD *e) { return IS(e[@"type"], "message"); });
        int lastKp = 0;
        for (OD *e in messages) if ([e[@"by"] isEqual:KP]) lastKp = jint(e, @"seq");
        NSMutableSet *spoke = [NSMutableSet new];
        for (OD *e in messages) if (jint(e, @"seq") > lastKp) [spoke addObject:e[@"by"]];
        if (!ooc && lastKp > 0 && spoke.count && jbool(_s.prefs, @"autoMates")) for (OD *m in self.mates) if (![spoke containsObject:m[@"id"]]) [_session playerTurn:m[@"id"]];
        if ([_session kpTurn:ooc ? @"请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : nil]) [self notice:@"这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"];
    }];
}
- (NSArray *)mates {
    GameState *st = _session.state;
    return Where(st.investigators, ^BOOL(OD *s) { OD *x = st.status[s[@"id"]]; return IS(s[@"control"], "ai") && IS(x[@"life"], "ok") && !IS(x[@"sanity"], "permanent"); });
}
- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret {
    [_session say:seatId channel:channel text:text secret:secret];
    if (self.autoRun) [self run:IS(channel, "ooc")];
}
- (void)advance {
    if (self.aiKp) [self run:NO];
    else [self work:^{ for (OD *m in self.mates) [_session playerTurn:m[@"id"]]; }];
}
- (void)mateTurn:(NSString *)seatId { [self work:^{ [_session playerTurn:seatId]; }]; }
- (void)ask:(NSString *)question { [self work:^{ [_session ask:question]; }]; }
- (void)stop {
    [_session stop];
    [_gate lock];
    [_gate broadcast];
    [_gate unlock];
}
- (void)regenerate {
    if (self.busy) Fail(@"上一轮还在进行中");
    NSArray *events = _session.state.events;
    int last = 0;
    for (OD *e in events) if (![e[@"by"] isEqual:KP]) last = jint(e, @"seq");
    OD *first = First(events, ^BOOL(OD *e) { return jint(e, @"seq") > last && !IS(e[@"type"], "seat"); });
    if (first) [_session retractFrom:jint(first, @"seq")];
    [self work:^{ [_session kpTurn:nil]; }];
}
- (void)check:(NSString *)seatId skill:(NSString *)skill extra:(NSDictionary *)x {
    BOOL coc = IS(self.system, "coc7");
    OD *args = Obj(coc ? @"investigator" : @"character", seatId, coc ? @"skill" : @"name", skill, @"reason", @"主动检定", nil);
    if (!coc) {
        if (jint(x, @"advantage")) args[@"advantage"] = x[@"advantage"];
        if (jint(x, @"luck") > 0) args[@"luck"] = x[@"luck"];
        if (jtext(x, @"dice")) {
            args[@"dice"] = x[@"dice"];
            args[@"compare"] = jbool(x, @"low") ? @"at_most" : @"at_least";
        }
    }
    [_session act:@"request_check" args:args];
}
- (void)roll:(NSString *)expr { [_session act:@"roll_dice" args:Obj(@"expr", expr, @"label", @"自由掷骰", nil)]; }
- (void)push:(NSString *)checkId how:(NSString *)how {
    [_session push:checkId how:how];
    if (self.autoRun) [self run:NO];
}
- (void)close {
    [_gate lock];
    _closed = YES;
    [_gate unlock];
    [self stop];
}
@end

// ---------- 加入房间 ----------

@implementation GuestTable {
    NSArray *_log, *_seats;
    Store *_store;
    NSString *_room;
}
- (id)initWithServices:(Services *)s info:(NSDictionary *)info {
    if (!(self = [super init])) return nil;
    _store = s.store;
    _room = F(@"%@:%d/%@", jstr(info, @"host"), jint(info, @"port"), jstr(info, @"code"));
    _guest = [[RoomGuest alloc] initWithInfo:info];
    __weak GuestTable *me = self;
    _guest.onFailed = ^(NSString *text) { [me notice:text]; };
    _guest.onToken = ^(NSString *token) { [s.store setSetting:@"lastRoom" value:With(info, @"token", token, nil)]; };
    _guest.onChanged = ^{ [me refresh]; };
    [_guest start];
    return self;
}
- (void)refresh {
    self.draft = _guest.draft;
    // 流式文字变化很频繁，日志没变时不重新推算状态
    NSArray *log = _guest.log, *seats = _guest.seats;
    BOOL changed = log != _log || seats != _seats;
    _log = log;
    _seats = seats;
    [self bump:changed];
}
/// 只留最近一个房间的
- (OD *)unsent { id x = [_store setting:@"unsent:guest"]; return jtext(x, @"text") && [jstr(x, @"room") isEqual:_room] ? With(x, @"room", nil, nil) : nil; }
- (void)setUnsent:(OD *)x { if (x) [_store setSetting:@"unsent:guest" value:With(x, @"room", _room, nil)]; else [_store removeSetting:@"unsent:guest"]; }
- (NSString *)title { return _guest.title; }
- (NSString *)system { return _guest.system; }
- (OD *)defaultCheck { return _guest.check; }
- (NSArray *)mine { return @[_guest.seatId]; }
- (BOOL)busy { return _guest.busy; }
- (BOOL)offline { return IS(_guest.status, "offline"); }
- (NSArray *)gates { return _guest.gates; }
- (TableView *)makeView {
    TableView *v = [TableView new];
    v.log = _guest.log;
    v.state = Replay(_guest.seats, v.log);
    return v;
}
- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret { [_guest act:Obj(@"t", @"say", @"channel", channel, @"text", text, @"secret", Bool(secret), nil)]; }
- (void)check:(NSString *)seatId skill:(NSString *)skill extra:(NSDictionary *)extra { [_guest act:Obj(@"t", @"check", @"skill", skill, @"extra", extra, nil)]; }
- (void)roll:(NSString *)expr { [_guest act:Obj(@"t", @"roll", @"expr", expr, nil)]; }
- (void)push:(NSString *)checkId how:(NSString *)how { [_guest act:Obj(@"t", @"push", @"checkId", checkId, @"how", how, nil)]; }
- (void)advance { [_guest act:Obj(@"t", @"advance", nil)]; }
- (void)answer:(NSString *)gateId ok:(BOOL)ok {
    NSString *e = Try(^{ [_guest answer:gateId ok:ok]; });
    if (e) [self notice:e];
}
- (void)close { [_guest close]; }
@end
