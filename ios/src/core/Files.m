#import "Files.h"
#import <zlib.h>

static const NSUInteger MAX_ENTRY = 64 * 1024 * 1024;

static unsigned u16(const unsigned char *b) { return b[0] | b[1] << 8; }
static unsigned u32(const unsigned char *b) { return b[0] | b[1] << 8 | b[2] << 16 | (unsigned)b[3] << 24; }

static NSData *inflated(const unsigned char *in, NSUInteger n) {
    z_stream z = { 0 };
    if (inflateInit2(&z, -MAX_WBITS) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData new];
    unsigned char *buf = malloc(65536);
    z.next_in = (Bytef *)in;
    z.avail_in = (uInt)n;
    int r;
    do {
        z.next_out = buf;
        z.avail_out = 65536;
        r = inflate(&z, Z_NO_FLUSH);
        [out appendBytes:buf length:65536 - z.avail_out];
        // 防止压缩炸弹
    } while (r == Z_OK && out.length <= MAX_ENTRY && (z.avail_in || !z.avail_out));
    inflateEnd(&z);
    free(buf);
    if (out.length > MAX_ENTRY) Fail(@"文件过大");
    return r == Z_STREAM_END ? out : nil;
}

NSDictionary *Unzip(NSData *data, BOOL (^wanted)(NSString *)) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    const unsigned char *b = data.bytes;
    NSUInteger n = data.length;
    if (n < 22) return out;
    // 从文件尾找中央目录
    NSUInteger end = n - 22, stop = n > 65557 ? n - 65557 : 0;
    while (end > stop && u32(b + end) != 0x06054b50) end--;
    if (u32(b + end) != 0x06054b50) return out;
    unsigned count = u16(b + end + 10);
    NSUInteger at = u32(b + end + 16);
    for (unsigned i = 0; i < count && at + 46 <= n && u32(b + at) == 0x02014b50; i++) {
        unsigned method = u16(b + at + 10), size = u32(b + at + 20), nameLength = u16(b + at + 28);
        NSUInteger local = u32(b + at + 42);
        if (at + 46 + nameLength > n) break;
        NSString *name = [[NSString alloc] initWithBytes:b + at + 46 length:nameLength encoding:NSUTF8StringEncoding];
        at += 46 + nameLength + u16(b + at + 30) + u16(b + at + 32);
        if (!name || !wanted(name) || local + 30 > n || u32(b + local) != 0x04034b50) continue;
        NSUInteger from = local + 30 + u16(b + local + 26) + u16(b + local + 28);
        if (from > n || size > n - from) continue;
        NSData *body = method == 0 ? [NSData dataWithBytes:b + from length:size] : method == 8 ? inflated(b + from, size) : nil;
        if (body) out[name] = body;
    }
    return out;
}

NSData *ZipOne(NSString *name, NSData *body) {
    NSData *title = [name dataUsingEncoding:NSUTF8StringEncoding];
    z_stream z = { 0 };
    deflateInit2(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY);
    NSMutableData *packed = [NSMutableData dataWithLength:deflateBound(&z, body.length)];
    z.next_in = (Bytef *)body.bytes;
    z.avail_in = (uInt)body.length;
    z.next_out = packed.mutableBytes;
    z.avail_out = (uInt)packed.length;
    deflate(&z, Z_FINISH);
    packed.length = z.total_out;
    deflateEnd(&z);
    unsigned crc = (unsigned)crc32(0, body.bytes, (uInt)body.length);
    NSMutableData *o = [NSMutableData new];
    void (^w2)(unsigned) = ^(unsigned v) { unsigned char c[2] = { v, v >> 8 }; [o appendBytes:c length:2]; };
    void (^w4)(unsigned) = ^(unsigned v) { unsigned char c[4] = { v, v >> 8, v >> 16, v >> 24 }; [o appendBytes:c length:4]; };
    // 标志 0x800：文件名为 UTF-8；日期固定为 1980-01-01
    void (^common)(void) = ^{ w2(0x800); w2(8); w2(0); w2(0x21); w4(crc); w4((unsigned)packed.length); w4((unsigned)body.length); w2((unsigned)title.length); w2(0); };
    w4(0x04034b50); w2(20); common();
    [o appendData:title];
    [o appendData:packed];
    unsigned dir = (unsigned)o.length;
    w4(0x02014b50); w2(20); w2(20); common(); w2(0); w2(0); w2(0); w4(0); w4(0);
    [o appendData:title];
    unsigned size = (unsigned)o.length - dir;
    w4(0x06054b50); w2(0); w2(0); w2(1); w2(1); w4(size); w4(dir); w2(0);
    return o;
}

// ---------- XML ----------

@interface XmlWalker : NSObject <NSXMLParserDelegate>
@property (nonatomic, copy) void (^start)(NSString *, NSDictionary *, NSMutableString *);
@property (nonatomic, copy) void (^end)(NSString *, NSMutableString *);
@property (nonatomic, strong) NSMutableString *text;
@end
@implementation XmlWalker
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)q attributes:(NSDictionary *)a { _start(name, a, _text); }
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)q { _end(name, _text); }
- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { [_text appendString:s]; }
@end

