// 跑团页：队伍、对话记录与输入区
#import "Play.h"
#import "BagUi.h"
#import "Coc.h"
#import "Desk.h"
#import "DeskUi.h"
#import "MapUi.h"
#import "Prompts.h"
#import "Rpg.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>

#define IS(s, x) [(s) isEqual:@x]
static UIColor *tone(unsigned archive, unsigned mythos, unsigned simple) { return Hex(DarkTheme() ? mythos : IS(jtext(Shared.prefs, @"theme") ?: @"archive", "plain") ? simple : archive); }
static BOOL tilted(void) { return !IS(jtext(Shared.prefs, @"theme") ?: @"archive", "plain"); }

// ---------- 排版 ----------

static NSAttributedString *styled(NSString *s, UIFont *font, UIColor *color, BOOL center) {
    CGFloat line = roundf(font.pointSize * 1.45), gap = roundf(font.pointSize * 0.5);
    CTTextAlignment align = center ? kCTCenterTextAlignment : kCTNaturalTextAlignment;
    CTParagraphStyleSetting set[] = {
        { kCTParagraphStyleSpecifierAlignment, sizeof align, &align },
        { kCTParagraphStyleSpecifierMinimumLineHeight, sizeof line, &line },
        { kCTParagraphStyleSpecifierMaximumLineHeight, sizeof line, &line },
        { kCTParagraphStyleSpecifierParagraphSpacing, sizeof gap, &gap },
    };
    CTParagraphStyleRef style = CTParagraphStyleCreate(set, 4);
    CTFontRef f = CTFontCreateWithName((__bridge CFStringRef)font.fontName, font.pointSize, NULL);
    NSAttributedString *a = [[NSAttributedString alloc] initWithString:s ?: @"" attributes:@{
        (__bridge id)kCTFontAttributeName: (__bridge id)f, (__bridge id)kCTForegroundColorAttributeName: (__bridge id)color.CGColor, (__bridge id)kCTParagraphStyleAttributeName: (__bridge id)style }];
    CFRelease(f);
    CFRelease(style);
    return a;
}
/// 模型常用 **粗体** 和 *斜体*，其余标记原样显示
static NSAttributedString *rich(NSString *s, UIFont *font, UIColor *color, BOOL center) {
    NSAttributedString *(^part)(NSString *, UIFont *, UIColor *) = ^(NSString *t, UIFont *f, UIColor *c) { return styled(t, f, c, center); };
    // 空行改成段距，小屏幕上不留大片空白
    s = [s replace:@"\\n\\s*\\n" with:@"\n"];
    NSArray *found = [Rx(@"\\*\\*([^*\\n]+)\\*\\*|\\*([^*\\n]+)\\*") matchesInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!found.count) return part(s, font, color);
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSUInteger at = 0;
    for (NSTextCheckingResult *m in found) {
        [out appendAttributedString:part([s substringWithRange:NSMakeRange(at, m.range.location - at)], font, color)];
        BOOL bold = [m rangeAtIndex:1].location != NSNotFound;
        NSString *t = [s substringWithRange:[m rangeAtIndex:bold ? 1 : 2]];
        // 中文没有斜体字形，另用颜色区分
        [out appendAttributedString:bold ? part(t, [UIFont boldSystemFontOfSize:font.pointSize], color) : part(t, [UIFont italicSystemFontOfSize:font.pointSize], Accent())];
        at = NSMaxRange(m.range);
    }
    [out appendAttributedString:part([s substringFromIndex:at], font, color)];
    return out;
}

static const CGFloat TALL = 60000;
/// 排好版的一段文字
@interface Words : NSObject
@property (nonatomic, readonly) CGSize size;
@end
@implementation Words {
    CTFrameRef _frame;
    NSData *_at;
}
- (id)init:(NSAttributedString *)s width:(CGFloat)w {
    if (!(self = [super init]) || !s.length) return self;
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)s);
    CGPathRef p = CGPathCreateWithRect(CGRectMake(0, 0, w, TALL), NULL);
    _frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), p, NULL);
    CGPathRelease(p);
    CFRelease(setter);
    NSArray *lines = (__bridge NSArray *)CTFrameGetLines(_frame);
    if (!lines.count) return self;
    NSMutableData *at = [NSMutableData dataWithLength:lines.count * sizeof(CGPoint)];
    CGPoint *o = at.mutableBytes;
    CTFrameGetLineOrigins(_frame, CFRangeMake(0, 0), o);
    CGFloat wide = 0, low = 0;
    for (NSUInteger i = 0; i < lines.count; i++) wide = MAX(wide, o[i].x + CTLineGetTypographicBounds((__bridge CTLineRef)lines[i], NULL, &low, NULL) - CTLineGetTrailingWhitespaceWidth((__bridge CTLineRef)lines[i]));
    _at = at;
    _size = CGSizeMake(ceilf(MIN(w, wide)), ceilf(TALL - o[lines.count - 1].y + low));
    return self;
}
- (void)dealloc { if (_frame) CFRelease(_frame); }
- (void)draw:(CGContextRef)c x:(CGFloat)x y:(CGFloat)y {
    if (!_at) return;
    CGRect clip = CGContextGetClipBoundingBox(c);
    NSArray *lines = (__bridge NSArray *)CTFrameGetLines(_frame);
    const CGPoint *o = _at.bytes;
    for (NSUInteger i = 0; i < lines.count; i++) {
        CGFloat base = y + TALL - o[i].y;
        if (base < CGRectGetMinY(clip) - 30 || base > CGRectGetMaxY(clip) + 60) continue;
        // 画布的纵轴向下，文字要翻回来
        CGContextSetTextMatrix(c, CGAffineTransformMakeScale(1, -1));
        CGContextSetTextPosition(c, x + o[i].x, base);
        CTLineDraw((__bridge CTLineRef)lines[i], c);
    }
}
@end

/// 一条记录的画法。只算一次，滚动时直接画。
@interface Layout : NSObject
@property (nonatomic) CGFloat y;
@property (nonatomic, strong) NSMutableArray *ops;
/// 供拷贝与旁白使用的文字
@property (nonatomic, strong) NSMutableArray *said;
/// [{title, style, tap, frame}]
@property (nonatomic, strong) NSMutableArray *buttons;
@end
@implementation Layout
- (id)init {
    if (!(self = [super init])) return nil;
    _ops = [NSMutableArray new];
    _said = [NSMutableArray new];
    _buttons = [NSMutableArray new];
    return self;
}
- (Words *)put:(NSAttributedString *)s x:(CGFloat)x w:(CGFloat)w {
    if (!s.length) return nil;
    Words *t = [[Words alloc] init:s width:w];
    CGFloat y = _y;
    [_ops addObject:^(CGContextRef c) { [t draw:c x:x y:y]; }];
    [_said addObject:s.string];
    _y += t.size.height;
    return t;
}
/// 垫在已有内容下面
- (void)under:(void (^)(CGContextRef c))f { [_ops insertObject:f atIndex:0]; }
- (void)button:(NSString *)title style:(int)style x:(CGFloat)x w:(CGFloat)w tap:(void (^)(void))tap {
    [_buttons addObject:@[title, @(style), tap, [NSValue valueWithCGRect:CGRectMake(x, _y, w, 36)]]];
}
@end

@interface Tile : UIView
@property (nonatomic, strong) NSArray *ops;
@property (nonatomic) CGFloat top;
@end
@implementation Tile
- (void)drawRect:(CGRect)r {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextTranslateCTM(c, 0, -_top);
    for (void (^f)(CGContextRef) in _ops) f(c);
}
@end
/// 显示一个 Layout。太高的分成几块，避免超出显卡的贴图上限。
@interface Canvas : UIView
- (void)show:(Layout *)l;
@end
@implementation Canvas { NSMutableArray *_tiles, *_buttons; }
- (void)show:(Layout *)l {
    static const CGFloat STEP = 480;
    if (!_tiles) _tiles = [NSMutableArray new];
    self.backgroundColor = [UIColor clearColor];
    NSUInteger n = MAX(1, (NSUInteger)ceilf(l.y / STEP));
    while (_tiles.count > n) { [_tiles.lastObject removeFromSuperview]; [_tiles removeLastObject]; }
    while (_tiles.count < n) {
        Tile *t = [Tile new];
        t.backgroundColor = [UIColor clearColor];
        [self addSubview:t];
        [_tiles addObject:t];
    }
    for (NSUInteger i = 0; i < n; i++) {
        Tile *t = _tiles[i];
        t.top = i * STEP;
        t.ops = l.ops;
        t.frame = CGRectMake(0, t.top, 320, MIN(STEP, l.y - t.top));
        [t setNeedsDisplay];
    }
    [_buttons makeObjectsPerformSelector:@selector(removeFromSuperview)];
    _buttons = [NSMutableArray new];
    for (NSArray *b in l.buttons) {
        UIButton *x = GlossButton(b[0], [b[1] intValue], b[2]);
        x.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        x.frame = [b[3] CGRectValue];
        [self addSubview:x];
        [_buttons addObject:x];
    }
    self.accessibilityLabel = Join(l.said, @"\n");
    self.isAccessibilityElement = !l.buttons.count;
}
@end

// ---------- 各种记录的样子 ----------

static const CGFloat EDGE = 14, FULL = 320 - EDGE * 2;

