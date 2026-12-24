#import "Kit.h"
#import "Coc.h"
#import "Rpg.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#define IS(s, x) [(s) isEqual:@x]
Services *Shared;

void OnMain(void (^f)(void)) { if ([NSThread isMainThread]) f(); else dispatch_async(dispatch_get_main_queue(), f); }
void Attempt(void (^f)(void)) { NSString *e = Try(f); if (e) Tell(nil, e); }

NSString *MakeAvatar(UIImage *src) {
    if (!src || src.size.width < 1) Fail(@"无法读取这张图片");
    const CGFloat size = 256;
    CGFloat w = src.size.width, h = src.size.height, k = size / MIN(w, h);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), YES, 1);
    [[UIColor whiteColor] setFill];
    UIRectFill(CGRectMake(0, 0, size, size));
    // 立绘通常头在上方，竖图从顶部裁
    [src drawInRect:CGRectMake((size - w * k) / 2, h > w ? 0 : (size - h * k) / 2, w * k, h * k)];
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [@"data:image/jpeg;base64," stringByAppendingString:Base64Encode(UIImageJPEGRepresentation(out, 0.85))];
}

CGSize TextSize(NSString *s, UIFont *font, CGFloat width) {
    CGSize z = [s sizeWithFont:font constrainedToSize:CGSizeMake(width, 100000) lineBreakMode:NSLineBreakByWordWrapping];
    return CGSizeMake(ceilf(z.width), ceilf(z.height));
}
UILabel *Label(NSString *s, UIFont *font, UIColor *color) {
    UILabel *l = [UILabel new];
    l.text = s;
    l.font = font;
    l.textColor = color;
    l.backgroundColor = [UIColor clearColor];
    l.numberOfLines = 0;
    return l;
}

// ---------- 弹窗 ----------

/// 弹窗显示期间自己保留自己
@interface Dialog : NSObject <UIAlertViewDelegate, UIActionSheetDelegate>
@property (nonatomic, copy) void (^picked)(NSInteger i, NSString *text);
@property (nonatomic, strong) Dialog *me;
@end
@implementation Dialog
- (void)finish:(NSInteger)i text:(NSString *)s {
    void (^p)(NSInteger, NSString *) = _picked;
    _picked = nil;
    _me = nil;
    if (p) Attempt(^{ p(i, s); });
}
- (void)alertView:(UIAlertView *)a didDismissWithButtonIndex:(NSInteger)i { [self finish:i == a.cancelButtonIndex ? -1 : i text:a.alertViewStyle == UIAlertViewStylePlainTextInput ? [a textFieldAtIndex:0].text : nil]; }
- (void)actionSheet:(UIActionSheet *)a didDismissWithButtonIndex:(NSInteger)i { [self finish:i == a.cancelButtonIndex ? -1 : i text:nil]; }
@end

static Dialog *dialog(void (^picked)(NSInteger, NSString *)) {
    Dialog *d = [Dialog new];
    d.picked = picked;
    d.me = d;
    return d;
}
static UIView *host(void) { return [UIApplication sharedApplication].delegate.window; }

void Tell(NSString *title, NSString *text) {
    OnMain(^{ [[[UIAlertView alloc] initWithTitle:title ?: @"提示" message:text delegate:nil cancelButtonTitle:@"好" otherButtonTitles:nil] show]; });
}
void Menu(NSString *title, NSArray *items, int danger) {
    [host() endEditing:YES];
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:title delegate:dialog(^(NSInteger i, NSString *t) { if (i >= 0 && i < (NSInteger)items.count) ((void (^)(void))items[i][1])(); }) cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    for (NSArray *x in items) [s addButtonWithTitle:x[0]];
    s.destructiveButtonIndex = danger;
    s.cancelButtonIndex = [s addButtonWithTitle:@"取消"];
    [s showInView:host()];
}
void Confirm(NSString *title, NSString *text, NSString *ok, BOOL danger, void (^yes)(void)) {
    if (danger) {
        Menu(text.length ? F(@"%@\n%@", title, text) : title, @[@[ok ?: @"确定", yes]], 0);
        return;
    }
    [[[UIAlertView alloc] initWithTitle:title message:text delegate:dialog(^(NSInteger i, NSString *t) { if (i >= 0) yes(); }) cancelButtonTitle:@"取消" otherButtonTitles:ok ?: @"确定", nil] show];
}
void Prompt(NSString *title, NSString *text, NSString *value, NSString *ok, void (^done)(NSString *)) {
    UIAlertView *a = [[UIAlertView alloc] initWithTitle:title message:text delegate:dialog(^(NSInteger i, NSString *t) { if (i >= 0) done(t ?: @""); }) cancelButtonTitle:@"取消" otherButtonTitles:ok, nil];
    a.alertViewStyle = UIAlertViewStylePlainTextInput;
    [a textFieldAtIndex:0].text = value;
    [a textFieldAtIndex:0].clearButtonMode = UITextFieldViewModeWhileEditing;
    [a show];
}

static UIView *bezel(NSString *text, UIView *top, CGFloat minWidth) {
    UILabel *l = Label(text, [UIFont boldSystemFontOfSize:15], [UIColor whiteColor]);
    l.textAlignment = NSTextAlignmentCenter;
    l.tag = 7;
    CGSize s = TextSize(text, l.font, 220);
    CGFloat w = MAX(minWidth, s.width + 32), y = 16;
    UIView *v = [UIView new];
    v.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
    v.layer.cornerRadius = 10;
    if (top) { top.center = CGPointMake(w / 2, y + top.bounds.size.height / 2); [v addSubview:top]; y += top.bounds.size.height + 10; }
    l.frame = CGRectMake(16, y, w - 32, s.height);
    [v addSubview:l];
    v.bounds = CGRectMake(0, 0, w, y + s.height + 16);
    return v;
}
void Say(NSString *text) {
    OnMain(^{
        static UIView *old;
        [old removeFromSuperview];
        UIView *v = old = bezel(text, nil, 0), *w = host();
        v.userInteractionEnabled = NO;
        v.center = CGPointMake(w.bounds.size.width / 2, w.bounds.size.height * 0.42);
        [w addSubview:v];
        [UIView animateWithDuration:0.4 delay:MIN(4, 1.1 + text.length * 0.06) options:0 animations:^{ v.alpha = 0; } completion:^(BOOL f) { [v removeFromSuperview]; }];
    });
}

// ---------- 后台任务 ----------

void Awake(NSString *who, BOOL on) {
    static NSMutableSet *all;
    static int turn;
    all = all ?: [NSMutableSet new];
    if (on == [all containsObject:who]) return;
    if (on) [all addObject:who]; else [all removeObject:who];
    int mine = ++turn;
    if (all.count) { [UIApplication sharedApplication].idleTimerDisabled = YES; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (mine == turn) [UIApplication sharedApplication].idleTimerDisabled = NO; });
}

