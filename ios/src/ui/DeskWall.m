// 线索墙。只画手机屏幕里的部分，避免为整面墙分配高清位图。
#import "DeskUi.h"
#import "Play.h"

static NSString *kindName(NSString *kind) {
    return @{@"note":@"便签", @"person":@"人物", @"place":@"地点", @"clue":@"线索", @"handout":@"手书"}[kind] ?: @"卡片";
}
static BOOL secret(OD *e) { return e[@"vis"] && ![e[@"vis"] isEqual:@"public"]; }
static NSString *pinName(OD *e) { return jtext(e[@"pin"], @"title") ?: Cut(jstr(e[@"pin"], @"text"), 18); }
static OD *byId(NSArray *pins, NSString *pid) { return First(pins, ^BOOL(OD *e) { return [e[@"pin"][@"id"] isEqual:pid]; }); }
static CGRect pinRect(OD *e) { return CGRectMake(jint(e[@"pin"], @"x"), jint(e[@"pin"], @"y"), 190, 120); }
static CGPoint nail(CGRect r) { return CGPointMake(CGRectGetMidX(r), r.origin.y + 12); }
static OD *freeSpot(NSArray *pins) {
    // 先排两列，满后往右放。卡片尺寸和坐标系与其他端一致。
    for (int i = 0; i < 360; i++) {
        int x = 20 + (i / 40 * 2 + i % 2) * 220, y = 20 + i / 2 % 20 * 150;
        CGRect rect = CGRectMake(x, y, 190, 120);
        if (!First(pins, ^BOOL(OD *e) { return CGRectIntersectsRect(rect, pinRect(e)); })) return Obj(@"x", @(x), @"y", @(y), nil);
    }
    return Obj(@"x", @20, @"y", @20, nil);
}
static OD *pinSource(GameState *s, OD *pin, NSString *seat) {
    NSString *ref = jtext(pin, @"ref");
    if (!ref) return nil;
    BOOL clue = [pin[@"kind"] isEqual:@"clue"];
    return First(clue ? s.clues : s.handouts, ^BOOL(OD *e) {
        return [e[clue ? @"clueId" : @"handoutId"] isEqual:ref] && CanSee(e[@"vis"], seat);
    });
}
static NSString *pinBody(OD *pin, OD *src) {
    return src ? jstr(src, [pin[@"kind"] isEqual:@"clue"] ? @"text" : @"caption") : jstr(pin, @"text");
}

