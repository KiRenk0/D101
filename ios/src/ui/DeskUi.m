#import "DeskUi.h"
#import "Play.h"

@implementation DeskForm
- (void)build { _fields(self, _values); }
- (void)submit {
    [self.view endEditing:YES];
    OD *values = Copy(_values);
    void (^save)(OD *) = _save;
    Work(@"正在处理…", NO, ^(Job *job) { save(values); }, ^{
        if (self.navigationController.topViewController == self) [self.navigationController popViewControllerAnimated:YES];
    });
}
@end

DeskForm *DeskEdit(NSString *title, NSString *ok, OD *values, void (^fields)(DeskForm *, OD *), void (^save)(OD *)) {
    DeskForm *form = [[DeskForm alloc] initWithTitle:title];
    form.values = values;
    form.fields = fields;
    form.save = save;
    __weak DeskForm *me = form;
    form.navigationItem.rightBarButtonItem = BarButton(ok, YES, ^{ [me submit]; });
    return form;
}

// ---------- 进度钟 ----------

static UIImage *face(OD *clock) {
    int size = Clamp(jint(clock, @"size"), 2, 24), n = Clamp(jint(clock, @"filled"), 0, size);
    return Drawn(CGSizeMake(46, 46), ^(CGContextRef c) {
        CGRect disk = CGRectMake(2, 2, 42, 42);
        [LineColor() setFill];
        CGContextFillEllipseInRect(c, disk);
        CGFloat step = 2 * M_PI / size;
        if (n) {
            [(n == size ? Danger() : Accent()) setFill];
            CGContextMoveToPoint(c, 23, 23);
            CGContextAddArc(c, 23, 23, 21, -M_PI_2, n * step - M_PI_2, 0);
            CGContextFillPath(c);
        }
        [CellColor() setStroke];
        CGContextSetLineWidth(c, 1.3);
        for (int i = 0; i < size; i++) {
            CGContextMoveToPoint(c, 23, 23);
            CGContextAddLineToPoint(c, 23 + 21 * sin(i * step), 23 - 21 * cos(i * step));
        }
        CGContextStrokePath(c);
        [Faded() setStroke];
        CGContextStrokeEllipseInRect(c, disk);
        [Mark() setFill];
        CGContextFillEllipseInRect(c, CGRectMake(20.5, 20.5, 5, 5));
    });
}
static DeskForm *clockForm(HostTable *host, OD *e) {
    OD *c = e[@"clock"];
    OD *a = Obj(@"action", c ? @"edit" : @"start", @"title", c[@"id"] ?: @"", @"size", c[@"size"] ?: @6,
        @"each_round", c[@"eachRound"] ?: @0, @"hidden", Bool(c ? [e[@"vis"] isEqual:KP] : host.isKp), nil);
    return DeskEdit(c ? @"修改进度钟" : @"新建进度钟", c ? @"保存" : @"新建", a, ^(DeskForm *p, OD *v) {
        if (c) [p text:c[@"title"]];
        else [p field:@"名称" value:v[@"title"] hint:@"例如追兵赶到" max:60 change:^(NSString *s) { v[@"title"] = s; }];
        [p number:@"总格数" value:jint(v, @"size") min:2 max:24 change:^(int n) { v[@"size"] = @(n); }];
        if (!c) [p number:@"已填格数" value:jint(v, @"by") min:0 max:24 change:^(int n) { v[@"by"] = @(n); }];
        [p number:@"战斗每轮推进" value:jint(v, @"each_round") min:0 max:24 change:^(int n) { v[@"each_round"] = @(n); }];
        if (host.isKp) [p toggle:@"仅 KP 可见" sub:nil on:jbool(v, @"hidden") change:^(BOOL on) { v[@"hidden"] = Bool(on); }];
        [p foot:@"进度钟有 2–24 格。每轮推进填 0 即可关闭自动推进。公开的钟，玩家也能看到名称。"];
        if (c) {
            [p head:nil];
            [p button:@"移除进度钟" style:2 tap:^{
                Confirm(F(@"移除“%@”？", c[@"title"]), nil, @"移除", YES, ^{ v[@"action"] = @"remove"; [p submit]; v[@"action"] = @"edit"; });
            }];
        }
    }, ^(OD *v) { [host.session act:@"clock" args:v]; });
}

