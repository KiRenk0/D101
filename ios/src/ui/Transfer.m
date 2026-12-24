// 文件进出：手机里的导入文件夹、从别的程序打开的文件、邮件附件
#import "Kit.h"
#import <MessageUI/MessageUI.h>

#define IS(s, x) [(s) isEqual:@x]
/// 用数据线连上电脑后，iTools、爱思助手等能直接看到的位置
static NSString *const FOLDER = @"/var/mobile/Media/D101";

static NSString *folder(void) {
    [[NSFileManager defaultManager] createDirectoryAtPath:FOLDER withIntermediateDirectories:YES attributes:nil error:NULL];
    return FOLDER;
}

@interface Browser : Page
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) void (^done)(NSString *, NSData *);
@property (nonatomic, weak) UIViewController *origin;
@end
@implementation Browser
- (void)viewWillAppear:(BOOL)a {
    // 选好后回到打开它的那一页
    NSArray *all = self.navigationController.viewControllers;
    if (!_origin && all.count > 1) _origin = all[all.count - 2];
    [super viewWillAppear:a];
}
- (void)build {
    __weak Browser *me = self;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL root = [_path isEqual:FOLDER];
    NSArray *names = [[fm contentsOfDirectoryAtPath:_path error:NULL] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    int shown = 0;
    [self head:nil];
    for (NSString *n in names) {
        if ([n hasPrefix:@"."]) continue;
        NSString *full = [_path stringByAppendingPathComponent:n];
        BOOL dir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&dir]) continue;
        shown++;
        if (dir) { [self link:n sub:nil tap:^{ [me open:full]; }]; continue; }
        unsigned long long size = [[fm attributesOfItemAtPath:full error:NULL] fileSize];
        [self link:n sub:size < 1024 ? F(@"%llu 字节", size) : size < 1048576 ? F(@"%.0f KB", size / 1024.0) : F(@"%.1f MB", size / 1048576.0) tap:^{
            NSData *d = size > 40 << 20 ? nil : [NSData dataWithContentsOfFile:full];
            if (!d) Fail(size > 40 << 20 ? @"文件太大，这台手机处理不了，请在电脑上导入后用备份传过来" : @"读不到这个文件");
            void (^done)(NSString *, NSData *) = me.done;
            UINavigationController *nav = me.navigationController;
            UIViewController *origin = me.origin;
            if (origin) [nav popToViewController:origin animated:NO];
            done(n, d);
        }];
    }
    if (!shown) [self empty:root ? @"导入文件夹还是空的。" : @"这个文件夹是空的。"];
    if (!root) return;
    [self foot:@"用数据线连接电脑，把文件放进手机的“D101”文件夹（iTools、爱思助手等的“文件管理”里能看到），这里就会列出来。\n也可以在邮件、Safari 或 iFile 里打开文件，选择用 D101 打开。"];
    [self head:nil];
    [self link:@"浏览其他文件夹" sub:nil tap:^{ [me open:@"/var/mobile"]; }];
}
- (void)open:(NSString *)path {
    Browser *b = [[Browser alloc] initWithTitle:path.lastPathComponent];
    b.path = path;
    b.done = _done;
    b.origin = _origin;
    [self push:b];
}
@end
UIViewController *FilesPage(void (^done)(NSString *, NSData *)) {
    Browser *b = [[Browser alloc] initWithTitle:@"选择文件"];
    b.path = folder();
    b.done = done;
    return b;
}

// ---------- 导出 ----------

@interface Mailer : NSObject <MFMailComposeViewControllerDelegate>
@property (nonatomic, strong) Mailer *me;
@end
@implementation Mailer
- (void)mailComposeController:(MFMailComposeViewController *)c didFinishWithResult:(MFMailComposeResult)r error:(NSError *)e {
    [c dismissViewControllerAnimated:YES completion:nil];
    if (r == MFMailComposeResultFailed) Tell(@"邮件没有发出", e.localizedDescription);
    _me = nil;
}
@end

void ExportFile(NSString *name, NSData *data) {
    NSString *safe = [name replace:@"[/:\\\\\\x00-\\x1f]" with:@"_"];
    if ([safe hasPrefix:@"."]) safe = [@"_" stringByAppendingString:safe];
    void (^save)(void) = ^{
        // 同名时加序号，不覆盖以前导出的
        NSString *base = safe.stringByDeletingPathExtension, *ext = safe.pathExtension, *n = safe;
        for (int i = 2; [[NSFileManager defaultManager] fileExistsAtPath:[folder() stringByAppendingPathComponent:n]]; i++) n = F(@"%@ %d.%@", base, i, ext);
        if (![data writeToFile:[folder() stringByAppendingPathComponent:n] atomically:YES]) Fail(@"保存失败，请检查手机的存储空间");
        Tell(@"已导出", F(@"%@\n\n用数据线连接电脑，在手机的“D101”文件夹里可以取出。", n));
    };
    if (![MFMailComposeViewController canSendMail]) { save(); return; }
    Menu(name, @[@[@"存到手机的 D101 文件夹", save], @[@"用邮件发送", ^{
        MFMailComposeViewController *m = [MFMailComposeViewController new];
        Mailer *d = [Mailer new];
        d.me = d;
        m.mailComposeDelegate = d;
        [m setSubject:safe];
        [m addAttachmentData:data mimeType:[safe hasSuffix:@".zip"] ? @"application/zip" : @"application/json" fileName:safe];
        [[UIApplication sharedApplication].delegate.window.rootViewController presentViewController:m animated:YES completion:nil];
    }]], -1);
}