static void wash(CGContextRef c, CGRect r, UIColor *a, UIColor *b) {
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGGradientRef g = CGGradientCreateWithColors(s, (__bridge CFArrayRef)@[(__bridge id)a.CGColor, (__bridge id)b.CGColor], NULL);
    CGContextDrawLinearGradient(c, g, r.origin, CGPointMake(r.origin.x, CGRectGetMaxY(r)), 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(s);
}
/// 带投影和描边的底板
static void plate(CGContextRef c, UIBezierPath *p, UIColor *top, UIColor *bottom, UIColor *line) {
    CGContextSaveGState(c);
    CGContextSetShadowWithColor(c, CGSizeMake(0, 1), 2, [UIColor colorWithWhite:0 alpha:0.35].CGColor);
    [bottom setFill];
    [p fill];
    CGContextRestoreGState(c);
    CGContextSaveGState(c);
    [p addClip];
    wash(c, p.bounds, top, bottom);
    CGContextRestoreGState(c);
    [line setStroke];
    p.lineWidth = 1;
    [p stroke];
}
/// 圆角气泡，一角带朝向说话人的小尾巴；按右侧画，左侧的左右翻转
static UIBezierPath *bubble(CGRect r, BOOL right) {
    CGFloat w = r.size.width, h = r.size.height, k = MIN(13, h / 2);
    UIBezierPath *p = [UIBezierPath new];
    [p moveToPoint:CGPointMake(k, 0)];
    [p addArcWithCenter:CGPointMake(w - k, k) radius:k startAngle:-M_PI_2 endAngle:0 clockwise:YES];
    [p addLineToPoint:CGPointMake(w, h - 11)];
    [p addQuadCurveToPoint:CGPointMake(w + 5, h) controlPoint:CGPointMake(w, h - 3)];
    [p addQuadCurveToPoint:CGPointMake(w - 5, h - 3) controlPoint:CGPointMake(w - 1, h)];
    [p addQuadCurveToPoint:CGPointMake(w - k, h) controlPoint:CGPointMake(w - 8, h)];
    [p addArcWithCenter:CGPointMake(k, h - k) radius:k startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
    [p addArcWithCenter:CGPointMake(k, k) radius:k startAngle:M_PI endAngle:M_PI * 1.5 clockwise:YES];
    [p closePath];
    [p applyTransform:right ? CGAffineTransformMakeTranslation(r.origin.x, r.origin.y) : CGAffineTransformMake(-1, 0, 0, 1, r.origin.x + w, r.origin.y)];
    return p;
}
static NSString *quoted(NSString *s) { return F(@"“%@”", [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"“”\"「」"]]); }
static UIFont *tiny(void) { return [UIFont systemFontOfSize:roundf(13 * MIN(1.3, TextScale()))]; }
static UIFont *strong(void) { return [UIFont boldSystemFontOfSize:roundf(15 * MIN(1.3, TextScale()))]; }

static void note(Layout *l, NSString *text) { [l put:styled(text, tiny(), Faded(), YES) x:EDGE + 10 w:FULL - 20]; }
/// 左侧一道竖线的引用
static void quote(Layout *l, NSString *name, NSString *text) {
    CGFloat top = l.y;
    [l put:styled(name, [UIFont boldSystemFontOfSize:tiny().pointSize], Mark(), NO) x:EDGE + 13 w:FULL - 13];
    [l put:rich(text, StoryFont(), Ink(), NO) x:EDGE + 13 w:FULL - 13];
    CGFloat h = l.y - top;
    [l under:^(CGContextRef c) { [Mark() setFill]; [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(EDGE, top + 2, 4, h - 2) cornerRadius:2] fill]; }];
}
static void balloon(Layout *l, OD *seat, NSString *name, NSString *text, BOOL mine) {
    CGFloat left = mine ? 0 : EDGE + 36, max = 236;
    if (name.length) {
        if (mine) {
            Words *w = [[Words alloc] init:styled(name, tiny(), Faded(), NO) width:max];
            CGFloat y = l.y;
            [l.ops addObject:^(CGContextRef c) { [w draw:c x:320 - EDGE - 10 - w.size.width y:y]; }];
            l.y += w.size.height;
        } else [l put:styled(name, tiny(), Faded(), NO) x:left + 10 w:max];
        l.y += 2;
    }
    Words *w = [[Words alloc] init:rich(text, StoryFont(), Ink(), NO) width:max - 22];
    CGFloat y = l.y, h = w.size.height + 13, wide = MAX(34, w.size.width + 22), x = mine ? 320 - EDGE - 4 - wide : left;
    UIImage *face = !mine && seat ? Face(jget(seat, @"character") ?: Obj(@"name", SeatName(seat), nil), 32) : nil;
    [l.ops addObject:^(CGContextRef c) {
        UIColor *a = mine ? tone(0xf3dcae, 0x3a6e5d, 0xd9ecfd) : tone(0xfffdf6, 0x35453f, 0xffffff), *b = mine ? tone(0xe2c284, 0x2a5346, 0xb4d6f7) : tone(0xf3ebd8, 0x293633, 0xe6e8ec);
        plate(c, bubble(CGRectMake(x + 0.5, y + 0.5, wide - 1, h - 1), mine), a, b, mine ? tone(0xb38f4e, 0x1c3a31, 0x85aed6) : tone(0xc9b88f, 0x18211f, 0xb9bdc5));
        [w draw:c x:x + 11 y:y + 5];
        [face drawAtPoint:CGPointMake(EDGE - 6, y + h - 32)];
    }];
    [l.said addObject:text];
    l.y += h + 2;
}
/// 检定结果：左边文字，右边盖章。大成功与大失败用实底，一眼能看出来。
static void result(Layout *l, NSArray *lines, NSString *verdict, BOOL good, BOOL solid) {
    CGFloat top = l.y, pad = 11, w = FULL - pad * 2 - 100;
    l.y += 8;
    for (NSAttributedString *s in lines) [l put:s x:EDGE + pad w:w];
    CGFloat h = MAX(58, l.y - top + 9);
    l.y = top + h;
    UIFont *f = [UIFont boldSystemFontOfSize:verdict.length > 6 ? 13 : 17];
    CGSize z = [verdict sizeWithFont:f constrainedToSize:CGSizeMake(80, 60)];
    [l.said addObject:verdict];
    [l under:^(CGContextRef c) {
        plate(c, [UIBezierPath bezierPathWithRoundedRect:CGRectMake(EDGE + 0.5, top + 0.5, FULL - 1, h - 1) cornerRadius:7], tone(0xfffcf4, 0x2c3a36, 0xffffff), tone(0xf7efdc, 0x24302d, 0xf4f5f7), LineColor());
        UIColor *ink = good ? Good() : Danger();
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, EDGE + FULL - pad - 44, top + h / 2);
        if (tilted()) CGContextRotateCTM(c, -0.1);
        CGRect box = CGRectMake(-z.width / 2 - 8, -z.height / 2 - 4, z.width + 16, z.height + 8);
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:tilted() ? 3 : 7];
        p.lineWidth = 2;
        [ink set];
        if (solid) [p fill];
        [p stroke];
        [solid ? CellColor() : ink set];
        [verdict drawInRect:CGRectMake(-z.width / 2, -z.height / 2, z.width, z.height) withFont:f lineBreakMode:NSLineBreakByWordWrapping alignment:NSTextAlignmentCenter];
        CGContextRestoreGState(c);
    }];
}
/// 贴在纸上的便签
static void sticky(Layout *l, NSString *title, NSString *text) {
    CGFloat top = l.y;
    UIColor *ink = DarkTheme() ? Ink() : Hex(0x3a3012);
    l.y += 9;
    [l put:styled(title, strong(), ink, NO) x:EDGE + 13 w:FULL - 26];
    if (text.length) { l.y += 2; [l put:rich(text, StoryFont(), ink, NO) x:EDGE + 13 w:FULL - 26]; }
    l.y += 10;
    CGFloat h = l.y - top;
    [l under:^(CGContextRef c) { plate(c, [UIBezierPath bezierPathWithRect:CGRectMake(EDGE + 2.5, top + 0.5, FULL - 5, h - 1)], tone(0xfff3b5, 0x4a4428, 0xfff6c2), tone(0xf6e28a, 0x3b3620, 0xfbe98f), tone(0xd6bd5c, 0x24210f, 0xdac967)); }];
}

// ---------- 输入区 ----------

@interface Composer : UIView <UITextViewDelegate>
- (id)initWithRoom:(PlayRoom *)room;
/// 高度变化时通知跑团页重排
@property (nonatomic, copy) void (^resized)(void);
- (void)update;
- (CGFloat)wanted;
/// 放回上次没发出的内容
- (void)restore;
- (void)save;
/// 撤回自己的发言后，把原文和发言方式放回来
- (void)takeBack:(OD *)e;
@end

@interface PlayRoom () <UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate>
@end

