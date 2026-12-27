#import "Base.h"
#import <sys/time.h>

Rng const CryptoRng = ^int(int sides) { return (int)arc4random_uniform((u_int32_t)sides) + 1; };

@implementation CocError
@end

void Fail(NSString *format, ...) {
    va_list a;
    va_start(a, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:a];
    va_end(a);
    @throw [[CocError alloc] initWithName:@"CocError" reason:s userInfo:nil];
}

NSString *F(NSString *format, ...) {
    va_list a;
    va_start(a, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:a];
    va_end(a);
    return s;
}

NSString *Try(void (^body)(void)) {
    @try {
        body();
    } @catch (CocError *e) {
        return e.reason;
    }
    return nil;
}

@implementation OD {
    NSMutableArray *_keys;
    NSMutableDictionary *_map;
}
- (id)init { return [self initWithCapacity:0]; }
- (id)initWithCapacity:(NSUInteger)n {
    if ((self = [super init])) {
        _keys = [NSMutableArray new];
        _map = [NSMutableDictionary new];
    }
    return self;
}
- (NSUInteger)count { return _map.count; }
- (id)objectForKey:(id)k { return _map[k]; }
- (NSEnumerator *)keyEnumerator { return _keys.objectEnumerator; }
- (NSArray *)allKeys { return [_keys copy]; }
- (NSArray *)allValues {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:_keys.count];
    for (id k in _keys) [a addObject:_map[k]];
    return a;
}
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)s objects:(id __unsafe_unretained [])b count:(NSUInteger)n {
    return [_keys countByEnumeratingWithState:s objects:b count:n];
}
- (void)setObject:(id)v forKey:(id<NSCopying>)k {
    // 写入 nil 等于去掉这个键，与 With 相同
    if (!v) { [self removeObjectForKey:(id)k]; return; }
    if (!_map[k]) [_keys addObject:[(id)k copy]];
    _map[k] = v;
}
- (void)removeObjectForKey:(id)k {
    if (!_map[k]) return;
    [_map removeObjectForKey:k];
    [_keys removeObject:k];
}
- (id)copyWithZone:(NSZone *)z { return Copy(self); }
- (id)mutableCopyWithZone:(NSZone *)z { return Copy(self); }
- (Class)classForCoder { return [OD class]; }
@end

OD *Copy(NSDictionary *d) {
    OD *o = [OD new];
    for (id k in d) o[k] = d[k];
    return o;
}

static void fill(OD *o, id key, va_list a) {
    while (key) {
        id v = va_arg(a, id);
        if (v) o[key] = v; else [o removeObjectForKey:key];
        key = va_arg(a, id);
    }
}

OD *Obj(id key, ...) {
    OD *o = [OD new];
    va_list a;
    va_start(a, key);
    fill(o, key, a);
    va_end(a);
    return o;
}

OD *With(NSDictionary *d, id key, ...) {
    OD *o = Copy(d);
    va_list a;
    va_start(a, key);
    fill(o, key, a);
    va_end(a);
    return o;
}

// ---------- JSON 读取 ----------

typedef struct { const char *p, *end; BOOL bad, keepNull; int depth; } Reader;

static void space(Reader *r) { while (r->p < r->end && (*r->p == ' ' || *r->p == '\n' || *r->p == '\r' || *r->p == '\t')) r->p++; }

static int hex4(Reader *r) {
    if (r->end - r->p < 4) { r->bad = YES; return 0; }
    int v = 0;
    for (int i = 0; i < 4; i++) {
        char c = *r->p++;
        int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (d < 0) { r->bad = YES; return 0; }
        v = v * 16 + d;
    }
    return v;
}

