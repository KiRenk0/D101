#import "Session.h"
#import "Battle.h"
#import "Coc.h"
#import "Desk.h"
#import "Llm.h"

#define IS(s, x) [(s) isEqual:@x]
static const int MAX_STEPS = 12;

@implementation Session {
    NSArray *_seats, *_log, *_lookupTools;
    Library *_library;
    NSString *_house, *_system;
    GameState *_cached;
    NSObject *_writing;
    BOOL _discard;
}

- (id)initWithSeats:(NSArray *)seats log:(NSArray *)log library:(Library *)library house:(NSString *)house system:(NSString *)system {
    if (!(self = [super init])) return nil;
    _seats = seats;
    _log = log;
    _library = library;
    _house = house;
    _system = system;
    _writing = [NSObject new];
    _safetyText = @"";
    _lookupTools = Where(ToolsFor(@"coc7", library.rules.count > 0, NO, NO), ^BOOL(OD *t) { return [t[@"name"] hasPrefix:@"lookup_"]; });
    return self;
}
- (void)useLibrary:(Library *)library house:(NSString *)house safety:(NSString *)safety {
    @synchronized (self) {
        _library = library;
        _house = house;
        _lookupTools = Where(ToolsFor(@"coc7", library.rules.count > 0, NO, NO), ^BOOL(OD *t) { return [t[@"name"] hasPrefix:@"lookup_"]; });
    }
    self.safetyText = safety ?: @"";
    _onChanged();
}
/// 每次动作各用一份，发起者和是否来自模型才不会串
- (ActionContext *)contextBy:(NSString *)by job:(Job *)job {
    __weak Session *me = self;
    Library *library = self.library;
    ActionContext *x = [ActionContext new];
    x.state = ^{ return me.state; };
    x.emit = ^(NSArray *items) { [me emit:items by:by]; };
    NSObject *writing = _writing;
    x.locked = ^(void (^work)(void)) { @synchronized (writing) { work(); } };
    x.rng = CryptoRng;
    x.system = _system;
    x.by = by;
    x.gates = _gates;
    x.check = library.check;
    x.tables = library.tables;
    x.lookupModule = ^(NSString *q) { return [library searchModule:q limit:5]; };
    x.lookupLore = ^(NSString *q) { return [library searchLore:q limit:5]; };
    x.lookupRules = ^(NSString *q) { return [library searchRules:q limit:5]; };
    x.fromModel = job != nil;
    if (job) x.lookMap = ^(NSString *q) { return [me lookMap:q job:job]; };
    return x;
}
- (Library *)library { @synchronized (self) { return _library; } }
- (NSString *)house { @synchronized (self) { return _house; } }
- (NSArray *)log { @synchronized (self) { return _log; } }
- (GameState *)state {
    @synchronized (self) {
        if (!_cached) _cached = Replay(_seats, _log);
        return _cached;
    }
}
- (BOOL)busy { return self.running != nil; }
- (void)stop { [self.running stop]; }
- (void)stopDiscarding {
    @synchronized (self) { _discard = YES; }
    [self.running stop];
}
- (void)setRunning:(Job *)job { _running = job; }

/// 所有写入排队进行，内存与存储保持一致
- (void)emit:(NSArray *)items by:(NSString *)by {
    if (!items.count) return;
    @synchronized (_writing) {
        NSArray *added = _append(items, by);
        @synchronized (self) {
            _log = [_log arrayByAddingObjectsFromArray:added];
            _cached = nil;
        }
    }
    _onChanged();
}

// ---------- 真人操作 ----------

static OD *message(NSString *channel, NSString *speaker, NSString *text, id vis) { return Event(@"message", @"channel", channel, @"speaker", speaker, @"text", text.trimmed, @"vis", vis ?: @"public", nil); }

- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret {
    OD *seat = [self.state seat:seatId];
    if (!seat) Fail(@"座位不存在");
    if (text.blank) return;
    [self emit:@[message(channel, SeatName(seat), text, !secret ? @"public" : [seatId isEqual:KP] ? @"kp" : Obj(@"seats", @[seatId], nil))] by:seatId];
}
- (void)narrate:(NSString *)text vis:(id)vis { if (!text.blank) [self emit:@[message(@"narration", @"KP", text, vis)] by:KP]; }
- (void)npc:(NSString *)name text:(NSString *)text vis:(id)vis { if (!text.blank) [self emit:@[message(@"npc", name.blank ? @"NPC" : name.trimmed, text, vis)] by:KP]; }
- (NSString *)act:(NSString *)name args:(NSDictionary *)args { return [self act:name args:args by:KP]; }
- (NSString *)act:(NSString *)name args:(NSDictionary *)args by:(NSString *)by { return RunAction([self contextBy:by job:nil], name, args); }
- (NSString *)push:(NSString *)checkId how:(NSString *)how {
    NSString *seatId = nil;
    for (OD *e in self.state.events) if (IS(e[@"type"], "check") && [e[@"checkId"] isEqual:checkId]) seatId = jtext(e, @"seatId");
    if (seatId && !how.blank) [self say:seatId channel:@"action" text:F(@"（孤注一掷）%@", how.trimmed) secret:NO];
    return PushCheck([self contextBy:KP job:nil], checkId);
}
- (void)retractFrom:(int)seq {
    if (self.busy) Fail(@"请先停止正在进行的生成");
    @synchronized (_writing) {
        NSArray *kept = DeskKept(self.state.events, seq);
        [self emit:@[Event(@"retract", @"fromSeq", @(seq), nil)] by:KP];
        // 按原来的发起者重新写入
        for (OD *e in kept) [self emit:@[e] by:jstr(e, @"by")];
    }
}
- (void)safety:(NSString *)kind {
    if (![@[@"pause", @"resume", @"skip", @"soften"] containsObject:kind]) Fail(@"没有这张安全牌");
    @synchronized (_writing) {
        BOOL paused = self.state.paused;
        if ((IS(kind, "pause") && paused) || (IS(kind, "resume") && !paused)) return;
        // 发起者一律写成 table，不对应任何座位
        [self emit:@[Event(@"safety", @"kind", kind, @"vis", @"public", nil)] by:@"table"];
    }
}
- (void)vote:(NSDictionary *)event { [self emit:@[event] by:KP]; }

// ---------- AI ----------

- (void)turn:(void (^)(Job *job))run {
    Job *job = [Job new];
    @synchronized (self) {
        if (_running) Fail(@"上一轮还在进行中");
        _running = job;
        _discard = NO;
    }
    @try {
        run(job);
    } @finally {
        self.running = nil;
        _onDraft(nil);
        _onChanged();
    }
}

/// 流式请求一次；中途停止时保留已经写出的文字，除非要求丢弃
- (OD *)stream:(NSString *)role request:(NSDictionary *)r seat:(NSString *)seatId private:(BOOL)private job:(Job *)job keep:(void (^)(NSString *))keep {
    NSMutableString *text = [NSMutableString new];
    @try {
        OD *res = _chat(role, r, job, ^(NSString *t) {
            [text appendString:t];
            _onDraft(Obj(@"seatId", seatId, @"text", [text copy], @"private", Bool(private), nil));
        });
        // 回复刚好收完时点了停止，也算停下
        CheckStop(job);
        if (IS(res[@"stop"], "refusal")) LlmFail(@"request", @"模型拒绝了这次内容。可以换个描述方式，或在设置里换一个模型");
        return res;
    } @catch (LlmError *e) {
        BOOL drop;
        @synchronized (self) { drop = _discard; }
        if (IS(e.kind, "aborted") && !text.blank && !drop) keep(text);
        @throw;
    }
}

