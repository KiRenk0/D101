#import "MapCanvas.h"
#import "Coc.h"

CGPoint MapXY(NSString *s) {
    int x = 0, y = 0;
    if ([s isKindOfClass:[NSString class]] && s.length <= 4) {
        for (int i = 0; i < s.length; i++) {
            unichar c = [s characterAtIndex:i];
            if (c >= 'A' && c <= 'Z' && !y) x = 26 * x + c - 'A' + 1;
            else if (c >= '0' && c <= '9') y = 10 * y + c - '0';
            else return CGPointMake(-1, -1);
        }
    }
    return CGPointMake(x - 1, y - 1);
}
NSString *MapCoord(CGPoint p) { return BattleCell(floorf(p.x), floorf(p.y)); }
CGRect MapBox(CGPoint a, CGPoint b) {
    int x = floorf(a.x), y = floorf(a.y), u = floorf(b.x), v = floorf(b.y);
    return CGRectMake(MIN(x, u), MIN(y, v), abs(x - u) + 1, abs(y - v) + 1);
}
int MapSide(NSDictionary *t) { return Clamp(jintOr(t, @"size", 1), 1, 4); }

@implementation MapDesk {
    UISegmentedControl *_modes;
    OnInt _change;
    NSArray *_buttons;
}
- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = Backdrop();
    _canvas = [[MapCanvas alloc] initWithFrame:CGRectZero];
    [self addSubview:_canvas];
    _hint = Label(@"", [UIFont boldSystemFontOfSize:12], OnBack());
    _hint.shadowColor = Emboss(); _hint.shadowOffset = CGSizeMake(0, 1);
    _hint.numberOfLines = 2;
    [self addSubview:_hint];
    _empty = Label(@"", [UIFont boldSystemFontOfSize:16], OnBack());
    _empty.numberOfLines = 0; _empty.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_empty];
    return self;
}
- (void)modes:(NSArray *)names selected:(int)i change:(OnInt)change {
    [_modes removeFromSuperview];
    _modes = nil;
    _change = change;
    if (names.count > 1) {
        _modes = [[UISegmentedControl alloc] initWithItems:names];
        _modes.frame = CGRectMake(6, 5, MAX(1, self.bounds.size.width - 12), 34);
        [_modes setTitleTextAttributes:@{UITextAttributeFont:[UIFont boldSystemFontOfSize:names.count > 5 ? 12 : 14]} forState:UIControlStateNormal];
        _modes.selectedSegmentIndex = i >= 0 && i < (int)names.count ? i : UISegmentedControlNoSegment;
        SkinSegments(_modes);
        [_modes addTarget:self action:@selector(choseMode) forControlEvents:UIControlEventValueChanged];
        [self addSubview:_modes];
    }
    [self setNeedsLayout];
}
- (void)choseMode { if (_change && _modes.selectedSegmentIndex >= 0) _change(_modes.selectedSegmentIndex); }
- (void)commands:(NSArray *)items {
    for (UIView *v in _buttons) [v removeFromSuperview];
    _buttons = Each(items, ^id(NSArray *item) {
        UIButton *b = GlossButton(item[0], 0, item[1]);
        b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [self addSubview:b];
        return b;
    });
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, top = _modes ? 44 : 0;
    _modes.frame = CGRectMake(6, 5, w - 12, 34);
    _canvas.frame = CGRectMake(0, top, w, MAX(0, h - top - 84));
    _hint.frame = CGRectMake(9, h - 83, w - 18, 36);
    _empty.frame = CGRectMake(24, 0, w - 48, MAX(0, h - 54));
    CGFloat bw = (w - 6) / MAX(1u, _buttons.count);
    int i = 0;
    for (UIButton *b in _buttons) b.frame = CGRectMake(roundf(6 + bw * i++), h - 46, bw - 6, 40);
}
@end

static void stroke(CGContextRef c, CGPoint a, CGPoint b, UIColor *ink, CGFloat width) {
    CGContextSetStrokeColorWithColor(c, ink.CGColor);
    CGContextSetLineWidth(c, width);
    CGContextMoveToPoint(c, a.x, a.y); CGContextAddLineToPoint(c, b.x, b.y); CGContextStrokePath(c);
}
static void caption(NSString *s, CGPoint p, UIColor *ink, CGFloat limit) {
    UIFont *f = [UIFont boldSystemFontOfSize:11];
    CGFloat w = MIN(limit, ceilf([s sizeWithFont:f].width) + 6);
    CGRect r = CGRectMake(roundf(p.x - w / 2), roundf(p.y - 8), w, 16);
    [[UIColor colorWithWhite:1 alpha:0.9] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:3] fill];
    [ink set];
    [s drawInRect:CGRectInset(r, 2, 1) withFont:f lineBreakMode:NSLineBreakByTruncatingTail alignment:NSTextAlignmentCenter];
}