static UIView *cover;
static Job *current;
static void uncover(void) {
    [cover removeFromSuperview];
    cover = nil;
    current = nil;
    Awake(@"work", NO);
}
void WorkText(NSString *text) {
    OnMain(^{
        UIView *box = cover.subviews.lastObject;
        ((UILabel *)[box viewWithTag:7]).text = text;
    });
}
void Work(NSString *busy, BOOL canStop, void (^work)(Job *), void (^done)(void)) {
    if (cover) return;
    UIView *w = host();
    [w endEditing:YES];
    Job *job = current = [Job new];
    cover = [[UIView alloc] initWithFrame:w.bounds];
    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    [spin startAnimating];
    UIView *box = bezel(busy, spin, 190);
    if (canStop) {
        UIButton *b = GlossButton(@"取消", 0, ^{ [job stop]; WorkText(@"正在停止…"); });
        CGRect r = box.bounds;
        b.frame = CGRectMake(16, r.size.height - 2, r.size.width - 32, 36);
        [box addSubview:b];
        r.size.height += 48;
        box.bounds = r;
    }
    box.center = CGPointMake(w.bounds.size.width / 2, w.bounds.size.height / 2);
    [cover addSubview:box];
    // 很快就完成的不闪一下
    box.alpha = 0;
    [UIView animateWithDuration:0.15 delay:0.25 options:UIViewAnimationOptionAllowUserInteraction animations:^{ box.alpha = 1; } completion:nil];
    [w addSubview:cover];
    // 等待时不熄屏，否则系统会断网
    Awake(@"work", YES);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool {
        NSString *e = Try(^{ work(job); });
        dispatch_async(dispatch_get_main_queue(), ^{
            uncover();
            if (e) { if (!job.stopped) Tell(nil, e); }
            else if (!job.stopped && done) Attempt(done);
        });
    } });
}
Ask Asking(NSString *role, Job *job) { return ^OD *(NSDictionary *r) { return [Shared chat:role request:r game:nil job:job onText:nil]; }; }

// ---------- 导航栏按钮 ----------

@interface BarBlock : UIBarButtonItem
@property (nonatomic, copy) void (^run)(void);
@end
@implementation BarBlock
- (void)go { if (_run) Attempt(_run); }
@end
UIBarButtonItem *BarButton(NSString *title, BOOL primary, void (^tap)(void)) {
    BarBlock *b = [[BarBlock alloc] initWithTitle:title style:primary && IS(jtext(Shared.prefs, @"theme") ?: @"archive", "plain") ? UIBarButtonItemStyleDone : UIBarButtonItemStyleBordered target:nil action:@selector(go)];
    if (primary && !IS(jtext(Shared.prefs, @"theme") ?: @"archive", "plain")) b.tintColor = DarkTheme() ? Hex(0x3b8a70) : Hex(0xb5893f);
    b.target = b;
    b.run = tap;
    return b;
}
UIBarButtonItem *BarIcon(UIBarButtonSystemItem item, void (^tap)(void)) {
    BarBlock *b = [[BarBlock alloc] initWithBarButtonSystemItem:item target:nil action:@selector(go)];
    b.target = b;
    b.run = tap;
    return b;
}

// ---------- 输入框 ----------

@interface Input : UITextField
@property (nonatomic, copy) OnText typed;
/// 结束输入时整理文字
@property (nonatomic, copy) NSString *(^settle)(NSString *s);
@property (nonatomic) int limit;
@end
@interface Input ()
- (void)finished;
@end
/// 输入框不能当自己的代理：iOS 6 的 respondsToSelector: 会转问代理，造成死循环
@interface InputGuide : NSObject <UITextFieldDelegate>
@end
@implementation InputGuide
- (BOOL)textFieldShouldReturn:(UITextField *)t { [t resignFirstResponder]; return NO; }
- (void)textFieldDidEndEditing:(UITextField *)t { [(Input *)t finished]; }
@end
@implementation Input
- (id)initWithFrame:(CGRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    static InputGuide *guide;
    if (!guide) guide = [InputGuide new];
    self.delegate = guide;
    self.font = [UIFont systemFontOfSize:17];
    self.textColor = Accent();
    self.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    self.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.autocorrectionType = UITextAutocorrectionTypeNo;
    self.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.returnKeyType = UIReturnKeyDone;
    self.adjustsFontSizeToFitWidth = YES;
    self.minimumFontSize = 12;
    if (DarkTheme()) self.keyboardAppearance = UIKeyboardAppearanceAlert;
    [self addTarget:self action:@selector(edited) forControlEvents:UIControlEventEditingChanged];
    return self;
}
- (void)edited {
    // 拼音还没选字时不处理
    if (self.markedTextRange) return;
    if ((int)self.text.length > _limit) self.text = Cut(self.text, _limit);
    if (_typed) _typed(self.text);
}
- (void)finished {
    if (_settle) self.text = _settle(self.text);
    [self edited];
}
- (void)drawPlaceholderInRect:(CGRect)r {
    [[Faded() colorWithAlphaComponent:0.6] setFill];
    CGFloat h = self.font.lineHeight;
    [self.placeholder drawInRect:CGRectMake(0, (r.size.height - h) / 2, r.size.width, h) withFont:self.font lineBreakMode:NSLineBreakByTruncatingTail alignment:self.textAlignment];
}
/// 数字键盘没有完成键，补一条工具栏
- (void)addDone {
    UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    __weak Input *me = self;
    bar.items = @[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil], BarButton(@"完成", YES, ^{ [me resignFirstResponder]; })];
    self.inputAccessoryView = bar;
}
@end

// ---------- 行 ----------

static const CGFloat WIDTH = 300;

@interface Row ()
@property (nonatomic, copy) UITableViewCell *(^make)(UITableView *t);
@property (nonatomic, copy) CGFloat (^height)(void);
@property (nonatomic, strong) UITableViewCell *cell;
@property (nonatomic) BOOL clear, keep;
@property (nonatomic, strong) UILabel *liveLabel;
@end
@implementation Row
@end

@interface Part : NSObject
@property (nonatomic, copy) NSString *head, *foot;
@property (nonatomic, strong) NSMutableArray *rows;
@end
@implementation Part
@end