static OD *assistantTurn(OD *r) { return Obj(@"role", @"assistant", @"content", r[@"text"], @"toolCalls", r[@"toolCalls"], @"native", jget(r, @"native"), nil); }

/// allowed 为 nil 时不限工具
- (OD *)answer:(OD *)c allowed:(NSArray *)allowed job:(Job *)job {
    NSString *text;
    BOOL failed = NO;
    @try {
        if (jtext(c, @"error")) Fail(@"%@", c[@"error"]);
        if (allowed && !First(allowed, ^BOOL(OD *t) { return [t[@"name"] isEqual:c[@"name"]]; })) Fail(@"助理不能使用这个工具");
        text = RunAction([self contextBy:KP job:job], c[@"name"], c[@"args"]);
    } @catch (LlmError *e) {
        // 等待玩家掷骰或读图时点了停止。读图接口自己出错只告诉模型，这一轮继续
        if (job.stopped || IS(e.kind, "aborted")) @throw;
        text = e.reason;
        failed = YES;
    } @catch (CocError *e) {
        text = e.reason;
        failed = YES;
    }
    return Obj(@"role", @"tool", @"callId", c[@"id"], @"name", c[@"name"], @"content", text, @"isError", Bool(failed), nil);
}

- (BOOL)kpTurn:(NSString *)hint {
    __block BOOL truncated = NO;
    [self turn:^(Job *job) {
        [self summarize:job];
        _hitCombatStepLimit = NO;
        GameState *now = self.state;
        Library *library = self.library;
        OD *request = KpPrompt(now, library, self.house, self.safetyText, _limits(@"kp"), hint, _system);
        NSArray *tools = ToolsFor(_system, library.rules.count > 0, _picture && [jmap(now.board, @"tiles") count], library.tables.count > 0);
        NSMutableArray *messages = [request[@"messages"] mutableCopy];
        BOOL spoke = NO;
        for (int step = 0; step < MAX_STEPS; step++) @autoreleasepool {
            OD *r = [self stream:@"kp" request:ChatRequest(request[@"system"], messages, tools) seat:KP private:NO job:job keep:^(NSString *t) { [self narrate:t vis:nil]; }];
            if (![r[@"text"] blank]) {
                [self narrate:r[@"text"] vis:nil];
                spoke = YES;
            }
            _onDraft(nil);
            truncated = IS(r[@"stop"], "length");
            if (![r[@"toolCalls"] count]) break;
            [messages addObject:assistantTurn(r)];
            for (OD *c in r[@"toolCalls"]) {
                CheckStop(job);
                [messages addObject:[self answer:c allowed:nil job:job]];
            }
            CheckStop(job);
            _hitCombatStepLimit = step + 1 == MAX_STEPS && self.state.combat;
        }
        if (!spoke && !_hitCombatStepLimit) LlmFail(@"protocol", @"模型没有输出叙述内容，可以重试或换一个模型");
    }];
    return truncated;
}

- (void)playerTurn:(NSString *)seatId {
    [self turn:^(Job *job) {
        OD *seat = FindSeat(self.state, seatId), *st = self.state.status[seat[@"id"]];
        if (!IS(st[@"life"], "ok") || IS(st[@"sanity"], "permanent")) Fail(@"%@目前无法行动", SeatName(seat));
        NSString *prefix = F(@"\\A%@%@*[:：]%@*", [NSRegularExpression escapedPatternForString:SeatName(seat)], SP, SP);
        void (^save)(NSString *) = ^(NSString *t) { [self say:seat[@"id"] channel:@"action" text:[t.trimmed replace:prefix with:@""] secret:NO]; };
        OD *r = [self stream:@"player" request:PlayerPrompt(_seats, self.log, seat[@"id"], self.safetyText, _limits(@"player"), _system) seat:seat[@"id"] private:NO job:job keep:save];
        if ([r[@"text"] blank]) LlmFail(@"protocol", @"模型没有输出内容，可以重试");
        save(r[@"text"]);
    }];
}