@implementation MapCanvas {
    GameState *_game;
    BOOL _all, _fitted, _acting, _multi, _loading;
    int _w, _h;
    CGFloat _scale, _span;
    CGPoint _origin, _finger;
    UIImage *_picture;
    NSDictionary *_sheet;
    NSData *_fog;
    OD *_health;
}
- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.multipleTouchEnabled = YES;
    self.contentMode = UIViewContentModeRedraw;
    self.backgroundColor = Hex(0x313b47);
    self.clipsToBounds = YES;
    _fitted = YES;
    return self;
}
- (void)clearMarks {
    _box = CGRectZero; _route = nil; _area = nil; _blocked = NO;
    [self setNeedsDisplay];
}
// 底图按内容复用，防止切换可见范围时显示上一张图的格子。只允许一张在后台拼合。
- (void)loadSheetFrom:(NSDictionary *)prior base:(UIImage *)base {
    if (_loading || _picture || !_sheet) return;
    _loading = YES;
    NSDictionary *sheet = _sheet;
    __weak MapCanvas *me = self;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool {
        __block UIImage *image;
        NSString *error = Try(^{ image = MapJoin(sheet, prior, base); });
        OnMain(^{
            MapCanvas *v = me;
            if (!v) return;
            v->_loading = NO;
            if (v->_sheet != sheet) { [v loadSheetFrom:nil base:nil]; return; }
            v->_picture = image;
            if (error && v.window) Say(error);
            [v setNeedsDisplay];
        });
    } });
}
- (void)showBoard:(NSDictionary *)board game:(GameState *)game all:(BOOL)all source:(UIImage *)image {
    NSDictionary *m = board[@"map"], *old = _board[@"map"];
    int w = Clamp(jint(m, @"width"), 0, 60), h = Clamp(jint(m, @"height"), 0, 60);
    BOOL reset = _w != w || _h != h || ![jstr(m, @"id") isEqual:jstr(old, @"id")];
    if (reset) {
        _fitted = YES; _selected = nil; _ping = nil;
        [self clearMarks];
    }
    if (game != _game) {
        _health = [OD new];
        for (NSDictionary *seat in game.investigators) {
            if (jtext(seat,@"id")) _health[seat[@"id"]] = @(jint(DerivedOf(seat[@"character"]),@"hpMax"));
        }
    }
    _board = board; _game = game; _all = all; _w = w; _h = h;
    if (image || ![board[@"tiles"] count]) { _sheet = nil; _picture = image; }
    else if (reset || ![jstr(board, @"tileHead") isEqual:jstr(_sheet, @"tileHead")] || ![board[@"tiles"] isEqual:_sheet[@"tiles"]]) {
        UIImage *base = _picture;
        NSDictionary *prior = _sheet;
        _picture = nil;
        _sheet = Obj(@"map", m, @"tiles", board[@"tiles"], @"tileHead", board[@"tileHead"], nil);
        [self loadSheetFrom:prior base:base];
    }
    NSMutableData *flags = [NSMutableData dataWithLength:w * h];
    NSString *known = jstr(board, @"explored"), *seen = jstr(board, @"visible");
    if (known.length || seen.length) {
        unsigned char *bits = flags.mutableBytes;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++)
            bits[y * w + x] = !BattleHas(known, w, x, y) ? 2 : !BattleHas(seen, w, x, y) ? 1 : 0;
    }
    _fog = flags;
    if (_fitted) [self fitMap];
    [self setNeedsDisplay];
}
- (CGFloat)fitScale {
    CGSize z = self.bounds.size;
    return MAX(1, MIN((z.width - 26) / MAX(1, _w), (z.height - 25) / MAX(1, _h)));
}
- (void)fitMap {
    _fitted = YES;
    CGSize z = self.bounds.size;
    _scale = [self fitScale];
    _origin = CGPointMake((z.width + 16 - _scale * _w) / 2, (z.height + 15 - _scale * _h) / 2);
    [self setNeedsDisplay];
}
- (void)layoutSubviews { [super layoutSubviews]; if (_fitted) [self fitMap]; }
- (BOOL)inside:(CGPoint)p { return p.x >= 0 && p.y >= 0 && p.x < _w && p.y < _h; }
- (CGPoint)gridPoint:(CGPoint)p { return CGPointMake((p.x - _origin.x) / _scale, (p.y - _origin.y) / _scale); }
- (CGPoint)screenX:(CGFloat)x y:(CGFloat)y { return CGPointMake(_origin.x + _scale * x, _origin.y + _scale * y); }
- (CGPoint)centerOf:(NSString *)coord { CGPoint p = MapXY(coord); return [self screenX:p.x + 0.5 y:p.y + 0.5]; }