/// 一组单元格合成一块圆角卡片：外框、内部分隔线和顶部的压印阴影都自己画
@interface CardBack : UIView
@property (nonatomic) BOOL top, bottom, lit;
@end
@implementation CardBack
- (id)initWithFrame:(CGRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.contentMode = UIViewContentModeRedraw;
    return self;
}
- (void)drawRect:(CGRect)dirty {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGRect r = CGRectInset(self.bounds, 0.5, 0);
    CGFloat over = 20;
    if (_top) { r.origin.y += 0.5; r.size.height -= 0.5; } else { r.origin.y -= over; r.size.height += over; }
    if (_bottom) r.size.height -= 1.5; else r.size.height += over;
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:9];
    if (_bottom) {
        // 下沿的高光，像压进桌面
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 1), 0, Emboss().CGColor);
        [CellColor() setFill];
        [p fill];
        CGContextRestoreGState(c);
    }
    CGContextSaveGState(c);
    [p addClip];
    [_lit ? Accent() : CellColor() setFill];
    CGContextFillRect(c, self.bounds);
    if (!_bottom) {
        [LineColor() setFill];
        CGContextFillRect(c, CGRectMake(0, self.bounds.size.height - 0.5, self.bounds.size.width, 0.5));
    }
    CGContextRestoreGState(c);
    [[LineColor() colorWithAlphaComponent:1] setStroke];
    p.lineWidth = 1;
    [p stroke];
}
@end

/// 图片、标题、右侧的值或下方的说明
@interface LineCell : UITableViewCell
@property (nonatomic, readonly) UILabel *title, *side, *sub;
@property (nonatomic, strong) UIImageView *picture;
@end
@implementation LineCell
- (id)initWithKey:(NSString *)key {
    if (!(self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:key])) return nil;
    _title = Label(nil, nil, nil);
    _side = Label(nil, nil, nil);
    _sub = Label(nil, nil, nil);
    _picture = [UIImageView new];
    _title.numberOfLines = _side.numberOfLines = 1;
    _title.adjustsFontSizeToFitWidth = _side.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = _side.minimumScaleFactor = 0.75;
    _side.textAlignment = NSTextAlignmentRight;
    for (UIView *v in @[_picture, _title, _side, _sub]) [self.contentView addSubview:v];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize z = self.contentView.bounds.size;
    CGFloat x = 10, right = z.width - (self.accessoryView || self.accessoryType ? 4 : 10);
    if (_picture.image) {
        CGSize p = _picture.image.size;
        _picture.frame = CGRectMake(x - 2, floorf((z.height - p.height) / 2), p.width, p.height);
        x += p.width + 8;
    } else _picture.frame = CGRectZero;
    CGFloat w = right - x;
    if (_sub.text.length) {
        CGFloat h = MIN(TextSize(_sub.text, _sub.font, w).height, _sub.numberOfLines ? _sub.numberOfLines * _sub.font.lineHeight : 9999), y = floorf((z.height - 22 - h) / 2);
        _title.frame = CGRectMake(x, y, w, 22);
        _sub.frame = CGRectMake(x, y + 22, w, h);
        _side.frame = CGRectZero;
        return;
    }
    CGFloat t = _side.text.length ? MIN(TextSize(_title.text ?: @"", _title.font, 400).width, w * 0.7) : w;
    _title.frame = CGRectMake(x, 0, t, z.height);
    _side.frame = _side.text.length ? CGRectMake(x + t + 8, 0, w - t - 8, z.height) : CGRectZero;
    _sub.frame = CGRectZero;
}
/// 按下时底色变深，文字反白
- (void)tint:(BOOL)on {
    for (UILabel *l in @[_title, _side, _sub]) l.highlighted = on;
}
- (void)setHighlighted:(BOOL)on animated:(BOOL)a { [super setHighlighted:on animated:a]; [self tint:on || self.selected]; }
- (void)setSelected:(BOOL)on animated:(BOOL)a { [super setSelected:on animated:a]; [self tint:on || self.highlighted]; }
@end

static LineCell *cellOf(UITableView *t, NSString *title, UIColor *color) {
    LineCell *c = [t dequeueReusableCellWithIdentifier:@"line"] ?: [[LineCell alloc] initWithKey:@"line"];
    UIColor *lit = DarkTheme() ? [UIColor blackColor] : [UIColor whiteColor];
    c.title.text = title;
    c.title.textColor = color ?: Ink();
    c.title.font = [UIFont boldSystemFontOfSize:17];
    c.title.textAlignment = NSTextAlignmentLeft;
    c.side.text = c.sub.text = nil;
    c.side.font = [UIFont systemFontOfSize:16];
    c.side.textColor = Accent();
    c.sub.font = [UIFont systemFontOfSize:13];
    c.sub.textColor = Faded();
    c.sub.numberOfLines = 0;
    c.title.highlightedTextColor = c.side.highlightedTextColor = c.sub.highlightedTextColor = lit;
    c.picture.image = nil;
    c.accessoryView = nil;
    c.accessoryType = UITableViewCellAccessoryNone;
    c.selectionStyle = UITableViewCellSelectionStyleBlue;
    return c;
}
static UITableViewCell *bare(void) {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    return c;
}

// ---------- 表单页 ----------

NSString *HalfFifth(int v) { return F(@"%d / %d", v / 2, v / 5); }
NSString *Flow(NSArray *items) {
    return Join(Each(items, ^id(NSString *s) {
        NSMutableString *t = [[s swap:@" " to:@"\u00a0"] mutableCopy];
        for (NSUInteger i = t.length; i-- > 1;) if ([t characterAtIndex:i] >= 0x2e80 && [t characterAtIndex:i - 1] >= 0x2e80) [t insertString:@"\u2060" atIndex:i];
        return t;
    }), @"   ");
}

@interface PickPage : Page
@property (nonatomic, strong) NSArray *options;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy) OnText change;
@end

@interface Page () <UISearchBarDelegate>
@end
@implementation Page {
    NSMutableArray *_parts;
    BOOL _shown, _stale;
    OnText _searched;
}

