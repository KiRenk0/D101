#import "Table.h"
#import "Coc.h"
#import "Desk.h"
#import "Battle.h"
#import "Fight.h"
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
    NSMutableDictionary *_own;
}
@dynamic title, system, defaultCheck, mine, gates, busy, unsent;

- (BOOL)offline { return NO; }
- (BOOL)isSpectator { return NO; }
- (OD *)ballots { return nil; }
- (void)showTimer:(NSString *)title seconds:(int)n {
    self.timer = n > 0 ? Obj(@"title", title, @"total", @(n), @"endsAt", @(NowMs() + n * 1000LL), nil) : nil;
    [self bump:NO];
}
- (void)showPoint:(NSString *)name at:(NSString *)at {
    self.pointed = Obj(@"name", name, @"at", at, @"ts", @(NowMs()), nil);
    [self bump:NO];
}
- (NSNumber *)castBy:(NSString *)seat vote:(NSString *)vote { @synchronized (self) { return _own[F(@"%@/%@", vote, seat)]; } }
- (void)remember:(NSString *)seat vote:(NSString *)vote option:(int)i {
    @synchronized (self) {
        if (!_own) _own = [NSMutableDictionary new];
        _own[F(@"%@/%@", vote, seat)] = @(i);
    }
}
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
- (void)item:(NSString *)seatId args:(NSDictionary *)args {}
- (void)stepToken:(NSString *)seatId to:(NSString *)to {}
- (void)point:(NSString *)at {}
- (void)wall:(NSString *)seatId args:(NSDictionary *)args {}
- (void)safety:(NSString *)kind {}
- (void)cast:(NSString *)seatId vote:(NSString *)voteId option:(int)i {}
- (void)answer:(NSString *)gateId ok:(BOOL)ok {}
- (void)close {}
@end

// ---------- 本机主持 ----------

@implementation HostTable {
    Services *_s;
    NSCondition *_gate;
    NSMutableArray *_waiting;
    NSMutableDictionary *_answers;
    OD *_limits, *_votes;
    NSString *_votesFor;
    BattleFeed *_feed;
    BOOL _working, _closed;
    NSThread *_worker;
}
@synthesize game = _game, library = _library;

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
    _votes = [OD new];
    _library = [self libraryFor:game];
    _session = [[Session alloc] initWithSeats:game[@"seats"] log:[store log:gameId] library:_library house:jstr(game, @"house") system:self.system];
    __weak HostTable *me = self;
    _session.append = ^(NSArray *items, NSString *by) { return [store append:gameId events:items by:by]; };
    _session.chat = ^(NSString *role, NSDictionary *r, Job *job, void (^onText)(NSString *)) { return [s chat:role request:r game:me.game job:job onText:onText]; };
    _session.limits = ^(NSString *role) { return [me limitsFor:role]; };
    _session.onChanged = ^{ [me bump:YES]; };
    _session.onDraft = ^(OD *d) {
        me.draft = d;
        [me bump:NO];
    };
    _session.gates = self;
    _session.safetyText = DeskLimits(game);
    if (s.drawPicture) _session.picture = s.drawPicture;
    return self;
}
- (Library *)libraryFor:(NSDictionary *)g {
    Store *store = _s.store;
    Library *l = [[Library alloc] initWithModule:jtext(g, @"moduleId") ? [store book:g[@"moduleId"]] : nil books:Each(jstrs(g, @"bookIds"), ^id(NSString *b) { return [store book:b]; })];
    l.tables = Each(jstrs(g, @"tableIds"), ^id(NSString *t) { return [store table:t]; });
    return l;
}
- (OD *)game { @synchronized (self) { return _game; } }
- (Library *)library { @synchronized (self) { return _library; } }
- (void)updateGame:(NSDictionary *)g {
    NSString *title = jstr(g, @"title").trimmed;
    if (!title.length) Fail(@"请填写存档名称");
    NSString *(^limit)(NSString *) = ^NSString *(NSString *k) { NSString *s = jstr(g, k).trimmed; return s.length ? Cut(s, 1000) : nil; };
    NSArray *tables = jstrs(g, @"tableIds");
    OD *next = With(g, @"title", Cut(title, 60), @"tableIds", tables.count ? tables : nil, @"lines", limit(@"lines"), @"veils", limit(@"veils"), nil);
    [_s.store saveGame:next updated:NowMs()];
    Library *library = [self libraryFor:next];
    @synchronized (self) {
        _game = next;
        _library = library;
    }
    [_session useLibrary:library house:jstr(next, @"house") safety:DeskLimits(next)];
    [self bump:YES];
}
- (Limits)limitsFor:(NSString *)role {
    NSArray *l;
    @synchronized (self) { l = _limits[role]; }
    return l ? (Limits){ [l[0] intValue], [l[1] intValue] } : (Limits){ 32000, 4000 };
}