@implementation Composer {
    __weak PlayRoom *_room;
    UISegmentedControl *_modes;
    UIButton *_dice, *_more, *_safe, *_flow, *_send, *_who;
    UITextView *_text;
    UITextField *_npc;
    UILabel *_hint, *_none;
    UIImageView *_box;
    UIScrollView *_rolls;
    NSString *_seat, *_to, *_flowKey, *_modeKey;
    int _mode;
    BOOL _secret, _open;
    OD *_saved;
}
- (id)initWithRoom:(PlayRoom *)room {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, 320, 86)])) return nil;
    _room = room;
    _to = @"public";
    self.backgroundColor = Backdrop();
    __weak Composer *me = self;
    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 1)];
    line.backgroundColor = [UIColor colorWithWhite:0 alpha:0.3];
    [self addSubview:line];
    UIFont *small = [UIFont boldSystemFontOfSize:13];
    _dice = GlossButton(@"骰子", 0, ^{ [me toggleDice]; });
    _more = GlossButton(@"更多", 0, ^{ [me menu]; });
    _safe = GlossButton(@"安全", 0, ^{ [me safety]; });
    _safe.accessibilityLabel = @"安全牌";
    _dice.titleLabel.font = _more.titleLabel.font = _safe.titleLabel.font = small;
    _dice.contentEdgeInsets = _more.contentEdgeInsets = _safe.contentEdgeInsets = UIEdgeInsetsMake(0, 1, 2, 1);
    _dice.frame = CGRectMake(136, 6, 40, 32);
    _more.frame = CGRectMake(180, 6, 40, 32);
    _safe.frame = CGRectMake(224, 6, 40, 32);
    _rolls = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 43, 320, 36)];
    _rolls.showsHorizontalScrollIndicator = NO;
    CGFloat x = 8;
    for (NSString *d in @[@"1D100", @"1D20", @"1D10", @"1D8", @"1D6", @"1D4", @"1D3", @"自定…"]) {
        UIButton *b = GlossButton(d, 0, ^{
            if (![d hasSuffix:@"…"]) { [me roll:d]; return; }
            Prompt(@"掷骰", @"例如 2D6+3", @"1D6", @"掷", ^(NSString *s) { if (!s.blank) [me roll:Cut(s.trimmed, 100)]; });
        });
        b.titleLabel.font = small;
        b.contentEdgeInsets = UIEdgeInsetsMake(0, 3, 2, 3);
        b.frame = CGRectMake(x, 2, d.length > 4 ? 56 : 50, 32);
        x += b.frame.size.width + 5;
        [_rolls addSubview:b];
    }
    _rolls.contentSize = CGSizeMake(x + 3, 36);
    UIImage *well = [Drawn(CGSizeMake(34, 34), ^(CGContextRef c) {
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.5, 0.5, 33, 32) cornerRadius:14];
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 1), 0, Emboss().CGColor);
        [CellColor() setFill];
        [p fill];
        CGContextRestoreGState(c);
        // 内阴影：只画在框内的外侧投影
        CGContextSaveGState(c);
        [p addClip];
        CGContextSetShadowWithColor(c, CGSizeMake(0, 1.5), 3, [UIColor colorWithWhite:0 alpha:0.45].CGColor);
        [[UIColor colorWithWhite:0 alpha:0.5] setStroke];
        [p stroke];
        CGContextRestoreGState(c);
    }) resizableImageWithCapInsets:UIEdgeInsetsMake(16, 16, 16, 16)];
    _box = [[UIImageView alloc] initWithImage:well];
    _text = [UITextView new];
    _text.backgroundColor = [UIColor clearColor];
    _text.font = [UIFont systemFontOfSize:16];
    _text.textColor = Ink();
    _text.delegate = self;
    _text.scrollsToTop = NO;
    _text.accessibilityLabel = @"输入内容";
    _hint = Label(nil, [UIFont systemFontOfSize:15], [Faded() colorWithAlphaComponent:0.8]);
    _hint.numberOfLines = 1;
    _npc = [UITextField new];
    _npc.borderStyle = UITextBorderStyleRoundedRect;
    _npc.font = [UIFont systemFontOfSize:15];
    _npc.placeholder = @"NPC 名字";
    _npc.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    _npc.autocorrectionType = UITextAutocorrectionTypeNo;
    if (DarkTheme()) _text.keyboardAppearance = _npc.keyboardAppearance = UIKeyboardAppearanceAlert;
    [_npc addTarget:self action:@selector(later) forControlEvents:UIControlEventEditingChanged];
    _send = GlossButton(@"发送", 1, ^{ [me send]; });
    _send.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    _send.contentEdgeInsets = UIEdgeInsetsMake(0, 2, 2, 2);
    _who = [UIButton buttonWithType:UIButtonTypeCustom];
    _who.accessibilityLabel = @"发言角色";
    [_who addTarget:self action:@selector(pickWho) forControlEvents:UIControlEventTouchUpInside];
    _none = Label(@"你不在座位上，只能旁观。", [UIFont systemFontOfSize:14], OnBack());
    _none.textAlignment = NSTextAlignmentCenter;
    for (UIView *v in @[_dice, _more, _safe, _rolls, _box, _text, _hint, _npc, _send, _who, _none]) [self addSubview:v];
    return self;
}

- (NSArray *)seats { NSArray *mine = _room.t.mine; return Where(_room.t.view.state.seats, ^BOOL(OD *s) { return [mine containsObject:s[@"id"]]; }); }
- (OD *)me { NSArray *a = self.seats; return First(a, ^BOOL(OD *s) { return [s[@"id"] isEqual:_seat]; }) ?: (a.count ? a[0] : nil); }
- (BOOL)kp { return [self.me[@"id"] isEqual:KP]; }
- (NSString *)channel { return (self.kp ? @[@"narration", @"npc", @"ooc"] : @[@"action", @"say", @"ooc"])[_mode]; }
- (BOOL)aiKp { return IS([_room.t.view.state seat:KP][@"control"], "ai"); }
- (NSString *)lastBy {
    for (OD *e in _room.t.view.state.events.reverseObjectEnumerator) if (IS(e[@"type"], "message")) return e[@"by"];
    return nil;
}

/// 按当前状态决定各按钮，再排好位置
- (void)update {
    __weak Composer *me = self;
    Table *t = _room.t;
    HostTable *host = _room.host;
    OD *seat = self.me;
    BOOL kp = self.kp, busy = t.busy;
    for (UIView *v in self.subviews) if (v != self.subviews[0]) v.hidden = (v == _none) == (seat != nil);
    // 旁观者也能按安全牌
    _safe.hidden = NO;
    [_safe setTitle:t.view.state.paused ? @"继续" : @"安全" forState:UIControlStateNormal];
    _safe.accessibilityLabel = t.view.state.paused ? @"解除暂停" : @"安全牌";
    if (!seat) return;

    NSString *key = kp ? @"kp" : @"pc";
    if (![key isEqual:_modeKey]) {
        _modeKey = key;
        [_modes removeFromSuperview];
        _modes = [[UISegmentedControl alloc] initWithItems:kp ? @[@"叙述", @"NPC", @"场外"] : @[@"行动", @"说话", @"场外"]];
        [_modes setTitleTextAttributes:@{ UITextAttributeFont: [UIFont boldSystemFontOfSize:13] } forState:UIControlStateNormal];
        _modes.frame = CGRectMake(6, 6, 126, 32);
        SkinSegments(_modes);
        _modes.selectedSegmentIndex = _mode = 0;
        [_modes addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];
        [self addSubview:_modes];
    }
    // 推进故事的按钮
    NSString *last = self.lastBy, *flow = busy ? (host ? @"停止" : @"") : self.aiKp && (last || t.view.state.combat) ? @"推进" : host && kp && host.mates.count ? @"队友" : @"";
    if (![flow isEqual:_flowKey]) {
        _flowKey = flow;
        [_flow removeFromSuperview];
        _flow = nil;
        if (flow.length) {
            _flow = GlossButton(flow, busy ? 2 : 1, ^{ [me push]; });
            _flow.accessibilityLabel = IS(flow, "推进") ? @"KP 继续" : IS(flow, "队友") ? @"AI 全体行动" : flow;
            _flow.titleLabel.font = [UIFont boldSystemFontOfSize:14];
            _flow.contentEdgeInsets = UIEdgeInsetsMake(0, 2, 2, 2);
            _flow.frame = CGRectMake(268, 6, 46, 32);
            [self addSubview:_flow];
        }
    }
    _npc.hidden = !IS(self.channel, "npc");
    _rolls.hidden = !_open;
    _who.hidden = self.seats.count < 2;
    if (!_who.hidden) [_who setImage:Face(jget(seat, @"character") ?: Obj(@"name", kp ? @"KP" : SeatName(seat), nil), 34) forState:UIControlStateNormal];
    NSString *only = !IS(self.channel, "ooc") ? (kp ? (IS(_to, "public") ? nil : IS(_to, "kp") ? @"仅自己备注" : F(@"只给 %@", SeatName([t.view.state seat:_to]))) : _secret ? @"只让 KP 知道" : nil) : nil;
    _hint.text = only ? only : kp ? @"叙述场景或扮演 NPC" : busy ? @"可以先写好，这一轮结束再发" : F(@"%@要做什么？", SeatName(seat));
    _box.alpha = only ? 0.75 : 1;
    [self typed];
    [self setNeedsLayout];
}
- (CGFloat)textHeight {
    CGFloat w = 320 - 8 - 62 - 8 - (_who.hidden ? 0 : 40);
    return Clamp(TextSize([_text.text stringByAppendingString:@"字"], _text.font, w - 20).height + 15, 34, 95);
}
- (CGFloat)wanted { return !self.me ? 40 : 43 + (_rolls.hidden ? 0 : 38) + (_npc.hidden ? 0 : 36) + self.textHeight + 7; }
- (void)layoutSubviews {
    [super layoutSubviews];
    _none.frame = CGRectMake(10, 0, 206, 40);
    CGFloat y = 43, x = _who.hidden ? 8 : 48, h = self.textHeight, w = 320 - x - 62 - 8;
    if (!_rolls.hidden) y += 38;
    if (!_npc.hidden) { _npc.frame = CGRectMake(8, y, 304, 31); y += 36; }
    _who.frame = CGRectMake(8, y + h - 34, 34, 34);
    _box.frame = CGRectMake(x, y, w, h);
    _text.frame = CGRectMake(x + 3, y - 1, w - 6, h);
    _hint.frame = CGRectMake(x + 12, y, w - 22, 33);
    _send.frame = CGRectMake(320 - 8 - 56, y + h - 34, 56, 34);
}
- (void)typed {
    _hint.hidden = _text.text.length > 0;
    _send.enabled = !_text.text.blank && (!_room.t.busy || self.kp);
    _send.alpha = _send.enabled ? 1 : 0.55;
}
- (void)textViewDidChange:(UITextView *)v {
    if (!v.markedTextRange && v.text.length > 20000) v.text = Cut(v.text, 20000);
    CGFloat was = self.bounds.size.height;
    [self typed];
    [self setNeedsLayout];
    [self later];
    if (was != self.wanted && _resized) _resized();
}
- (void)changed { [self update]; [self later]; if (_resized) _resized(); }

