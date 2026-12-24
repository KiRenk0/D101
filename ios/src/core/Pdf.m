// 从 PDF 里取文字。系统只提供逐条指令的扫描器，字形到文字的对应关系要自己读。
#import "Files.h"
#import <CoreGraphics/CoreGraphics.h>

@interface PdfFont : NSObject {
@public
    /// 编码 → 文字，来自 ToUnicode
    NSMutableDictionary *map;
    /// 每个字符的字节数
    int width;
    /// 没有 ToUnicode 时的编码；0 表示无法识别
    NSStringEncoding encoding;
}
@end
@implementation PdfFont
@end

@interface PdfText : NSObject {
@public
    NSMutableString *out;
    NSMutableDictionary *fonts;
    NSMutableArray *stack;
    CGPDFOperatorTableRef table;
    CGPDFContentStreamRef content;
    PdfFont *font;
    CGAffineTransform ctm, line;
    CGFloat leading, size, lastY;
    BOOL fresh, moved;
    int depth;
}
@end
@implementation PdfText
@end

static unsigned hexOf(NSString *s) { return (unsigned)strtoul(s.UTF8String, NULL, 16); }
static NSString *utf16(NSString *hex) {
    NSMutableString *s = [NSMutableString new];
    for (NSUInteger i = 0; i + 4 <= hex.length; i += 4) [s appendFormat:@"%C", (unichar)hexOf([hex substringWithRange:NSMakeRange(i, 4)])];
    if (hex.length < 4 && hex.length) [s appendFormat:@"%C", (unichar)hexOf(hex)];
    return s;
}

static void readCMap(PdfFont *f, NSString *cmap) {
    f->map = [NSMutableDictionary new];
    cmap = [cmap replace:@"(?<=[0-9A-Fa-f])\\s+(?=[0-9A-Fa-f]+\\s*>)" with:@""];
    for (NSArray *b in [cmap allGroups:@"(?s)begincodespacerange(.*?)endcodespacerange"]) for (NSArray *g in [b[1] allGroups:@"<([0-9A-Fa-f]+)>\\s*<([0-9A-Fa-f]+)>"]) f->width = MAX(f->width, (int)[g[1] length] / 2);
    for (NSArray *b in [cmap allGroups:@"(?s)beginbfchar(.*?)endbfchar"]) for (NSArray *g in [b[1] allGroups:@"<([0-9A-Fa-f]+)>\\s*<([0-9A-Fa-f]+)>"]) {
        f->map[@(hexOf(g[1]))] = utf16(g[2]);
        if (!f->width) f->width = (int)[g[1] length] / 2;
    }
    for (NSArray *b in [cmap allGroups:@"(?s)beginbfrange(.*?)endbfrange"]) for (NSArray *g in [b[1] allGroups:@"<([0-9A-Fa-f]+)>\\s*<([0-9A-Fa-f]+)>\\s*(?:<([0-9A-Fa-f]+)>|\\[([^\\]]*)\\])"]) {
        unsigned lo = hexOf(g[1]), hi = MIN(hexOf(g[2]), lo + 0xffff);
        if (!f->width) f->width = (int)[g[1] length] / 2;
        if ([g[3] length]) {
            NSString *first = utf16(g[3]);
            if (!first.length) continue;
            NSString *head = [first substringToIndex:first.length - 1];
            unichar last = [first characterAtIndex:first.length - 1];
            for (unsigned c = lo; c <= hi; c++) f->map[@(c)] = [head stringByAppendingFormat:@"%C", (unichar)(last + c - lo)];
        } else {
            unsigned c = lo;
            for (NSArray *x in [g[4] allGroups:@"<([0-9A-Fa-f]+)>"]) f->map[@(c++)] = utf16(x[1]);
        }
    }
}

static PdfFont *loadFont(CGPDFDictionaryRef d) {
    PdfFont *f = [PdfFont new];
    const char *subtype = "", *name = "";
    CGPDFDictionaryGetName(d, "Subtype", &subtype);
    BOOL wide = !strcmp(subtype, "Type0");
    CGPDFStreamRef s;
    if (CGPDFDictionaryGetStream(d, "ToUnicode", &s)) {
        CGPDFDataFormat format;
        NSData *data = CFBridgingRelease(CGPDFStreamCopyData(s, &format));
        readCMap(f, [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] ?: @"");
    }
    if (!wide) {
        f->width = 1;
        f->encoding = NSWindowsCP1252StringEncoding;
    } else {
        if (!f->width) f->width = 2;
        if (CGPDFDictionaryGetName(d, "Encoding", &name)) {
            if (strstr(name, "UTF16") || strstr(name, "UCS2")) f->encoding = NSUTF16BigEndianStringEncoding;
            else if (!strncmp(name, "GB", 2)) f->encoding = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
            else if (strstr(name, "B5") || !strncmp(name, "ETen", 4)) f->encoding = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingBig5);
        }
    }
    return f;
}

