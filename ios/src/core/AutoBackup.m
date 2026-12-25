#import "AutoBackup.h"
#import "Llm.h"

static NSFileManager *files(void) { return [NSFileManager defaultManager]; }
static NSString *stamp(NSString *format) {
    NSDateFormatter *f = [NSDateFormatter new];
    // 用户可能把系统日历设成别的历法
    f.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    f.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSGregorianCalendar];
    f.dateFormat = format;
    return [f stringFromDate:[NSDate date]];
}
NSString *Today(void) { return stamp(@"yyyy-MM-dd"); }
NSString *DayLabel(NSString *day) {
    NSArray *p = [day split:@"-"];
    return F(@"%d月%d日", [p[1] intValue], [p[2] intValue]);
}

NSArray *AutoBackups(NSString *dir) {
    NSArray *all = Each([files() contentsOfDirectoryAtPath:dir error:NULL], ^id(NSString *n) {
        NSArray *g = [n fullGroups:@"auto-([0-9]{4}-[0-9]{2}-[0-9]{2})\\.zip"];
        if (!g) return nil;
        NSString *p = [dir stringByAppendingPathComponent:n];
        return Obj(@"path", p, @"day", g[1], @"size", @([[files() attributesOfItemAtPath:p error:NULL] fileSize]), nil);
    });
    return Sorted(all, ^NSComparisonResult(OD *a, OD *b) { return [b[@"day"] compare:a[@"day"]]; });
}

BOOL AutoBackup(Store *store, NSString *dir, NSString *day) {
    if (First(AutoBackups(dir), ^BOOL(OD *x) { return [x[@"day"] isEqual:day]; }) || !store.hasContent) return NO;
    [files() createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:NULL];
    // 打包要把全部内容读进内存。内存不够时系统会直接关掉程序，留下记号，当天就不再试，免得每次打开都这样
    NSString *mark = [dir stringByAppendingPathComponent:@"trying"];
    if ([[NSString stringWithContentsOfFile:mark encoding:NSUTF8StringEncoding error:NULL] isEqual:day]) return NO;
    [day writeToFile:mark atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    @try {
        // 数据库读不完整时这里会报错，旧备份因此不受影响
        NSData *data = [store exportBackup:nil];
        NSError *e = nil;
        if (![data writeToFile:[dir stringByAppendingPathComponent:F(@"auto-%@.zip", day)] options:NSDataWritingAtomic error:&e]) Fail(@"%@", e.localizedDescription);
    } @finally {
        [files() removeItemAtPath:mark error:NULL];
    }
    NSArray *all = AutoBackups(dir);
    for (NSUInteger i = AUTO_KEEP; i < all.count; i++) [files() removeItemAtPath:all[i][@"path"] error:NULL];
    return YES;
}

OD *AutoRestore(Store *store, NSString *path, BOOL changed) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) Fail(@"这份备份读不出来");
    OD *r = [store importBackup:d onlyMissing:!changed];
    // 备份里没有密钥，但这台手机上保存过的还在
    for (OD *p in store.profiles) if (!jbool(p, @"hasKey") && SecretGet(SecretId(p))) [store saveProfile:With(p, @"hasKey", @YES, nil)];
    return r;
}

NSString *RebuildStore(NSString *path, NSString *dir) {
    NSArray *parts = @[@"", @"-journal", @"-wal", @"-shm"];
    // 先在旁边建好再换上去，中途被系统关掉也不会留下一个空的数据库
    NSString *fresh = [path stringByAppendingString:@".new"], *kept = F(@"%@.damaged-%@", path, stamp(@"yyyyMMdd-HHmmss"));
    for (OD *b in AutoBackups(dir)) {
        for (NSString *x in parts) [files() removeItemAtPath:[fresh stringByAppendingString:x] error:NULL];
        __block Store *s = nil;
        NSString *e = Try(^{
            s = [[Store alloc] initWithPath:fresh];
            AutoRestore(s, b[@"path"], NO);
        });
        [s close];
        if (e) continue;
        for (NSString *x in parts) {
            NSString *from = [path stringByAppendingString:x];
            if ([files() fileExistsAtPath:from] && ![files() moveItemAtPath:from toPath:[kept stringByAppendingString:x] error:NULL]) Fail(@"无法移走损坏的数据文件");
        }
        if (![files() moveItemAtPath:fresh toPath:path error:NULL]) Fail(@"无法换上恢复好的数据文件");
        return F(@"数据文件已损坏，已用 %@ 的自动备份恢复，那之后的内容和偏好设置需要重新填写。损坏的文件保留为 %@。", DayLabel(b[@"day"]), kept.lastPathComponent);
    }
    for (NSString *x in parts) [files() removeItemAtPath:[fresh stringByAppendingString:x] error:NULL];
    return nil;
}
