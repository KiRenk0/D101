#import "MapCanvas.h"

static NSString *atCell(NSDictionary *t) { return BattleCell(jint(t,@"x"), jint(t,@"y")); }
static BOOL covers(NSDictionary *t, CGPoint p) {
    int k = MapSide(t);
    return CGRectContainsPoint(CGRectMake(jint(t,@"x"), jint(t,@"y"), k, k), p);
}

@interface MapPlace : Panel
@property (nonatomic, copy) NSString *name, *at, *mapId;
@property (nonatomic) int side;
@property (nonatomic) BOOL secret;
@end
@implementation MapPlace
/// 正在填写时不随日志重建
- (void)tableChanged:(BOOL)logChanged {}
- (void)build {
    __weak MapPlace *me = self;
    [self head:@"按角色或战斗序列里的名字匹配"];
    [self field:@"名字" value:_name hint:@"例如食尸鬼" max:60 change:^(NSString *s) { me.name = s; }];
    GameState *game = self.room.t.view.state;
    NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *s in game.investigators) [names addObject:SeatName(s)];
    for (NSDictionary *t in jarr(game.combat,@"order")) if (jtext(t,@"name")) [names addObject:t[@"name"]];
    if (names.count) [self link:@"从角色或战斗序列选择" sub:nil tap:^{
        Menu(@"选择棋子", Each(names, ^id(NSString *n) { return @[n, ^{ me.name = n; [me refresh]; }]; }), -1);
    }];
    [self field:@"坐标" value:_at hint:@"例如 C5" max:4 change:^(NSString *s) { me.at = s; }];
    [self number:@"边长（格）" value:_side min:1 max:4 change:^(int n) { me.side = n; }];
    [self toggle:@"先隐藏" sub:@"只对非玩家棋子生效" on:_secret change:^(BOOL b) { me.secret = b; }];
    [self head:nil];
    [self button:@"放置棋子" style:1 tap:^{
        [me.view endEditing:YES];
        if (!me.name.trimmed.length || !me.at.trimmed.length) Fail(@"请填写名字和坐标");
        HostTable *host = me.room.host;
        if (!host.isKp || ![me.mapId isEqual:host.view.state.activeMap]) Fail(@"地图或身份已变化，请返回地图重试");
        NSDictionary *args = @{@"token":me.name.trimmed, @"to":me.at.trimmed.uppercaseString, @"size":@(me.side), @"hidden":Bool(me.secret)};
        Work(@"正在放置…", NO, ^(Job *job) { [host.session act:@"move_token" args:args]; }, ^{ [me leave]; });
    }];
}
@end