static NSString *decoded(PdfFont *f, const unsigned char *b, size_t n) {
    if (!f) return @"";
    if (!f->map.count) return f->encoding ? [[NSString alloc] initWithBytes:b length:n encoding:f->encoding] ?: @"" : @"";
    NSMutableString *s = [NSMutableString new];
    for (size_t i = 0; i + f->width <= n; i += f->width) {
        unsigned code = 0;
        for (int k = 0; k < f->width; k++) code = code << 8 | b[i + k];
        NSString *t = f->map[@(code)];
        if (t) [s appendString:t];
        else if (f->width == 1 && code >= 32) [s appendString:[[NSString alloc] initWithBytes:b + i length:1 encoding:NSWindowsCP1252StringEncoding] ?: @""];
    }
    return s;
}

static BOOL latin(NSString *s, BOOL last) {
    if (!s.length) return NO;
    unichar c = [s characterAtIndex:last ? s.length - 1 : 0];
    return c > 32 && c < 0x250;
}

static void show(PdfText *p, CGPDFStringRef str) {
    NSString *s = str ? decoded(p->font, CGPDFStringGetBytePtr(str), CGPDFStringGetLength(str)) : @"";
    if (!s.length) return;
    CGAffineTransform m = CGAffineTransformConcat(p->line, p->ctm);
    CGFloat height = MAX(1, fabs(p->size * m.d) + fabs(p->size * m.b)), gap = fabs(m.ty - p->lastY);
    if (p->fresh) p->fresh = NO;
    else if (gap > height * 0.5) [p->out appendString:gap > height * 2.2 ? @"\n\n" : @"\n"];
    else if (p->moved && latin(p->out, YES) && latin(s, NO)) [p->out appendString:@" "];
    p->lastY = m.ty;
    p->moved = NO;
    [p->out appendString:s];
}
#define P PdfText *p = (__bridge PdfText *)info
static CGFloat pop(CGPDFScannerRef s) { CGPDFReal r = 0; CGPDFScannerPopNumber(s, &r); return r; }
static void move(PdfText *p, CGFloat x, CGFloat y) { p->line = CGAffineTransformConcat(CGAffineTransformMakeTranslation(x, y), p->line); p->moved = YES; }

