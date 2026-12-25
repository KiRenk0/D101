// 真机界面测试用：读取 /tmp/aicoc-drive/cmd 里的命令并执行，结果写到 out。只编进测试版，正式版不含。
//   tap 文字 | at x y | type 文字 | clear | drag x1 y1 x2 y2 | swipe 文字 | shot 名称 | dump | wait 秒 | alert 序号
#import "../src/ui/Kit.h"
#import <mach/mach.h>
#import <execinfo.h>
#import <fcntl.h>
#import <pthread.h>
#import <signal.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const DIR_ = @"/tmp/aicoc-drive";
CGImageRef UIGetScreenImage(void);

@interface NSObject (Private)
- (void)_setLocationInWindow:(CGPoint)p resetPrevious:(BOOL)r;
- (void)setWindow:(id)w;
- (void)setView:(id)v;
- (void)setGestureView:(id)v;
- (void)setPhase:(int)p;
- (void)setTapCount:(int)n;
- (void)setTimestamp:(double)t;
- (void)_setIsFirstTouchForView:(BOOL)b;
- (id)_touchesEvent;
- (void)_clearTouches;
- (void)_setGSEvent:(void *)e;
- (void)_addTouch:(id)t forDelayedDelivery:(BOOL)d;
@end
@interface GSProxy : NSObject {
@public
    unsigned flags, type, a;
    float x1, y1, x2, y2;
    unsigned b[10], c[7];
    float w, h, x3, y3;
    unsigned d[3];
}
@end
@implementation GSProxy
@end