- (id)initWithTitle:(NSString *)title {
    if (!(self = [super initWithStyle:UITableViewStyleGrouped])) return nil;
    self.title = title;
    _parts = [NSMutableArray new];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundView = nil;
    self.tableView.backgroundColor = Backdrop();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.navigationItem.backBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:self.title.length > 5 ? @"返回" : self.title style:UIBarButtonItemStyleBordered target:nil action:nil];
    [self refresh];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_shown) [self refresh];
    _shown = YES;
}
- (void)setStored:(BOOL)on {
    _stored = on;
    if (on) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(storeChanged) name:StoreChanged object:nil];
}
- (void)storeChanged {
    if (!self.isViewLoaded || _stale) return;
    // 一次操作可能触发多次，合并刷新
    _stale = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ _stale = NO; if (self.view.window) [self refresh]; });
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)didMoveToParentViewController:(UIViewController *)parent {
    [super didMoveToParentViewController:parent];
    if (parent) return;
    // 行里的 block 引用着本页，离开时清空才能释放
    [self closed];
    _searched = nil;
    _parts = [NSMutableArray new];
    self.leaving = nil;
    if (self.isViewLoaded) [self.tableView reloadData];
}
- (void)closed {}
- (void)build {}
- (void)refresh {
    if (!self.isViewLoaded) return;
    [self.view endEditing:YES];
    [self refill];
}
- (void)searchBar:(NSString *)hint change:(OnText)change {
    if (self.tableView.tableHeaderView) return;
    UISearchBar *b = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    b.placeholder = hint;
    b.delegate = self;
    b.autocorrectionType = UITextAutocorrectionTypeNo;
    b.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _searched = [change copy];
    self.tableView.tableHeaderView = b;
}
- (void)searchBar:(UISearchBar *)b textDidChange:(NSString *)s { if (_searched) _searched(s.trimmed); [self refill]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)b { [b resignFirstResponder]; }
- (void)refill {
    if (!self.isViewLoaded) return;
    _parts = [NSMutableArray new];
    Attempt(^{ [self build]; });
    [self.tableView reloadData];
}
- (void)update {
    for (Part *p in _parts) for (Row *r in p.rows) if (r.live && r.liveLabel && r.cell) r.liveLabel.text = r.live();
}

- (void)setLeaving:(NSString *(^)(void))leaving {
    _leaving = [leaving copy];
    __weak Page *me = self;
    if (leaving) self.navigationItem.leftBarButtonItem = BarButton(@"返回", NO, ^{ [me leave]; });
}
- (void)leave {
    [self.view endEditing:YES];
    NSString *ask = _leaving ? _leaving() : nil;
    __weak Page *me = self;
    if (ask) Confirm(ask, nil, @"放弃", YES, ^{ [me.navigationController popViewControllerAnimated:YES]; });
    else [self.navigationController popViewControllerAnimated:YES];
}
- (void)push:(UIViewController *)page { [self.navigationController pushViewController:page animated:YES]; }
- (void)replace:(UIViewController *)page {
    NSMutableArray *all = [self.navigationController.viewControllers mutableCopy];
    [all removeObject:self];
    [all addObject:page];
    [self.navigationController setViewControllers:all animated:YES];
}

// ---------- 添加行 ----------

- (Part *)part {
    if (!_parts.count) [self head:nil];
    return _parts.lastObject;
}
- (void)head:(NSString *)title {
    Part *p = [Part new];
    p.head = title;
    p.rows = [NSMutableArray new];
    [_parts addObject:p];
}
- (void)foot:(NSString *)text { Part *p = self.part; if (text.length) p.foot = p.foot ? F(@"%@\n%@", p.foot, text) : text; }
- (Row *)add:(UITableViewCell *(^)(UITableView *t))make {
    Row *r = [Row new];
    r.make = make;
    [self.part.rows addObject:r];
    return r;
}
- (Row *)link:(NSString *)title sub:(NSString *)sub tap:(void (^)(void))tap { return [self link:title sub:sub image:nil tap:tap]; }
- (Row *)link:(NSString *)title sub:(NSString *)sub image:(UIImage *)image tap:(void (^)(void))tap {
    CGFloat w = WIDTH - 20 - (tap ? 24 : 0) - (image ? image.size.width + 10 : 0);
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, title, nil);
        c.sub.text = sub;
        c.picture.image = image;
        if (tap) c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return c;
    }];
    r.tap = tap;
    r.height = ^{ return MAX(sub ? 50 : 44, MAX(image.size.height + 10, sub ? 32 + TextSize(sub, [UIFont systemFontOfSize:13], w).height : 0)); };
    return r;
}
- (Row *)value:(NSString *)title value:(NSString *)value tap:(void (^)(void))tap {
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, title, nil);
        c.side.text = value;
        if (tap) c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        else c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }];
    r.tap = tap;
    return r;
}
- (Row *)words:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    Row *r = [self add:^(UITableView *t) {
        UITableViewCell *c = [t dequeueReusableCellWithIdentifier:@"text"];
        if (!c) {
            c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"text"];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            UILabel *l = Label(nil, font, color);
            l.tag = 9;
            [c.contentView addSubview:l];
        }
        UILabel *l = (UILabel *)[c.contentView viewWithTag:9];
        l.font = font;
        l.textColor = color;
        l.text = text;
        l.frame = CGRectMake(10, 10, WIDTH - 20, TextSize(text, font, WIDTH - 20).height);
        return c;
    }];
    r.height = ^{ return MAX(44, TextSize(text, font, WIDTH - 20).height + 20); };
    return r;
}
- (Row *)text:(NSString *)text { return [self words:text font:[UIFont systemFontOfSize:15] color:Ink()]; }
- (Row *)story:(NSString *)text { return [self words:text font:StoryFont() color:Ink()]; }
- (Row *)liveText:(NSString *(^)(void))text {
    Row *r = [Row new];
    __weak Row *me = r;
    r.live = text;
    r.keep = YES;
    r.make = ^(UITableView *t) {
        UITableViewCell *c = bare();
        UILabel *l = me.liveLabel = Label(text(), [UIFont systemFontOfSize:14], Ink());
        l.frame = CGRectMake(10, 4, WIDTH - 20, 56);
        l.adjustsFontSizeToFitWidth = YES;
        [c.contentView addSubview:l];
        return c;
    };
    r.height = ^{ return (CGFloat)64; };
    [self.part.rows addObject:r];
    return r;
}