- (NSString *)unsentKey { return F(@"unsent:%@", self.game[@"id"]); }
- (OD *)unsent { id x = [_s.store setting:self.unsentKey]; return jtext(x, @"text") ? x : nil; }
- (void)setUnsent:(OD *)x { if (x) [_s.store setSetting:self.unsentKey value:x]; else [_s.store removeSetting:self.unsentKey]; }
- (NSString *)title { return jstr(self.game, @"title"); }
- (NSString *)system { return jtext(self.game, @"system") ?: @"coc7"; }
- (OD *)defaultCheck {
    OD *c = IS(self.system, "custom") ? self.library.check : nil;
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
    NSArray *shown = Each(log, ^id(OD *e) {
        if (![seen containsObject:e[@"seq"]]) return nil;
        return IS(e[@"type"], "combat") && jget(e, @"combat") ? With(e, @"combat", PublicCombat(e[@"combat"], @"-"), nil) : e;
    });
    if (!_feed) _feed = [BattleFeed new];
    NSArray *maps = [_feed party:log after:0];
    // 地图只给玩家能看的版本
    v.log = maps.count ? Sorted([shown arrayByAddingObjectsFromArray:maps], ^NSComparisonResult(id a, id b) { return [a[@"seq"] compare:b[@"seq"]]; }) : shown;
    v.state = Replay(self.game[@"seats"], v.log);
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
- (BOOL)autoRun { return self.aiKp && !self.busy && !_session.state.paused && Where(_session.state.investigators, ^BOOL(OD *s) { return !IS(s[@"control"], "ai"); }).count == 1; }

/// 占用整桌直到完成，期间其他人不能推进
- (void)work:(void (^)(void))run { [self work:run aside:NO]; }
/// aside：不推进剧情，暂停时也可以用
- (void)work:(void (^)(void))run aside:(BOOL)aside {
    if (_session.state.paused && !aside) Fail(@"现在是暂停状态，点“继续”后再往下玩");
    @synchronized (self) {
        if (_working || _session.busy) Fail(@"上一轮还在进行中");
        _working = YES;
        _worker = [NSThread currentThread];
    }
    [self bump:NO];
    @try {
        OD *limits = [OD new];
        for (NSString *role in @[@"kp", @"player", @"summary", @"vision"]) {
            OD *p = [_s profileFor:role game:self.game];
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

- (void)tell:(BOOL)truncated { if (truncated) [self notice:@"这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"]; }
/// 战斗中轮到的 AI 队友；不是 AI 队友或不能行动时为 nil
- (NSString *)currentMate {
    NSString *id = jtext(_session.state.turn, @"seatId");
    return id && First(self.mates, ^BOOL(OD *m) { return [m[@"id"] isEqual:id]; }) ? id : nil;
}

/// AI KP 推进：平时让没说过话的 AI 队友先行动，再由 KP 回应；战斗中严格按行动顺序
- (void)run:(BOOL)ooc {
    [self work:^{
        BOOL autoMates = !ooc && jbool(_s.prefs, @"autoMates");
        NSMutableSet *acted = [NSMutableSet new];
        if (autoMates) {
            NSArray *messages = Where(_session.state.events, ^BOOL(OD *e) { return IS(e[@"type"], "message"); });
            int lastKp = 0;
            for (OD *e in messages) if ([e[@"by"] isEqual:KP]) lastKp = jint(e, @"seq");
            NSMutableSet *spoke = [NSMutableSet new];
            for (OD *e in messages) if (jint(e, @"seq") > lastKp) [spoke addObject:e[@"by"]];
            NSString *first = self.currentMate;
            if (!_session.state.combat) {
                if (lastKp > 0 && spoke.count) for (OD *m in self.mates) if (![spoke containsObject:m[@"id"]]) [_session playerTurn:m[@"id"]];
            } else if (first && ![spoke containsObject:first]) {
                [acted addObject:first];
                [_session playerTurn:first];
            }
        }
        [self tell:[_session kpTurn:ooc ? @"请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : nil]];
        // KP 可能刚刚开战。开战前说过话的队友，轮到时仍要行动
        if (ooc || !_session.state.combat) return;
        // 每名队友一次推进里最多行动一次，防止模型忘记换人时停不下来
        for (int left = (int)self.mates.count; autoMates && left > 0; left--) {
            NSString *next = self.currentMate;
            if (!next || [acted containsObject:next]) break;
            [acted addObject:next];
            [_session playerTurn:next];
            [self tell:[_session kpTurn:nil]];
        }
        if (_session.hitCombatStepLimit) [self notice:@"本次战斗结算已到工具调用步数上限。已完成的操作已保存，可点“推进”接着结算。"];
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
    else [self work:^{
        if (_session.state.combat) {
            NSString *mate = self.currentMate;
            if (!mate) Fail(@"当前战斗轮到 %@，不是 AI 队友的回合", jstr(_session.state.turn, @"name"));
            [_session playerTurn:mate];
        } else for (OD *m in self.mates) [_session playerTurn:m[@"id"]];
    }];
}
- (void)mateTurn:(NSString *)seatId { [self work:^{ [_session playerTurn:seatId]; }]; }
- (void)ask:(NSString *)question { [self work:^{ [_session ask:question]; } aside:YES]; }
- (void)wake {
    [_gate lock];
    [_gate broadcast];
    [_gate unlock];
}
- (void)stop {
    [_session stop];
    [self wake];
}
- (void)regenerate {
    if (self.busy) Fail(@"上一轮还在进行中");
    // 先查暂停，免得撤回之后才发现不能生成
    if (_session.state.paused) Fail(@"现在是暂停状态，点“继续”后再往下玩");
    NSArray *events = _session.state.events;
    int last = 0;
    // 整理物品、移动棋子不算发言；贴便签、投票和安全牌不属于这一轮
    for (OD *e in events) if (IS(e[@"type"], "message") && ![e[@"by"] isEqual:KP]) last = jint(e, @"seq");
    OD *first = First(events, ^BOOL(OD *e) { return jint(e, @"seq") > last && ![@[@"seat", @"wall", @"vote", @"safety"] containsObject:e[@"type"]]; });
    if (first) [_session retractFrom:jint(first, @"seq")];
    [self work:^{ [self tell:[_session kpTurn:nil]]; }];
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
- (void)item:(NSString *)seatId args:(NSDictionary *)args { [_session act:@"move_item" args:With(args, @"character", seatId, nil) by:seatId]; }
- (void)stepToken:(NSString *)seatId to:(NSString *)to { [_session act:@"step_token" args:Obj(@"character", seatId, @"to", to, nil) by:seatId]; }
- (void)point:(NSString *)at {
    OD *me = First(_session.state.investigators, ^BOOL(OD *s) { return IS(s[@"control"], "local"); });
    [self showPoint:self.isKp ? @"KP" : me ? SeatName(me) : self.title at:at];
}
- (void)wall:(NSString *)seatId args:(NSDictionary *)args { [_session act:@"wall" args:With(args, @"seat", seatId, nil) by:seatId]; }

- (void)safety:(NSString *)kind {
    if (IS(kind, "resume")) { [_session safety:kind]; return; }
    BOOL pause = IS(kind, "pause");
    // 可能正好在两段生成之间，所以一直请求到真的停下
    while (self.busy) {
        if (pause) [_session stop]; else [_session stopDiscarding];
        [self wake];
        usleep(30000);
    }
    [_session safety:kind];
    // AI 主持时直接换方向，不用再有人开口
    if (pause || !self.aiKp || self.busy || _session.state.paused) return;
    [self work:^{ [self tell:[_session kpTurn:IS(kind, "skip") ? @"有人按了“跳过”。不要描述被跳过的内容，直接从之后的场景接着讲。" : @"有人按了“淡化”。用一两句话把当前内容带过，然后接着往下讲。"]]; }];
}

- (OD *)readMap:(NSString *)picture width:(int)w height:(int)h notes:(NSMutableArray *)notes job:(Job *)job {
    @try {
        OD *r = [_s chat:@"vision" request:ReadMapPrompt(picture, w, h) game:self.game job:job onText:nil];
        return ReadMapResult(r[@"text"], w, h, notes);
    } @catch (LlmError *e) {
        if (IS(e.kind, "request")) Fail(@"%@\n如果这个模型不支持图片，请在“本局设置”里另选一个读图模型，或手动画墙和标注。", e.reason);
        @throw;
    }
}

- (void)startTimer:(NSString *)title seconds:(int)n {
    if (n < 1 || n > 24 * 3600) Fail(@"倒计时应在 1 秒到 24 小时之间");
    [self showTimer:title.blank ? @"倒计时" : Cut(title.trimmed, 40) seconds:n];
}
- (void)stopTimer { [self showTimer:@"" seconds:0]; }

/// 能投票的人：本机的真人玩家。AI 队友不投，手机不能开房，局域网座位按离线处理
- (NSArray *)voters { return Each(_session.state.investigators, ^id(OD *s) { return IS(s[@"control"], "local") ? s[@"id"] : nil; }); }
/// 选票只在内存里，重开软件后要重新投。要在 @synchronized (_votes) 里用
- (OD *)votes:(NSString *)vote {
    if (![_votesFor isEqual:vote]) [_votes removeAllObjects];
    _votesFor = vote;
    return _votes;
}
- (OD *)ballots {
    NSString *vote = jtext(_session.state.vote, @"voteId");
    if (!vote) return nil;
    NSUInteger n;
    @synchronized (_votes) { n = [self votes:vote].count; }
    return Obj(@"voteId", vote, @"count", @(n), @"total", @(self.voters.count), nil);
}
- (void)startVote:(NSString *)title options:(NSArray *)options {
    NSString *t = title.trimmed;
    NSArray *list = [NSOrderedSet orderedSetWithArray:Each(options, ^id(NSString *o) { return o.blank ? nil : o.trimmed; })].array;
    if (!t.length || t.length > 80) Fail(@"请写明要投票决定什么（1–80 字）");
    if (list.count < 2 || list.count > 8 || First(list, ^BOOL(NSString *o) { return o.length > 40; })) Fail(@"需要 2–8 个不同的选项，每个最多 40 字");
    if (_session.state.vote) Fail(@"上一次投票还没有结束");
    if (!self.voters.count) Fail(@"没有可以投票的真人玩家");
    [_session vote:Event(@"vote", @"voteId", NewId(), @"title", t, @"options", list, @"vis", @"public", nil)];
}
- (void)cast:(NSString *)seatId vote:(NSString *)voteId option:(int)i {
    OD *v = _session.state.vote;
    NSArray *voters = self.voters;
    if (![jstr(v, @"voteId") isEqual:voteId]) Fail(@"这次投票已经结束");
    if (![voters containsObject:seatId]) Fail(@"只有真人玩家可以投票");
    if (i < 0 || i >= (int)jarr(v, @"options").count) Fail(@"没有这个选项");
    BOOL all;
    @synchronized (_votes) {
        OD *votes = [self votes:voteId];
        votes[seatId] = @(i);
        all = !First(voters, ^BOOL(NSString *s) { return !votes[s]; });
    }
    [self remember:seatId vote:voteId option:i];
    [self bump:NO];
    // 人到齐就公布，不用再点一次
    if (all) [self endVote:NO];
}
- (void)endVote:(BOOL)cancel {
    OD *v = _session.state.vote, *votes;
    if (!v) return;
    NSString *vote = jstr(v, @"voteId");
    @synchronized (_votes) {
        votes = Copy([self votes:vote]);
        [_votes removeAllObjects];
    }
    NSMutableArray *counts = [NSMutableArray new];
    NSArray *voters = self.voters;
    for (int i = 0; i < (int)jarr(v, @"options").count; i++) [counts addObject:@(Where(voters, ^BOOL(NSString *s) { return votes[s] && [votes[s] intValue] == i; }).count)];
    [_session vote:Event(@"vote", @"voteId", vote, @"title", jstr(v, @"title"), @"options", v[@"options"], @"counts", cancel ? nil : counts, @"cancelled", cancel ? @YES : nil, @"vis", @"public", nil)];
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
    _guest.onTimer = ^(NSString *title, int n) { [me showTimer:title seconds:n]; };
    _guest.onPointed = ^(NSString *name, NSString *at) { [me showPoint:name at:at]; };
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
- (BOOL)isSpectator { return IS(_guest.seatId, "spectator"); }
- (NSArray *)mine { return self.isSpectator ? @[] : @[_guest.seatId]; }
- (OD *)ballots {
    OD *b = _guest.ballots;
    return b && [jstr(b, @"voteId") isEqual:jstr(self.view.state.vote, @"voteId")] ? b : nil;
}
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
/// t 必须是第一个字段，座位由房主按连接认定
- (void)send:(NSString *)t args:(NSDictionary *)args without:(NSString *)skip {
    OD *m = Obj(@"t", t, nil);
    for (NSString *k in args) if (![k isEqual:skip]) m[k] = args[k];
    [_guest act:m];
}
- (void)item:(NSString *)seatId args:(NSDictionary *)args { [self send:@"item" args:args without:@"character"]; }
- (void)stepToken:(NSString *)seatId to:(NSString *)to { [_guest act:Obj(@"t", @"token", @"to", to, nil)]; }
- (void)point:(NSString *)at { [_guest act:Obj(@"t", @"point", @"at", at, nil)]; }
- (void)wall:(NSString *)seatId args:(NSDictionary *)args { [self send:@"wall" args:args without:@"seat"]; }
- (void)safety:(NSString *)kind { [_guest act:Obj(@"t", @"safety", @"kind", kind, nil)]; }
- (void)cast:(NSString *)seatId vote:(NSString *)voteId option:(int)i {
    [_guest act:Obj(@"t", @"ballot", @"voteId", voteId, @"option", @(i), nil)];
    [self remember:seatId vote:voteId option:i];
    [self bump:NO];
}
- (void)answer:(NSString *)gateId ok:(BOOL)ok {
    NSString *e = Try(^{ [_guest answer:gateId ok:ok]; });
    if (e) [self notice:e];
}
- (void)close { [_guest close]; }
@end