@interface MapPanel : Panel <MapTouch>
@end
@implementation MapPanel {
    MapDesk *_desk;
    MapCanvas *_canvas;
    NSString *_mode, *_shape, *_last, *_origin;
    NSDictionary *_held, *_point;
    int _length;
    BOOL _hide, _tracking, _noRoute;
    CGPoint _from;
    GameState *_game;
    NSArray *_hits;
}
- (void)viewDidLoad {
    _shape = @"circle"; _length = 2;
    _desk = [[MapDesk alloc] initWithFrame:CGRectMake(0,0,320,360)];
    _canvas = _desk.canvas; _canvas.input = self;
    [super viewDidLoad];
    self.tableView.scrollEnabled = NO;
    self.tableView.tableHeaderView = _desk;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect frame = (CGRect){CGPointZero, self.view.bounds.size};
    if (!CGRectEqualToRect(_desk.frame,frame)) {
        _desk.frame = frame;
        self.tableView.tableHeaderView = _desk;
    }
}
- (void)build { [self tableChanged:YES]; }
- (void)tableChanged:(BOOL)changed {
    Table *table = self.room.t;
    if (changed || _game != table.view.state) {
        if (_tracking) [self mapCancel];
        _game = table.view.state;
        NSDictionary *b = _game.board;
        [_canvas showBoard:b game:_game all:table.isKp source:nil];
        _canvas.hidden = !b;
        _desk.empty.hidden = b != nil;
        _desk.empty.text = self.room.host ? @"还没有展开地图。\n可以新建、导入底图或选择已有地图。" : @"房主还没有展开地图。";
        self.title = jtext(b[@"map"],@"title") ?: @"地图";
        NSMutableArray *modes = [NSMutableArray array];
        if (b) {
            if (table.isSpectator) [modes addObject:@"测距"];
            else {
                [modes addObjectsFromArray:@[@"移动", @"测距", @"范围", @"指示"]];
                if (table.isKp && [@[@"manual", @"sight"] containsObject:jstr(b[@"map"], @"fog")]) [modes addObject:@"迷雾"];
            }
        }
        if (!_mode || ![modes containsObject:_mode]) _mode = modes.count ? modes[0] : nil;
        __weak MapPanel *me = self;
        [_desk modes:modes selected:_mode ? [modes indexOfObject:_mode] : 0 change:^(int i) { [me switchTo:modes[i]]; }];
        [self switchTo:_mode];
    }
    NSDictionary *p = table.pointed;
    if (p && _point != p) {
        _point = p;
        long long left = 4000 - (NowMs() - [jnum(p,@"ts") longLongValue]);
        if (left <= 0 || ![_canvas inside:MapXY(p[@"at"])]) return;
        _canvas.ping = p; [_canvas setNeedsDisplay];
        __weak MapCanvas *v = _canvas;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, MIN(left,4000) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (v.ping == p) { v.ping = nil; [v setNeedsDisplay]; }
        });
    }
}
- (void)switchTo:(NSString *)mode {
    _mode = mode;
    [self mapCancel];
    __weak MapPanel *me = self;
    NSMutableArray *items = [NSMutableArray array];
    if (_canvas.board) {
        [items addObject:@[@"全图", ^{ [me fit]; }]];
        if ([mode isEqual:@"移动"]) {
            [items addObject:@[@"棋子", ^{ [me tokens]; }]];
            if (self.room.t.isKp) [items addObject:@[@"放置", ^{ [me place]; }]];
        } else if ([mode isEqual:@"范围"]) {
            [items addObject:@[@"形状", ^{ [me shapeMenu]; }]];
            [items addObject:@[F(@"%d 格",_length), ^{ [me lengthMenu]; }]];
            [items addObject:@[@"命中", ^{ [me showHits]; }]];
        } else if ([mode isEqual:@"迷雾"]) [items addObject:@[_hide ? @"改为揭开" : @"改为遮住", ^{ [me toggleFog]; }]];
    } else if (self.room.host) [items addObject:@[@"新建或导入", ^{ [me edit:NO]; }]];
    if (self.room.host) [items addObject:@[@"地图", ^{ [me maps]; }]];
    [_desk commands:items];
}
- (void)fit { [_canvas fitMap]; }
- (void)toggleFog { _hide = !_hide; [self switchTo:_mode]; }
- (NSDictionary *)shapes { return @{@"circle":@"圆形",@"square":@"方形",@"cone":@"锥形",@"line":@"直线"}; }
- (BOOL)roundShape { return [_shape isEqual:@"circle"] || [_shape isEqual:@"square"]; }
- (void)shapeMenu {
    Menu(@"范围形状", Each(@[@"circle", @"square", @"cone", @"line"], ^id(NSString *s) {
        return @[self.shapes[s], ^{ _shape = s; [self switchTo:_mode]; }];
    }), -1);
}
- (void)lengthMenu {
    Prompt(@"范围大小", @"半径或长度，0 至 60 格", F(@"%d",_length), @"确定", ^(NSString *s) {
        if (![s.trimmed matches:@"[0-9]{1,2}"] || s.intValue > 60) Fail(@"请填写 0 至 60 之间的整数");
        _length = s.intValue; [self switchTo:_mode];
    });
}
- (void)showHits {
    if (!_canvas.area) { Say(@"请先在地图上选择范围"); return; }
    Tell(F(@"范围共 %u 格", _canvas.area.count), _hits.count ? Join(_hits,@"、") : @"范围内没有棋子");
}
- (void)mapCancel {
    _tracking = NO; _noRoute = NO; _held = nil; _last = nil; _hits = nil;
    [_canvas clearMarks];
    NSString *hint = @"";
    if ([_mode isEqual:@"移动"]) hint = self.room.t.isKp ? @"拖动棋子移动，点门开关。双指缩放或平移。" : @"拖动自己的棋子移动。双指缩放，拖空白处平移。";
    if ([_mode isEqual:@"测距"]) hint = @"从一格拖到另一格，查看距离和视线。双指平移。";
    if ([_mode isEqual:@"范围"]) hint = F(@"%@ %d 格，%@。", self.shapes[_shape], _length, self.roundShape ? @"点一下中心查看范围" : @"从起点拖向目标");
    if ([_mode isEqual:@"指示"]) hint = @"点一个格子，全桌都会看到几秒。";
    if ([_mode isEqual:@"迷雾"]) hint = _hide ? @"拖出要遮住的区域。" : @"拖出要揭开的区域。";
    _desk.hint.text = hint;
}