/// 带着问题看一次底图。结果只交给 KP，不写进记录
- (NSString *)lookMap:(NSString *)question job:(Job *)job {
    OD *board = self.state.board;
    NSString *picture = [jmap(board, @"tiles") count] && _picture ? _picture(board) : nil;
    if (!picture) Fail(@"当前地图没有底图可看，请以地图文字说明为准");
    NSString *said = [_chat(@"vision", LookMapPrompt(board, picture, question), job, ^(NSString *t) {})[@"text"] trimmed];
    if (!said.length) Fail(@"读图模型没有回答，请以地图文字说明为准");
    return said;
}

- (void)ask:(NSString *)question {
    NSString *q = question.trimmed;
    if (!q.length) return;
    [self turn:^(Job *job) {
        OD *request = AssistantPrompt(self.state, self.library, self.house, self.safetyText, _limits(@"kp"), q, _system);
        OD *(^event)(NSString *, NSString *) = ^OD *(NSString *role, NSString *text) { return Event(@"assistant", @"role", role, @"text", text, @"vis", @"kp", nil); };
        [self emit:@[event(@"user", q)] by:KP];
        void (^save)(NSString *) = ^(NSString *t) { [self emit:@[event(@"assistant", t.trimmed)] by:KP]; };
        NSMutableArray *messages = [request[@"messages"] mutableCopy];
        for (int step = 0; step < 5; step++) {
            OD *r = [self stream:@"kp" request:ChatRequest(request[@"system"], messages, _lookupTools) seat:KP private:YES job:job keep:save];
            if (![r[@"toolCalls"] count]) {
                if ([r[@"text"] blank]) LlmFail(@"protocol", @"模型没有输出内容，可以重试");
                save(r[@"text"]);
                return;
            }
            [messages addObject:assistantTurn(r)];
            // 助理只能查资料，不能改动游戏
            for (OD *c in r[@"toolCalls"]) [messages addObject:[self answer:c allowed:_lookupTools job:job]];
        }
        LlmFail(@"protocol", @"助理查阅次数过多仍没有答复，请换个问法");
    }];
}

/// 对话接近上限时，把较早的部分压缩成摘要。原始记录不删除。
- (void)summarize:(Job *)job {
    GameState *s = self.state;
    int budget = HistoryBudget(s, self.library, self.house, self.safetyText, _limits(@"kp"), _system), sum = 0;
    NSArray *pending = Unsummarized(s);
    NSMutableArray *sizes = [NSMutableArray new];
    for (OD *e in pending) {
        int n = EstimateTokens(EventText(e, s.seats)) + 4;
        [sizes addObject:@(n)];
        sum += n;
    }
    if (sum <= budget * 0.8) return;
    // 保留最近约四成预算的原文
    int keep = 0, cut = (int)pending.count;
    while (cut > 0 && keep + [sizes[cut - 1] intValue] <= budget * 0.4) keep += [sizes[--cut] intValue];
    cut = MIN(cut, (int)pending.count - 1);
    // 摘要模型的窗口可能更小，分批压缩
    Limits limit = _limits(@"summary");
    int room = MAX(1500, limit.context - limit.output - 2500);
    for (int from = 0; from < cut;) {
        int to = from, used = 0;
        while (to < cut && (to == from || used + [sizes[to] intValue] <= room)) used += [sizes[to++] intValue];
        OD *r = _chat(@"summary", SummaryPrompt(self.state, [pending subarrayWithRange:NSMakeRange(from, to - from)], _system), job, ^(NSString *t) {});
        if ([r[@"text"] blank] || IS(r[@"stop"], "refusal")) LlmFail(@"protocol", @"生成前情摘要失败，请重试或更换摘要模型");
        [self emit:@[Event(@"summary", @"upToSeq", pending[to - 1][@"seq"], @"text", [r[@"text"] trimmed], @"vis", @"kp", nil)] by:KP];
        from = to;
    }
}
@end