// 停下来一秒后再存，不必每个字都写数据库
- (void)later {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(save) object:nil];
    [self performSelector:@selector(save) withObject:nil afterDelay:1];
}
- (OD *)now {
    NSString *seat = self.me[@"id"];
    return _text.text.blank || !seat ? nil : Obj(@"text", _text.text, @"seat", seat, @"mode", self.channel, @"to", _to, @"npc", _npc.text ?: @"", @"secret", Bool(_secret), nil);
}
- (void)save {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(save) object:nil];
    Table *t = _room.t;
    OD *now = self.now;
    // 座位还没同步过来时说不清是谁的话，先不动已存的
    if (!t || (!self.me && !_text.text.blank) || now == _saved || [now isEqual:_saved]) return;
    NSString *e = Try(^{ t.unsent = now; });
    if (e) NSLog(@"没能保存还没发出的内容：%@", e); else _saved = now;
}
- (void)put:(OD *)x {
    _seat = jstr(x, @"seat");
    _to = jtext(x, @"to") ?: @"public";
    _secret = jbool(x, @"secret");
    _npc.text = jstr(x, @"npc");
    _text.text = jstr(x, @"text");
    // 先按发言角色换好频道按钮，再选中原来的频道
    [self update];
    NSUInteger i = [(self.kp ? @[@"narration", @"npc", @"ooc"] : @[@"action", @"say", @"ooc"]) indexOfObject:jstr(x, @"mode")];
    _modes.selectedSegmentIndex = _mode = i == NSNotFound ? 0 : (int)i;
    [self update];
}
- (void)restore {
    __block OD *x;
    Try(^{ x = _room.t.unsent; });
    if (!x) return;
    _saved = x;
    [self put:x];
}
/// 已经写了别的内容时接在后面，不丢掉；其中有一段是私密的，就都按私密处理
- (void)takeBack:(OD *)e {
    NSString *rest = _text.text.trimmed;
    id vis = e[@"vis"];
    NSArray *only = jarr(vis, @"seats");
    BOOL kp = [e[@"by"] isEqual:KP], open = [vis isEqual:@"public"], npc = IS(e[@"channel"], "npc");
    NSString *back = open ? (rest.length ? _to : @"public") : only.count == 1 ? only[0] : @"kp";
    [self put:Obj(@"text", rest.length ? F(@"%@\n%@", e[@"text"], rest) : e[@"text"], @"seat", e[@"by"], @"mode", e[@"channel"], @"to", kp ? back : _to, @"npc", npc ? jstr(e, @"speaker") : _npc.text ?: @"",
        @"secret", Bool(kp ? _secret : !open || (rest.length && _secret)), nil)];
    [self textViewDidChange:_text];
    if (_resized) _resized();
}
- (void)modeChanged { _mode = (int)_modes.selectedSegmentIndex; [self changed]; }
- (void)toggleDice { _open = !_open; [self changed]; }
- (void)pickWho {
    [_text resignFirstResponder];
    Menu(@"发言角色", Each(self.seats, ^id(OD *s) { return @[SeatName(s), ^{ _seat = s[@"id"]; [self changed]; }]; }), -1);
}
- (void)roll:(NSString *)d {
    Table *t = _room.t;
    [_room talk];
    [_room run:^{ [t roll:d]; } done:nil];
}
/// 暂停、淡化、跳过。立刻停止生成，记录里不写是谁按的
- (void)safety {
    Table *t = _room.t;
    PlayRoom *room = _room;
    [_text resignFirstResponder];
    void (^go)(NSString *) = ^(NSString *kind) { [room run:^{ [t safety:kind]; } done:nil]; };
    if (t.view.state.paused) { go(@"resume"); return; }
    Menu(@"任何人都可以按，不用说明原因，也不会显示是谁。", @[@[@"暂停", ^{ go(@"pause"); }], @[@"淡化：一笔带过", ^{ go(@"soften"); }], @[@"跳过这段内容", ^{ go(@"skip"); }]], -1);
}
- (void)push {
    Table *t = _room.t;
    [_text resignFirstResponder];
    if (t.busy) { [_room.host stop]; return; }
    [_room talk];
    [_room run:^{ [t advance]; } done:nil];
}
- (void)menu {
    __weak Composer *me = self;
    PlayRoom *room = _room;
    HostTable *host = room.host;
    BOOL kp = self.kp, ooc = IS(self.channel, "ooc"), free = !room.t.busy;
    NSMutableArray *a = [NSMutableArray new];
    if (host && free && !room.t.view.state.paused && self.aiKp && [self.lastBy isEqual:KP]) [a addObject:@[@"重新生成", ^{ [room talk]; [room run:^{ [host regenerate]; } done:nil]; }]];
    if (kp && !ooc) [a addObject:@[@"谁能看到", ^{
        NSMutableArray *who = [@[@[@"所有人", ^{ [me see:@"public"]; }], @[@"仅自己备注", ^{ [me see:@"kp"]; }]] mutableCopy];
        for (OD *s in room.t.view.state.investigators) [who addObject:@[F(@"只给 %@", SeatName(s)), ^{ [me see:s[@"id"]]; }]];
        Menu(@"谁能看到", who, -1);
    }]];
    if (!kp && !ooc) [a addObject:@[_secret ? @"让所有人看到" : @"只让 KP 知道", ^{ [me hide]; }]];
    if (self.seats.count > 1) [a addObject:@[@"发言角色", ^{ [me pickWho]; }]];
    if (!a.count) { Say(@"现在没有别的操作"); return; }
    Menu(nil, a, -1);
}
- (void)see:(NSString *)to { _to = to; [self changed]; }
- (void)hide { _secret = !_secret; [self changed]; }
- (void)send {
    PlayRoom *room = _room;
    HostTable *host = room.host;
    Table *t = room.t;
    NSString *s = _text.text.trimmed, *seat = self.me[@"id"], *mode = self.channel, *npc = _npc.text.trimmed;
    if (!s.length) return;
    BOOL kp = self.kp, secret = _secret && !IS(mode, "ooc");
    if (kp && host && IS(mode, "npc") && !npc.length) Fail(@"请填写 NPC 名字");
    id vis = IS(_to, "public") || IS(_to, "kp") ? _to : Obj(@"seats", @[_to], nil);
    _text.text = @"";
    [_text resignFirstResponder];
    [self textViewDidChange:_text];
    [room talk];
    __weak Composer *me = self;
    [room run:^{
        if (!kp || !host) [t say:seat channel:mode text:s secret:secret];
        else if (IS(mode, "npc")) [host.session npc:npc text:s vis:vis];
        else if (IS(mode, "ooc")) [host.session say:KP channel:mode text:s secret:NO];
        else [host.session narrate:s vis:vis];
    } done:^(BOOL ok) { if (!ok) [me giveBack:s]; }];
}
/// 没发出去就把文字还给用户；已经入库的不要重复
- (void)giveBack:(NSString *)s {
    NSArray *log = _room.t.view.log;
    log = [log subarrayWithRange:NSMakeRange(log.count - MIN(12, log.count), MIN(12, log.count))];
    if (_text.text.length || First(log, ^BOOL(OD *e) { return IS(e[@"type"], "message") && [e[@"text"] isEqual:s]; })) return;
    _text.text = s;
    [self textViewDidChange:_text];
}
@end

// ---------- 跑团页 ----------

@interface LogCell : UITableViewCell
@property (nonatomic, strong) Canvas *canvas;
@end
@implementation LogCell
@end