static DeskForm *timerForm(HostTable *host) {
    return DeskEdit(@"倒计时", @"开始", Obj(@"minutes", @5, @"seconds", @0, nil), ^(DeskForm *p, OD *v) {
        [p field:@"名称" value:jstr(v, @"title") hint:@"可以留空" max:40 change:^(NSString *s) { v[@"title"] = s; }];
        [p number:@"分钟" value:jint(v, @"minutes") min:0 max:1440 change:^(int n) { v[@"minutes"] = @(n); }];
        [p number:@"秒" value:jint(v, @"seconds") min:0 max:59 change:^(int n) { v[@"seconds"] = @(n); }];
        [p foot:@"按现实时间倒数，最长 24 小时。所有人都能看到。"];
    }, ^(OD *v) { [host startTimer:jstr(v, @"title") seconds:60 * jint(v, @"minutes") + jint(v, @"seconds")]; });
}
static DeskForm *voteForm(HostTable *host) {
    return DeskEdit(@"发起投票", @"开始", [OD new], ^(DeskForm *p, OD *v) {
        [p field:@"议题" value:jstr(v, @"title") hint:@"例如接下来去哪里？" max:80 change:^(NSString *s) { v[@"title"] = s; }];
        [p area:@"选项" value:jstr(v, @"options") hint:@"每行写一个选项" max:500 change:^(NSString *s) { v[@"options"] = s; }];
        [p foot:@"写出 2–8 个不同的选项，每个最多 40 字。真人玩家各投一票，投齐后公布票数。"];
    }, ^(OD *v) { [host startVote:jstr(v, @"title") options:Lines(jstr(v, @"options"))]; });
}

// ---------- 本局的桌面 ----------

// 共用一台手机时，桌面只显示投票人数，具体选项在对应座位的页面里显示。
@interface DeskBallot : Panel
@property (nonatomic, copy) NSString *seat, *vote;
@end

static void choices(Panel *panel, OD *vote, NSString *sid, BOOL shared) {
    PlayRoom *room = panel.room;
    Table *t = room.t;
    NSString *vid = vote[@"voteId"];
    NSNumber *selection = [t castBy:sid vote:vid];
    NSArray *options = jstrs(vote, @"options");
    for (int i = 0; i < (int)options.count; i++) {
        NSString *label = [selection isEqual:@(i)] ? F(@"选项 %d · 已选", i + 1) : F(@"选项 %d", i + 1);
        [panel link:label sub:options[i] tap:^{
            [room run:^{ [t cast:sid vote:vid option:i]; } done:^(BOOL ok) {
                if (!ok || panel.navigationController.topViewController != panel) return;
                if (shared) [panel leave]; else [panel refill];
            }];
        }];
    }
}
@implementation DeskBallot
- (void)build {
    Table *t = self.room.t;
    OD *v = t.view.state.vote;
    if (![_vote isEqual:v[@"voteId"]] || ![t.mine containsObject:_seat]) { [self empty:@"投票已结束或座位已变动。"]; return; }
    [self text:jstr(v, @"title")];
    choices(self, v, _seat, YES);
}
@end