static NSString *readString(Reader *r) {
    const char *start = ++r->p;
    while (r->p < r->end && *r->p != '"' && *r->p != '\\') r->p++;
    if (r->p < r->end && *r->p == '"') {
        NSString *s = [[NSString alloc] initWithBytes:start length:r->p - start encoding:NSUTF8StringEncoding];
        r->p++;
        if (!s) r->bad = YES;
        return s;
    }
    NSMutableString *out = [NSMutableString new];
    const char *from = start;
    for (;;) {
        while (r->p < r->end && *r->p != '"' && *r->p != '\\') r->p++;
        if (r->p > from) {
            NSString *s = [[NSString alloc] initWithBytes:from length:r->p - from encoding:NSUTF8StringEncoding];
            if (!s) { r->bad = YES; return nil; }
            [out appendString:s];
        }
        if (r->p >= r->end) { r->bad = YES; return nil; }
        if (*r->p++ == '"') return out;
        if (r->p >= r->end) { r->bad = YES; return nil; }
        unichar c = (unichar)*r->p++;
        switch (c) {
            case 'n': c = '\n'; break;
            case 't': c = '\t'; break;
            case 'r': c = '\r'; break;
            case 'b': c = '\b'; break;
            case 'f': c = '\f'; break;
            case 'u': c = (unichar)hex4(r); break;
            case '"': case '\\': case '/': break;
            default: r->bad = YES;
        }
        if (r->bad) return nil;
        CFStringAppendCharacters((__bridge CFMutableStringRef)out, &c, 1);
        from = r->p;
    }
}

static id readValue(Reader *r) {
    space(r);
    if (r->p >= r->end || r->depth > 200) { r->bad = YES; return nil; }
    char c = *r->p;
    if (c == '"') return readString(r);
    if (c == '{') {
        OD *o = [OD new];
        r->p++;
        r->depth++;
        space(r);
        if (r->p < r->end && *r->p == '}') { r->p++; r->depth--; return o; }
        for (;;) {
            space(r);
            if (r->p >= r->end || *r->p != '"') break;
            NSString *k = readString(r);
            space(r);
            if (r->bad || r->p >= r->end || *r->p++ != ':') break;
            id v = readValue(r);
            if (r->bad) return nil;
            if (v != [NSNull null] || r->keepNull) o[k] = v;
            space(r);
            if (r->p >= r->end) break;
            char e = *r->p++;
            if (e == '}') { r->depth--; return o; }
            if (e != ',') break;
        }
        r->bad = YES;
        return nil;
    }
    if (c == '[') {
        NSMutableArray *a = [NSMutableArray new];
        r->p++;
        r->depth++;
        space(r);
        if (r->p < r->end && *r->p == ']') { r->p++; r->depth--; return a; }
        for (;;) {
            id v = readValue(r);
            if (r->bad) return nil;
            [a addObject:v];
            space(r);
            if (r->p >= r->end) break;
            char e = *r->p++;
            if (e == ']') { r->depth--; return a; }
            if (e != ',') break;
        }
        r->bad = YES;
        return nil;
    }
    long left = r->end - r->p;
    if (left >= 4 && !memcmp(r->p, "true", 4)) { r->p += 4; return @YES; }
    if (left >= 5 && !memcmp(r->p, "false", 5)) { r->p += 5; return @NO; }
    if (left >= 4 && !memcmp(r->p, "null", 4)) { r->p += 4; return [NSNull null]; }
    char b[64];
    int n = 0;
    BOOL real = NO;
    while (r->p < r->end && n < 63 && strchr("+-0123456789.eE", *r->p) && *r->p) {
        if (*r->p == '.' || *r->p == 'e' || *r->p == 'E') real = YES;
        b[n++] = *r->p++;
    }
    b[n] = 0;
    char *stop;
    id v = real || n > 18 ? (id)@(strtod(b, &stop)) : (id)@(strtoll(b, &stop, 10));
    if (!n || *stop) { r->bad = YES; return nil; }
    return v;
}

static id parse(NSData *data, BOOL keepNull) {
    if (!data.length) return nil;
    Reader r = { data.bytes, (const char *)data.bytes + data.length, NO, keepNull, 0 };
    if (data.length > 3 && !memcmp(r.p, "\xef\xbb\xbf", 3)) r.p += 3;
    id v = readValue(&r);
    space(&r);
    return r.bad || r.p != r.end ? nil : v;
}
id JsonParse(NSData *data) { return parse(data, NO); }
id JsonParseKeepingNull(NSData *data) { return parse(data, YES); }
id JsonFrom(NSString *s) { return parse([s dataUsingEncoding:NSUTF8StringEncoding], NO); }