/// 左边名称、右边输入框；live 显示在最右侧
- (Row *)input:(NSString *)label value:(NSString *)value hint:(NSString *)hint max:(int)max number:(BOOL)number setup:(void (^)(Input *))setup change:(OnText)change {
    Row *r = [Row new];
    __weak Row *me = r;
    __weak Page *page = self;
    r.keep = YES;
    r.make = ^(UITableView *t) {
        UITableViewCell *c = bare();
        UILabel *l = Label(label, [UIFont boldSystemFontOfSize:17], Ink());
        l.numberOfLines = 1;
        l.adjustsFontSizeToFitWidth = YES;
        l.minimumScaleFactor = 0.7;
        CGFloat side = me.live ? 62 : 0, w = label.length ? MIN(number ? WIDTH - 90 - side : 150, TextSize(label, l.font, 400).width + 2) : 0, x = 10 + (w ? w + 12 : 0);
        l.frame = CGRectMake(10, 0, w, 43);
        [c.contentView addSubview:l];
        if (number) x = WIDTH - 80 - side;
        Input *f = [[Input alloc] initWithFrame:CGRectMake(x, 0, WIDTH - 10 - side - x, 43)];
        f.text = value;
        f.placeholder = hint;
        f.limit = max;
        f.accessibilityLabel = label;
        if (number) f.textAlignment = NSTextAlignmentRight;
        if (setup) setup(f);
        f.typed = ^(NSString *s) { change(s); [page update]; };
        f.tag = 11;
        [c.contentView addSubview:f];
        if (side) {
            UILabel *v = me.liveLabel = Label(me.live(), [UIFont systemFontOfSize:14], Faded());
            v.numberOfLines = 1;
            v.adjustsFontSizeToFitWidth = YES;
            v.textAlignment = NSTextAlignmentRight;
            v.frame = CGRectMake(WIDTH - 10 - side + 4, 0, side - 4, 43);
            [c.contentView addSubview:v];
        }
        return c;
    };
    r.tap = ^{ [[me.cell.contentView viewWithTag:11] becomeFirstResponder]; };
    [self.part.rows addObject:r];
    return r;
}
- (Row *)field:(NSString *)label value:(NSString *)value hint:(NSString *)hint max:(int)max change:(OnText)change { return [self input:label value:value hint:hint max:max number:NO setup:nil change:change]; }
- (Row *)secret:(NSString *)label hint:(NSString *)hint change:(OnText)change { return [self input:label value:@"" hint:hint max:1000 number:NO setup:^(Input *f) { f.secureTextEntry = YES; } change:change]; }
- (Row *)number:(NSString *)label value:(int)value min:(int)min max:(int)max change:(OnInt)change {
    return [self input:label value:F(@"%d", value) hint:@"0" max:7 number:YES setup:^(Input *f) {
        // 数字键盘没有负号
        f.keyboardType = min < 0 ? UIKeyboardTypeNumbersAndPunctuation : UIKeyboardTypeNumberPad;
        f.clearButtonMode = UITextFieldViewModeNever;
        f.clearsOnBeginEditing = YES;
        if (min >= 0) [f addDone];
        // 没有输入就离开时恢复原值，超出范围时取最近的合法值
        __block int last = value;
        f.settle = ^(NSString *s) {
            if ([s.trimmed matches:@"[+-]?[0-9]+"]) last = Clamp(s.intValue, min, max);
            return F(@"%d", last);
        };
    } change:^(NSString *s) { if ([s.trimmed matches:@"[+-]?[0-9]+"]) change(Clamp(s.intValue, min, max)); }];
}
/// 一行两个数字，如职业点与兴趣点；live 显示合计
- (Row *)duo:(NSString *)label first:(int)a second:(int)b max:(int)max change:(void (^)(int, int))change {
    __block int one = a, two = b;
    Row *r = [self number:label value:b min:0 max:max change:^(int n) { two = n; change(one, two); }];
    UITableViewCell *(^inner)(UITableView *) = r.make;
    __weak Page *page = self;
    r.make = ^(UITableView *t) {
        UITableViewCell *c = inner(t);
        Input *f = (Input *)[c.contentView viewWithTag:11], *g = [[Input alloc] initWithFrame:CGRectZero];
        f.frame = CGRectMake(194, 7, 48, 30);
        g.frame = CGRectMake(141, 7, 48, 30);
        g.text = a ? F(@"%d", a) : @"";
        if (!b) f.text = @"";
        for (Input *x in @[f, g]) {
            x.borderStyle = UITextBorderStyleRoundedRect;
            x.textAlignment = NSTextAlignmentCenter;
            x.font = [UIFont systemFontOfSize:14];
            x.placeholder = x == g ? @"职业" : @"兴趣";
            x.keyboardType = UIKeyboardTypeNumberPad;
            x.clearsOnBeginEditing = NO;
            x.limit = 3;
            BOOL first = x == g;
            x.settle = nil;
            x.typed = ^(NSString *s) { int n = Clamp(s.intValue, 0, max); if (first) one = n; else two = n; change(one, two); [page update]; };
        }
        [g addDone];
        f.accessibilityLabel = [label stringByAppendingString:@"兴趣点"];
        g.accessibilityLabel = [label stringByAppendingString:@"职业点"];
        UILabel *l = c.contentView.subviews[0];
        l.frame = CGRectMake(10, 0, 126, 43);
        l.font = [UIFont boldSystemFontOfSize:15];
        [c.contentView addSubview:g];
        return c;
    };
    return r;
}
- (Row *)area:(NSString *)label value:(NSString *)value hint:(NSString *)hint max:(int)max change:(OnText)change {
    __weak Page *me = self;
    NSString *shown = value.blank ? hint ?: @"未填写" : [Cut(value, 200) replace:@"\\s*\\n\\s*" with:@" "];
    UIFont *font = [UIFont systemFontOfSize:14];
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, label, nil);
        c.sub.text = shown;
        c.sub.font = font;
        c.sub.numberOfLines = 3;
        c.sub.textColor = value.blank ? [Faded() colorWithAlphaComponent:0.7] : Accent();
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return c;
    }];
    r.height = ^{ return 34 + MIN(54, TextSize(shown, font, WIDTH - 44).height); };
    r.tap = ^{ [me push:[[TextPage alloc] initWithTitle:label text:value hint:hint max:max done:change]]; };
    return r;
}
- (Row *)pick:(NSString *)label options:(NSArray *)options value:(NSString *)value change:(OnText)change {
    __weak Page *me = self;
    NSArray *now = First(options, ^BOOL(NSArray *o) { return [o[0] isEqual:value ?: @""]; });
    return [self value:label value:now[1] tap:^{
        PickPage *p = [[PickPage alloc] initWithTitle:label];
        p.options = options;
        p.value = value ?: @"";
        p.change = change;
        [me push:p];
    }];
}
- (Row *)segments:(NSArray *)options value:(NSString *)value change:(OnText)change {
    __weak Page *me = self;
    UISegmentedControl *s = [[UISegmentedControl alloc] initWithItems:Each(options, ^id(NSArray *o) { return o[1]; })];
    s.frame = CGRectMake(0, 0, WIDTH, 40);
    // 选项多时按字数分配宽度，避免挤在一起
    CGFloat sum = 0;
    for (NSArray *o in options) sum += TextSize(o[1], [UIFont boldSystemFontOfSize:14], 300).width + 14;
    // 分隔线各占一点，算进总宽，右边才能与卡片对齐
    CGFloat room = WIDTH - (options.count - 1), left = room;
    if (options.count > 3) for (NSUInteger i = 0; i < options.count; i++) {
        CGFloat w = i == options.count - 1 ? left : floorf((TextSize(options[i][1], [UIFont boldSystemFontOfSize:14], 300).width + 14) * room / sum);
        [s setWidth:w forSegmentAtIndex:i];
        left -= w;
    }
    [s setTitleTextAttributes:@{ UITextAttributeFont: [UIFont boldSystemFontOfSize:sum > WIDTH ? 12 : 14] } forState:UIControlStateNormal];
    for (NSUInteger i = 0; i < options.count; i++) if ([options[i][0] isEqual:value]) s.selectedSegmentIndex = i;
    OnText changed = ^(NSString *v) { change(v); [me refresh]; };
    SkinSegments(s);
    objc_setAssociatedObject(s, "run", ^(UISegmentedControl *x) { Attempt(^{ changed(options[x.selectedSegmentIndex][0]); }); }, OBJC_ASSOCIATION_COPY);
    [s addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    return [self view:s height:40 plain:YES];
}
- (void)segmentChanged:(UISegmentedControl *)s { ((void (^)(UISegmentedControl *))objc_getAssociatedObject(s, "run"))(s); }
- (Row *)toggle:(NSString *)label sub:(NSString *)sub on:(BOOL)on change:(OnBool)change {
    UISwitch *s = [UISwitch new];
    s.on = on;
    s.accessibilityLabel = label;
    objc_setAssociatedObject(s, "run", ^(UISwitch *x) { BOOL v = x.on; Attempt(^{ change(v); }); }, OBJC_ASSOCIATION_COPY);
    [s addTarget:self action:@selector(switched:) forControlEvents:UIControlEventValueChanged];
    CGFloat w = WIDTH - 20 - 94;
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, label, nil);
        c.sub.text = sub;
        c.accessoryView = s;
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }];
    r.height = ^{ return sub ? 34 + TextSize(sub, [UIFont systemFontOfSize:13], w).height : 44; };
    return r;
}
- (void)switched:(UISwitch *)s { ((void (^)(UISwitch *))objc_getAssociatedObject(s, "run"))(s); }
- (Row *)check:(NSString *)label on:(BOOL)on change:(OnBool)change {
    __weak Page *me = self;
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, label, on ? Accent() : nil);
        c.title.font = [UIFont systemFontOfSize:17];
        if (on) c.accessoryType = UITableViewCellAccessoryCheckmark;
        return c;
    }];
    r.tap = ^{ change(!on); [me refresh]; };
    return r;
}
- (Row *)button:(NSString *)title style:(int)style tap:(void (^)(void))tap {
    if (style) return [self view:GlossButton(title, style, tap) height:44 plain:YES];
    Row *r = [self add:^(UITableView *t) {
        LineCell *c = cellOf(t, title, Accent());
        c.title.font = [UIFont boldSystemFontOfSize:16];
        c.title.textAlignment = NSTextAlignmentCenter;
        return c;
    }];
    r.tap = tap;
    return r;
}
- (Row *)buttons:(NSArray *)items {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, WIDTH, 44)];
    CGFloat w = (WIDTH - 8 * (items.count - 1)) / items.count, x = 0;
    for (NSArray *i in items) {
        UIButton *b = GlossButton(i[0], [i[1] intValue], i[2]);
        b.frame = CGRectMake(roundf(x), 0, roundf(w), 44);
        [v addSubview:b];
        x += w + 8;
    }
    return [self view:v height:44 plain:YES];
}
- (Row *)grid:(NSArray *)cells columns:(int)n {
    CGFloat w = floorf(WIDTH / n), h = 62;
    int rows = ((int)cells.count + n - 1) / n;
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, WIDTH, rows * h)];
    for (int i = 0; i < rows * n; i++) {
        OD *x = i < (int)cells.count ? cells[i] : nil;
        UIView *b = [[UIView alloc] initWithFrame:CGRectMake(i % n * w, i / n * h, i % n == n - 1 ? WIDTH - w * (n - 1) : w, h)];
        CGFloat bw = b.bounds.size.width;
        // 格线
        if (i % n) { UIView *l = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0.5, h)]; l.backgroundColor = LineColor(); [b addSubview:l]; }
        if (i / n) { UIView *l = [[UIView alloc] initWithFrame:CGRectMake(0, 0, bw, 0.5)]; l.backgroundColor = LineColor(); [b addSubview:l]; }
        if (x) {
            NSString *text[] = { x[@"label"], x[@"value"], jstr(x, @"foot") };
            UIFont *font[] = { [UIFont systemFontOfSize:12], [UIFont boldSystemFontOfSize:20], [UIFont systemFontOfSize:11] };
            CGFloat top[] = { 5, 20, 44 }, tall[] = { 15, 24, 14 };
            for (int k = 0; k < 3; k++) {
                UILabel *l = Label(text[k], font[k], k == 1 ? (x[@"tap"] ? Accent() : Ink()) : Faded());
                l.numberOfLines = 1;
                l.adjustsFontSizeToFitWidth = YES;
                l.minimumScaleFactor = 0.6;
                l.textAlignment = NSTextAlignmentCenter;
                l.frame = CGRectMake(3, top[k], bw - 6, tall[k]);
                [b addSubview:l];
            }
            if (x[@"tap"]) {
                UIButton *hit = [UIButton buttonWithType:UIButtonTypeCustom];
                hit.frame = b.bounds;
                hit.showsTouchWhenHighlighted = YES;
                hit.accessibilityLabel = x[@"label"];
                objc_setAssociatedObject(hit, "run", x[@"tap"], OBJC_ASSOCIATION_COPY);
                [hit addTarget:self action:@selector(gridTapped:) forControlEvents:UIControlEventTouchUpInside];
                [b addSubview:hit];
            }
        }
        [v addSubview:b];
    }
    return [self view:v height:rows * h plain:NO];
}
- (void)gridTapped:(UIButton *)b { Attempt(objc_getAssociatedObject(b, "run")); }
- (Row *)view:(UIView *)view height:(CGFloat)height plain:(BOOL)plain {
    Row *r = [self add:^(UITableView *t) {
        UITableViewCell *c = bare();
        // 单元格的内容宽度正好是 300
        [c.contentView addSubview:view];
        return c;
    }];
    r.keep = YES;
    r.clear = plain;
    r.height = ^{ return height; };
    return r;
}
- (void)empty:(NSString *)text {
    UILabel *l = Label(text, [UIFont systemFontOfSize:15], OnBack());
    l.textAlignment = NSTextAlignmentCenter;
    l.shadowColor = Emboss();
    l.shadowOffset = CGSizeMake(0, 1);
    CGFloat h = TextSize(text, l.font, 260).height;
    l.frame = CGRectMake(20, 24, 260, h);
    [self view:l height:h + 48 plain:YES];
}