// 画布以逻辑坐标记录拖动。只有松手才写入一条事件。
@interface WallCanvas : UIView
@property (nonatomic, strong) NSArray *pins, *links;
@property (nonatomic, strong) NSDictionary *bodies;
@property (nonatomic, copy) void (^choose)(OD *e), (^move)(OD *e, int x, int y), (^link)(OD *a, OD *b);
@property (nonatomic, strong) UIPanGestureRecognizer *pan;
@property (nonatomic) BOOL readOnly, linking;
- (void)fit;
@end
@implementation WallCanvas {
    CGFloat _scale;
    CGPoint _origin, _start, _cursor;
    OD *_moving;
    CGRect _drop;
}
- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _scale = 1;
    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    _pan.maximumNumberOfTouches = 1;
    [self addGestureRecognizer:_pan];
    [self addGestureRecognizer:[[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(zoom:)]];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)]];
    self.backgroundColor = DarkTheme() ? Hex(0x302920) : Hex(0xa97443);
    self.clipsToBounds = YES;
    return self;
}
- (void)fit {
    CGRect box = CGRectNull;
    for (OD *e in _pins) box = CGRectUnion(box, pinRect(e));
    if (CGRectIsNull(box)) return;
    box = CGRectInset(box, -16, -16);
    _scale = MIN(1.2, MIN(self.bounds.size.width / box.size.width, self.bounds.size.height / box.size.height));
    _origin = CGPointMake(CGRectGetMidX(self.bounds) - CGRectGetMidX(box) * _scale, CGRectGetMidY(self.bounds) - CGRectGetMidY(box) * _scale);
    [self setNeedsDisplay];
}
- (CGPoint)point:(CGPoint)p { return CGPointMake((p.x - _origin.x) / _scale, (p.y - _origin.y) / _scale); }
- (OD *)hit:(CGPoint)p {
    for (OD *e in _pins.reverseObjectEnumerator) if (CGRectContainsPoint(pinRect(e), p)) return e;
    return nil;
}
- (void)tap:(UITapGestureRecognizer *)g {
    OD *e = [self hit:[self point:[g locationInView:self]]];
    if (e) _choose(e);
}
- (void)zoom:(UIPinchGestureRecognizer *)g {
    CGPoint at = [g locationInView:self], focus = [self point:at];
    _scale = MAX(0.05, MIN(3, _scale * g.scale));
    _origin = CGPointMake(at.x - focus.x * _scale, at.y - focus.y * _scale);
    g.scale = 1;
    [self setNeedsDisplay];
}
- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint delta = [g translationInView:self], now = [g locationInView:self];
    _cursor = [self point:now];
    if (g.state == UIGestureRecognizerStateBegan) {
        _start = _origin;
        _moving = _readOnly ? nil : [self hit:[self point:CGPointMake(now.x - delta.x, now.y - delta.y)]];
    }
    if (!_moving) _origin = CGPointMake(_start.x + delta.x, _start.y + delta.y);
    else if (!_linking) {
        _drop = pinRect(_moving);
        _drop.origin.x = Clamp(roundf(_drop.origin.x + delta.x / _scale), 0, DeskWallWidth);
        _drop.origin.y = Clamp(roundf(_drop.origin.y + delta.y / _scale), 0, DeskWallHeight);
    }
    if (g.state == UIGestureRecognizerStateEnded && _moving) {
        if (_linking) {
            OD *target = [self hit:_cursor];
            if (target && target != _moving) _link(_moving, target);
        } else if (!CGRectEqualToRect(pinRect(_moving), _drop)) _move(_moving, _drop.origin.x, _drop.origin.y);
    }
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) _moving = nil;
    [self setNeedsDisplay];
}
- (CGRect)frameFor:(OD *)e { return _moving == e && !_linking ? _drop : pinRect(e); }
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextTranslateCTM(c, _origin.x, _origin.y);
    CGContextScaleCTM(c, _scale, _scale);
    CGRect visible = CGContextGetClipBoundingBox(c);
    // 软木板的小孔随画布一起移动。
    if (_scale > 0.25) {
        [[UIColor colorWithWhite:0 alpha:0.20] setFill];
        for (CGFloat x = floor(visible.origin.x / 24) * 24; x < CGRectGetMaxX(visible); x += 24)
            for (CGFloat y = floor(visible.origin.y / 24) * 24; y < CGRectGetMaxY(visible); y += 24)
                CGContextFillEllipseInRect(c, CGRectMake(x, y, 2, 2));
    }
    NSMutableDictionary *pins = [NSMutableDictionary new];
    for (OD *e in _pins) pins[jstr(e[@"pin"], @"id")] = e;
    for (OD *e in _pins) {
        CGRect r = [self frameFor:e];
        if (!CGRectIntersectsRect(r, visible)) continue;
        OD *p = e[@"pin"];
        [[UIColor colorWithWhite:0 alpha:0.28] setFill];
        CGContextFillRect(c, CGRectOffset(r, 2, 4));
        [(secret(e) ? Hex(0xf8d6c5) : Hex(0xffefbd)) setFill];
        CGContextFillRect(c, r);
        if (_scale < 0.25) continue;
        CGFloat x = r.origin.x + 10, y = r.origin.y;
        [Hex(0x6d4722) set];
        [F(@"%@%@", kindName(p[@"kind"]), secret(e) ? @" · 私密" : @"") drawAtPoint:CGPointMake(x, y + 6) withFont:[UIFont boldSystemFontOfSize:12]];
        [Hex(0x312515) set];
        [pinName(e) drawInRect:CGRectMake(x, y + 26, 170, 21) withFont:[UIFont boldSystemFontOfSize:16] lineBreakMode:NSLineBreakByTruncatingTail];
        NSString *text = _bodies[p[@"id"]];
        if (!jtext(p, @"title")) text = text.length > 18 ? [text substringFromIndex:18] : @"";
        [Cut(text, 100) drawInRect:CGRectMake(x, y + 51, 170, 61) withFont:[UIFont systemFontOfSize:14] lineBreakMode:NSLineBreakByTruncatingTail];
    }
    // 线绳连到图钉。推理全文在卡片详情里查看。
    CGContextSetLineWidth(c, MAX(2.5, 1 / _scale));
    [Hex(0x971f16) setStroke];
    for (OD *e in _links) {
        OD *a = pins[e[@"link"][@"from"]], *b = pins[e[@"link"][@"to"]];
        if (!a || !b) continue;
        CGPoint p = nail([self frameFor:a]), q = nail([self frameFor:b]);
        CGContextMoveToPoint(c, p.x, p.y);
        CGContextAddLineToPoint(c, q.x, q.y);
    }
    if (_moving && _linking) {
        CGPoint p = nail(pinRect(_moving));
        CGContextMoveToPoint(c, p.x, p.y);
        CGContextAddLineToPoint(c, _cursor.x, _cursor.y);
    }
    CGContextStrokePath(c);
    for (OD *e in _pins) {
        CGPoint p = nail([self frameFor:e]);
        [Hex(0x841911) setFill];
        CGContextFillEllipseInRect(c, CGRectMake(p.x - 6, p.y - 6, 12, 12));
        [Hex(0xffb599) setFill];
        CGContextFillEllipseInRect(c, CGRectMake(p.x - 3, p.y - 4, 4, 4));
    }
}
@end