static void opBT(CGPDFScannerRef s, void *info) { P; p->line = CGAffineTransformIdentity; p->moved = YES; }
static void opTf(CGPDFScannerRef s, void *info) {
    P;
    const char *name = NULL;
    p->size = pop(s);
    if (!CGPDFScannerPopName(s, &name)) return;
    CGPDFObjectRef o = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), "Font", name);
    CGPDFDictionaryRef d = NULL;
    if (!o || !CGPDFObjectGetValue(o, kCGPDFObjectTypeDictionary, &d)) { p->font = nil; return; }
    NSValue *key = [NSValue valueWithPointer:d];
    p->font = p->fonts[key];
    if (!p->font) p->fonts[key] = p->font = loadFont(d);
}
static void opTL(CGPDFScannerRef s, void *info) { P; p->leading = pop(s); }
static void opTd(CGPDFScannerRef s, void *info) { P; CGFloat y = pop(s), x = pop(s); move(p, x, y); }
static void opTD(CGPDFScannerRef s, void *info) { P; CGFloat y = pop(s), x = pop(s); p->leading = -y; move(p, x, y); }
static void opNext(CGPDFScannerRef s, void *info) { P; move(p, 0, -p->leading); }
static CGAffineTransform popMatrix(CGPDFScannerRef s) { CGFloat f = pop(s), e = pop(s), d = pop(s), c = pop(s), b = pop(s), a = pop(s); return CGAffineTransformMake(a, b, c, d, e, f); }
static void opTm(CGPDFScannerRef s, void *info) { P; p->line = popMatrix(s); p->moved = YES; }
static void opCm(CGPDFScannerRef s, void *info) { P; p->ctm = CGAffineTransformConcat(popMatrix(s), p->ctm); }
static void opSave(CGPDFScannerRef s, void *info) { P; [p->stack addObject:[NSValue valueWithBytes:&p->ctm objCType:@encode(CGAffineTransform)]]; }
static void opRestore(CGPDFScannerRef s, void *info) {
    P;
    if (!p->stack.count) return;
    [p->stack.lastObject getValue:&p->ctm];
    [p->stack removeLastObject];
}
static void opTj(CGPDFScannerRef s, void *info) { P; CGPDFStringRef t = NULL; if (CGPDFScannerPopString(s, &t)) show(p, t); }
static void opQuote(CGPDFScannerRef s, void *info) { opNext(s, info); opTj(s, info); }
static void opTJ(CGPDFScannerRef s, void *info) {
    P;
    CGPDFArrayRef a = NULL;
    if (!CGPDFScannerPopArray(s, &a)) return;
    for (size_t i = 0; i < CGPDFArrayGetCount(a); i++) {
        CGPDFStringRef t = NULL;
        CGPDFReal n = 0;
        if (CGPDFArrayGetString(a, i, &t)) show(p, t);
        else if (CGPDFArrayGetNumber(a, i, &n) && n < -180) p->moved = YES;
    }
}
static void opDo(CGPDFScannerRef s, void *info) {
    P;
    const char *name = NULL, *subtype = "";
    CGPDFStreamRef form = NULL;
    if (!CGPDFScannerPopName(s, &name) || p->depth > 4) return;
    CGPDFContentStreamRef parent = CGPDFScannerGetContentStream(s);
    CGPDFObjectRef o = CGPDFContentStreamGetResource(parent, "XObject", name);
    if (!o || !CGPDFObjectGetValue(o, kCGPDFObjectTypeStream, &form)) return;
    CGPDFDictionaryRef d = CGPDFStreamGetDictionary(form), res = NULL;
    if (!CGPDFDictionaryGetName(d, "Subtype", &subtype) || strcmp(subtype, "Form")) return;
    CGPDFDictionaryGetDictionary(d, "Resources", &res);
    CGAffineTransform saved = p->ctm;
    CGPDFArrayRef m = NULL;
    if (CGPDFDictionaryGetArray(d, "Matrix", &m) && CGPDFArrayGetCount(m) == 6) {
        CGPDFReal v[6] = { 0 };
        for (int i = 0; i < 6; i++) CGPDFArrayGetNumber(m, i, &v[i]);
        p->ctm = CGAffineTransformConcat(CGAffineTransformMake(v[0], v[1], v[2], v[3], v[4], v[5]), p->ctm);
    }
    CGPDFContentStreamRef c = CGPDFContentStreamCreateWithStream(form, res, parent);
    CGPDFScannerRef inner = CGPDFScannerCreate(c, p->table, info);
    p->depth++;
    CGPDFScannerScan(inner);
    p->depth--;
    CGPDFScannerRelease(inner);
    CGPDFContentStreamRelease(c);
    p->ctm = saved;
}

NSArray *ReadPdf(NSData *data) {
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGPDFDocumentRef doc = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    if (!doc) Fail(@"无法读取这个 PDF，文件可能已损坏");
    if (!CGPDFDocumentIsUnlocked(doc) && !CGPDFDocumentUnlockWithPassword(doc, "")) {
        CGPDFDocumentRelease(doc);
        Fail(@"这个 PDF 有密码，请先去掉密码再导入");
    }
    CGPDFOperatorTableRef t = CGPDFOperatorTableCreate();
    struct { const char *name; CGPDFOperatorCallback f; } ops[] = { { "BT", opBT }, { "Tf", opTf }, { "TL", opTL }, { "Td", opTd }, { "TD", opTD }, { "T*", opNext }, { "Tm", opTm }, { "cm", opCm },
        { "q", opSave }, { "Q", opRestore }, { "Tj", opTj }, { "'", opQuote }, { "\"", opQuote }, { "TJ", opTJ }, { "Do", opDo } };
    for (size_t i = 0; i < sizeof ops / sizeof *ops; i++) CGPDFOperatorTableSetCallback(t, ops[i].name, ops[i].f);
    PdfText *p = [PdfText new];
    p->fonts = [NSMutableDictionary new];
    p->table = t;
    NSMutableArray *pages = [NSMutableArray new];
    for (size_t i = 1; i <= CGPDFDocumentGetNumberOfPages(doc); i++) @autoreleasepool {
        CGPDFPageRef page = CGPDFDocumentGetPage(doc, i);
        p->out = [NSMutableString new];
        p->stack = [NSMutableArray new];
        p->ctm = p->line = CGAffineTransformIdentity;
        p->font = nil;
        p->fresh = YES;
        CGPDFContentStreamRef c = CGPDFContentStreamCreateWithPage(page);
        CGPDFScannerRef s = CGPDFScannerCreate(c, t, (__bridge void *)p);
        CGPDFScannerScan(s);
        CGPDFScannerRelease(s);
        CGPDFContentStreamRelease(c);
        [pages addObject:p->out];
    }
    CGPDFOperatorTableRelease(t);
    CGPDFDocumentRelease(doc);
    return pages;
}
