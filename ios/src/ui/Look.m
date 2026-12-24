// 主题、纹理与图形，全部由程序画出
#import "Kit.h"
#import "Coc.h"
#import <QuartzCore/QuartzCore.h>

#define IS(s, x) [(s) isEqual:@x]
UIColor *Hex(unsigned v) { return [UIColor colorWithRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1]; }

static NSString *theme(void) { return jtext(Shared.prefs, @"theme") ?: @"archive"; }
BOOL DarkTheme(void) { return IS(theme(), "mythos"); }
static BOOL plain(void) { return IS(theme(), "plain"); }
static UIColor *pick(unsigned archive, unsigned mythos, unsigned simple) { return Hex(DarkTheme() ? mythos : plain() ? simple : archive); }

UIColor *Ink(void) { return pick(0x2b2118, 0xe6ebe2, 0x000000); }
UIColor *Faded(void) { return pick(0x7d6c55, 0x93a79c, 0x808080); }
UIColor *Accent(void) { return pick(0x7a3b1d, 0xd2b36a, 0x385487); }
UIColor *Danger(void) { return pick(0xa3231b, 0xe0705f, 0xb3261e); }
UIColor *Good(void) { return pick(0x2f6b3c, 0x7fc08d, 0x2e7d32); }
UIColor *Mark(void) { return pick(0x8a5a12, 0xd2b36a, 0x8a5a12); }
UIColor *CellColor(void) { return pick(0xfcf8ee, 0x26332f, 0xffffff); }
UIColor *LineColor(void) { return pick(0xcdbd9c, 0x3d4d47, 0xababab); }
UIColor *OnBack(void) { return pick(0x5a4630, 0xb9c8be, 0x4c566c); }
UIColor *Emboss(void) { return DarkTheme() ? [UIColor colorWithWhite:0 alpha:0.7] : [UIColor colorWithWhite:1 alpha:plain() ? 1 : 0.45]; }

CGFloat TextScale(void) { double s = jdbl(Shared.prefs, @"scale"); return s < 0.5 || s > 2 ? 1 : s; }
UIFont *StoryFont(void) { return [UIFont systemFontOfSize:round(16 * TextScale())]; }

UIImage *Drawn(CGSize size, void (^draw)(CGContextRef)) {
    UIGraphicsBeginImageContextWithOptions(size, NO, 0);
    draw(UIGraphicsGetCurrentContext());
    UIImage *i = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return i;
}