@implementation PlayRoom {
    UITableView *_list;
    UIScrollView *_party;
    UILabel *_fight, *_banner, *_title, *_sub;
    UIButton *_desk;
    NSTimer *_tick;
    Composer *_input;
    UIView *_foot;
    Canvas *_draft;
    UIButton *_down;
    /// [{event, push, key}]
    NSArray *_rows;
    NSMutableDictionary *_layouts;
    NSMutableSet *_opened;
    NSString *_told;
    TableView *_seen;
    NSString *_footKey;
    int _count;
    BOOL _stick, _wasBusy, _waiting, _closed, _wasAsking;
    CGFloat _keyboard;
    CFAbsoluteTime _drawn;
    UIBackgroundTaskIdentifier _task;
}
- (id)initWithTable:(Table *)t {
    if (!(self = [super init])) return nil;
    _t = t;
    _host = [t isKindOfClass:[HostTable class]] ? (HostTable *)t : nil;
    _forms = [NSMutableDictionary new];
    _layouts = [NSMutableDictionary new];
    _opened = [NSMutableSet new];
    _count = 60;
    _stick = YES;
    _task = UIBackgroundTaskInvalid;
    self.hidesBottomBarWhenPushed = YES;
    self.navigationItem.backBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"对话" style:UIBarButtonItemStyleBordered target:nil action:nil];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    __weak PlayRoom *me = self;
    self.view.backgroundColor = Paper();
    CGSize z = self.view.bounds.size;

    UIView *top = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 180, 44)];
    _title = Label(nil, [UIFont boldSystemFontOfSize:17], [UIColor whiteColor]);
    _sub = Label(nil, [UIFont systemFontOfSize:12], [UIColor colorWithWhite:1 alpha:0.8]);
    _title.frame = CGRectMake(0, 4, 180, 21);
    _sub.frame = CGRectMake(0, 24, 180, 15);
    for (UILabel *l in @[_title, _sub]) {
        l.numberOfLines = 1;
        l.textAlignment = NSTextAlignmentCenter;
        l.shadowColor = [UIColor colorWithWhite:0 alpha:0.5];
        l.shadowOffset = CGSizeMake(0, -1);
        l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [top addSubview:l];
    }
    self.navigationItem.titleView = top;
    self.navigationItem.rightBarButtonItem = BarButton(@"资料", NO, ^{ [me menu]; });

    _list = [[UITableView alloc] initWithFrame:CGRectMake(0, 0, 320, z.height) style:UITableViewStylePlain];
    _list.dataSource = self;
    _list.delegate = self;
    _list.backgroundColor = [UIColor clearColor];
    _list.separatorStyle = UITableViewCellSeparatorStyleNone;
    _list.allowsSelection = NO;
    _list.contentInset = UIEdgeInsetsMake(8, 0, 4, 0);
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    [_list addGestureRecognizer:hold];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)];
    tap.cancelsTouchesInView = NO;
    tap.delegate = self;
    [_list addGestureRecognizer:tap];
    _party = [UIScrollView new];
    _party.showsHorizontalScrollIndicator = NO;
    _party.scrollsToTop = NO;
    _party.backgroundColor = Backdrop();
    _fight = Label(nil, [UIFont boldSystemFontOfSize:12], [UIColor whiteColor]);
    _fight.numberOfLines = 1;
    _fight.textAlignment = NSTextAlignmentCenter;
    _fight.adjustsFontSizeToFitWidth = YES;
    _fight.minimumScaleFactor = 0.7;
    _fight.backgroundColor = Danger();
    _desk = [UIButton buttonWithType:UIButtonTypeCustom];
    _desk.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    _desk.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _desk.backgroundColor = Accent();
    [_desk addTarget:self action:@selector(openDesk) forControlEvents:UIControlEventTouchUpInside];
    _banner = Label(nil, [UIFont boldSystemFontOfSize:13], [UIColor whiteColor]);
    _banner.textAlignment = NSTextAlignmentCenter;
    _banner.backgroundColor = Danger();
    _input = [[Composer alloc] initWithRoom:self];
    _input.resized = ^{ [UIView animateWithDuration:0.15 animations:^{ [me arrange]; }]; };
    _down = GlossButton(@"回到最新", 0, ^{ [me talk]; });
    _down.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    for (UIView *v in @[_list, _party, _fight, _desk, _banner, _down, _input]) [self.view addSubview:v];

    NSNotificationCenter *n = [NSNotificationCenter defaultCenter];
    [n addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [n addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillHideNotification object:nil];
    [n addObserver:self selector:@selector(slept) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [n addObserver:self selector:@selector(woke) name:UIApplicationWillEnterForegroundNotification object:nil];
    _t.onNotice = ^(NSString *s) { Say(s); };
    _t.onChanged = ^{ [me changed]; };
    [_input restore];
    [self show];
}
- (void)viewWillAppear:(BOOL)a { [super viewWillAppear:a]; [self show]; }
- (void)didMoveToParentViewController:(UIViewController *)parent {
    [super didMoveToParentViewController:parent];
    if (parent || _closed) return;
    _closed = YES;
    [_tick invalidate];
    [_input save];
    _t.onChanged = nil;
    _t.onNotice = nil;
    [_t close];
    Awake(@"play", NO);
    [self woke];
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)run:(void (^)(void))work done:(void (^)(BOOL))done {
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool {
        NSString *e = Try(work);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (done) done(e == nil);
            if (!e || _closed) return;
            // 用户自己按的停止不算出错
            if (IS(e, "已停止生成")) Say(e); else Tell(nil, e);
        });
    } });
}
- (void)takeBack:(OD *)e { [_input takeBack:e]; }
- (void)talk {
    UINavigationController *nav = self.navigationController;
    if (nav.topViewController != self && [nav.viewControllers containsObject:self]) [nav popToViewController:self animated:YES];
    _stick = YES;
    [self bottom];
}

// ---------- 后台 ----------

/// 切到别的程序时，再争取几分钟让这一轮生成完
- (void)slept {
    [_input save];
    if (!_t.busy || _task != UIBackgroundTaskInvalid) return;
    _task = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{ [self woke]; }];
}
- (void)woke {
    if (_task == UIBackgroundTaskInvalid) return;
    [[UIApplication sharedApplication] endBackgroundTask:_task];
    _task = UIBackgroundTaskInvalid;
}

// ---------- 刷新 ----------