/// 表格在事件为空时命中测试只返回自己，所以要给真的事件
#define EVENT ((UIEvent *)[[UIApplication sharedApplication] _touchesEvent])
static NSMutableString *out;
static void say(NSString *s) { [out appendFormat:@"%@\n", s]; }
static void spin(double s) { [UIApplication sharedApplication].idleTimerDisabled = YES; [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static void send(UITouch *t, int phase, CGPoint p) {
    UIApplication *app = [UIApplication sharedApplication];
    [t setTimestamp:[NSProcessInfo processInfo].systemUptime];
    [t _setLocationInWindow:p resetPrevious:phase == 0];
    [t setPhase:phase];
    id e = [app _touchesEvent];
    [e _clearTouches];
    GSProxy *g = [GSProxy new];
    g->x1 = g->x2 = p.x; g->y1 = g->y2 = p.y; g->x3 = p.x; g->y3 = p.y; g->w = g->h = 1;
    g->flags = 0x1010180; g->type = 3001;
    [e _setGSEvent:(__bridge void *)g];
    [e _addTouch:t forDelayedDelivery:NO];
    [app sendEvent:e];
}
static UIWindow *topWindow(CGPoint p) {
    for (UIWindow *w in [UIApplication sharedApplication].windows.reverseObjectEnumerator) if (!w.hidden && w.alpha > 0 && [w hitTest:[w convertPoint:p fromWindow:nil] withEvent:EVENT]) return w;
    return [UIApplication sharedApplication].keyWindow;
}
static BOOL walk(UIView *v, BOOL (^f)(UIView *v, CGRect r));
static double holding;
@interface NSObject (Held)
- (void)held:(id)g;
@end
/// 合成的触摸不会进入手势识别器，长按用假的识别器直接通知
@interface FakeHold : UILongPressGestureRecognizer
@property (nonatomic) CGPoint at;
@end
@implementation FakeHold
- (UIGestureRecognizerState)state { return UIGestureRecognizerStateBegan; }
- (CGPoint)locationInView:(UIView *)v { return [v convertPoint:_at fromView:nil]; }
@end
static void drag(CGPoint a, CGPoint b, int steps) {
    UIWindow *w = topWindow(a);
    if (!steps) {
        UIView *v = [w hitTest:[w convertPoint:a fromWindow:nil] withEvent:EVENT];
        if (holding) {
            UIResponder *r = v;
            while (r && ![r respondsToSelector:@selector(held:)]) r = r.nextResponder;
            FakeHold *g = [FakeHold new];
            g.at = a;
            [(NSObject *)r held:g];
            spin(0.7);
            return;
        }
        // iOS 6 的表格会截下合成的触摸，表格里的控件和行都改为直接触发
        __block UIView *hit = nil;
        walk(w, ^BOOL(UIView *x, CGRect r) {
            if (!CGRectContainsPoint(r, a) || !x.userInteractionEnabled) return NO;
            if ([x isKindOfClass:[UIControl class]] || [x isKindOfClass:[UITextView class]] || [x isKindOfClass:[UITableViewCell class]]) hit = x;
            return hit != nil;
        });
        if (hit && [v isKindOfClass:[UITableView class]] | [hit isKindOfClass:[UITextView class]] | [hit isKindOfClass:[UITextField class]]) {
            if ([hit isKindOfClass:[UITextField class]] || [hit isKindOfClass:[UITextView class]]) [hit becomeFirstResponder];
            else if ([hit isKindOfClass:[UIButton class]]) { if (((UIButton *)hit).enabled) [(UIButton *)hit sendActionsForControlEvents:UIControlEventTouchUpInside]; }
            else if ([hit isKindOfClass:[UISwitch class]]) { UISwitch *k = (UISwitch *)hit; [k setOn:!k.on animated:YES]; [k sendActionsForControlEvents:UIControlEventValueChanged]; }
            else if ([hit isKindOfClass:[UISegmentedControl class]]) {
                UISegmentedControl *k = (UISegmentedControl *)hit;
                CGFloat x = [k convertPoint:a fromView:nil].x, at = 0;
                for (NSUInteger i = 0; i < k.numberOfSegments; i++) {
                    CGFloat wide = [k widthForSegmentAtIndex:i] ?: k.bounds.size.width / k.numberOfSegments;
                    if (x >= at && x < at + wide) { k.selectedSegmentIndex = i; [k sendActionsForControlEvents:UIControlEventValueChanged]; break; }
                    at += wide;
                }
            } else {
                UITableView *table = (UITableView *)v;
                NSIndexPath *row = [table isKindOfClass:[UITableView class]] ? [table indexPathForCell:(UITableViewCell *)hit] : nil;
                if (row && [table.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) [table.delegate tableView:table didSelectRowAtIndexPath:row];
            }
            spin(0.7);
            return;
        }
    }
    UITouch *t = [[UITouch alloc] init];
    [t setWindow:w];
    [t setTapCount:1];
    CGPoint pa = [w convertPoint:a fromWindow:nil];
    [t _setLocationInWindow:pa resetPrevious:YES];
    // 手势识别器只收到登记了 gestureView 的触摸
    [t setView:[w hitTest:pa withEvent:EVENT]];
    if ([t respondsToSelector:@selector(setGestureView:)]) [t setGestureView:t.view];
    [t _setIsFirstTouchForView:YES];
    send(t, 0, pa);
    spin(0.12 + holding);
    for (int i = 1; i <= steps; i++) {
        send(t, 1, [w convertPoint:CGPointMake(a.x + (b.x - a.x) * i / steps, a.y + (b.y - a.y) * i / steps) fromWindow:nil]);
        spin(0.02);
    }
    send(t, 3, [w convertPoint:b fromWindow:nil]);
    spin(0.7);
}

static NSString *textOf(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UITextField class]]) return ((UITextField *)v).text.length ? ((UITextField *)v).text : ((UITextField *)v).placeholder;
    if ([v isKindOfClass:[UITextView class]]) return ((UITextView *)v).text;
    if ([v isKindOfClass:[UIButton class]]) return ((UIButton *)v).currentTitle ?: v.accessibilityLabel;
    if ([v isKindOfClass:NSClassFromString(@"UINavigationItemView")] || [v isKindOfClass:NSClassFromString(@"UINavigationItemButtonView")]) return [v valueForKey:@"title"];
    return v.accessibilityLabel;
}
static BOOL walk(UIView *v, BOOL (^f)(UIView *v, CGRect r)) {
    if (v.hidden || v.alpha < 0.02) return NO;
    for (UIView *s in v.subviews.reverseObjectEnumerator) if (walk(s, f)) return YES;
    return f(v, [v convertRect:v.bounds toView:nil]);
}
static BOOL onScreen(CGRect r) { CGPoint m = { CGRectGetMidX(r), CGRectGetMidY(r) }; return m.x > 0 && m.x < 320 && m.y > 20 && m.y < 480; }
/// 中心点没有被别的东西挡住
static BOOL exposed(UIWindow *w, UIView *v, CGRect r) {
    CGPoint m = { CGRectGetMidX(r), CGRectGetMidY(r) };
    if (topWindow(m) != w) return NO;
    UIView *h = [w hitTest:[w convertPoint:m fromWindow:nil] withEvent:EVENT];
    return [v isDescendantOfView:h] || [h isDescendantOfView:v] || [h isDescendantOfView:v.superview];
}
static CGRect locate(NSString *text) {
    __block CGRect hit = CGRectNull;
    for (int exact = 1; exact >= 0 && CGRectIsNull(hit); exact--)
        for (UIWindow *w in [UIApplication sharedApplication].windows.reverseObjectEnumerator) if (walk(w, ^BOOL(UIView *v, CGRect r) {
            NSString *s = textOf(v);
            if (!s.length || !onScreen(r) || !(exact ? [s isEqual:text] : [s has:text]) || !exposed(w, v, r)) return NO;
            hit = r;
            return YES;
        })) break;
    return hit;
}
/// 屏幕上没有时先往下滚动再找
static CGRect find(NSString *text) {
    CGRect r = locate(text);
    if (!CGRectIsNull(r)) return r;
    __block UIScrollView *list = nil;
    walk([UIApplication sharedApplication].delegate.window, ^BOOL(UIView *v, CGRect r) { if ([v isKindOfClass:[UITableView class]]) list = (UIScrollView *)v; return list != nil; });
    CGFloat max = list.contentSize.height + list.contentInset.bottom - list.bounds.size.height;
    for (CGFloat y = 0; list && CGRectIsNull(r) && y < max + 200; y += 200) {
        list.contentOffset = CGPointMake(0, MAX(0, MIN(y, max)));
        spin(0.05);
        r = locate(text);
    }
    return r;
}
static UIView *first(UIView *v) { if (v.isFirstResponder) return v; for (UIView *s in v.subviews) { UIView *x = first(s); if (x) return x; } return nil; }

