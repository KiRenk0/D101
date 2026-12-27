// 程序入口：四个标签页，以及从别的程序打开的文件和房间链接
#import "MapUi.h"
#import "Kit.h"
#import "AutoBackup.h"

@interface AppDelegate : UIResponder <UIApplicationDelegate, UITabBarControllerDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

static UITabBarController *tabs;
UINavigationController *TabNav(int i) { return tabs.viewControllers[i]; }
void SelectTab(int i) {
    [TabNav(i) popToRootViewControllerAnimated:NO];
    tabs.selectedIndex = i;
}

static NSString *dataDir(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/AIcoc"]; }
NSString *BackupDir(void) { return [dataDir() stringByAppendingPathComponent:@"backups"]; }

@implementation AppDelegate

- (UITabBarController *)makeRoot {
    UIViewController *pages[] = { HomePage(), CardsPage(), LibraryPage(), SettingsPage() };
    NSString *names[] = { @"跑团", @"角色卡", @"资料库", @"设置" }, *icons[] = { @"die", @"cards", @"books", @"gear" };
    NSMutableArray *navs = [NSMutableArray new];
    for (int i = 0; i < 4; i++) {
        UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:pages[i]];
        n.tabBarItem = [[UITabBarItem alloc] initWithTitle:names[i] image:TabIcon(icons[i]) tag:i];
        [navs addObject:n];
    }
    UITabBarController *t = [UITabBarController new];
    t.viewControllers = navs;
    t.delegate = self;
    return t;
}

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = [UIColor blackColor];
    NSString *path = [dataDir() stringByAppendingPathComponent:@"aicoc.db"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dataDir() withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:NULL];
    __block BOOL damaged = NO;
    void (^open)(void) = ^{
        @try {
            Shared = [[Services alloc] initWithStore:[[Store alloc] initWithPath:path]];
        } @catch (DamagedError *e) {
            damaged = YES;
            @throw;
        }
    };
    NSString *e = Try(open);
    if (!e) {
        [self start];
        [self.window makeKeyAndVisible];
        return YES;
    }
    UIViewController *wait = [UIViewController new];
    self.window.rootViewController = wait;
    [self.window makeKeyAndVisible];
    if (!damaged || !AutoBackups(BackupDir()).count) {
        Tell(@"无法启动", e);
        return YES;
    }
    // 恢复可能要很久，放到后台做，否则系统会以为程序卡死而关掉它
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectInset(wait.view.bounds, 20, 0)];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    l.backgroundColor = [UIColor clearColor];
    l.textColor = [UIColor whiteColor];
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    l.text = @"数据文件已损坏，正在用自动备份恢复…";
    [wait.view addSubview:l];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool {
        __block NSString *notice = nil;
        NSString *bad = Try(^{ notice = RebuildStore(path, BackupDir()); });
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *still = bad ?: notice ? Try(open) : e;
            if (bad || still) { l.text = @""; Tell(@"无法启动", bad ?: still); return; }
            [self start];
            [self backUp];
            Tell(@"数据已从备份恢复", notice);
        });
    } });
    return YES;
}
- (void)start {
    Shared.drawPicture = ^(NSDictionary *board) { return MapPicture(board); };
    ApplyTheme();
    self.window.rootViewController = tabs = [self makeRoot];
}

- (void)applicationDidBecomeActive:(UIApplication *)app {
    // 让界面先显示出来
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self backUp]; });
}
/// 每天第一次打开时自动备份。平时不打扰，失败才提示。
- (void)backUp {
    static BOOL running;
    if (!Shared || running) return;
    running = YES;
    UIApplication *app = [UIApplication sharedApplication];
    // 刚好切走时也让它做完
    __block UIBackgroundTaskIdentifier task = [app beginBackgroundTaskWithExpirationHandler:^{ [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; }];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{ @autoreleasepool {
        NSString *e = Try(^{ AutoBackup(DB, BackupDir(), Today()); });
        dispatch_async(dispatch_get_main_queue(), ^{
            running = NO;
            if (task != UIBackgroundTaskInvalid) { [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; }
            if (e) Say(F(@"今天的自动备份没有成功：%@", e));
        });
    } });
}

/// 有没保存的内容时，再点当前标签不会直接回到首页
- (BOOL)tabBarController:(UITabBarController *)t shouldSelectViewController:(UIViewController *)v {
    if (v != t.selectedViewController) return YES;
    UINavigationController *n = (UINavigationController *)v;
    for (UIViewController *p in n.viewControllers) if ([p isKindOfClass:[Page class]] && ((Page *)p).leaving) return NO;
    return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url sourceApplication:(NSString *)from annotation:(id)x {
    if (!Shared) return NO;
    if (!url.isFileURL) {
        OD *link = RoomLinkParse(url.absoluteString);
        if (!link) return NO;
        SelectTab(0);
        [TabNav(0) pushViewController:JoinPage(link) animated:NO];
        return YES;
    }
    NSData *d = [NSData dataWithContentsOfURL:url];
    // 收件箱里的副本用完就删；直接指向原文件的不动
    if ([url.path has:@"/Inbox/"]) [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
    if (!d) return NO;
    ImportFile(url.lastPathComponent, d, nil, (UINavigationController *)tabs.selectedViewController);
    return YES;
}
@end

void RebuildRoot(int tab) {
    AppDelegate *d = (AppDelegate *)[UIApplication sharedApplication].delegate;
    ApplyTheme();
    d.window.rootViewController = tabs = [d makeRoot];
    tabs.selectedIndex = tab;
}

int main(int argc, char **argv) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"AppDelegate"); } }