@interface DeskPanel : Panel
@end
@implementation DeskPanel {
    NSTimer *_ticker;
    OD *_timer, *_ballots;
}
- (void)viewWillDisappear:(BOOL)animated {
    [_ticker invalidate];
    _ticker = nil;
    [super viewWillDisappear:animated];
}
- (void)tick:(NSTimer *)timer {
    [self update];
    if (jnum(_timer, @"endsAt").longLongValue <= NowMs()) { [timer invalidate]; _ticker = nil; }
}
- (void)tableChanged:(BOOL)logChanged {
    Table *t = self.room.t;
    OD *b = t.ballots;
    if (logChanged || t.timer != _timer || (b != _ballots && ![b isEqual:_ballots])) [self refill];
}
- (void)showVote:(OD *)vote {
    PlayRoom *room = self.room;
    HostTable *host = room.host;
    Table *t = room.t;
    NSString *vid = vote[@"voteId"];
    [self head:@"投票"];
    [self text:jstr(vote, @"title")];
    NSArray *voters = Where(t.view.state.investigators, ^BOOL(OD *s) { return !t.isSpectator && [t.mine containsObject:s[@"id"]]; });
    NSArray *options = jstrs(vote, @"options");
    if (!voters.count) [self text:Join(options, @"、")];
    for (OD *seat in voters) {
        NSString *sid = seat[@"id"];
        if (t.mine.count <= 1) { choices(self, vote, sid, NO); continue; }
        [self link:F(@"%@ 投票", SeatName(seat)) sub:@"请把手机交给这名玩家再点开" tap:^{
            DeskBallot *page = [[DeskBallot alloc] initWithTitle:SeatName(seat) room:room];
            page.seat = sid;
            page.vote = vid;
            [self push:page];
        }];
    }
    [self foot:[_ballots[@"voteId"] isEqual:vid] ? F(@"已投 %d/%d 人，结束前可以改投。", jint(_ballots, @"count"), jint(_ballots, @"total")) : @"等待投票。结束前可以改投。"];
    if (host) {
        void (^end)(BOOL) = ^(BOOL cancel) {
            [room run:^{
                if (![host.session.state.vote[@"voteId"] isEqual:vid]) Fail(@"这次投票已经结束");
                [host endVote:cancel];
            } done:nil];
        };
        [self head:nil];
        [self buttons:@[@[@"现在公布", @1, ^{ end(NO); }], @[@"作废", @2, ^{ Confirm(@"作废这次投票？", @"不会公布票数。", @"作废", YES, ^{ end(YES); }); }]]];
    }
}
- (void)showTimer:(OD *)timer {
    HostTable *host = self.room.host;
    [self head:@"倒计时"];
    [self liveText:^NSString *{
        long long left = ([jnum(timer, @"endsAt") longLongValue] - NowMs() + 999) / 1000;
        NSString *label = left > 0 ? F(@"%lld:%02lld", left / 60, left % 60) : @"时间到";
        return F(@"%@　%@", jstr(timer, @"title"), label);
    }];
    if (!_ticker && jnum(timer, @"endsAt").longLongValue > NowMs()) _ticker = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    if (host) [self button:@"停止倒计时" style:0 tap:^{ [host stopTimer]; }];
}
- (void)draw:(OD *)table hidden:(BOOL)hidden shuffle:(BOOL)shuffle {
    HostTable *host = self.room.host;
    OD *args = Obj(@"table", table[@"id"], @"hidden", Bool(hidden), @"shuffle", Bool(shuffle), @"count", shuffle ? @0 : @1, nil);
    __block NSString *result;
    [self.room run:^{ result = [host.session act:@"draw_table" args:args]; } done:^(BOOL ok) {
        if (ok && self.view.window) Tell(hidden ? @"暗抽 · 仅 KP 可见" : @"抽取结果", result);
    }];
}
- (void)build {
    __weak DeskPanel *me = self;
    PlayRoom *room = self.room;
    Table *t = room.t;
    GameState *s = t.view.state;
    HostTable *host = room.host;
    _timer = t.timer;
    _ballots = t.ballots;
    if (!_timer) { [_ticker invalidate]; _ticker = nil; }
    if (s.vote) [self showVote:s.vote];
    if (_timer) [self showTimer:_timer];
    if (host && (!s.vote || !_timer)) {
        [self head:nil];
        if (!s.vote) [self link:@"发起投票" sub:@"真人玩家各投一票，投齐后公布" tap:^{ [me push:voteForm(host)]; }];
        if (!_timer) [self link:@"开始倒计时" sub:@"所有人都能看到剩余时间" tap:^{ [me push:timerForm(host)]; }];
    }
    if (s.clocks.count || host) [self head:@"进度钟"];
    for (OD *e in s.clocks) {
        OD *c = e[@"clock"];
        int n = jint(c, @"filled"), size = jint(c, @"size"), each = jint(c, @"eachRound");
        NSString *label = F(@"%d/%d%@%@%@", n, size, n >= size ? @"，已满" : @"", each ? F(@"　每轮 +%d", each) : @"", [e[@"vis"] isEqual:KP] ? @"　仅 KP" : @"");
        [self link:c[@"title"] sub:label image:face(c) tap:nil];
        if (!host) continue;
        void (^advance)(int) = ^(int by) {
            [room run:^{ [host.session act:@"clock" args:Obj(@"action", @"advance", @"title", c[@"id"], @"by", @(by), nil)]; } done:nil];
        };
        [self buttons:@[@[@"退一格", @0, ^{ advance(-1); }], @[@"进一格", @1, ^{ advance(1); }], @[@"修改", @0, ^{ [me push:clockForm(host, e)]; }]]];
    }
    if (host) {
        [self button:@"新建进度钟" style:0 tap:^{ [me push:clockForm(host, nil)]; }];
        if (!s.clocks.count) [self foot:@"用几格进度表示正在逼近的事，例如仪式完成、追兵赶到。"];
        [self head:@"随机表与牌堆"];
        NSArray *tables = host.library.tables;
        for (OD *table in tables) {
            BOOL deck = jbool(table, @"deck");
            int left = deck ? DeskRemaining(table, host.session.state.events) : 0;
            [self link:table[@"title"] sub:deck ? F(@"剩 %d / %d 张", left, DeskCards(table)) : table[@"dice"] tap:nil];
            NSMutableArray *actions = [NSMutableArray new];
            [actions addObject:@[deck ? @"抽牌" : @"抽表", @1, ^{ [me draw:table hidden:NO shuffle:NO]; }]];
            if (t.isKp) [actions addObject:@[@"暗抽", @0, ^{ [me draw:table hidden:YES shuffle:NO]; }]];
            if (deck && left < DeskCards(table)) [actions addObject:@[@"洗牌", @0, ^{ [me draw:table hidden:NO shuffle:YES]; }]];
            [self buttons:actions];
        }
        [self link:@"放到桌上" sub:tables.count ? nil : @"从资料库里挑选随机表和牌堆" tap:^{ [me push:DeskChoose(host)]; }];
    } else if (!s.vote && !_timer && !s.clocks.count) [self empty:@"桌面还是空的。房主可以放上进度钟和倒计时，或发起投票。"];
    [self head:nil];
    NSString *summary = !t.isKp && t.mine.count > 1 ? @"查看公开内容，或切换到自己的座位" : F(@"%d 张卡，%d 条连线", (int)s.pins.count, (int)s.links.count);
    [self link:@"线索墙" sub:summary tap:^{ [me push:WallPage(room)]; }];
}
@end

UIViewController *DeskPage(PlayRoom *room) { return [[DeskPanel alloc] initWithTitle:@"桌面工具" room:room]; }