- (void)changed {
    if (_closed || _waiting) return;
    // 逐字生成时最多每秒刷新五次，让出时间给滚动
    CFAbsoluteTime left = _drawn + 0.2 - CFAbsoluteTimeGetCurrent();
    if (left <= 0) { [self show]; return; }
    _waiting = YES;
    __weak PlayRoom *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, left * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [me late]; });
}
- (void)late { _waiting = NO; if (!_closed) [self show]; }
- (NSArray *)gates { NSArray *mine = _t.mine; return Where(_t.gates, ^BOOL(OD *g) { return [mine containsObject:g[@"seatId"]]; }); }
- (void)show {
    if (!self.isViewLoaded) return;
    _drawn = CFAbsoluteTimeGetCurrent();
    TableView *v = _t.view;
    BOOL busy = _t.busy, fresh = v != _seen, asking = self.gates.count > 0;
    if (fresh || busy != _wasBusy || asking != _wasAsking) {
        _seen = v;
        _wasBusy = busy;
        _wasAsking = asking;
        Awake(@"play", busy);
        if (!busy) [self woke];
        [self makeRows];
        [self showTop];
        [_input update];
    }
    NSString *lost = [_t isKindOfClass:[GuestTable class]] && IS(((GuestTable *)_t).guest.status, "denied") ? F(@"已离开房间：%@", ((GuestTable *)_t).guest.reason) : _t.offline ? @"与房主断开了连接，正在重连…" : v.state.paused ? @"已暂停。大家准备好后点“继续”。" : nil;
    _banner.text = lost;
    [self showDesk];
    [self showFoot];
    [self arrange];
    UIViewController *top = self.navigationController.topViewController;
    NSString *gate = self.gates.count ? self.gates[0][@"id"] : nil;
    if (top != self && gate && !self.presentedViewController && self.onlyPanels) [self talk];
    else if (top != self && gate && ![gate isEqual:_told]) { _told = gate; Say(@"有一次掷骰等你决定，填完后请回到对话"); }
    else if ([top isKindOfClass:[Panel class]]) [(Panel *)top tableChanged:fresh];
}
/// 倒计时和正在进行的投票，点一下打开桌面
- (void)showDesk {
    NSMutableArray *a = [NSMutableArray new];
    OD *timer = _t.timer, *vote = _seen.state.vote, *n = _t.ballots;
    long long left = timer ? (jnum(timer, @"endsAt").longLongValue - NowMs() + 999) / 1000 : 0;
    if (timer) [a addObject:left > 0 ? F(@"%@ %lld:%02lld", timer[@"title"], left / 60, left % 60) : F(@"%@ 时间到", timer[@"title"])];
    if (vote) [a addObject:F(@"投票：%@%@", vote[@"title"], n ? F(@"（%@/%@）", n[@"count"], n[@"total"]) : @"")];
    NSString *s = Join(a, @"　");
    if (![s isEqual:[_desk titleForState:UIControlStateNormal] ?: @""]) [_desk setTitle:s forState:UIControlStateNormal];
    if (left > 0 && !_tick) _tick = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(ticked) userInfo:nil repeats:YES];
    if (left <= 0) { [_tick invalidate]; _tick = nil; }
}
- (void)ticked { if (_closed) [_tick invalidate]; else [self showDesk]; }
- (void)openDesk { if (!_t.isSpectator) [self open:DeskPage(self)]; }
/// 对话上面只有随时能关的资料页。正在填表单时不能自动退回，否则填的内容会丢
- (BOOL)onlyPanels {
    NSArray *all = self.navigationController.viewControllers;
    NSUInteger i = [all indexOfObject:self];
    if (i == NSNotFound) return NO;
    for (UIViewController *v in [all subarrayWithRange:NSMakeRange(i + 1, all.count - i - 1)]) if (![v isKindOfClass:[Panel class]] || ((Panel *)v).leaving) return NO;
    return YES;
}
- (void)didReceiveMemoryWarning { [super didReceiveMemoryWarning]; [_layouts removeAllObjects]; }
- (void)arrange {
    CGSize z = self.view.bounds.size;
    CGFloat y = 0, foot = _input.wanted;
    BOOL typing = _keyboard > 0;
    void (^row)(UIView *, CGFloat) = ^(UIView *v, CGFloat h) { v.hidden = h == 0; if (h) v.frame = CGRectMake(0, 0, 320, h); };
    CGFloat b = _banner.text.length ? MAX(26, TextSize(_banner.text, _banner.font, 300).height + 10) : 0;
    row(_banner, b);
    y += b;
    // 打字时让出空间给对话
    CGFloat p = _party.subviews.count && !typing ? 58 : 0;
    row(_party, p);
    if (p) { _party.frame = CGRectMake(0, y, 320, p); y += p; }
    CGFloat f = _fight.text.length && !typing ? 21 : 0;
    row(_fight, f);
    if (f) { _fight.frame = CGRectMake(0, y, 320, f); y += f; }
    CGFloat k = [_desk titleForState:UIControlStateNormal].length && !typing ? 24 : 0;
    row(_desk, k);
    if (k) { _desk.frame = CGRectMake(0, y, 320, k); y += k; }
    CGFloat end = z.height - _keyboard - foot;
    _input.frame = CGRectMake(0, end, 320, foot);
    [_input layoutIfNeeded];
    _list.frame = CGRectMake(0, y, 320, MAX(0, end - y));
    _down.frame = CGRectMake(115, end - 42, 90, 32);
    [self bottom];
}
- (void)bottom {
    _down.hidden = _stick;
    if (!_stick) return;
    CGFloat max = _list.contentSize.height + _list.contentInset.bottom - _list.bounds.size.height;
    _list.contentOffset = CGPointMake(0, MAX(-_list.contentInset.top, max));
}
- (void)scrollViewDidScroll:(UIScrollView *)s {
    if (s != _list || !(s.dragging || s.decelerating)) return;
    BOOL now = s.contentSize.height + s.contentInset.bottom - s.bounds.size.height - s.contentOffset.y < 60;
    if (now != _stick) { _stick = now; _down.hidden = now; }
}
- (void)keyboard:(NSNotification *)n {
    CGRect r = [self.view convertRect:[n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
    _keyboard = [n.name isEqual:UIKeyboardWillHideNotification] ? 0 : MAX(0, self.view.bounds.size.height - r.origin.y);
    if (self.navigationController.topViewController != self) _keyboard = 0;
    [UIView beginAnimations:nil context:NULL];
    [UIView setAnimationDuration:[n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue]];
    [UIView setAnimationCurve:[n.userInfo[UIKeyboardAnimationCurveUserInfoKey] intValue]];
    [self arrange];
    [UIView commitAnimations];
}
- (void)tapped { [self.view endEditing:YES]; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t { return _keyboard > 0 && ![t.view isKindOfClass:[UIButton class]]; }

// ---------- 队伍 ----------

- (void)showTop {
    GameState *s = _seen.state;
    _title.text = jtext(s.scene, @"title") ?: _t.title;
    _sub.text = s.scene ? Join(Where(@[jstr(s.scene, @"time"), _t.title ?: @""], ^BOOL(NSString *x) { return x.length > 0; }), @" · ") : @"尚未开场";
    [_party.subviews makeObjectsPerformSelector:@selector(removeFromSuperview)];
    NSArray *all = s.investigators;
    CGFloat x = 6, w = all.count == 1 ? 308 : 172;
    for (OD *seat in all) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        [b setImage:[self chip:seat status:s.status[seat[@"id"]] width:w] forState:UIControlStateNormal];
        b.adjustsImageWhenHighlighted = _t.isKp || [_t.mine containsObject:seat[@"id"]];
        b.frame = CGRectMake(x, 4, w, 51);
        b.tag = [s.seats indexOfObject:seat];
        b.accessibilityLabel = F(@"%@的状态", SeatName(seat));
        [b addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_party addSubview:b];
        x += w + 5;
    }
    _party.contentSize = CGSizeMake(x + 1, 58);
    int turn = jint(s.combat, @"turn");
    __block int i = 0;
    _fight.text = s.combat ? F(@"第 %d 轮　%@", jint(s.combat, @"round"), Join(Each(jarr(s.combat, @"order"), ^id(OD *o) {
        NSString *hurt = jtext(o, @"injury"), *name = hurt && !IS(hurt, "未受伤") ? F(@"%@·%@", o[@"name"], hurt) : o[@"name"];
        return i++ == turn ? F(@"【%@】", name) : name;
    }), @"　")) : nil;
}
- (UIImage *)chip:(OD *)seat status:(OD *)st width:(CGFloat)w {
    OD *c = seat[@"character"], *r = jget(c, @"rpg");
    NSString *system = SystemOf(c), *flags = Join(StatusFlags(st), @"·"), *who = IS(seat[@"control"], "ai") ? @"AI" : jstr(seat, @"name");
    void (^bar)(NSString *, int, int, UIColor *, CGFloat, CGFloat) = ^(NSString *label, int v, int max, UIColor *color, CGFloat x, CGFloat wide) {
        CGRect b = CGRectMake(x + 0.5, 28.5, wide - 1, 14);
        CGContextRef g = UIGraphicsGetCurrentContext();
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:4];
        CGContextSaveGState(g);
        [p addClip];
        [[UIColor colorWithWhite:0 alpha:DarkTheme() ? 0.45 : 0.2] setFill];
        UIRectFill(b);
        [color setFill];
        UIRectFill(CGRectMake(b.origin.x, b.origin.y, b.size.width * (max > 0 ? MIN(1, MAX(0, v / (float)max)) : 0), b.size.height));
        [[UIColor colorWithWhite:1 alpha:0.22] setFill];
        UIRectFillUsingBlendMode(CGRectMake(b.origin.x, b.origin.y, b.size.width, 7), kCGBlendModeNormal);
        CGContextRestoreGState(g);
        [[UIColor colorWithWhite:0 alpha:0.45] setStroke];
        [p stroke];
        CGContextSaveGState(g);
        CGContextSetShadowWithColor(g, CGSizeMake(0, -0.5), 1, [UIColor colorWithWhite:0 alpha:0.8].CGColor);
        [[UIColor whiteColor] set];
        [(max > 0 ? F(@"%@ %d/%d", label, v, max) : F(@"%@ %d", label, v)) drawInRect:CGRectMake(x + 2, 29.5, wide - 4, 13) withFont:[UIFont boldSystemFontOfSize:w < 200 ? 9.5 : 10] lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
        CGContextRestoreGState(g);
    };
    return Drawn(CGSizeMake(w, 51), ^(CGContextRef g) {
        plate(g, [UIBezierPath bezierPathWithRoundedRect:CGRectMake(1.5, 0.5, w - 3, 47) cornerRadius:6], tone(0xfffcf4, 0x2f3e39, 0xffffff), tone(0xf3ead4, 0x25312e, 0xeef0f3), LineColor());
        [Face(c, 38) drawAtPoint:CGPointMake(5, 5)];
        CGFloat x = 47, wide = w - x - 7;
        [Ink() set];
        UIFont *f = [UIFont boldSystemFontOfSize:13];
        CGFloat used = [c[@"name"] drawInRect:CGRectMake(x, 6, wide - (flags.length || who.length ? 34 : 0), 17) withFont:f lineBreakMode:NSLineBreakByTruncatingTail].width;
        [flags.length ? Danger() : Faded() set];
        [flags.length ? flags : who drawInRect:CGRectMake(x + used + 5, 8, wide - used - 5, 14) withFont:[UIFont systemFontOfSize:11] lineBreakMode:NSLineBreakByTruncatingTail alignment:NSTextAlignmentRight];
        CGFloat half = floorf((wide - 4) / 2);
        UIColor *red = Hex(0xb03a2e), *blue = DarkTheme() ? Hex(0x3f8f78) : Hex(0x4a6d8c);
        int hpMax = jint(DerivedOf(c), @"hpMax"), most = jint(r ? r[@"stats"] : nil, @"幸运");
        BOOL two = !r || IS(system, "dnd5e") || (IS(system, "cpred") && most);
        bar(two && w < 200 ? @"HP" : @"生命", jint(st, @"hp"), hpMax, red, x, two ? half : wide);
        if (!r) bar(w < 200 ? @"SAN" : @"理智", jint(st, @"san"), 99, blue, x + half + 4, half);
        else if (IS(system, "dnd5e")) bar(w < 200 ? @"AC" : @"护甲等级", jint(r, @"armor"), 0, blue, x + half + 4, half);
        // 联机时看不到队友的属性，也就没有幸运上限
        else if (two) bar(@"幸运", jint(st, @"luck"), most, blue, x + half + 4, half);
    });
}
- (void)chipTapped:(UIButton *)b {
    NSArray *seats = _seen.state.seats;
    if (b.tag < 0 || b.tag >= (NSInteger)seats.count) return;
    NSString *seat = seats[b.tag][@"id"];
    if (_t.isKp || [_t.mine containsObject:seat]) [self open:SheetPage(self, seat)];
}
- (void)open:(UIViewController *)p { [self.view endEditing:YES]; [self.navigationController pushViewController:p animated:YES]; }
- (void)menu {
    __weak PlayRoom *me = self;
    BOOL tools = _host && _t.isKp;
    NSMutableArray *a = [NSMutableArray new];
    if (tools) [a addObject:@[@"主持工具", ^{ [me open:ToolsPage(me)]; }]];
    [a addObject:@[@"角色", ^{ [me open:SheetPage(me, nil)]; }]];
    if (_t.mine.count) [a addObject:@[@"背包", ^{ [me open:BagPage(me, nil)]; }]];
    [a addObject:@[@"地图", ^{ [me open:MapPage(me)]; }]];
    if (!_t.isSpectator) [a addObject:@[@"桌面", ^{ [me open:DeskPage(me)]; }]];
    [a addObject:@[@"线索", ^{ [me open:CluesPage(me)]; }]];
    [a addObject:@[@"线索墙", ^{ [me open:WallPage(me)]; }]];
    if (tools) {
        [a addObject:@[_host.library.rules.count ? @"模组与规则" : @"模组", ^{ [me open:ModulePage(me)]; }]];
        [a addObject:@[@"助理", ^{ [me open:HelperPage(me)]; }]];
    }
    if (_host && !tools) [a addObject:@[@"本局设置", ^{ [me open:SetupPage(me)]; }]];
    if (_t.mine.count) [a addObject:@[@"结团", ^{ [me open:EndPage(me)]; }]];
    Menu(nil, a, -1);
}

// ---------- 对话记录 ----------

- (void)makeRows {
    // 骰子还等着玩家决定时（掷骰、花费幸运），先不提供孤注一掷
    BOOL busy = _t.busy || self.gates.count;
    NSArray *mine = _t.mine;
    NSMutableDictionary *last = [NSMutableDictionary new], *lucky = [NSMutableDictionary new];
    for (OD *e in _seen.state.events) if (IS(e[@"type"], "check")) {
        last[jstr(e, @"checkId")] = e[@"id"];
        if (jint(e, @"luckSpent") > 0) lucky[jstr(e, @"checkId")] = @YES;
    }
    _rows = Each(_seen.state.events, ^id(OD *e) {
        NSString *type = e[@"type"], *check = jstr(e, @"checkId"), *seat = jstr(e, @"seatId");
        if (IS(type, "summary") || IS(type, "assistant") || IS(type, "seat") || (IS(type, "status") && !jtext(e, @"note"))) return nil;
        // 线索墙的改动只在墙上看；没有说明的桌面事件也不占一行
        if (IS(type, "wall") || ((IS(type, "stash") || IS(type, "clock")) && !jtext(e, @"note")) || (IS(type, "map") && !jtext(e, @"note") && !jtext(e, @"detail"))) return nil;
        BOOL push = NO;
        if (IS(type, "check")) {
            // 花费幸运后会再记一次，只显示后一次
            if (lucky[check] && jint(e, @"luckSpent") <= 0) return nil;
            push = !busy && ![seat isEqual:KP] && [mine containsObject:seat] && !jbool(e, @"final") && !jbool(e, @"pushed") && !IS(jget(e, @"vis"), "kp") && !IS(e[@"skillName"], "幸运") && [last[check] isEqual:e[@"id"]] && CanPush(e[@"result"]);
        }
        BOOL closed = [self shared:e] && ![_opened containsObject:e[@"id"]];
        return @[e, @(push), F(@"%@%d%d", e[@"id"], push, closed)];
    });

    NSUInteger more = _rows.count > (NSUInteger)_count;
    if (more != (_list.tableHeaderView != nil)) {
        __weak PlayRoom *me = self;
        UIView *head = nil;
        if (more) {
            head = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 46)];
            UIButton *b = GlossButton(@"显示更早的记录", 0, ^{ [me earlier]; });
            b.titleLabel.font = [UIFont boldSystemFontOfSize:13];
            b.frame = CGRectMake(85, 2, 150, 32);
            [head addSubview:b];
        }
        _list.tableHeaderView = head;
    }
    [_list reloadData];
}
- (void)earlier {
    CGFloat from = _list.contentSize.height - _list.contentOffset.y;
    _count += 60;
    _stick = NO;
    [self makeRows];
    [_list layoutIfNeeded];
    _list.contentOffset = CGPointMake(0, MAX(0, _list.contentSize.height - from));
    [self bottom];
}
/// 共用屏幕时，私密内容要由本人点开
- (BOOL)shared:(OD *)e { return [jget(e, @"vis") isKindOfClass:[NSDictionary class]] && !_t.isKp && _t.mine.count > 1; }
- (NSString *)who:(NSString *)seat { OD *s = [_seen.state seat:seat]; return s ? SeatName(s) : seat; }