// ---------- 表格 ----------

- (Row *)row:(NSIndexPath *)i { return [_parts[i.section] rows][i.row]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return _parts.count; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return [_parts[s] rows].count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)i {
    Row *r = [self row:i];
    UITableViewCell *c = r.cell ?: r.make(t);
    if (r.keep) r.cell = c;
    if (r.more) c.accessoryType = UITableViewCellAccessoryDetailDisclosureButton;
    // 系统的行尾箭头是深灰色，深色主题下看不见
    if (DarkTheme() && c.accessoryType == UITableViewCellAccessoryDisclosureIndicator) c.accessoryView = [[UIImageView alloc] initWithImage:Drawn(CGSizeMake(9, 13), ^(CGContextRef g) {
        CGContextMoveToPoint(g, 1.5, 1.5);
        CGContextAddLineToPoint(g, 7, 6.5);
        CGContextAddLineToPoint(g, 1.5, 11.5);
        CGContextSetLineWidth(g, 2.5);
        [Faded() setStroke];
        CGContextStrokePath(g);
    })];
    if (r.clear) {
        c.backgroundView = [UIView new];
        // 紧跟在卡片下面的按钮往下让一点
        UIView *v = c.contentView.subviews.count ? c.contentView.subviews[0] : nil;
        CGRect f = v.frame;
        f.origin.y = [self gapAbove:i];
        if (![v isKindOfClass:[UILabel class]]) v.frame = f;
        return c;
    }
    NSInteger n = [_parts[i.section] rows].count;
    for (int lit = 0; lit < 2; lit++) {
        UIView *old = lit ? c.selectedBackgroundView : c.backgroundView;
        CardBack *b = [old isKindOfClass:[CardBack class]] ? (CardBack *)old : [CardBack new];
        b.top = i.row == 0;
        b.bottom = i.row == n - 1;
        // 与透明的行相邻时也收成圆角
        if (i.row > 0 && ((Row *)[_parts[i.section] rows][i.row - 1]).clear) b.top = YES;
        if (i.row < n - 1 && ((Row *)[_parts[i.section] rows][i.row + 1]).clear) b.bottom = YES;
        b.lit = lit;
        [b setNeedsDisplay];
        if (lit) c.selectedBackgroundView = b; else c.backgroundView = b;
    }
    return c;
}
- (CGFloat)tableView:(UITableView *)t heightForRowAtIndexPath:(NSIndexPath *)i {
    Row *r = [self row:i];
    CGFloat h = r.height ? r.height() : 44;
    // 透明的行（按钮、分段）与上下的内容之间留出间距
    return r.clear ? h + [self gapAbove:i] + (i.row < (NSInteger)[_parts[i.section] rows].count - 1 ? 10 : 0) : h;
}
- (CGFloat)gapAbove:(NSIndexPath *)i { return i.row > 0 && !((Row *)[_parts[i.section] rows][i.row - 1]).clear ? 10 : 0; }
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)i {
    [t deselectRowAtIndexPath:i animated:YES];
    Row *r = [self row:i];
    if (r.tap) Attempt(r.tap);
}
- (void)tableView:(UITableView *)t accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)i { Row *r = [self row:i]; if (r.more) Attempt(r.more); }
- (BOOL)tableView:(UITableView *)t canEditRowAtIndexPath:(NSIndexPath *)i { return [self row:i].remove != nil; }
- (NSString *)tableView:(UITableView *)t titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)i { return @"删除"; }
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)s forRowAtIndexPath:(NSIndexPath *)i { Row *r = [self row:i]; if (s == UITableViewCellEditingStyleDelete && r.remove) Attempt(r.remove); }