// 房主的切图和编辑使用完整状态，玩家浏览与测量始终用本机可见的状态。
- (void)act:(NSString *)action args:(NSDictionary *)args {
    HostTable *host = self.room.host;
    if (!host || (![action isEqual:@"switch_map"] && !host.isKp)) return;
    NSString *key = _game.activeMap;
    [self.room run:^{
        if (![action isEqual:@"switch_map"] && ![key isEqual:host.session.state.activeMap]) Fail(@"当前地图已切换");
        [host.session act:action args:args];
    } done:nil];
}
- (void)maps {
    GameState *s = self.room.host.session.state;
    NSMutableArray *items = [NSMutableArray arrayWithObject:@[@"新建或导入", ^{ [self edit:NO]; }]];
    if (s.board) [items addObject:@[@"编辑地图", ^{ [self edit:YES]; }]];
    for (NSString *key in s.maps) {
        NSDictionary *m = s.maps[key][@"map"];
        if (![key isEqual:s.activeMap]) [items addObject:@[jstr(m,@"title"), ^{ [self act:@"switch_map" args:@{@"title":key}]; }]];
    }
    if (s.board) [items addObject:@[@"收起地图", ^{ [self act:@"switch_map" args:@{}]; }]];
    Menu(@"地图", items, -1);
}
- (void)edit:(BOOL)existing {
    if (self.room.t.busy) { Say(@"请等当前操作结束后再编辑"); return; }
    void (^open)(void) = ^{ [self push:MapEditPage(self.room, existing ? self.room.host.session.state.board : nil)]; };
    if (existing && !self.room.t.isKp) Confirm(@"可能包含剧透", @"编辑时会看到未探索的区域、暗门和隐藏的敌人。仍要打开吗？", @"打开", NO, open);
    else open();
}
- (void)place {
    MapPlace *page = [[MapPlace alloc] initWithTitle:@"放置棋子" room:self.room];
    page.side = 1; page.mapId = _game.activeMap;
    [self push:page];
}
- (BOOL)mine:(NSDictionary *)token {
    Table *t = self.room.t;
    return !t.isSpectator && (t.isKp || [t.mine containsObject:jstr(token,@"seatId")]);
}
- (void)tokens {
    NSArray *items = Each(jarr(_canvas.board,@"tokens"), ^id(NSDictionary *t) {
        if (![self mine:t]) return nil;
        return @[F(@"%@  %@", t[@"name"], atCell(t)), ^{ [self tokenMenu:t]; }];
    });
    if (items.count) Menu(@"选择棋子", items, -1); else Say(@"还没有可以移动的棋子");
}
- (void)tokenMenu:(NSDictionary *)t {
    _canvas.selected = t[@"id"]; [_canvas setNeedsDisplay];
    NSString *name = F(@"%@  %@", t[@"name"], atCell(t));
    NSMutableArray *items = [NSMutableArray arrayWithObject:@[@"移到…", ^{
        Prompt(name, @"填写目标格子，例如 C5", @"", @"移动", ^(NSString *s) { [self go:t to:s.trimmed.uppercaseString force:NO]; });
    }]];
    if (self.room.t.isKp) {
        if (_game.combat) [items addObject:@[@"直接放到…", ^{
            Prompt(name, @"直接放置，不计算路径和移动力", @"", @"放置", ^(NSString *s) { [self go:t to:s.trimmed.uppercaseString force:YES]; });
        }]];
        if (!jtext(t,@"seatId")) [items addObject:@[jbool(t,@"hidden") ? @"现身" : @"隐藏", ^{
            [self act:@"move_token" args:@{@"token":t[@"id"], @"hidden":Bool(!jbool(t,@"hidden"))}];
        }]];
        [items addObject:@[@"移除棋子", ^{ [self act:@"move_token" args:@{@"token":t[@"id"],@"remove":@YES}]; }]];
    }
    Menu(name, items, self.room.t.isKp ? (int)items.count - 1 : -1);
}
- (void)go:(NSDictionary *)t to:(NSString *)coord force:(BOOL)force {
    if (![self mine:t] || !coord.length) return;
    if (![jarr(_canvas.board,@"tokens") containsObject:t]) { Say(@"棋子已发生变化，请重新选择"); return; }
    Table *table = self.room.t;
    if (table.isKp) [self act:@"move_token" args:@{@"token":t[@"id"], @"to":coord, @"force":Bool(force)}];
    else [self.room run:^{ [table stepToken:t[@"seatId"] to:coord]; } done:nil];
}