- (Layout *)layout:(NSArray *)row {
    Layout *l = _layouts[row[2]];
    if (l) return l;
    if (_layouts.count > 400) [_layouts removeAllObjects];
    l = _layouts[row[2]] = [Layout new];
    l.y = 5;
    OD *e = row[0];
    id vis = jget(e, @"vis");
    BOOL some = [vis isKindOfClass:[NSDictionary class]], shared = [self shared:e];
    NSString *only = some ? Join(Each(jstrs(vis, @"seats"), ^id(NSString *s) { return [self who:s]; }), @"、") : @"", *key = e[@"id"];
    __weak PlayRoom *me = self;
    if (shared && ![_opened containsObject:key]) {
        note(l, F(@"有一条只给 %@ 的内容", only));
        l.y += 4;
        [l button:@"我是本人，查看" style:0 x:95 w:130 tap:^{ [me open:YES key:key]; }];
        l.y += 42;
        return l;
    }
    [self body:e push:[row[1] boolValue] into:l];
    if (some || IS(vis, "kp")) {
        l.y += 2;
        NSString *s = some ? F(@"仅 %@ 可见", only) : @"仅 KP 可见", *ch = jstr(e, @"channel");
        UIFont *f = [UIFont boldSystemFontOfSize:12];
        // 自己说的话气泡在右边，说明也跟到右边；共用屏幕时右边留给“收起”
        BOOL right = !shared && IS(e[@"type"], "message") && !IS(ch, "narration") && !IS(ch, "npc") && !IS(ch, "ooc") && [_t.mine containsObject:e[@"by"]];
        CGFloat w = FULL - 70, wide = MIN(w, TextSize(s, f, w).width + 4);
        [l put:styled(s, f, Mark(), NO) x:right ? 320 - EDGE - wide : EDGE w:right ? wide : w];
        if (shared) { l.y -= 14; [l button:@"收起" style:0 x:320 - EDGE - 56 w:56 tap:^{ [me open:NO key:key]; }]; l.y += 38; }
    }
    l.y += 5;
    return l;
}
- (void)open:(BOOL)on key:(NSString *)key {
    if (on) [_opened addObject:key]; else [_opened removeObject:key];
    [self makeRows];
    [self bottom];
}
- (void)body:(OD *)e push:(BOOL)push into:(Layout *)l {
    NSString *type = e[@"type"], *text = jstr(e, @"text"), *reason = jstr(e, @"reason");
    OD *r = jget(e, @"result");
    NSAttributedString *(^head)(NSString *) = ^(NSString *s) { return styled(s, strong(), Ink(), NO); }, *(^faint)(NSString *) = ^(NSString *s) { return styled(s, tiny(), Faded(), NO); };
    if (IS(type, "message")) {
        NSString *ch = e[@"channel"];
        if (IS(ch, "narration")) [l put:rich(text, StoryFont(), Ink(), NO) x:EDGE w:FULL];
        else if (IS(ch, "npc")) quote(l, jstr(e, @"speaker"), quoted(text));
        else if (IS(ch, "ooc")) [l put:styled(F(@"%@（场外）：%@", e[@"speaker"], text), tiny(), Faded(), NO) x:EDGE w:FULL];
        else {
            BOOL mine = [_t.mine containsObject:e[@"by"]];
            balloon(l, [_seen.state seat:e[@"by"]], mine && _t.mine.count < 2 ? nil : e[@"speaker"], IS(ch, "say") ? quoted(text) : text, mine);
        }
    } else if (IS(type, "roll")) {
        BOOL many = First(r[@"groups"], ^BOOL(OD *g) { return [g[@"rolls"] count] > 1; }) != nil;
        NSMutableArray *all = [NSMutableArray new];
        for (OD *g in r[@"groups"]) [all addObjectsFromArray:g[@"rolls"]];
        note(l, F(@"%@：%@ = %d%@", e[@"label"], r[@"expr"], jint(r, @"total"), many ? F(@"　[%@]", Join(all, @", ")) : @""));
    } else if (IS(type, "check")) {
        NSString *level = r[@"level"];
        OD *roll = r[@"roll"];
        BOOL ok = jbool(r, @"success"), miss = !ok && !IS(level, "fail") && !IS(level, "fumble");
        int bonus = jint(roll, @"bonus"), spent = jint(e, @"luckSpent");
        NSString *sum = F(@"%d / %d%@%@%@", jint(roll, @"value"), jint(r, @"target"), IS(r[@"difficulty"], "regular") ? @"" : F(@"（%@）", DifficultyName(r[@"difficulty"])),
            bonus ? F(@"　%@骰 %@", bonus > 0 ? @"奖励" : @"惩罚", Join(Each(roll[@"tens"], ^id(NSNumber *n) { return @(n.intValue * 10); }), @"·")) : @"", spent > 0 ? F(@"　幸运 −%d", spent) : @"");
        result(l, @[head(F(@"%@　%@%@", e[@"name"], jbool(e, @"pushed") ? @"孤注一掷 " : @"", e[@"skillName"])), faint(reason), styled(sum, [UIFont boldSystemFontOfSize:14], Ink(), NO)],
            miss ? F(@"%@，未达难度", LevelName(level)) : LevelName(level), ok, IS(level, "critical") || IS(level, "fumble"));
        if (push) {
            __weak PlayRoom *me = self;
            Table *t = _t;
            NSString *check = e[@"checkId"];
            l.y += 5;
            [l button:@"孤注一掷" style:0 x:320 - EDGE - 96 w:96 tap:^{
                Prompt(@"孤注一掷", @"你打算怎样豁出去？失败的后果会更严重。", @"", @"重掷", ^(NSString *how) {
                    if (how.blank) Fail(@"请先写明你打算怎样豁出去");
                    [me talk];
                    [me run:^{ [t push:check how:Cut(how, 500)]; } done:nil];
                });
            }];
            l.y += 38;
        }
    } else if (IS(type, "test")) {
        NSString *out = jstr(r, @"outcome");
        BOOL plain = !out.length || IS(out, "none");
        result(l, @[head(F(@"%@　%@", e[@"name"], e[@"skillName"])), faint(reason), styled(Flow(Where(@[TestFormula(r), TestGoal(r)], ^BOOL(NSString *s) { return s.length > 0; })), [UIFont boldSystemFontOfSize:14], Ink(), NO), faint(jstr(r, @"parts"))],
            plain ? F(@"%d", jint(r, @"total")) : OutcomeName(out), TestSuccess(r) || plain, IS(out, "critical") || IS(out, "fumble"));
    } else if (IS(type, "san")) {
        BOOL ok = jbool(r, @"success"), bad = jbool(r, @"fumble"), gone = jbool(r, @"permanent");
        result(l, @[head(F(@"%@　理智检定", [self who:e[@"seatId"]])), faint(reason), styled(F(@"%d / %d　损失 %d", jint(r[@"roll"], @"value"), jint(r, @"before"), jint(r, @"loss")), [UIFont boldSystemFontOfSize:14], Ink(), NO)],
            gone ? @"永久疯狂" : bad ? @"大失败" : ok ? @"稳住" : @"动摇", ok, bad || gone);
    } else if (IS(type, "status")) note(l, F(@"%@：%@", [self who:e[@"seatId"]], e[@"note"]));
    else if (IS(type, "stash")) note(l, F(@"公共物品：%@", e[@"note"]));
    else if (IS(type, "map")) note(l, F(@"地图：%@", jtext(e, @"note") ?: e[@"detail"]));
    else if (IS(type, "safety")) note(l, F(@"安全牌：%@", DeskEventText(e, NO)));
    else if (IS(type, "clock") || IS(type, "vote")) note(l, DeskEventText(e, NO));
    else if (IS(type, "draw")) { if (jtext(e, @"text")) sticky(l, F(@"抽取　%@", e[@"title"]), DeskEventText(e, NO)); else note(l, DeskEventText(e, NO)); }
    else if (IS(type, "handout")) {
        sticky(l, F(@"手书　%@", e[@"title"]), jstr(e, @"caption"));
        UIImage *small = HandoutThumb(e, FULL, 200);
        if (small) {
            CGFloat w = small.size.width, h = small.size.height, y = l.y += 5;
            [l.ops addObject:^(CGContextRef c) { [small drawAtPoint:CGPointMake((320 - w) / 2, y)]; }];
            l.y += h + 5;
            __weak PlayRoom *me = self;
            [l button:@"查看大图" style:0 x:115 w:90 tap:^{ [me open:HandoutPage(e)]; }];
            l.y += 40;
        }
    } else if (IS(type, "clue")) sticky(l, F(@"发现线索　%@", e[@"title"]), text);
    else if (IS(type, "scene")) {
        CGFloat top = l.y += 6;
        l.y += 8;
        [l put:styled(e[@"title"], [UIFont boldSystemFontOfSize:roundf(19 * MIN(1.3, TextScale()))], Ink(), YES) x:EDGE w:FULL];
        [l put:styled(jstr(e, @"time"), tiny(), Faded(), YES) x:EDGE w:FULL];
        if (jtext(e, @"description")) { l.y += 4; [l put:rich(e[@"description"], StoryFont(), Ink(), YES) x:EDGE w:FULL]; }
        CGFloat end = l.y += 9;
        [l under:^(CGContextRef c) {
            for (int i = 0; i < 2; i++) {
                CGFloat y = i ? end : top;
                [Mark() setFill];
                CGContextFillRect(c, CGRectMake(EDGE + 20, y, FULL / 2 - 30, 1));
                CGContextFillRect(c, CGRectMake(170, y, FULL / 2 - 30, 1));
                UIBezierPath *d = [UIBezierPath new];
                [d moveToPoint:CGPointMake(160, y - 4)]; [d addLineToPoint:CGPointMake(164.5, y + 0.5)]; [d addLineToPoint:CGPointMake(160, y + 5)]; [d addLineToPoint:CGPointMake(155.5, y + 0.5)];
                [d fill];
            }
        }];
        l.y += 7;
    } else if (IS(type, "combat")) {
        OD *c = jget(e, @"combat");
        note(l, jtext(e, @"note") ? e[@"note"] : c ? F(@"战斗第 %d 轮，轮到 %@", jint(c, @"round"), jstr(jarr(c, @"order")[jint(c, @"turn")], @"name")) : @"战斗结束");
    }
}