BOOL WalkXml(NSData *xml, void (^start)(NSString *, NSDictionary *, NSMutableString *), void (^end)(NSString *, NSMutableString *)) {
    // Office 文件不含 DTD，出现即视为异常文件
    NSString *head = [[NSString alloc] initWithData:[xml subdataWithRange:NSMakeRange(0, MIN(xml.length, 2048u))] encoding:NSISOLatin1StringEncoding];
    if ([head rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch].location != NSNotFound) return NO;
    XmlWalker *w = [XmlWalker new];
    w.start = start;
    w.end = end;
    w.text = [NSMutableString new];
    NSXMLParser *p = [[NSXMLParser alloc] initWithData:xml];
    p.shouldProcessNamespaces = YES;
    p.shouldResolveExternalEntities = NO;
    p.delegate = w;
    return [p parse];
}

// ---------- 文本 ----------

NSString *DecodeText(NSData *d) {
    const unsigned char *b = d.bytes;
    NSUInteger n = d.length;
    if (n >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff)))
        return [[NSString alloc] initWithBytes:b + 2 length:(n - 2) & ~1u encoding:b[0] == 0xff ? NSUTF16LittleEndianStringEncoding : NSUTF16BigEndianStringEncoding] ?: @"";
    NSUInteger skip = n >= 3 && b[0] == 0xef && b[1] == 0xbb && b[2] == 0xbf ? 3 : 0;
    NSString *s = [[NSString alloc] initWithBytes:b + skip length:n - skip encoding:NSUTF8StringEncoding];
    // 国内旧 txt 常见 GB18030
    return s ?: [[NSString alloc] initWithData:d encoding:CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000)] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] ?: @"";
}

NSString *Tidy(NSString *s) {
    s = [[s swap:@"\r\n" to:@"\n"] swap:@"\r" to:@"\n"];
    s = [s replace:@"[\\u0000-\\u0008\\u000b\\u000c\\u000e-\\u001f]" with:@""];
    return [[s replace:@"[ \\t]+\\n" with:@"\n"] replace:@"\\n{3,}" with:@"\n\n"].trimmed;
}

NSString *ReadDocx(NSData *data) {
    NSMutableString *out = [NSMutableString new];
    NSString *path = @"word/document.xml";
    NSData *xml = Unzip(data, ^BOOL(NSString *n) { return [n isEqual:path]; })[path];
    // 兼容内容与正文重复；删除的修订不算正文；属性里的 tab 是制表位定义
    NSSet *skip = [NSSet setWithObjects:@"Fallback", @"del", @"pPr", @"rPr", nil];
    __block int skipping = 0;
    BOOL ok = xml && WalkXml(xml, ^(NSString *name, NSDictionary *a, NSMutableString *text) {
        if ([skip containsObject:name]) skipping++;
        if (skipping > 0) return;
        if ([name isEqual:@"t"]) [text setString:@""];
        else if ([name isEqual:@"tab"]) [out appendString:@"\t"];
        else if ([name isEqual:@"br"] || [name isEqual:@"cr"]) [out appendString:@"\n"];
    }, ^(NSString *name, NSMutableString *text) {
        if ([skip containsObject:name]) skipping--;
        if (skipping > 0) return;
        if ([name isEqual:@"t"]) [out appendString:text];
        else if ([name isEqual:@"p"]) [out appendString:@"\n\n"];
    });
    if (!ok) Fail(@"无法读取这个 Word 文件。请确认它是 .docx；旧版 .doc 请先另存为 .docx");
    return Tidy(out);
}

/// PDF 按版面断行，把句中的硬换行接回去，保留段落和标题
NSString *JoinPdfLines(NSString *s) {
    NSArray *lines = [Tidy(s) split:@"\n"];
    NSArray *widths = Sorted(Each(lines, ^id(NSString *l) { return l.length > 8 ? Int(l.length) : nil; }), ^NSComparisonResult(id a, id b) { return [a compare:b]; });
    double full = widths.count ? [widths[(NSUInteger)(widths.count * 0.7)] intValue] * 0.8 : 0;
    NSMutableString *out = [NSMutableString new];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *l = lines[i], *next = i + 1 < lines.count ? lines[i + 1] : nil;
        [out appendString:l];
        if (!next) break;
        BOOL wrapped = l.length > 8 && l.length >= full && next.length && ![l finds:@"[。！？；：…”」』）.!?:]\\z"] && ![next finds:@"\\A[" WS @"第【#●·\\-0-9]"];
        if (!wrapped) [out appendString:@"\n"];
        else if ([l finds:@"[A-Za-z,]\\z"] && [next finds:@"\\A[A-Za-z]"]) [out appendString:@" "];
    }
    return out;
}