/// 颗粒：每个像素随机加深或提亮一点
static void grain(CGContextRef c, CGSize size, int strength) {
    int w = size.width * 2, h = size.height * 2;
    NSMutableData *d = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *p = d.mutableBytes;
    for (int i = 0; i < w * h; i++) {
        int r = arc4random_uniform(strength * 2 + 1) - strength, a = abs(r);
        uint8_t v = r > 0 ? a : 0;
        p[i * 4] = p[i * 4 + 1] = p[i * 4 + 2] = v;
        p[i * 4 + 3] = a;
    }
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef b = CGBitmapContextCreate(p, w, h, 8, w * 4, s, kCGImageAlphaPremultipliedLast);
    CGImageRef i = CGBitmapContextCreateImage(b);
    CGContextDrawImage(c, CGRectMake(0, 0, size.width, size.height), i);
    CGImageRelease(i);
    CGContextRelease(b);
    CGColorSpaceRelease(s);
}
static void gradient(CGContextRef c, CGRect r, NSArray *colors, const CGFloat *at) {
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGGradientRef g = CGGradientCreateWithColors(s, (__bridge CFArrayRef)Each(colors, ^id(UIColor *x) { return (__bridge id)x.CGColor; }), at);
    CGContextDrawLinearGradient(c, g, r.origin, CGPointMake(r.origin.x, CGRectGetMaxY(r)), 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(s);
}
static UIColor *shade(UIColor *c, CGFloat k) {
    CGFloat r, g, b, a;
    [c getRed:&r green:&g blue:&b alpha:&a];
    if (k > 0) { r += (1 - r) * k; g += (1 - g) * k; b += (1 - b) * k; } else { r *= 1 + k; g *= 1 + k; b *= 1 + k; }
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

static NSMutableDictionary *cache;
static UIColor *texture(NSString *name, UIColor *(^make)(void)) {
    NSString *k = [theme() stringByAppendingString:name];
    if (!cache) cache = [NSMutableDictionary new];
    return cache[k] ?: (cache[k] = make());
}
UIColor *Backdrop(void) {
    // 系统分组表格的蓝灰竖条纹。iOS 6 起取不到系统的那一张，按原样画
    if (plain()) return texture(@"pin", ^{
        return [UIColor colorWithPatternImage:Drawn(CGSizeMake(7, 7), ^(CGContextRef c) {
            [Hex(0xcbd2d8) setFill];
            CGContextFillRect(c, CGRectMake(0, 0, 7, 7));
            [Hex(0xc5ccd4) setFill];
            CGContextFillRect(c, CGRectMake(5, 0, 2, 7));
        })];
    });
    // 亚麻布：经纬线加颗粒
    return texture(@"back", ^{
        BOOL dark = DarkTheme();
        CGSize size = { 64, 64 };
        return [UIColor colorWithPatternImage:Drawn(size, ^(CGContextRef c) {
            [Hex(dark ? 0x18211f : 0xcbb891) setFill];
            CGContextFillRect(c, CGRectMake(0, 0, 64, 64));
            for (int i = 0; i < 32; i++) {
                [[UIColor colorWithWhite:0 alpha:(i & 1 ? 0.07 : 0.03) + arc4random_uniform(4) / 100.0] setFill];
                CGContextFillRect(c, CGRectMake(0, i * 2, 64, 0.5));
                [[UIColor colorWithWhite:1 alpha:dark ? 0.02 : 0.10] setFill];
                CGContextFillRect(c, CGRectMake(i * 2, 0, 0.5, 64));
            }
            grain(c, size, 10);
        })];
    });
}
UIColor *Paper(void) {
    return texture(@"paper", ^{
        CGSize size = { 128, 128 };
        return [UIColor colorWithPatternImage:Drawn(size, ^(CGContextRef c) {
            [pick(0xefe3c8, 0x1d2725, 0xf4f4f0) setFill];
            CGContextFillRect(c, CGRectMake(0, 0, 128, 128));
            grain(c, size, plain() ? 3 : 7);
        })];
    });
}

// ---------- 皮革导航栏 ----------

static UIImage *leather(CGFloat height, UIColor *base, BOOL stitchBottom) {
    CGSize size = { 320, height };
    return Drawn(size, ^(CGContextRef c) {
        gradient(c, CGRectMake(0, 0, 320, height), @[shade(base, 0.22), base, shade(base, -0.28)], (CGFloat[]){ 0, 0.5, 1 });
        // 皮纹：许多细小的浅坑
        for (int i = 0; i < 1500 * height / 44; i++) {
            CGFloat x = arc4random_uniform(640) / 2.0, y = arc4random_uniform(height * 2) / 2.0, w = 1 + arc4random_uniform(3) / 2.0;
            CGContextSetGrayFillColor(c, 0, 0.09);
            CGContextFillEllipseInRect(c, CGRectMake(x, y, w, w * 0.7));
            CGContextSetGrayFillColor(c, 1, 0.05);
            CGContextFillEllipseInRect(c, CGRectMake(x, y + 0.6, w, w * 0.6));
        }
        grain(c, size, 8);
        CGContextSetGrayFillColor(c, 1, 0.28);
        CGContextFillRect(c, CGRectMake(0, 0, 320, 0.5));
        CGContextSetGrayFillColor(c, 0, 0.55);
        CGContextFillRect(c, CGRectMake(0, height - 0.5, 320, 0.5));
        // 缝线
        CGFloat y = stitchBottom ? height - 4 : 4;
        for (int k = 0; k < 2; k++) {
            CGContextSetLineWidth(c, 1);
            CGContextSetLineCap(c, kCGLineCapRound);
            CGContextSetLineDash(c, 2, (CGFloat[]){ 5, 3 }, 2);
            CGContextSetStrokeColorWithColor(c, (k ? [Hex(0xe3c48d) colorWithAlphaComponent:0.75] : [UIColor colorWithWhite:0 alpha:0.5]).CGColor);
            CGContextMoveToPoint(c, 0, y + (k ? 0 : 0.8));
            CGContextAddLineToPoint(c, 320, y + (k ? 0 : 0.8));
            CGContextStrokePath(c);
        }
    });
}

void ApplyTheme(void) {
    UINavigationBar *nav = [UINavigationBar appearance];
    UIToolbar *tool = [UIToolbar appearance];
    UIColor *base = DarkTheme() ? Hex(0x1f3b33) : Hex(0x5d3520);
    BOOL std = plain();
    [nav setBackgroundImage:std ? nil : leather(44, base, YES) forBarMetrics:UIBarMetricsDefault];
    [nav setTintColor:std ? nil : shade(base, 0.05)];
    [tool setBackgroundImage:std ? nil : leather(44, base, NO) forToolbarPosition:0 barMetrics:UIBarMetricsDefault];
    [tool setTintColor:std ? nil : shade(base, 0.05)];
    [[UISegmentedControl appearanceWhenContainedIn:[UINavigationBar class], nil] setTintColor:std ? nil : base];
    [[UITabBar appearance] setSelectedImageTintColor:std ? nil : Hex(0xe0b765)];
    [[UISwitch appearance] setOnTintColor:std ? nil : (DarkTheme() ? Hex(0x3f7a68) : Hex(0x8c5a2b))];
    [[UISearchBar appearance] setTintColor:std ? nil : (DarkTheme() ? Hex(0x2a3a36) : Hex(0xb39b6e))];
}

// ---------- 光泽按钮 ----------

/// 按控件的实际高度生成，矮的按钮才不会压扁圆角
static UIImage *glossy(UIColor *color, CGFloat radius, CGFloat h) {
    static NSCache *made;
    if (!made) made = [NSCache new];
    CGFloat r, g, b, a;
    [color getRed:&r green:&g blue:&b alpha:&a];
    NSString *key = F(@"%.3f %.3f %.3f %g %g %d", r, g, b, radius, h, DarkTheme());
    UIImage *hit = [made objectForKey:key];
    if (hit) return hit;
    CGFloat w = radius * 2 + 3;
    hit = [Drawn(CGSizeMake(w, h), ^(CGContextRef c) {
        CGRect r = CGRectMake(0.5, 0.5, w - 1, h - 2);
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:radius];
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 1), 0, [UIColor colorWithWhite:1 alpha:DarkTheme() ? 0.12 : 0.5].CGColor);
        [color setFill];
        [p fill];
        CGContextRestoreGState(c);
        CGContextSaveGState(c);
        [p addClip];
        gradient(c, r, @[shade(color, 0.42), shade(color, 0.14), shade(color, 0), shade(color, -0.16)], (CGFloat[]){ 0, 0.5, 0.5, 1 });
        CGContextRestoreGState(c);
        [[UIColor colorWithWhite:1 alpha:0.35] setStroke];
        UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, 1, 1) cornerRadius:radius - 1];
        CGContextSaveGState(c);
        CGContextClipToRect(c, CGRectMake(0, 0, w, 8));
        [inner stroke];
        CGContextRestoreGState(c);
        [shade(color, -0.5) setStroke];
        [p stroke];
    }) resizableImageWithCapInsets:UIEdgeInsetsMake(floorf(h / 2) - 1, radius + 1, floorf(h / 2) - 1, radius + 1)];
    [made setObject:hit forKey:key];
    return hit;
}
UIImage *GlossImage(UIColor *color, CGFloat radius) { return glossy(color, radius, 44); }