- (NSDictionary *)doorAt:(CGPoint)p {
    if (!self.room.t.isKp) return nil;
    CGFloat x = p.x - floorf(p.x), y = p.y - floorf(p.y);
    BOOL n = MIN(y,1-y) <= MIN(x,1-x);
    if (MIN(MIN(y,1-y),MIN(x,1-x)) > 0.25) return nil;
    int u = n ? floorf(p.x) : roundf(p.x), v = n ? roundf(p.y) : floorf(p.y);
    return First(jarr(_canvas.board[@"map"],@"edges"), ^BOOL(NSDictionary *e) {
        return jint(e,@"x") == u && jint(e,@"y") == v && [e[@"side"] isEqual:n ? @"n" : @"w"] && [e[@"kind"] isEqual:@"door"];
    });
}
- (void)doorMenu:(NSDictionary *)e {
    int x = jint(e,@"x"), y = jint(e,@"y");
    NSDictionary *m = _canvas.board[@"map"];
    NSString *side = jstr(e,@"side");
    if (x == jint(m,@"width")) { x--; side = @"e"; }
    if (y == jint(m,@"height")) { y--; side = @"s"; }
    NSString *at = BattleCell(x,y);
    BOOL open = jbool(e,@"open");
    NSMutableArray *items = [NSMutableArray arrayWithObject:@[open ? @"关门" : @"开门", ^{
        [self act:@"map_door" args:@{@"at":at,@"side":side,@"open":Bool(!open)}];
    }]];
    if (jbool(e,@"secret")) [items addObject:@[@"让玩家发现暗门", ^{ [self act:@"map_door" args:@{@"at":at,@"side":side,@"reveal":@YES}]; }]];
    Menu(at,items,-1);
}
- (BOOL)mapBegin:(CGPoint)p {
    [self mapCancel];
    _from = p; _origin = MapCoord(p);
    if ([_mode isEqual:@"移动"]) {
        for (NSDictionary *t in [jarr(_canvas.board,@"tokens") reverseObjectEnumerator]) if (covers(t,p)) {
            _canvas.selected = t[@"id"]; [_canvas setNeedsDisplay];
            _desk.hint.text = F(@"%@  %@", t[@"name"], atCell(t));
            if ([self mine:t]) _held = t;
            break;
        }
        if (!_held && ![self doorAt:p]) {
            for (NSDictionary *l in jarr(_canvas.board[@"map"],@"labels")) {
                if (jint(l,@"x") == floorf(p.x) && jint(l,@"y") == floorf(p.y)) {
                    _desk.hint.text = F(@"%@  %@", _origin, jstr(l,@"text"));
                    break;
                }
            }
            return NO;
        }
    }
    _tracking = YES;
    [self mapDrag:p];
    return YES;
}
- (void)mapDrag:(CGPoint)p {
    if (!_tracking || ![_canvas inside:p]) return;
    NSString *to = MapCoord(p);
    if ([_last isEqual:to]) return;
    _last = to;
    NSDictionary *m = _canvas.board[@"map"];
    NSString *error = Try(^{
        if (_held && ![to isEqual:_origin]) {
            BOOL player = !self.room.t.isKp;
            NSDictionary *path = BattlePath(_game, _held, to, player);
            _noRoute = path == nil;
            NSNumber *left = BattleLeft(_game, _held);
            int cost = jint(path,@"cost");
            _canvas.route = [@[atCell(_held)] arrayByAddingObjectsFromArray:path ? jarr(path,@"cells") : @[to]];
            _canvas.blocked = !path || (left && left.intValue < cost);
            NSString *remain = left ? F(@"，剩 %d 格",MAX(0,left.intValue-cost)) : @"";
            _desk.hint.text = path ? F(@"%@  %@%@", to, BattleLength(m,cost), remain) : player ? @"走不到这里" : @"没有可行路线，松手可选择直接放置";
        } else if (_held) _canvas.route = nil;
        else if ([_mode isEqual:@"测距"]) {
            _canvas.route = @[_origin,to];
            _canvas.blocked = !BattleSees(m,_origin,to);
            _desk.hint.text = F(@"%@ 至 %@  %@，%@", _origin,to,BattleLength(m,BattleDistance(_origin,to,1,1)), _canvas.blocked ? @"视线被挡" : @"视线通畅");
        } else if ([_mode isEqual:@"范围"]) {
            _canvas.area = nil;
            _canvas.area = [NSSet setWithArray:BattleArea(m,_shape,self.roundShape ? to : _origin,_length,to)];
            _hits = Each(jarr(_canvas.board,@"tokens"), ^id(NSDictionary *t) {
                for (int y = 0; y < MapSide(t); y++) for (int x = 0; x < MapSide(t); x++)
                    if ([_canvas.area containsObject:BattleCell(jint(t,@"x")+x,jint(t,@"y")+y)]) return t[@"name"];
                return nil;
            });
            _desk.hint.text = F(@"范围共 %u 格，%@",_canvas.area.count,_hits.count ? Join(_hits,@"、") : @"没有棋子");
        } else if ([_mode isEqual:@"迷雾"]) _canvas.box = MapBox(_from,p);
    });
    if (error) _desk.hint.text = error;
    [_canvas setNeedsDisplay];
}
- (void)mapEnd:(CGPoint)p {
    if (!_tracking || ![_canvas inside:p]) { [self mapCancel]; return; }
    [self mapDrag:p];
    _tracking = NO;
    if ([_mode isEqual:@"测距"] || [_mode isEqual:@"范围"]) return;
    NSString *to = MapCoord(p);
    NSDictionary *t = _held;
    if ([_mode isEqual:@"迷雾"]) [self act:@"reveal_map" args:@{@"from":_origin,@"to":to,@"hide":Bool(_hide)}];
    else if ([_mode isEqual:@"指示"]) {
        Table *table = self.room.t;
        [self.room run:^{ [table point:to]; } done:nil];
    } else if ([to isEqual:_origin]) {
        NSDictionary *door = [self doorAt:p];
        if (door) [self doorMenu:door]; else if (t) [self tokenMenu:t];
    } else if (t && ![to isEqual:atCell(t)]) {
        if (self.room.t.isKp && _game.combat && _noRoute) {
            Confirm(@"没有可行路线", F(@"直接将%@放到 %@？", t[@"name"],to), @"放置", NO, ^{ [self go:t to:to force:YES]; });
        } else [self go:t to:to force:NO];
    }
    [self mapCancel];
}
@end

UIViewController *MapPage(PlayRoom *room) { return [[MapPanel alloc] initWithTitle:@"地图" room:room]; }