// 共用屏幕时先给大家看公开的卡。切换到自己的座位后才能操作私密内容。
static NSString *viewer(Table *t, NSString *selected) {
    if (t.isKp) return KP;
    if (t.isSpectator) return @"";
    NSArray *mine = t.mine;
    return mine.count == 1 ? mine[0] : [mine containsObject:selected ?: @""] ? selected : @"";
}
static NSString *author(Table *t, NSString *seat) { return seat.length ? seat : t.mine.firstObject; }
static NSArray *visible(NSArray *posted, NSString *seat) {
    return Where(posted, ^BOOL(OD *e) { return CanSee(e[@"vis"], seat); });
}
static void sendWall(Panel *p, NSString *seat, OD *args, BOOL leave) {
    Table *t = p.room.t;
    NSString *sid = author(t, seat);
    [p.room run:^{ [t wall:sid args:args]; } done:^(BOOL ok) {
        if (ok && leave && p.navigationController.topViewController == p) [p leave];
    }];
}
static DeskForm *noteForm(Table *t, NSString *seat, NSArray *pins, OD *old) {
    NSString *sid = author(t, seat);
    OD *args = old ? Obj(@"action", @"edit", @"id", old[@"id"], @"title", old[@"title"], @"text", old[@"text"], nil) : With(freeSpot(pins), @"action", @"pin", @"kind", @"note", nil);
    return DeskEdit(old ? @"编辑卡片" : @"写一张卡", old ? @"保存" : @"钉上", args, ^(DeskForm *p, OD *v) {
        if (!old) [p segments:@[@[@"note", @"便签"], @[@"person", @"人物"], @[@"place", @"地点"]] value:v[@"kind"] change:^(NSString *kind) { v[@"kind"] = kind; }];
        [p field:@"标题" value:jstr(v, @"title") hint:@"可以留空" max:80 change:^(NSString *s) { v[@"title"] = s; }];
        [p area:@"内容" value:jstr(v, @"text") hint:@"写下发现或推理" max:500 change:^(NSString *s) { v[@"text"] = s; }];
        if (!old && seat.length) [p toggle:t.isKp ? @"仅 KP 可见" : @"仅自己和 KP 可见" sub:nil on:jbool(v, @"secret") change:^(BOOL on) { v[@"secret"] = Bool(on); }];
        if (!old && !seat.length) [p foot:@"这张卡会公开。写私人便签前，请先切换到自己的座位。"];
    }, ^(OD *v) { [t wall:sid args:v]; });
}
static DeskForm *lineForm(Table *t, NSString *seat, OD *from, OD *to, OD *old) {
    NSString *sid = author(t, seat);
    OD *args = old ? Obj(@"action", @"edit", @"id", old[@"id"], @"text", old[@"text"], nil) : Obj(@"action", @"link", @"from", from[@"pin"][@"id"], @"to", to[@"pin"][@"id"], nil);
    return DeskEdit(old ? @"修改连线" : @"连线", old ? @"保存" : @"连接", args, ^(DeskForm *p, OD *v) {
        [p text:F(@"%@ — %@", pinName(from), pinName(to))];
        [p area:@"推理" value:jstr(v, @"text") hint:@"两者有什么关系？可以留空" max:200 change:^(NSString *s) { v[@"text"] = s; }];
        [p foot:@"连线和推理只对能同时看到这两张卡的人可见。"];
        if (old) {
            [p head:nil];
            [p button:@"拆掉连线" style:2 tap:^{
                Confirm(@"拆掉这条连线？", nil, @"拆掉", YES, ^{
                    v[@"action"] = @"remove";
                    [p submit];
                    v[@"action"] = @"edit";
                });
            }];
        }
    }, ^(OD *v) { [t wall:sid args:v]; });
}