static UIFont *headFont(void) { return [UIFont boldSystemFontOfSize:17]; }
static UIFont *footFont(void) { return [UIFont systemFontOfSize:13]; }
- (UIView *)caption:(NSString *)s font:(UIFont *)f top:(CGFloat)top {
    if (!s.length) return nil;
    UIView *v = [UIView new];
    UILabel *l = Label(s, f, OnBack());
    l.shadowColor = Emboss();
    l.shadowOffset = CGSizeMake(0, 1);
    l.frame = CGRectMake(19, top, 282, TextSize(s, f, 282).height);
    [v addSubview:l];
    return v;
}
- (UIView *)tableView:(UITableView *)t viewForHeaderInSection:(NSInteger)s { return [self caption:[_parts[s] head] font:headFont() top:s ? 8 : 14]; }
- (UIView *)tableView:(UITableView *)t viewForFooterInSection:(NSInteger)s { return [self caption:[_parts[s] foot] font:footFont() top:6]; }
- (CGFloat)tableView:(UITableView *)t heightForHeaderInSection:(NSInteger)s { return [_parts[s] head].length ? (s ? 36 : 42) : s ? 10 : 14; }
- (CGFloat)tableView:(UITableView *)t heightForFooterInSection:(NSInteger)s { NSString *f = [_parts[s] foot]; return f.length ? TextSize(f, footFont(), 282).height + 14 : 5; }
@end

