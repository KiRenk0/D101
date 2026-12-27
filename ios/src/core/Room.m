#import "Room.h"
#import "Events.h"
#import <CommonCrypto/CommonDigest.h>

#define IS(s, x) [(s) isEqual:@x]
static const NSUInteger MAX_MESSAGE = 64 << 20;

OD *RoomLinkParse(NSString *s) {
    NSURL *u = [NSURL URLWithString:s.trimmed];
    if (!IS(u.scheme.lowercaseString, "aicoc") || !IS(u.host, "join")) return nil;
    OD *q = [OD new];
    for (NSString *p in [u.query ?: @"" split:@"&"]) if ([p has:@"="]) {
        NSString *v = [[[p after:@"="] swap:@"+" to:@" "] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        if (v) q[[p before:@"="]] = v;
    }
    int port = jstr(q, @"port").intValue;
    if (![jstr(q, @"host") matches:@"[A-Za-z0-9_.-]+"] || port < 1 || port > 65535) return nil;
    return Obj(@"host", q[@"host"], @"port", @(port), @"code", jstr(q, @"code"), nil);
}

// ---------- WebSocket ----------

@interface WebSocket : NSObject
- (id)initWithHost:(NSString *)host port:(int)port job:(Job *)job;
- (void)send:(int)op data:(NSData *)d;
/// 下一条文字消息；连接结束时返回 nil
- (NSString *)next;
- (void)close;
@end

@implementation WebSocket {
    Conn *_conn;
    Job *_job;
    NSMutableData *_in;
    BOOL _closed, _pinged;
}

- (id)initWithHost:(NSString *)host port:(int)port job:(Job *)job {
    if (!(self = [super init])) return nil;
    _job = job;
    _in = [NSMutableData new];
    _conn = [[Conn alloc] initWithHost:host port:port tls:NO proxy:NO job:job];
    uint8_t raw[16], sum[CC_SHA1_DIGEST_LENGTH];
    arc4random_buf(raw, sizeof raw);
    NSString *key = Base64Encode([NSData dataWithBytes:raw length:sizeof raw]);
    NSData *salted = [[key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"] dataUsingEncoding:NSUTF8StringEncoding];
    CC_SHA1(salted.bytes, (CC_LONG)salted.length, sum);
    [_conn write:[F(@"GET / HTTP/1.1\r\nHost: %@:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %@\r\nSec-WebSocket-Version: 13\r\n\r\n", host, port, key) dataUsingEncoding:NSUTF8StringEncoding] job:job];
    NSData *end = [NSData dataWithBytes:"\r\n\r\n" length:4];
    NSRange r;
    while ((r = [_in rangeOfData:end options:0 range:NSMakeRange(0, _in.length)]).location == NSNotFound) {
        NSData *d = _in.length < 16384 ? [_conn read:10 job:job] : nil;
        if (!d.length) LlmFail(@"network", @"对方没有响应");
        [_in appendData:d];
    }
    NSString *head = [[NSString alloc] initWithData:[_in subdataWithRange:NSMakeRange(0, r.location)] encoding:NSISOLatin1StringEncoding];
    NSArray *accept = [head groups:@"(?i)\\nSec-WebSocket-Accept:[ \\t]*([^\\r\\n]+)"];
    if (![head finds:@"\\AHTTP/1\\.1 101"] || ![[accept.lastObject trimmed] isEqual:Base64Encode([NSData dataWithBytes:sum length:sizeof sum])]) LlmFail(@"protocol", @"对方不是跑团房间");
    [_in replaceBytesInRange:NSMakeRange(0, NSMaxRange(r)) withBytes:NULL length:0];
    return self;
}

- (void)send:(int)op data:(NSData *)d {
    NSMutableData *f = [NSMutableData new];
    uint64_t n = d.length;
    uint8_t head[14] = { 0x80 | op };
    int h = 2;
    if (n < 126) head[1] = 0x80 | n;
    else {
        int bytes = n < 65536 ? 2 : 8;
        head[1] = 0x80 | (bytes == 2 ? 126 : 127);
        for (int i = bytes - 1; i >= 0; i--) head[h++] = n >> (8 * i);
    }
    uint8_t *mask = head + h;
    arc4random_buf(mask, 4);
    [f appendBytes:head length:h + 4];
    [f appendData:d];
    uint8_t *b = (uint8_t *)f.mutableBytes + h + 4;
    for (uint64_t i = 0; i < n; i++) b[i] ^= mask[i & 3];
    @synchronized (_conn) {
        if (_closed) return;
        [_conn write:f job:_job];
    }
}

/// 缓冲区攒够 n 字节；连接结束时返回 NO
- (BOOL)need:(NSUInteger)n {
    while (_in.length < n) {
        NSData *d = [_conn read:15 job:_job];
        if (!d) return NO;
        if (d.length) { [_in appendData:d]; _pinged = NO; continue; }
        // 15 秒没有动静就探一下，再过 15 秒仍没有回应视为断线
        if (_pinged) return NO;
        _pinged = YES;
        [self send:9 data:[NSData data]];
    }
    return YES;
}

- (NSString *)next {
    NSMutableData *message = [NSMutableData new];
    for (;;) {
        if (![self need:2]) return nil;
        const uint8_t *b = _in.bytes;
        int op = b[0] & 15, size = b[1] & 127, h = 2 + (size == 126 ? 2 : size == 127 ? 8 : 0);
        BOOL last = b[0] & 0x80;
        // 服务器发来的帧不应带掩码
        if (b[1] & 0x80 || ![self need:h]) return nil;
        b = _in.bytes;
        uint64_t n = h == 2 ? size : 0;
        for (int i = 2; i < h; i++) n = n << 8 | b[i];
        if (n > MAX_MESSAGE || message.length + n > MAX_MESSAGE || ![self need:h + (NSUInteger)n]) return nil;
        NSData *body = [_in subdataWithRange:NSMakeRange(h, (NSUInteger)n)];
        [_in replaceBytesInRange:NSMakeRange(0, h + (NSUInteger)n) withBytes:NULL length:0];
        if (op == 8) { [self send:8 data:body]; return nil; }
        if (op == 9) [self send:10 data:body];
        if (op > 2) continue;
        [message appendData:body];
        if (last) return [[NSString alloc] initWithData:message encoding:NSUTF8StringEncoding];
    }
}

- (void)close {
    @synchronized (_conn) {
        _closed = YES;
        [_conn close];
    }
}
@end

// ---------- 加入者 ----------

@interface RoomGuest ()
@property (readwrite) NSString *status, *reason, *title, *system, *seatId;
@property (readwrite) OD *check, *draft, *ballots;
@property (readwrite) NSArray *open, *seats, *log, *gates;
@property (readwrite) BOOL busy;
@end

@implementation RoomGuest {
    OD *_info;
    NSString *_token;
    Job *_job;
    WebSocket *_ws;
    dispatch_queue_t _sending;
}
@synthesize gates = _gates;

- (id)initWithInfo:(NSDictionary *)info {
    if (!(self = [super init])) return nil;
    _info = Copy(info);
    _token = jtext(info, @"token");
    _job = [Job new];
    _sending = dispatch_queue_create("com.aicoc.room", NULL);
    _status = @"connecting";
    _reason = _title = _seatId = @"";
    _system = @"coc7";
    _open = _seats = _log = _gates = @[];
    return self;
}
- (void)start { dispatch_async(dispatch_get_global_queue(0, 0), ^{ [self run]; }); }
- (void)close { [_job stop]; }
- (void)changed { if (!_job.stopped && _onChanged) _onChanged(); }

- (void)run {
    NSString *host = jstr(_info, @"host");
    int port = jint(_info, @"port"), tries = 0;
    if (![host matches:@"[A-Za-z0-9_.-]+"] || port < 1 || port > 65535) {
        self.reason = @"房间地址不正确";
        self.status = @"denied";
        [self changed];
        return;
    }
    while (!_job.stopped) @autoreleasepool {
        WebSocket *ws = nil;
        @try {
            ws = [[WebSocket alloc] initWithHost:host port:port job:_job];
            @synchronized (self) { _ws = ws; }
            [self send:Obj(@"t", @"join", @"v", @(ROOM_PROTOCOL), @"code", jstr(_info, @"code"), @"name", jstr(_info, @"name"), @"token", _token, @"lastSeq", @(jint(self.log.lastObject, @"seq")), nil)];
            for (;;) @autoreleasepool {
                NSString *text = [ws next];
                id m = text ? JsonFrom(text) : nil;
                // 看不懂的消息：断开重来
                if (!jtext(m, @"t")) break;
                tries = 0;
                [self receive:m];
                if (IS(self.status, "denied")) break;
            }
        } @catch (CocError *e) {
        } @finally {
            @synchronized (self) { _ws = nil; }
            [ws close];
        }
        self.draft = nil;
        self.busy = NO;
        self.gates = @[];
        if (IS(self.status, "denied")) { [self changed]; return; }
        self.status = @"offline";
        [self changed];
        CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + MIN(10, 1 << MIN(4, tries++));
        while (!_job.stopped && CFAbsoluteTimeGetCurrent() < until) usleep(200000);
    }
}

- (void)receive:(OD *)m {
    NSString *t = m[@"t"];
    if (IS(t, "wait")) self.status = @"waiting";
    else if (IS(t, "denied")) {
        self.reason = jstr(m, @"reason");
        self.status = @"denied";
    } else if (IS(t, "lobby")) {
        self.title = jstr(m, @"title");
        self.open = Where(jarr(m, @"seats"), ^BOOL(id s) { return jtext(s, @"id") != nil; });
        self.system = jtext(m, @"system") ?: @"coc7";
        self.status = @"lobby";
    } else if (IS(t, "welcome")) {
        int from = jint(m, @"from");
        self.title = jstr(m, @"title");
        self.seatId = jstr(m, @"seatId");
        self.seats = Each(jarr(m, @"seats"), ^id(id s) { return SeatFrom(s); });
        self.busy = jbool(m, @"busy");
        self.system = jtext(m, @"system") ?: @"coc7";
        self.check = jget(m, @"check");
        self.log = [Where(self.log, ^BOOL(OD *e) { return jint(e, @"seq") <= from; }) arrayByAddingObjectsFromArray:[self eventsIn:m after:from]];
        self.status = @"playing";
        NSString *token = jtext(m, @"token");
        if (token && ![token isEqual:_token]) {
            _token = token;
            if (_onToken) _onToken(token);
        }
    } else if (IS(t, "events")) self.log = [self.log arrayByAddingObjectsFromArray:[self eventsIn:m after:jint(self.log.lastObject, @"seq")]];
    else if (IS(t, "draft")) self.draft = jget(m, @"draft");
    else if (IS(t, "busy")) self.busy = jbool(m, @"busy");
    else if (IS(t, "gate")) {
        OD *g = jget(m, @"gate");
        if (jtext(g, @"id")) [self changeGates:g[@"id"] add:g];
    } else if (IS(t, "gateDone")) [self changeGates:jstr(m, @"id") add:nil];
    else if (IS(t, "error")) { if (_onFailed) _onFailed(jstr(m, @"text")); }
    else if (IS(t, "timer")) { if (_onTimer) _onTimer(jstr(m, @"title"), jint(m, @"seconds")); }
    else if (IS(t, "ballots")) self.ballots = m;
    else if (IS(t, "point")) { if (_onPointed) _onPointed(jstr(m, @"name"), jstr(m, @"at")); }
    // 经典版不显示谁准备好了
    else if (!IS(t, "ready")) Fail(@"看不懂的消息");
    [self changed];
}
- (NSArray *)eventsIn:(OD *)m after:(int)seq { return Where(jarr(m, @"events"), ^BOOL(id e) { return jtext(e, @"type") && jint(e, @"seq") > seq; }); }
- (void)changeGates:(NSString *)gate add:(OD *)g {
    @synchronized (self) {
        NSArray *rest = Where(_gates, ^BOOL(OD *x) { return ![x[@"id"] isEqual:gate]; });
        _gates = g ? [rest arrayByAddingObject:g] : rest;
    }
}
- (NSArray *)gates { @synchronized (self) { return _gates; } }
- (void)setGates:(NSArray *)g { @synchronized (self) { _gates = g; } }

/// 依次发送，不阻塞调用者
- (void)send:(NSDictionary *)m {
    WebSocket *ws;
    @synchronized (self) { ws = _ws; }
    NSData *d = JsonData(m);
    // 发送失败时读取一侧也会发现断线，由它重连
    dispatch_async(_sending, ^{ Try(^{ [ws send:1 data:d]; }); });
}
- (void)act:(NSDictionary *)m {
    if (!IS(self.status, "playing")) Fail(@"与房主的连接已断开，正在重连");
    [self send:m];
}
- (void)spectate { [self send:Obj(@"t", @"spectate", nil)]; }
- (void)sit:(NSString *)seat character:(NSDictionary *)c { [self send:Obj(@"t", @"seat", @"seatId", seat, @"character", c ? With(c, @"settled", nil, nil) : nil, nil)]; }
- (void)answer:(NSString *)gate ok:(BOOL)ok {
    [self act:Obj(@"t", @"gate", @"id", gate, @"ok", Bool(ok), nil)];
    [self changeGates:gate add:nil];
    [self changed];
}
@end