@interface WallSources : Panel
@property (nonatomic, copy) NSString *seat;
@end
@implementation WallSources
- (void)build {
    Table *t = self.room.t;
    GameState *s = t.view.state;
    NSString *seat = viewer(t, _seat);
    NSArray *pins = visible(s.pins, seat);
    OD *spot = freeSpot(pins);
    int n = 0;
    for (NSString *kind in @[@"clue", @"handout"]) {
        BOOL clue = [kind isEqual:@"clue"];
        for (OD *src in visible(clue ? s.clues : s.handouts, seat)) {
            NSString *ref = jtext(src, clue ? @"clueId" : @"handoutId");
            if (!ref || First(pins, ^BOOL(OD *e) { return [e[@"pin"][@"ref"] isEqual:ref] && [e[@"pin"][@"kind"] isEqual:kind]; })) continue;
            OD *msg = With(spot, @"action", @"pin", @"kind", kind, @"ref", ref, nil);
            [self link:jstr(src, @"title") sub:F(@"%@ · %@", kindName(kind), secret(src) ? @"保留原来的可见范围" : @"公开") tap:^{ sendWall(self, seat, msg, YES); }];
            n++;
        }
    }
    if (!n) [self empty:@"还没有可以钉上来的线索或手书。已经在墙上的卡不会重复列出。"];
}
@end

@interface WallDetail : Panel
@property (nonatomic, copy) NSString *seat, *pid;
@end
@implementation WallDetail
- (void)build {
    Table *t = self.room.t;
    GameState *s = t.view.state;
    NSString *seat = viewer(t, _seat), *pid = _pid;
    NSArray *pins = visible(s.pins, seat);
    OD *e = byId(pins, pid), *p = e[@"pin"];
    if (!e) { [self empty:@"这张卡已经不在墙上了。"]; return; }
    OD *src = pinSource(s, p, seat);
    NSString *body = pinBody(p, src);
    NSString *mark = @"公开";
    if (secret(e)) {
        NSArray *names = Each(jstrs(e[@"vis"], @"seats"), ^id(NSString *sid) { return SeatName([s seat:sid]) ?: sid; });
        mark = names.count ? F(@"仅 %@ 和 KP 可见", Join(names, @"、")) : @"仅 KP 可见";
    }
    [self head:F(@"%@ · %@", kindName(p[@"kind"]), mark)];
    if (jtext(p, @"title")) [self text:p[@"title"]];
    if (body.length) [self story:body];
    if (jtext(src, @"image")) {
        UIImage *image = HandoutThumb(src, 300, 260);
        if (image) {
            UIImageView *picture = [[UIImageView alloc] initWithImage:image];
            picture.contentMode = UIViewContentModeScaleAspectFit;
            picture.frame = CGRectMake(0, 0, 300, 260);
            [self view:picture height:260 plain:YES];
        }
    }
    if (!t.isSpectator && !jtext(p, @"ref")) [self button:@"编辑卡片" style:0 tap:^{ [self push:noteForm(t, seat, pins, p)]; }];
    NSMutableSet *joined = [NSMutableSet setWithObject:pid];
    [self head:@"关联与推理"];
    for (OD *event in visible(s.links, seat)) {
        OD *l = event[@"link"];
        NSString *peer = [l[@"from"] isEqual:pid] ? l[@"to"] : [l[@"to"] isEqual:pid] ? l[@"from"] : nil;
        if (!peer) continue;
        OD *other = byId(pins, peer);
        if (!other) continue;
        [joined addObject:peer];
        void (^tap)(void) = ^{ [self push:lineForm(t, seat, e, other, l)]; };
        if (t.isSpectator) tap = nil;
        [self link:pinName(other) sub:jtext(l, @"text") ?: @"已连接" tap:tap];
    }
    if (joined.count == 1) [self text:@"还没有连线。"];
    if (t.isSpectator) return;
    NSArray *choices = Each(pins, ^id(OD *o) {
        NSString *otherId = o[@"pin"][@"id"];
        return [joined containsObject:otherId] ? nil : @[otherId, pinName(o)];
    });
    if (choices.count) [self pick:@"连到…" options:choices value:nil change:^(NSString *v) {
        // 等选择页退出的动画做完再打开下一页
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self push:lineForm(t, seat, e, byId(pins, v), nil)]; });
    }];
    [self head:nil];
    [self button:@"从墙上取下" style:2 tap:^{
        Confirm(@"取下这张卡？", @"与它相连的线也会拆掉。原来的线索和手书会保留。", @"取下", YES, ^{ sendWall(self, seat, Obj(@"action", @"remove", @"id", pid, nil), YES); });
    }];
}
@end