- (NSArray *)row:(NSInteger)i { return _rows[_rows.count - MIN(_rows.count, (NSUInteger)_count) + i]; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return MIN(_rows.count, (NSUInteger)_count); }
- (CGFloat)tableView:(UITableView *)t heightForRowAtIndexPath:(NSIndexPath *)i { return ceilf([self layout:[self row:i.row]].y); }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)i {
    LogCell *c = [t dequeueReusableCellWithIdentifier:@"log"];
    if (!c) {
        c = [[LogCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"log"];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        c.canvas = [Canvas new];
        [c.contentView addSubview:c.canvas];
    }
    Layout *l = [self layout:[self row:i.row]];
    c.canvas.frame = CGRectMake(0, 0, 320, ceilf(l.y));
    [c.canvas show:l];
    return c;
}
- (void)held:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSIndexPath *i = [_list indexPathForRowAtPoint:[g locationInView:_list]];
    if (!i) return;
    NSArray *row = [self row:i.row];
    OD *e = row[0];
    Layout *l = [self layout:row];
    HostTable *host = _host;
    __weak PlayRoom *me = self;
    NSMutableArray *a = [NSMutableArray new];
    // 共用屏幕时，还没由本人点开的私密内容不能拷贝
    if (![self shared:e] || [_opened containsObject:e[@"id"]]) [a addObject:@[@"拷贝文字", ^{ [UIPasteboard generalPasteboard].string = jtext(e, @"text") ?: Join(l.said, @"\n"); Say(@"已拷贝"); }]];
    if (host) [a addObject:@[@"撤回到这里之前", ^{
        // 等上一张操作表收起再弹
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            BOOL own = IS(e[@"type"], "message") && [host.mine containsObject:e[@"by"]];
            Confirm(@"撤回到这里之前？", F(@"这一条以及之后的所有内容都会作废，包括掷骰和伤害。线索墙、投票和安全牌会保留。%@", own ? @"你的原文会放回输入框，可以改了再发。" : @""), @"撤回", YES,
                ^{ [me run:^{ [host.session retractFrom:jint(e, @"seq")]; } done:^(BOOL ok) { if (ok && own) [me takeBack:e]; }]; });
        });
    }]];
    if (a.count) Menu(nil, a, host ? (int)a.count - 1 : -1);
}

// ---------- 正在进行的内容 ----------

- (void)showFoot {
    __weak PlayRoom *me = self;
    Table *t = _t;
    OD *d = t.draft;
    if (jbool(d, @"private")) d = nil;
    NSArray *gates = self.gates;
    BOOL busy = t.busy, empty = !_rows.count && !d && !busy && !gates.count;
    NSString *key = F(@"%@|%d|%d|%@", Join(Each(gates, ^id(OD *g) { return g[@"id"]; }), @","), busy && !d && !gates.count, empty, d ? F(@"%@%lu", d[@"seatId"], (unsigned long)[jstr(d, @"text") length]) : @"");
    if ([key isEqual:_footKey]) return;
    _footKey = key;
    UIView *v = [UIView new];
    CGFloat y = 0;
    if (d) {
        Layout *l = [Layout new];
        l.y = 5;
        OD *seat = IS(d[@"seatId"], "kp") ? nil : [_seen.state seat:d[@"seatId"]];
        if (seat) balloon(l, seat, SeatName(seat), jstr(d, @"text"), [t.mine containsObject:seat[@"id"]]);
        else [l put:rich(jstr(d, @"text"), StoryFont(), Ink(), NO) x:EDGE w:FULL];
        l.y += 8;
        if (!_draft) _draft = [Canvas new];
        _draft.frame = CGRectMake(0, 0, 320, ceilf(l.y));
        [_draft show:l];
        [v addSubview:_draft];
        y = _draft.frame.size.height;
    }
    for (OD *g in gates) {
        BOOL luck = IS(g[@"kind"], "luck");
        NSString *id = g[@"id"];
        Layout *l = [Layout new];
        l.y = 16;
        [l put:styled(F(@"%@　%@", [self who:g[@"seatId"]], g[@"text"]), [UIFont boldSystemFontOfSize:16], Ink(), YES) x:EDGE + 12 w:FULL - 24];
        l.y += 8;
        CGFloat w = FULL - 24;
        if (luck) {
            [l button:F(@"花费 %d 点幸运，改为成功", jint(g, @"cost")) style:1 x:EDGE + 12 w:w tap:^{ [t answer:id ok:YES]; }];
            l.y += 42;
            [l button:@"接受失败" style:0 x:EDGE + 12 w:w tap:^{ [t answer:id ok:NO]; }];
        } else [l button:@"掷骰" style:1 x:EDGE + 12 w:w tap:^{ [t answer:id ok:YES]; }];
        l.y += 48;
        CGFloat h = l.y - 10;
        [l under:^(CGContextRef c) { plate(c, [UIBezierPath bezierPathWithRoundedRect:CGRectMake(EDGE + 1, 7, FULL - 2, h - 4) cornerRadius:9], tone(0xfff6dc, 0x32473f, 0xffffff), tone(0xf0dcae, 0x263731, 0xe9eef6), Accent()); }];
        Canvas *c = [[Canvas alloc] initWithFrame:CGRectMake(0, y, 320, ceilf(l.y))];
        [c show:l];
        [v addSubview:c];
        y += c.frame.size.height;
    }
    if (busy && !d && !gates.count) {
        UIActivityIndicatorView *s = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:DarkTheme() ? UIActivityIndicatorViewStyleWhite : UIActivityIndicatorViewStyleGray];
        s.center = CGPointMake(118, y + 22);
        [s startAnimating];
        UILabel *l = Label(@"正在构思…", [UIFont systemFontOfSize:15], Faded());
        l.frame = CGRectMake(136, y + 10, 120, 24);
        [v addSubview:s];
        [v addSubview:l];
        y += 44;
    }
    if (empty) {
        BOOL kp = t.isKp, can = !kp && _host;
        UILabel *l = Label(kp ? @"由你开场。可以在下方直接叙述，或用“主持工具”设置场景。" : can ? @"一切就绪。" : @"等待开场。", [UIFont systemFontOfSize:16], Faded());
        l.textAlignment = NSTextAlignmentCenter;
        l.frame = CGRectMake(40, 60, 240, 46);
        [v addSubview:l];
        y = 120;
        if (can) {
            UIButton *b = GlossButton(@"开始故事", 1, ^{ [me run:^{ [t advance]; } done:nil]; });
            b.frame = CGRectMake(90, 116, 140, 44);
            [v addSubview:b];
            y = 170;
        }
    }
    v.frame = CGRectMake(0, 0, 320, y);
    _foot = v;
    _list.tableFooterView = v;
}
@end

UIViewController *PlayPage(Table *t) { return [[PlayRoom alloc] initWithTable:t]; }