static void run(NSString *line) {
    // 被切到后台时先等着：后台不能截图
    while ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) spin(0.2);
    NSRange sp = [line rangeOfString:@" "];
    NSString *cmd = sp.location == NSNotFound ? line : [line substringToIndex:sp.location], *arg = sp.location == NSNotFound ? @"" : [line substringFromIndex:sp.location + 1];
    if ([cmd isEqual:@"hold"]) {
        CGRect r = find(arg);
        if (CGRectIsNull(r)) { say(F(@"!! 找不到“%@”", arg)); return; }
        holding = 0.8;
        drag(CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)), CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)), 0);
        holding = 0;
    } else if ([cmd isEqual:@"tap"] || [cmd isEqual:@"swipe"]) {
        CGRect r = CGRectNull;
        for (int i = 0; i < 10 && CGRectIsNull(r = find(arg)); i++) spin(0.2);
        if (CGRectIsNull(r)) { say(F(@"!! 找不到“%@”", arg)); return; }
        CGPoint p = { CGRectGetMidX(r), CGRectGetMidY(r) };
        if ([cmd isEqual:@"tap"]) drag(p, p, 0);
        else drag(CGPointMake(250, p.y), CGPointMake(90, p.y), 10);
    } else if ([cmd isEqual:@"at"]) {
        NSArray *a = [arg split:@" "];
        CGPoint p = { [a[0] floatValue], [a[1] floatValue] };
        drag(p, p, 0);
    } else if ([cmd isEqual:@"drag"]) {
        NSArray *a = [arg split:@" "];
        drag(CGPointMake([a[0] floatValue], [a[1] floatValue]), CGPointMake([a[2] floatValue], [a[3] floatValue]), 12);
        spin(0.6);
    } else if ([cmd isEqual:@"scroll"]) {
        __block UITableView *list = nil;
        walk([UIApplication sharedApplication].delegate.window, ^BOOL(UIView *v, CGRect r) { if ([v isKindOfClass:[UITableView class]] && r.origin.x == 0) list = (UITableView *)v; return list != nil; });
        CGFloat max = MAX(0, list.contentSize.height + list.contentInset.bottom - list.bounds.size.height);
        list.contentOffset = CGPointMake(0, MAX(0, MIN(max, list.contentOffset.y + arg.floatValue)));
        spin(0.3);
        say(F(@"滚动到 %d / %d", (int)list.contentOffset.y, (int)max));
    } else if ([cmd isEqual:@"type"]) {
        UIView *f = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) f = f ?: first(w);
        if ([f isKindOfClass:[UISearchBar class]]) {
            UISearchBar *b = (UISearchBar *)f;
            b.text = arg;
            [b.delegate searchBar:b textDidChange:arg];
            return;
        }
        if (![f respondsToSelector:@selector(insertText:)]) { say(F(@"!! 没有正在输入的地方 %@", NSStringFromClass(f.class))); return; }
        [(id<UIKeyInput>)f insertText:[arg swap:@"\\n" to:@"\n"]];
        // 程序插入的文字不会通知 UITextView 的代理
        if ([f isKindOfClass:[UITextView class]] && [((UITextView *)f).delegate respondsToSelector:@selector(textViewDidChange:)]) [((UITextView *)f).delegate textViewDidChange:(UITextView *)f];
    } else if ([cmd isEqual:@"clear"]) {
        UIView *f = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) f = f ?: first(w);
        while ([f conformsToProtocol:@protocol(UIKeyInput)] && [(id<UIKeyInput>)f hasText]) [(id<UIKeyInput>)f deleteBackward];
    } else if ([cmd isEqual:@"keys"]) {
        [[UIApplication sharedApplication].delegate.window endEditing:YES];
        spin(0.4);
    } else if ([cmd isEqual:@"shot"]) {
        CGImageRef i = UIGetScreenImage();
        [UIImagePNGRepresentation([UIImage imageWithCGImage:i]) writeToFile:F(@"%@/%@.png", DIR_, arg) atomically:YES];
        CGImageRelease(i);
    } else if ([cmd isEqual:@"wait"]) spin(arg.doubleValue);
    else if ([cmd isEqual:@"until"]) {
        CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 40;
        while (CGRectIsNull(locate(arg))) { if (CFAbsoluteTimeGetCurrent() > end) { say(F(@"!! 没等到“%@”", arg)); return; } spin(0.1); }
    } else if ([cmd isEqual:@"open"]) {
        NSURL *u = [arg hasPrefix:@"/"] ? [NSURL fileURLWithPath:arg] : [NSURL URLWithString:arg];
        UIApplication *app = [UIApplication sharedApplication];
        [app.delegate application:app openURL:u sourceApplication:@"" annotation:@""];
        spin(0.5);
    } else if ([cmd isEqual:@"mem"]) {
        struct task_basic_info i;
        mach_msg_type_number_t n = TASK_BASIC_INFO_COUNT;
        task_info(mach_task_self(), TASK_BASIC_INFO, (task_info_t)&i, &n);
        say(F(@"内存 %.1f MB", i.resident_size / 1048576.0));
    } else if ([cmd isEqual:@"dump"]) {
        NSMutableArray *rows = [NSMutableArray new];
        for (UIWindow *w in [UIApplication sharedApplication].windows) walk(w, ^BOOL(UIView *v, CGRect r) {
            NSString *s = textOf(v);
            if (s.length && onScreen(r) && ![v isKindOfClass:[UIButton class]]) [rows addObject:@[@((int)r.origin.y * 1000 + (int)r.origin.x), F(@"%3d,%3d %@", (int)r.origin.x, (int)r.origin.y, Cut(s, 200))]];
            return NO;
        });
        for (NSArray *r in Sorted(rows, ^NSComparisonResult(id a, id b) { return [a[0] compare:b[0]]; })) say(r[1]);
    } else say(F(@"!! 不认识的命令：%@", line));
}