@interface WallPanel : Panel
@property (nonatomic, copy) NSString *selected;
@end
@implementation WallPanel {
    WallCanvas *_canvas;
    BOOL _linking;
}
- (void)openPin:(OD *)e seat:(NSString *)seat {
    WallDetail *d = [[WallDetail alloc] initWithTitle:@"卡片详情" room:self.room];
    d.pid = e[@"pin"][@"id"];
    d.seat = seat;
    [self push:d];
}
- (void)build {
    __weak WallPanel *me = self;
    Table *t = self.room.t;
    GameState *s = t.view.state;
    NSString *seat = viewer(t, _selected);
    NSArray *pins = visible(s.pins, seat);
    if (!t.isKp && !t.isSpectator && t.mine.count > 1) {
        NSArray *opts = Each(t.mine, ^id(NSString *sid) { return @[sid, SeatName([s seat:sid])]; });
        [self pick:@"查看范围" options:[@[@[@"", @"只看公开内容"]] arrayByAddingObjectsFromArray:opts] value:seat change:^(NSString *v) {
            void (^use)(void) = ^{ me.selected = v; [me refresh]; };
            if (!v.length) use();
            else Confirm(@"查看私人内容？", @"请把手机交给这个座位的玩家。看完后可切回公开内容。", @"查看", NO, use);
        }];
    }
    if (!t.isSpectator) {
        [self buttons:@[@[@"写卡片", @1, ^{ [me push:noteForm(t, seat, pins, nil)]; }], @[@"钉线索或手书", @0, ^{
            WallSources *sources = [[WallSources alloc] initWithTitle:@"选择来源" room:me.room];
            sources.seat = seat;
            [me push:sources];
        }]]];
    }
    if (!pins.count) {
        self.navigationItem.rightBarButtonItem = nil;
        _canvas.pins = @[];
        _canvas.bodies = nil;
        _canvas.links = nil;
        [self empty:t.isSpectator ? @"线索墙还是空的。" : @"把线索、手书、人物和地点钉上来，再用连线记录推理。"];
        return;
    }
    if (!_canvas) {
        _canvas = [[WallCanvas alloc] initWithFrame:CGRectMake(0, 0, 300, 226)];
        [self.tableView.panGestureRecognizer requireGestureRecognizerToFail:_canvas.pan];
    }
    self.navigationItem.rightBarButtonItem = BarButton(@"看全图", NO, ^{ [me fit]; });
    if (!t.isSpectator && pins.count > 1) {
        [self segments:@[@[@"move", @"移动"], @[@"link", @"连线"]] value:_linking ? @"link" : @"move" change:^(NSString *mode) { _linking = [mode isEqual:@"link"]; }];
    }
    NSMutableDictionary *bodies = [NSMutableDictionary new];
    for (OD *e in pins) {
        OD *p = e[@"pin"];
        bodies[p[@"id"]] = pinBody(p, pinSource(s, p, seat));
    }
    BOOL fit = _canvas.pins.count != pins.count;
    _canvas.pins = pins;
    _canvas.links = visible(s.links, seat);
    _canvas.bodies = bodies;
    _canvas.readOnly = t.isSpectator;
    _canvas.linking = _linking && pins.count > 1 && !t.isSpectator;
    _canvas.choose = ^(OD *e) { [me openPin:e seat:seat]; };
    _canvas.move = ^(OD *e, int x, int y) { sendWall(me, seat, Obj(@"action", @"move", @"id", e[@"pin"][@"id"], @"x", @(x), @"y", @(y), nil), NO); };
    _canvas.link = ^(OD *a, OD *b) { [me push:lineForm(t, seat, a, b, nil)]; };
    if (fit) [_canvas fit];
    [_canvas setNeedsDisplay];
    [self view:_canvas height:226 plain:YES];
    [self foot:t.isSpectator ? @"双指缩放，拖动平移，点卡片查看。" : _canvas.linking ? @"从一张卡拖到另一张卡，写下两者的关系。" : @"点卡片查看，拖动卡片调整位置。双指缩放，拖空白处平移。"];
    [self head:F(@"墙上的卡片（%d）", (int)pins.count)];
    for (OD *e in pins) {
        [self link:pinName(e) sub:F(@"%@%@", kindName(e[@"pin"][@"kind"]), secret(e) ? @" · 私密" : @"") tap:^{ [me openPin:e seat:seat]; }];
    }
}
- (void)fit { [_canvas fit]; }
@end

UIViewController *WallPage(PlayRoom *room) { return [[WallPanel alloc] initWithTitle:@"线索墙" room:room]; }