// 第二根手指落下时取消单指笔画或移动，防止缩放时误提交动作。
- (void)trackEvent:(UIEvent *)event start:(BOOL)start {
    NSArray *touches = [[event touchesForView:self] allObjects];
    if (!touches.count || !_board) return;
    CGPoint point = [touches[0] locationInView:self];
    CGFloat span = 0;
    if (touches.count > 1) {
        CGPoint q = [touches[1] locationInView:self];
        span = hypotf(q.x - point.x, q.y - point.y);
        point = CGPointMake((point.x + q.x) / 2, (point.y + q.y) / 2);
        if (!_multi && _acting) [_input mapCancel];
        _multi = YES; _acting = NO;
    } else if (_multi) return;
    if (start) {
        if (!_multi) {
            CGPoint p = [self gridPoint:point];
            _acting = [self inside:p] && [_input mapBegin:p];
        }
    } else if (_acting) [_input mapDrag:[self gridPoint:point]];
    else {
        CGPoint anchor = [self gridPoint:_finger];
        if (_span > 3 && span > 3) _scale = MAX([self fitScale], MIN(120, _scale * span / _span));
        _fitted = NO;
        _origin.x = MAX(38 - _scale * _w, MIN(self.bounds.size.width - 30, point.x - anchor.x * _scale));
        _origin.y = MAX(38 - _scale * _h, MIN(self.bounds.size.height - 30, point.y - anchor.y * _scale));
        [self setNeedsDisplay];
    }
    _finger = point; _span = span;
}
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event { [self trackEvent:event start:YES]; }
- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event { [self trackEvent:event start:NO]; }
- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_acting) [_input mapCancel];
    _acting = _multi = NO;
}
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_acting) [_input mapEnd:[self gridPoint:[[touches anyObject] locationInView:self]]];
    _acting = NO;
    if ([event touchesForView:self].count <= touches.count) _multi = NO;
}