void SkinSegments(UISegmentedControl *s) {
    if (plain()) return;
    BOOL dark = DarkTheme();
    CGFloat h = s.bounds.size.height;
    UIColor *off = dark ? Hex(0x34443f) : Hex(0xeadfc6), *on = dark ? Hex(0x2f6b57) : Hex(0x7a4522);
    [s setBackgroundImage:glossy(off, 8, h) forState:UIControlStateNormal barMetrics:UIBarMetricsDefault];
    [s setBackgroundImage:glossy(on, 8, h) forState:UIControlStateSelected barMetrics:UIBarMetricsDefault];
    [s setBackgroundImage:glossy(shade(off, -0.15), 8, h) forState:UIControlStateHighlighted barMetrics:UIBarMetricsDefault];
    [s setDividerImage:Drawn(CGSizeMake(1, h), ^(CGContextRef c) { [shade(off, -0.5) setFill]; CGContextFillRect(c, CGRectMake(0, 0.5, 1, h - 1.5)); }) forLeftSegmentState:UIControlStateNormal rightSegmentState:UIControlStateNormal
        barMetrics:UIBarMetricsDefault];
    UIFont *f = [s titleTextAttributesForState:UIControlStateNormal][UITextAttributeFont] ?: [UIFont boldSystemFontOfSize:14];
    NSDictionary *(^text)(UIColor *, UIColor *, int) = ^(UIColor *c, UIColor *shadow, int y) {
        return @{ UITextAttributeFont: f, UITextAttributeTextColor: c, UITextAttributeTextShadowColor: shadow, UITextAttributeTextShadowOffset: [NSValue valueWithUIOffset:UIOffsetMake(0, y)] };
    };
    [s setTitleTextAttributes:dark ? text(Hex(0xc9d6ce), [UIColor colorWithWhite:0 alpha:0.6], -1) : text(Hex(0x4a3826), [UIColor colorWithWhite:1 alpha:0.7], 1) forState:UIControlStateNormal];
    [s setTitleTextAttributes:text([UIColor whiteColor], [UIColor colorWithWhite:0 alpha:0.5], -1) forState:UIControlStateSelected];
}