// 逐条记下执行到哪里；一条命令超过 25 秒还没完，就写出主线程的调用栈
static volatile double began;
static pthread_t mainThread;
static void trace(NSString *s) {
    int f = open("/tmp/aicoc-drive/trace", O_WRONLY | O_CREAT | O_APPEND, 0666);
    const char *c = [s stringByAppendingString:@"\n"].UTF8String;
    write(f, c, strlen(c));
    close(f);
}
static void *stack[60];
static volatile int depth;
static void stuck(int sig) { depth = backtrace(stack, 60); }
/// 系统库的符号被隐去，改从 Objective-C 运行时找地址所在的方法
static NSString *methodAt(uintptr_t pc) {
    uintptr_t best = 0;
    NSString *name = nil;
    unsigned n;
    Class *all = objc_copyClassList(&n);
    for (unsigned i = 0; i < n; i++) for (int meta = 0; meta < 2; meta++) {
        unsigned k;
        Method *m = class_copyMethodList(meta ? object_getClass(all[i]) : all[i], &k);
        for (unsigned j = 0; j < k; j++) {
            uintptr_t a = (uintptr_t)method_getImplementation(m[j]) & ~1u;
            if (a <= pc && a > best) { best = a; name = F(@"%c[%s %s]", meta ? '+' : '-', class_getName(all[i]), sel_getName(method_getName(m[j]))); }
        }
        free(m);
    }
    free(all);
    return F(@"%@ +%lu", name, (unsigned long)(pc - best));
}
static void watch(void) {
    mainThread = pthread_self();
    signal(SIGUSR2, stuck);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (;;) {
            sleep(5);
            if (began && CFAbsoluteTimeGetCurrent() - began > 25) { began = 0; trace(@"!! 卡住"); pthread_kill(mainThread, SIGUSR2);
                sleep(1);
                for (int i = 2; i < MIN(depth, 22); i++) trace(F(@"%d %@", i, methodAt((uintptr_t)stack[i]))); }
        }
    });
}