- (void)ground:(CGContextRef)c map:(NSDictionary *)m {
    CGFloat k = _scale;
    CGRect whole = (CGRect){_origin, CGSizeMake(_w * k, _h * k)};
    [Hex(0xe6debf) setFill]; UIRectFill(whole);
    [_picture drawInRect:whole];
    NSArray *rows = jarr(m, @"rows");
    for (int y = 0; y < _h && y < rows.count; y++) {
        NSString *row = rows[y];
        if (![row isKindOfClass:[NSString class]]) continue;
        for (int x = 0; x < _w && x < row.length; x++) {
            unichar t = [row characterAtIndex:x];
            if (t == '.') continue;
            CGRect r = (CGRect){[self screenX:x y:y], CGSizeMake(k, k)};
            if (!CGRectIntersectsRect(self.bounds, r)) continue;
            if (t == 'o') {
                CGContextSetRGBFillColor(c, 0.42, 0.26, 0.16, 0.75);
                r = CGRectInset(r, k * 0.16, k * 0.16);
            } else if (t == '~') CGContextSetRGBFillColor(c, 0.96, 0.58, 0.1, 0.44);
            else CGContextSetRGBFillColor(c, 0.15, 0.16, 0.18, _picture ? 0.48 : 0.79);
            CGContextFillRect(c, r);
        }
    }
    CGContextSetRGBStrokeColor(c, 0.18, 0.16, 0.12, 0.38);
    CGContextSetLineWidth(c, 0.75);
    for (int x = 0; x <= _w; x++) {
        CGFloat at = _origin.x + k * x;
        CGContextMoveToPoint(c, at, _origin.y); CGContextAddLineToPoint(c, at, CGRectGetMaxY(whole));
    }
    for (int y = 0; y <= _h; y++) {
        CGFloat at = _origin.y + k * y;
        CGContextMoveToPoint(c, _origin.x, at); CGContextAddLineToPoint(c, CGRectGetMaxX(whole), at);
    }
    CGContextStrokePath(c);
    CGFloat width = MIN(6, MAX(1.5, k * 0.12));
    UIColor *wall = Hex(0x251e1b), *door = Hex(0xb04b0a), *window = Hex(0x1473a2);
    for (NSDictionary *e in jarr(m, @"edges")) {
        BOOL n = [e[@"side"] isEqual:@"n"], secret = jbool(e, @"secret");
        BOOL win = [e[@"kind"] isEqual:@"window"], gate = [e[@"kind"] isEqual:@"door"];
        CGPoint a = [self screenX:jint(e,@"x") y:jint(e,@"y")];
        CGPoint b = CGPointMake(a.x + (n ? k : 0), a.y + (n ? 0 : k));
        if (gate && jbool(e, @"open")) b = CGPointMake(a.x + k * (n ? 0.3 : 0.75), a.y + k * (n ? 0.75 : 0.3));
        if (win || secret) CGContextSetLineDash(c, 0, (CGFloat[]){k * 0.2, k * 0.1}, 2);
        stroke(c, a, b, secret ? Danger() : gate ? door : win ? window : wall, gate ? width * 1.6 : width);
        if (win || secret) CGContextSetLineDash(c, 0, NULL, 0);
    }
    // 以连续格为单位绘制迷雾，避免小数像素边界露出底图。
    const unsigned char *bits = _fog.bytes;
    for (int y = 0; y < _h; y++) for (int x = 0; x < _w;) {
        int start = x, shade = bits[y * _w + x++];
        while (x < _w && bits[y * _w + x] == shade) x++;
        if (!shade) continue;
        CGContextSetRGBFillColor(c, 0.07, 0.09, 0.12, shade == 2 ? (_all ? 0.48 : 1) : (_all ? 0.16 : 0.37));
        CGContextFillRect(c, CGRectIntegral((CGRect){[self screenX:start y:y], CGSizeMake(k * (x - start), k)}));
    }
    if (k >= 17) {
        for (NSDictionary *r in jarr(m, @"areas")) {
            CGRect box = MapBox(MapXY(r[@"from"]), MapXY(r[@"to"]));
            caption(jstr(r,@"name"), [self screenX:CGRectGetMidX(box) y:box.origin.y + 9/k], wall, 128);
        }
        for (NSDictionary *l in jarr(m, @"labels")) {
            if (!_all && jbool(l, @"secret")) continue;
            caption(jstr(l,@"text"), [self screenX:jint(l,@"x") + 0.5 y:jint(l,@"y") + 0.5], jbool(l,@"secret") ? Danger() : wall, 144);
        }
    }
}

- (void)piece:(NSDictionary *)t context:(CGContextRef)c {
    if (!_all && jbool(t, @"hidden")) return;
    CGFloat side = MapSide(t) * _scale;
    CGRect r = (CGRect){[self screenX:jint(t,@"x") y:jint(t,@"y")], CGSizeMake(side,side)};
    if (!CGRectIntersectsRect(r, self.bounds)) return;
    NSString *seat = jtext(t,@"seatId"), *name = jstr(t,@"name");
    NSDictionary *turn = [_game turn], *card = seat ? [_game seat:seat][@"character"] : nil;
    BOOL current = seat ? [seat isEqual:turn[@"seatId"]] : !turn[@"seatId"] && [name isEqual:turn[@"name"]];
    NSDictionary *status = seat ? _game.status[seat] : First(jarr(_game.combat,@"order"), ^BOOL(id x) { return !x[@"seatId"] && [name isEqual:x[@"name"]]; });
    BOOL down = seat ? jtext(status,@"life") && ![status[@"life"] isEqual:@"ok"] : [status[@"hp"] isEqual:@0] || [status[@"injury"] isEqual:@"已倒下"];
    BOOL chosen = [_selected isEqual:t[@"id"]];
    UIColor *ink = Hex(seat ? 0x356991 : status ? 0x963e30 : 0x546150);
    CGContextSaveGState(c);
    if (current || chosen) {
        CGContextSetFillColorWithColor(c, Hex(current ? 0xffbd23 : 0x52e1f0).CGColor);
        CGContextFillEllipseInRect(c,r);
    }
    if (jbool(t,@"hidden") || down) CGContextSetAlpha(c, 0.55);
    r = CGRectInset(r, side * 0.12, side * 0.12);
    [ink set]; CGContextFillEllipseInRect(c, r);
    if (card && side > 11) {
        CGContextSaveGState(c); CGContextAddEllipseInRect(c, r); CGContextClip(c);
        [Face(card, 36) drawInRect:r]; CGContextRestoreGState(c);
    } else if (side > 11 && name.length) {
        UIFont *f = [UIFont boldSystemFontOfSize:MIN(32, side * 0.48)];
        [[UIColor whiteColor] set];
        NSString *initial = [name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]];
        [initial drawInRect:CGRectMake(r.origin.x, CGRectGetMidY(r) - f.lineHeight/2, r.size.width, f.lineHeight + 1) withFont:f lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
    }
    [ink setStroke]; CGContextSetLineWidth(c, MAX(1, MIN(4, side * 0.08)));
    if (jbool(t,@"hidden")) CGContextSetLineDash(c, 0, (CGFloat[]){3,2}, 2);
    CGContextStrokeEllipseInRect(c, r); CGContextRestoreGState(c);
    if (down) {
        stroke(c, r.origin, CGPointMake(CGRectGetMaxX(r),CGRectGetMaxY(r)), Danger(), 2);
        stroke(c, CGPointMake(r.origin.x,CGRectGetMaxY(r)), CGPointMake(CGRectGetMaxX(r),r.origin.y), Danger(), 2);
    }
    int max = seat ? jint(_health,seat) : jint(status,@"hpMax");
    if (max > 0 && (seat || _all) && jnum(status,@"hp") && side > 16) {
        CGRect bar = CGRectMake(r.origin.x,CGRectGetMaxY(r)-1,r.size.width,3);
        [[UIColor blackColor] setFill]; UIRectFill(bar);
        bar.size.width *= (CGFloat)Clamp(jint(status,@"hp"),0,max)/max;
        [Hex(0x55ba53) setFill]; UIRectFill(bar);
    }
    if (chosen || _scale >= 30) caption(name, CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)+10), ink, 108);
}