// ---------- JSON 写出 ----------

BOOL IsBool(id v) { return v && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID(); }

static void put(NSMutableData *d, const char *s) { [d appendBytes:s length:strlen(s)]; }

static void writeString(NSMutableData *d, NSString *s) {
    put(d, "\"");
    NSData *u = [s dataUsingEncoding:NSUTF8StringEncoding] ?: [s dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES] ?: [NSData data];
    const unsigned char *b = u.bytes;
    NSUInteger from = 0, n = u.length;
    for (NSUInteger i = 0; i < n; i++) {
        unsigned char c = b[i];
        if (c >= 0x20 && c != '"' && c != '\\') continue;
        if (i > from) [d appendBytes:b + from length:i - from];
        from = i + 1;
        char e[8];
        if (c == '\n') strcpy(e, "\\n");
        else if (c == '\t') strcpy(e, "\\t");
        else if (c == '\r') strcpy(e, "\\r");
        else if (c < 0x20) snprintf(e, sizeof e, "\\u%04x", c);
        else { e[0] = '\\'; e[1] = (char)c; e[2] = 0; }
        put(d, e);
    }
    if (n > from) [d appendBytes:b + from length:n - from];
    put(d, "\"");
}

static void newline(NSMutableData *d, int indent) {
    if (indent < 0) return;
    put(d, "\n");
    for (int i = 0; i < indent; i++) put(d, "    ");
}

static void writeValue(NSMutableData *d, id v, int indent) {
    int in = indent < 0 ? -1 : indent + 1;
    if ([v isKindOfClass:[NSString class]]) writeString(d, v);
    else if (IsBool(v)) put(d, [v boolValue] ? "true" : "false");
    else if ([v isKindOfClass:[NSNumber class]]) {
        char b[40];
        const char *t = [v objCType];
        double x = [v doubleValue];
        if (*t != 'd' && *t != 'f') snprintf(b, sizeof b, "%lld", [v longLongValue]);
        else if (x != x || x - x != 0) strcpy(b, "0");
        else {
            snprintf(b, sizeof b, "%.15g", x);
            if (strtod(b, NULL) != x) snprintf(b, sizeof b, "%.17g", x);
        }
        put(d, b);
    } else if ([v isKindOfClass:[NSDictionary class]]) {
        put(d, "{");
        BOOL first = YES;
        for (NSString *k in v) {
            id x = v[k];
            if (!first) put(d, ",");
            first = NO;
            newline(d, in);
            writeString(d, k);
            put(d, indent < 0 ? ":" : ": ");
            writeValue(d, x, in);
        }
        if (!first) newline(d, indent);
        put(d, "}");
    } else if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSOrderedSet class]]) {
        put(d, "[");
        BOOL first = YES;
        for (id x in v) {
            if (!first) put(d, ",");
            first = NO;
            newline(d, in);
            writeValue(d, x, in);
        }
        if (!first) newline(d, indent);
        put(d, "]");
    } else put(d, "null");
}