@interface GlossTarget : UIButton
@property (nonatomic, copy) void (^run)(void);
@property (nonatomic, strong) UIColor *color;
@end
@implementation GlossTarget { CGFloat _tall; }
- (void)layoutSubviews {
    CGFloat h = self.bounds.size.height;
    if (h != _tall && h > 20) {
        _tall = h;
        CGFloat r = MIN(9, h / 4);
        [self setBackgroundImage:glossy(_color, r, h) forState:UIControlStateNormal];
        [self setBackgroundImage:glossy(shade(_color, -0.25), r, h) forState:UIControlStateHighlighted];
    }
    [super layoutSubviews];
}
- (void)go { if (_run) Attempt(_run); }
@end

UIButton *GlossButton(NSString *title, int style, void (^tap)(void)) {
    GlossTarget *b = [GlossTarget buttonWithType:UIButtonTypeCustom];
    b.run = tap;
    BOOL dark = DarkTheme(), std = plain();
    UIColor *color = style == 1 ? (dark ? Hex(0x2f6b57) : std ? Hex(0x3568b8) : Hex(0x7a4522)) : style == 2 ? Hex(0xa8271d) : dark ? Hex(0x3a4a45) : std ? Hex(0xe4e6ea) : Hex(0xeadfc6);
    BOOL light = !style && !dark;
    b.color = color;
    [b setNeedsLayout];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:light ? Hex(0x3b2a1a) : [UIColor whiteColor] forState:UIControlStateNormal];
    [b setTitleShadowColor:light ? [UIColor colorWithWhite:1 alpha:0.7] : [UIColor colorWithWhite:0 alpha:0.5] forState:UIControlStateNormal];
    b.titleLabel.shadowOffset = CGSizeMake(0, light ? 1 : -1);
    b.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.7;
    b.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 2, 8);
    b.frame = CGRectMake(0, 0, 300, 44);
    [b addTarget:b action:@selector(go) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

// ---------- 图标与头像 ----------

UIImage *TabIcon(NSString *name) {
    return Drawn(CGSizeMake(30, 30), ^(CGContextRef c) {
        [[UIColor blackColor] set];
        CGContextSetLineJoin(c, kCGLineJoinRound);
        UIBezierPath *p = [UIBezierPath new];
        if (IS(name, "die")) {
            // 二十面骰：六边形外框，中间一个三角
            CGPoint h[6], t[3];
            for (int i = 0; i < 6; i++) h[i] = CGPointMake(15 + 13 * sin(M_PI / 3 * i), 15 - 13 * cos(M_PI / 3 * i));
            for (int i = 0; i < 3; i++) t[i] = CGPointMake(15 + 8 * sin(M_PI * 2 / 3 * i), 15 - 8 * cos(M_PI * 2 / 3 * i));
            [p moveToPoint:h[0]];
            for (int i = 1; i < 6; i++) [p addLineToPoint:h[i]];
            [p closePath];
            [p fill];
            CGContextSetBlendMode(c, kCGBlendModeClear);
            p = [UIBezierPath new];
            for (int i = 0; i < 3; i++) {
                [p moveToPoint:t[i]]; [p addLineToPoint:t[(i + 1) % 3]];
                for (int k = -1; k <= 1; k++) { [p moveToPoint:t[i]]; [p addLineToPoint:h[(2 * i + k + 6) % 6]]; }
            }
            p.lineWidth = 1.3;
            [p stroke];
        } else if (IS(name, "cards")) {
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(2, 5, 26, 20) cornerRadius:3] fill];
            CGContextSetBlendMode(c, kCGBlendModeClear);
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(7, 9, 6, 6)] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(5, 16, 10, 6) byRoundingCorners:UIRectCornerTopLeft | UIRectCornerTopRight cornerRadii:CGSizeMake(4, 4)] fill];
            for (int i = 0; i < 3; i++) CGContextFillRect(c, CGRectMake(18, 10 + i * 4.5, i == 2 ? 5 : 7, 1.5));
        } else if (IS(name, "books")) {
            CGFloat x[] = { 3, 10, 17 }, h[] = { 22, 25, 20 };
            for (int i = 0; i < 3; i++) [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x[i], 28 - h[i], 6, h[i]) cornerRadius:1.2] fill];
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, 24, 28);
            CGContextRotateCTM(c, -0.16);
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, -22, 5, 22) cornerRadius:1.2] fill];
            CGContextRestoreGState(c);
            CGContextSetBlendMode(c, kCGBlendModeClear);
            for (int i = 0; i < 3; i++) { CGContextFillRect(c, CGRectMake(x[i], 32 - h[i], 6, 1.2)); CGContextFillRect(c, CGRectMake(x[i], 23, 6, 1.2)); }
        } else {
            CGContextTranslateCTM(c, 15, 15);
            for (int i = 0; i < 8; i++) {
                [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(-2.6, -13.5, 5.2, 7) cornerRadius:1] fill];
                CGContextRotateCTM(c, M_PI / 4);
            }
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(-9.5, -9.5, 19, 19)] fill];
            CGContextSetBlendMode(c, kCGBlendModeClear);
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(-4, -4, 8, 8)] fill];
        }
    });
}