- (void)drawRect:(CGRect)rect {
    if (!_w || !_h || _scale <= 0) return;
    CGContextRef c = UIGraphicsGetCurrentContext();
    [self ground:c map:_board[@"map"]];
    CGFloat k = _scale;
    CGContextSetRGBFillColor(c, 0.9, 0.18, 0.1, 0.32);
    for (NSString *key in _area) {
        CGPoint p = MapXY(key);
        CGContextFillRect(c, (CGRect){[self screenX:p.x y:p.y], CGSizeMake(k,k)});
    }
    if (!CGRectIsEmpty(_box)) {
        CGRect b = (CGRect){[self screenX:_box.origin.x y:_box.origin.y], CGSizeMake(_box.size.width*k,_box.size.height*k)};
        CGContextSetRGBFillColor(c, 0.15, 0.5, 0.98, 0.28); CGContextFillRect(c,b);
        [Hex(0x2865a7) setStroke]; CGContextStrokeRectWithWidth(c,b,2);
    }
    for (NSDictionary *t in jarr(_board,@"tokens")) [self piece:t context:c];
    if (_route.count) {
        UIColor *color = _blocked ? Hex(0xb42621) : Hex(0x007948);
        CGPoint a = [self centerOf:_route[0]];
        for (NSUInteger i = 1; i < _route.count; i++) {
            CGPoint b = [self centerOf:_route[i]];
            stroke(c, a, b, [UIColor whiteColor], 4); stroke(c, a, b, color, 2.5);
            a = b;
        }
        [color setFill]; CGContextFillEllipseInRect(c, CGRectMake(a.x-4,a.y-4,8,8));
    }
    if (_ping) {
        CGPoint a = [self centerOf:_ping[@"at"]];
        CGFloat r = MAX(9, k * 0.55);
        [Hex(0xf32f30) setStroke]; CGContextSetLineWidth(c,3);
        CGContextStrokeEllipseInRect(c,CGRectMake(a.x-r,a.y-r,r*2,r*2));
        caption(F(@"%@ %@", _ping[@"name"], _ping[@"at"]), CGPointMake(a.x,MAX(9,a.y-r-9)), Hex(0x9a1819), 140);
    }
    UIFont *font = [UIFont boldSystemFontOfSize:10];
    [[UIColor whiteColor] set];
    int step = k < 10 ? 5 : k < 18 ? 2 : 1;
    for (int x = 0; x < _w; x += step) {
        NSString *s = [BattleCell(x,0) before:@"1"];
        [s drawInRect:CGRectMake(_origin.x+(x+0.5)*k-12,_origin.y-15,24,14) withFont:font lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
    }
    for (int y = 0; y < _h; y += step)
        [F(@"%d",y+1) drawInRect:CGRectMake(_origin.x-19,_origin.y+(y+0.5)*k-6,18,14) withFont:font lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
}
@end