NSData *JsonData(id v) {
    NSMutableData *d = [NSMutableData new];
    writeValue(d, v, -1);
    return d;
}
NSString *JsonString(id v) { return [[NSString alloc] initWithData:JsonData(v) encoding:NSUTF8StringEncoding]; }
NSString *JsonPretty(id v) {
    NSMutableData *d = [NSMutableData new];
    writeValue(d, v, 0);
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

// ---------- 取值 ----------

id jget(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id v = d[key];
    return v == [NSNull null] ? nil : v;
}
NSNumber *jnum(id d, NSString *key) {
    id v = jget(d, key);
    return [v isKindOfClass:[NSNumber class]] && !IsBool(v) ? v : nil;
}
int jintOr(id d, NSString *key, int fallback) {
    NSNumber *n = jnum(d, key);
    if (!n) return fallback;
    double x = n.doubleValue;
    return x >= INT_MAX ? INT_MAX : x <= INT_MIN ? INT_MIN : n.intValue;
}
int jint(id d, NSString *key) { return jintOr(d, key, 0); }
double jdbl(id d, NSString *key) { return jnum(d, key).doubleValue; }
BOOL jbool(id d, NSString *key) {
    id v = jget(d, key);
    return IsBool(v) && [v boolValue];
}
NSString *jstr(id d, NSString *key) {
    id v = jget(d, key);
    return [v isKindOfClass:[NSString class]] ? v : @"";
}
NSString *jtext(id d, NSString *key) {
    NSString *s = jstr(d, key);
    return s.length ? s : nil;
}
NSArray *jarr(id d, NSString *key) {
    id v = jget(d, key);
    return [v isKindOfClass:[NSArray class]] ? v : @[];
}
OD *jmap(id d, NSString *key) {
    id v = jget(d, key);
    return [v isKindOfClass:[OD class]] ? v : [v isKindOfClass:[NSDictionary class]] ? Copy(v) : [OD new];
}
NSArray *jstrs(id d, NSString *key) { return Where(jarr(d, key), ^BOOL(id x) { return [x isKindOfClass:[NSString class]]; }); }

// ---------- 集合 ----------

NSArray *Each(id<NSFastEnumeration> items, id (^f)(id)) {
    NSMutableArray *a = [NSMutableArray new];
    for (id x in items) {
        id y = f(x);
        if (y) [a addObject:y];
    }
    return a;
}
NSArray *Where(id<NSFastEnumeration> items, BOOL (^f)(id)) {
    NSMutableArray *a = [NSMutableArray new];
    for (id x in items) if (f(x)) [a addObject:x];
    return a;
}
id First(id<NSFastEnumeration> items, BOOL (^f)(id)) {
    for (id x in items) if (f(x)) return x;
    return nil;
}
NSArray *Sorted(NSArray *items, NSComparator cmp) { return [items sortedArrayWithOptions:NSSortStable usingComparator:cmp]; }
NSArray *Take(NSArray *items, NSUInteger n) { return items.count <= n ? items : [items subarrayWithRange:NSMakeRange(0, n)]; }

// ---------- 文字 ----------

NSRegularExpression *Rx(NSString *pattern) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    @synchronized (cache) {
        NSRegularExpression *r = cache[pattern];
        if (!r) {
            NSError *e = nil;
            r = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:&e];
            if (!r) [NSException raise:@"Regex" format:@"%@ %@", pattern, e];
            cache[pattern] = r;
        }
        return r;
    }
}

NSString *NewId(void) {
    CFUUIDRef u = CFUUIDCreate(NULL);
    NSString *s = CFBridgingRelease(CFUUIDCreateString(NULL, u));
    CFRelease(u);
    return s.lowercaseString;
}
NSString *Cut(NSString *s, NSUInteger max) { return !s ? @"" : s.length > max ? [s substringToIndex:max] : s; }
long long NowMs(void) {
    struct timeval t;
    gettimeofday(&t, NULL);
    return (long long)t.tv_sec * 1000 + t.tv_usec / 1000;
}

static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
NSString *Base64Encode(NSData *d) {
    const unsigned char *b = d.bytes;
    NSUInteger n = d.length;
    NSMutableData *o = [NSMutableData dataWithLength:(n + 2) / 3 * 4];
    char *p = o.mutableBytes;
    for (NSUInteger i = 0; i < n; i += 3) {
        unsigned v = b[i] << 16 | (i + 1 < n ? b[i + 1] << 8 : 0) | (i + 2 < n ? b[i + 2] : 0);
        *p++ = b64[v >> 18];
        *p++ = b64[v >> 12 & 63];
        *p++ = i + 1 < n ? b64[v >> 6 & 63] : '=';
        *p++ = i + 2 < n ? b64[v & 63] : '=';
    }
    return [[NSString alloc] initWithData:o encoding:NSASCIIStringEncoding];
}
NSData *Base64Decode(NSString *s) {
    NSData *in = [s dataUsingEncoding:NSASCIIStringEncoding];
    if (!in) return nil;
    NSMutableData *o = [NSMutableData dataWithCapacity:in.length * 3 / 4];
    const char *b = in.bytes;
    unsigned v = 0;
    int bits = 0;
    for (NSUInteger i = 0; i < in.length; i++) {
        if (b[i] == '=') break;
        const char *at = b[i] ? strchr(b64, b[i]) : NULL;
        if (!at) return nil;
        v = v << 6 | (unsigned)(at - b64);
        bits += 6;
        if (bits < 8) continue;
        bits -= 8;
        unsigned char c = (unsigned char)(v >> bits);
        [o appendBytes:&c length:1];
    }
    return o;
}