static void poll(void) {
    NSString *in = [DIR_ stringByAppendingPathComponent:@"cmd"], *s = [NSString stringWithContentsOfFile:in encoding:NSUTF8StringEncoding error:NULL];
    if (s && [s hasSuffix:@"\n.\n"]) {
        [[NSFileManager defaultManager] removeItemAtPath:in error:NULL];
        out = [NSMutableString new];
        for (NSString *l in [s split:@"\n"]) if (l.length && ![l isEqual:@"."]) { trace(l); began = CFAbsoluteTimeGetCurrent(); run(l); began = 0; }
        [out writeToFile:[DIR_ stringByAppendingPathComponent:@"out"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}
/// 用定时器而不是主队列来驱动：在主队列的任务里嵌套等待时，程序派到主队列的工作都会排不上
@interface Ticker : NSObject
@end
@implementation Ticker
- (void)tick { [UIApplication sharedApplication].idleTimerDisabled = YES; static BOOL inside; if (inside) return; inside = YES; poll(); inside = NO; }
@end
__attribute__((constructor)) static void start(void) {
    // 换用测试自己的数据目录，不碰手机上的真实存档。没换成就不要继续
    NSString *home = [DIR_ stringByAppendingPathComponent:@"home"];
    setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
    setenv("HOME", home.fileSystemRepresentation, 1);
    if (![NSHomeDirectory() isEqual:home]) { trace(F(@"!! 数据目录没有换成：%@", NSHomeDirectory())); _exit(3); }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ watch(); [NSTimer scheduledTimerWithTimeInterval:0.1 target:[Ticker new] selector:@selector(tick) userInfo:nil repeats:YES]; });
}
