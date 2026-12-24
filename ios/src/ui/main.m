// 程序入口：四个标签页，以及从别的程序打开的文件和房间链接
#import "Kit.h"

@interface AppDelegate : UIResponder <UIApplicationDelegate, UITabBarControllerDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

static UITabBarController *tabs;
UINavigationController *TabNav(int i) { return tabs.viewControllers[i]; }
void SelectTab(int i) {
    [TabNav(i) popToRootViewControllerAnimated:NO];
    tabs.selectedIndex = i;
}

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
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/AIcoc"];
    NSString *e = Try(^{
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:NULL];
        Shared = [[Services alloc] initWithStore:[[Store alloc] initWithPath:[dir stringByAppendingPathComponent:@"aicoc.db"]]];
    });
    if (e) {
        self.window.rootViewController = [UIViewController new];
        [self.window makeKeyAndVisible];
        Tell(@"无法启动", e);
        return YES;
    }
    ApplyTheme();
    self.window.rootViewController = tabs = [self makeRoot];
    [self.window makeKeyAndVisible];
    return YES;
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