static NSArray *groupsOf(NSTextCheckingResult *m, NSString *s) {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:m.numberOfRanges];
    for (NSUInteger i = 0; i < m.numberOfRanges; i++) {
        NSRange r = [m rangeAtIndex:i];
        [a addObject:r.location == NSNotFound ? @"" : [s substringWithRange:r]];
    }
    return a;
}
#define ALL NSMakeRange(0, self.length)

@implementation NSString (Coc)
- (NSString *)trimmed { return [self stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }
- (BOOL)blank { return self.trimmed.length == 0; }
- (BOOL)has:(NSString *)s { return s.length == 0 || [self rangeOfString:s options:NSLiteralSearch].location != NSNotFound; }
- (BOOL)finds:(NSString *)rx { return [Rx(rx) firstMatchInString:self options:0 range:ALL] != nil; }
- (BOOL)matches:(NSString *)rx { return [self finds:F(@"\\A(?:%@)\\z", rx)]; }
- (NSArray *)groups:(NSString *)rx {
    NSTextCheckingResult *m = [Rx(rx) firstMatchInString:self options:0 range:ALL];
    return m ? groupsOf(m, self) : nil;
}
- (NSArray *)fullGroups:(NSString *)rx { return [self groups:F(@"\\A(?:%@)\\z", rx)]; }
- (NSArray *)allGroups:(NSString *)rx { return Each([Rx(rx) matchesInString:self options:0 range:ALL], ^id(id m) { return groupsOf(m, self); }); }
- (NSString *)replace:(NSString *)rx with:(NSString *)s {
    return [Rx(rx) stringByReplacingMatchesInString:self options:0 range:ALL withTemplate:[NSRegularExpression escapedTemplateForString:s]];
}
- (NSString *)replace:(NSString *)rx by:(NSString *(^)(NSArray *))f {
    NSMutableString *o = [NSMutableString new];
    NSUInteger at = 0;
    for (NSTextCheckingResult *m in [Rx(rx) matchesInString:self options:0 range:ALL]) {
        [o appendString:[self substringWithRange:NSMakeRange(at, m.range.location - at)]];
        [o appendString:f(groupsOf(m, self))];
        at = NSMaxRange(m.range);
    }
    [o appendString:[self substringFromIndex:at]];
    return o;
}
- (NSString *)swap:(NSString *)a to:(NSString *)b { return [self stringByReplacingOccurrencesOfString:a withString:b options:NSLiteralSearch range:ALL]; }
- (NSString *)before:(NSString *)sep {
    NSRange r = [self rangeOfString:sep options:NSLiteralSearch];
    return r.location == NSNotFound ? self : [self substringToIndex:r.location];
}
- (NSString *)after:(NSString *)sep {
    NSRange r = [self rangeOfString:sep options:NSLiteralSearch];
    return r.location == NSNotFound ? self : [self substringFromIndex:NSMaxRange(r)];
}
- (NSString *)trimEnd:(NSString *)chars {
    NSUInteger n = self.length;
    while (n && [chars has:[self substringWithRange:NSMakeRange(n - 1, 1)]]) n--;
    return [self substringToIndex:n];
}
- (NSArray *)split:(NSString *)sep { return [self componentsSeparatedByString:sep]; }
@end

NSString *DataText(NSString *name) {
    const char *dir = getenv("AICOC_DATA");
    NSString *path = [dir ? @(dir) : [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"data"] stringByAppendingPathComponent:name];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!s) [NSException raise:@"Data" format:@"缺少内嵌数据 %@", name];
    return s;
}
id DataJson(NSString *name) {
    id v = JsonFrom(DataText(name));
    if (!v) [NSException raise:@"Data" format:@"内嵌数据格式错误 %@", name];
    return v;
}
