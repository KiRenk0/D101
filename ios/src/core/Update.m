#import "Update.h"

NSString *const UpdatePage = @"https://github.com/KiRenk0/D101/releases/latest";
static NSString *const LATEST = @"https://api.github.com/repos/KiRenk0/D101/releases/latest";

static NSArray *parts(NSString *v) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\Av?([0-9]{1,6})\\.([0-9]{1,6})(?:\\.([0-9]{1,6}))?\\z" options:0 error:NULL];
    NSTextCheckingResult *m = v ? [re firstMatchInString:v options:0 range:NSMakeRange(0, v.length)] : nil;
    if (!m) return nil;
    NSMutableArray *a = [NSMutableArray new];
    for (int i = 1; i <= 3; i++) { NSRange r = [m rangeAtIndex:i]; [a addObject:@(r.location == NSNotFound ? 0 : [v substringWithRange:r].intValue)]; }
    return a;
}
BOOL UpdateNewer(NSString *a, NSString *b) {
    NSArray *x = parts(a), *y = parts(b);
    if (!x || !y) return NO;
    for (int i = 0; i < 3; i++) if (![x[i] isEqual:y[i]]) return [x[i] intValue] > [y[i] intValue];
    return NO;
}
NSString *UpdateNotes(NSString *body) {
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSArray *lines = Each([[body swap:@"\r\n" to:@"\n"] componentsSeparatedByString:@"\n"], ^id(NSString *l) { return [l stringByTrimmingCharactersInSet:space]; });
    NSUInteger at = [lines indexOfObject:@"## 更新内容"];
    if (at != NSNotFound) {
        NSMutableArray *a = [NSMutableArray new];
        for (NSString *l in [lines subarrayWithRange:NSMakeRange(at + 1, lines.count - at - 1)]) { if ([l hasPrefix:@"## "]) break; [a addObject:l]; }
        lines = a;
    }
    NSMutableString *text = [NSMutableString new];
    BOOL blank = NO;
    for (NSString *l in lines) {
        if ([l hasPrefix:@"|"]) continue;
        NSString *s = [[[l replace:@"\\A(?:#{1,6} +|> ?)" with:@""] replace:@"\\A[-*] +" with:@"• "] replace:@"\\[([^\\]\\n]*)\\]\\([^)\\n]*\\)" by:^(NSArray *g) { return (NSString *)g[1]; }];
        s = [[[s swap:@"**" to:@""] swap:@"`" to:@""] stringByTrimmingCharactersInSet:space];
        if (!s.length) { blank = text.length > 0; continue; }
        if (text.length) [text appendString:blank ? @"\n\n" : @"\n"];
        [text appendString:s];
        blank = NO;
    }
    return text.length > 2000 ? [[text substringToIndex:2000] stringByAppendingString:@"…"] : [text copy];
}
OD *UpdateParse(id d) {
    if (![d isKindOfClass:[NSDictionary class]]) Fail(@"GitHub 返回的内容不完整，请稍后再试");
    NSArray *v = parts(jstr(d, @"tag_name"));
    if (!v) Fail(@"读不出最新的版本号，请到下载页查看");
    NSArray *files = Each(jarr(d, @"assets"), ^id(id a) {
        if (![a isKindOfClass:[NSDictionary class]]) return nil;
        NSString *name = jstr(a, @"name"), *url = jstr(a, @"browser_download_url"), *sum = jstr(a, @"digest");
        if (![name matches:@"[A-Za-z0-9][A-Za-z0-9._-]*"] || ![url hasPrefix:@"https://"]) return nil;
        id size = jget(a, @"size");
        return Obj(@"name", name, @"size", @([size isKindOfClass:[NSNumber class]] ? [size longLongValue] : 0),
            @"sha256", [sum matches:@"sha256:[0-9a-fA-F]{64}"] ? [sum substringFromIndex:7].lowercaseString : @"", @"url", url, nil);
    });
    return Obj(@"version", Join(v, @"."), @"notes", UpdateNotes(jstr(d, @"body")), @"files", files, nil);
}
OD *UpdateFetch(Job *job) {
    NSMutableData *all = [NSMutableData new];
    __block int status = 0;
    HttpSend(LATEST, @{ @"User-Agent": @"D101", @"Accept": @"application/vnd.github+json" }, nil, job, ^(int code, NSData *d) {
        status = code;
        if (all.length + d.length > 4 << 20) Fail(@"GitHub 返回的内容不完整，请稍后再试");
        [all appendData:d];
    });
    if (status == 404) Fail(@"还没有发布过新版本");
    if (status == 403 || status == 429) Fail(@"查询太频繁，GitHub 暂时不回应，请过一会儿再试");
    if (status != 200) Fail(@"GitHub 暂时没有回应（%d），请稍后再试", status);
    id v = nil;
    @try { v = JsonParse(all); } @catch (CocError *e) {}
    return UpdateParse(v);
}