static UIImage *decodeAvatar(NSString *s) {
    NSRange r = [s rangeOfString:@"base64,"];
    NSData *d = Base64Decode(r.location == NSNotFound ? s : [s substringFromIndex:NSMaxRange(r)]);
    return d ? [UIImage imageWithData:d] : nil;
}
UIImage *Face(NSDictionary *card, CGFloat size) {
    static NSCache *faces;
    if (!faces) { faces = [NSCache new]; faces.countLimit = 60; }
    NSString *avatar = jtext(card, @"avatar"), *name = jstr(card, @"name"), *key = F(@"%@|%lu|%@|%g", theme(), (unsigned long)avatar.hash, name, size);
    UIImage *hit = [faces objectForKey:key];
    if (hit) return hit;
    UIImage *photo = avatar ? decodeAvatar(avatar) : nil;
    hit = Drawn(CGSizeMake(size, size), ^(CGContextRef c) {
        CGRect r = CGRectMake(1, 1, size - 2, size - 3);
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:size / 9];
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 1), 1.5, [UIColor colorWithWhite:0 alpha:0.5].CGColor);
        [[UIColor whiteColor] setFill];
        [p fill];
        CGContextRestoreGState(c);
        UIBezierPath *in = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, size / 24, size / 24) cornerRadius:size / 12];
        CGContextSaveGState(c);
        [in addClip];
        if (photo) [photo drawInRect:r];
        else {
            static const unsigned tones[] = { 0x7a4522, 0x44614f, 0x3f5873, 0x6b4a6e, 0x80602a, 0x8a3f36 };
            UIColor *tone = Hex(tones[name.hash % 6]);
            gradient(c, r, @[shade(tone, 0.3), shade(tone, -0.15)], (CGFloat[]){ 0, 1 });
            NSString *first = name.length ? [name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] : @"?";
            UIFont *f = [UIFont boldSystemFontOfSize:size * 0.5];
            CGSize s = [first sizeWithFont:f];
            CGContextSetShadowWithColor(c, CGSizeMake(0, -1), 0, [UIColor colorWithWhite:0 alpha:0.4].CGColor);
            [[UIColor whiteColor] set];
            [first drawAtPoint:CGPointMake((size - s.width) / 2, (size - s.height) / 2 - 0.5) withFont:f];
        }
        CGContextRestoreGState(c);
    });
    [faces setObject:hit forKey:key];
    return hit;
}