@implementation PickPage
- (void)build {
    for (NSArray *o in _options) {
        __weak PickPage *me = self;
        [self check:o[1] on:[o[0] isEqual:_value] change:^(BOOL on) {
            OnText change = me.change;
            UINavigationController *nav = me.navigationController;
            // 先返回再通知：更改时可能还要弹窗确认
            [nav popViewControllerAnimated:YES];
            NSString *v = o[0];
            if (![v isEqual:me.value]) Attempt(^{ change(v); });
            if ([nav.topViewController isKindOfClass:[Page class]]) [(Page *)nav.topViewController refresh];
        }];
    }
}
- (void)viewDidAppear:(BOOL)a {
    [super viewDidAppear:a];
    NSUInteger i = [_options indexOfObjectPassingTest:^BOOL(NSArray *o, NSUInteger k, BOOL *stop) { return [o[0] isEqual:_value]; }];
    if (i != NSNotFound && i > 8) [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
}
@end

// ---------- 长文字 ----------

@implementation TextPage {
    UITextView *_view;
    NSString *_text, *_hint;
    int _max;
    OnText _done;
}
- (id)initWithTitle:(NSString *)title text:(NSString *)text hint:(NSString *)hint max:(int)max done:(OnText)done {
    if (!(self = [super init])) return nil;
    self.title = title;
    _text = text ?: @"";
    _hint = hint;
    _max = max;
    _done = [done copy];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = Paper();
    CGFloat top = 0;
    if (_hint.length) {
        UILabel *l = Label(_hint, [UIFont systemFontOfSize:13], Faded());
        CGFloat h = TextSize(_hint, l.font, 300).height;
        l.frame = CGRectMake(10, 8, 300, h);
        [self.view addSubview:l];
        top = h + 12;
    }
    _view = [[UITextView alloc] initWithFrame:CGRectMake(0, top, 320, self.view.bounds.size.height - top)];
    _view.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    _view.font = StoryFont();
    _view.textColor = Ink();
    _view.backgroundColor = [UIColor clearColor];
    _view.text = _text;
    _view.alwaysBounceVertical = YES;
    if (DarkTheme()) _view.keyboardAppearance = UIKeyboardAppearanceAlert;
    [self.view addSubview:_view];
    __weak TextPage *me = self;
    self.navigationItem.rightBarButtonItem = BarButton(@"完成", YES, ^{ [me.navigationController popViewControllerAnimated:YES]; });
    NSNotificationCenter *n = [NSNotificationCenter defaultCenter];
    [n addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)keyboard:(NSNotification *)n {
    CGRect r = [self.view convertRect:[n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
    CGRect f = _view.frame;
    f.size.height = MIN(self.view.bounds.size.height, r.origin.y) - f.origin.y;
    [UIView animateWithDuration:0.25 animations:^{ _view.frame = f; }];
}
- (void)viewDidAppear:(BOOL)a { [super viewDidAppear:a]; if (!_text.length) [_view becomeFirstResponder]; }
- (void)viewWillDisappear:(BOOL)a {
    [super viewWillDisappear:a];
    [_view resignFirstResponder];
    if (!self.isMovingFromParentViewController || !_done || [_view.text isEqual:_text]) return;
    NSString *s = Cut(_view.text, _max);
    OnText done = _done;
    _done = nil;
    Attempt(^{ done(s); });
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
@end

// ---------- 分页阅读 ----------

@implementation ReadPage {
    NSArray *_pages;
    UITextView *_view;
    UILabel *_count;
    UIBarButtonItem *_back, *_next;
    int _at;
}
- (id)initWithTitle:(NSString *)title text:(NSString *)text {
    if (!(self = [super init])) return nil;
    self.title = title;
    NSMutableArray *pages = [NSMutableArray new];
    // 每页约三千字，在换行处断开
    for (NSUInteger at = 0; at < text.length;) {
        NSUInteger end = MIN(text.length, at + 3000);
        if (end < text.length) {
            NSRange n = [text rangeOfString:@"\n" options:0 range:NSMakeRange(end, MIN(1500, text.length - end))];
            end = n.location != NSNotFound ? NSMaxRange(n) : [text rangeOfComposedCharacterSequenceAtIndex:end].location;
        }
        [pages addObject:[text substringWithRange:NSMakeRange(at, end - at)].trimmed];
        at = end;
    }
    _pages = pages.count ? pages : @[@"（没有内容）"];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = Paper();
    CGSize z = self.view.bounds.size;
    BOOL many = _pages.count > 1;
    _view = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, 320, z.height - (many ? 44 : 0))];
    _view.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    _view.editable = NO;
    _view.font = StoryFont();
    _view.textColor = Ink();
    _view.backgroundColor = [UIColor clearColor];
    [self.view addSubview:_view];
    if (many) {
        UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, z.height - 44, 320, 44)];
        bar.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
        __weak ReadPage *me = self;
        _back = BarButton(@"上一页", NO, ^{ [me go:-1]; });
        _next = BarButton(@"下一页", NO, ^{ [me go:1]; });
        _count = Label(nil, [UIFont boldSystemFontOfSize:14], [UIColor whiteColor]);
        _count.shadowColor = [UIColor colorWithWhite:0 alpha:0.5];
        _count.textAlignment = NSTextAlignmentCenter;
        _count.frame = CGRectMake(0, 0, 90, 30);
        UIBarButtonItem *(^gap)(void) = ^{ return [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil]; };
        bar.items = @[_back, gap(), [[UIBarButtonItem alloc] initWithCustomView:_count], gap(), _next];
        [self.view addSubview:bar];
    }
    [self go:0];
}
- (void)go:(int)step {
    _at = Clamp(_at + step, 0, (int)_pages.count - 1);
    _view.text = _pages[_at];
    _view.contentOffset = CGPointZero;
    _count.text = F(@"%d / %d", _at + 1, (int)_pages.count);
    _back.enabled = _at > 0;
    _next.enabled = _at < (int)_pages.count - 1;
}
@end

@interface PhotoPicker : NSObject <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, strong) PhotoPicker *me;
@property (nonatomic, copy) void (^done)(UIImage *);
@end
@implementation PhotoPicker
- (void)imagePickerController:(UIImagePickerController *)p didFinishPickingMediaWithInfo:(NSDictionary *)info {
    UIImage *i = info[UIImagePickerControllerOriginalImage];
    void (^done)(UIImage *) = _done;
    [p dismissViewControllerAnimated:YES completion:^{ Attempt(^{ done(i); }); }];
    _me = nil;
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController *)p { [p dismissViewControllerAnimated:YES completion:nil]; _me = nil; }
@end
void PickPhoto(UIViewController *from, void (^done)(UIImage *)) {
    PhotoPicker *d = [PhotoPicker new];
    d.me = d;
    d.done = done;
    UIImagePickerController *p = [UIImagePickerController new];
    p.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    p.delegate = d;
    [from presentViewController:p animated:YES completion:nil];
}

// ---------- 多处共用 ----------

NSArray *AllSystems(void) { return @[@"coc7", @"dnd5e", @"cpred", @"custom"]; }
NSArray *SystemOptions(NSArray *systems) { return Each(systems, ^id(NSString *s) { return @[s, SystemShort(s)]; }); }
NSString *LastSystem(void) { id s = [DB setting:@"lastSystem"]; return [AllSystems() containsObject:s ?: @""] ? s : @"coc7"; }
void SetLastSystem(NSString *s) { [DB setSetting:@"lastSystem" value:s]; }
NSArray *Lines(NSString *s) { return Each([s split:@"\n"], ^id(NSString *x) { return x.blank ? nil : x.trimmed; }); }
NSArray *Parts(NSString *s) { return Lines([[[s swap:@"，" to:@"\n"] swap:@"、" to:@"\n"] swap:@"," to:@"\n"]); }
NSString *Subtitle(NSDictionary *c) {
    OD *r = jget(c, @"rpg");
    NSString *system = SystemOf(c);
    NSArray *a;
    if (!r) a = @[jstr(c, @"occupation"), F(@"%d 岁", jint(c, @"age")), F(@"理智 %d", jint(c, @"san"))];
    else {
        int level = jint(r, @"level");
        a = @[jstr(r, @"origin"), jstr(c, @"occupation"), IS(system, "cpred") ? F(@"职业等级 %d", level) : IS(system, "custom") && level <= 1 ? @"" : F(@"%d 级", level), F(@"生命 %d", jint(DerivedOf(c), @"hpMax"))];
    }
    return Join(Where(a, ^BOOL(NSString *s) { return s.length > 0; }), @" · ");
}
