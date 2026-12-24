#import "Http.h"
#import <CFNetwork/CFNetwork.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <netdb.h>
#import <netinet/tcp.h>
#import <poll.h>
#import <sys/socket.h>
#import <mbedtls/ctr_drbg.h>
#import <mbedtls/entropy.h>
#import <mbedtls/error.h>
#import <mbedtls/ssl.h>
#import <psa/crypto.h>

@implementation Job {
    volatile BOOL _stopped;
}
- (BOOL)stopped { return _stopped; }
- (void)stop { _stopped = YES; }
@end

@implementation LlmError
@end
void LlmFail(NSString *kind, NSString *format, ...) {
    va_list a;
    va_start(a, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:a];
    va_end(a);
    LlmError *e = [[LlmError alloc] initWithName:@"LlmError" reason:s userInfo:nil];
    e.kind = kind;
    @throw e;
}
void CheckStop(Job *job) { if (job.stopped) LlmFail(@"aborted", @"已停止生成"); }

// ---------- 公用的 TLS 设置 ----------

static mbedtls_ssl_config config;
static int tlsState;

static void setupTls(void) {
    static mbedtls_entropy_context entropy;
    static mbedtls_ctr_drbg_context rng;
    static mbedtls_x509_crt roots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mbedtls_entropy_init(&entropy);
        mbedtls_ctr_drbg_init(&rng);
        mbedtls_x509_crt_init(&roots);
        mbedtls_ssl_config_init(&config);
        NSMutableData *pem = [[DataText(@"cacert.pem") dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [pem increaseLengthBy:1];
        tlsState = psa_crypto_init() || mbedtls_ctr_drbg_seed(&rng, mbedtls_entropy_func, &entropy, NULL, 0) || mbedtls_x509_crt_parse(&roots, pem.bytes, pem.length) < 0 ||
            mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) ? -1 : 1;
        mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_REQUIRED);
        mbedtls_ssl_conf_ca_chain(&config, &roots, NULL);
        mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &rng);
    });
    if (tlsState != 1) LlmFail(@"network", @"无法初始化加密组件");
}

static int sendRaw(void *fd, const unsigned char *b, size_t n) {
    ssize_t r = send(*(int *)fd, b, n, 0);
    return r >= 0 ? (int)r : errno == EAGAIN || errno == EINTR ? MBEDTLS_ERR_SSL_WANT_WRITE : -0x4e;
}
static int recvRaw(void *fd, unsigned char *b, size_t n) {
    ssize_t r = recv(*(int *)fd, b, n, 0);
    return r >= 0 ? (int)r : errno == EAGAIN || errno == EINTR ? MBEDTLS_ERR_SSL_WANT_READ : -0x4c;
}

// ---------- 连接 ----------

@implementation Conn {
    int _fd;
    BOOL _tls;
    mbedtls_ssl_context _ssl;
}

/// 每次最多等四分之一秒，好及时响应停止。到时仍不可用则返回 NO。
- (BOOL)wait:(short)events until:(CFAbsoluteTime)limit job:(Job *)job {
    for (;;) {
        CheckStop(job);
        struct pollfd p = { _fd, events, 0 };
        if (poll(&p, 1, 250) > 0) return YES;
        if (CFAbsoluteTimeGetCurrent() > limit) return NO;
    }
}

static int openSocket(NSString *host, int port, Conn *c, Job *job) {
    struct addrinfo hint = { 0 }, *list = NULL;
    hint.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host.UTF8String, F(@"%d", port).UTF8String, &hint, &list)) LlmFail(@"network", @"无法连接：找不到 %@，请检查网络和地址", host);
    for (struct addrinfo *a = list; a; a = a->ai_next) {
        int fd = socket(a->ai_family, SOCK_STREAM, 0), on = 1;
        if (fd < 0) continue;
        fcntl(fd, F_SETFL, O_NONBLOCK);
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
        int r = connect(fd, a->ai_addr, a->ai_addrlen);
        if (r && errno == EINPROGRESS) {
            CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 15;
            for (;;) {
                if (job.stopped) { close(fd); freeaddrinfo(list); CheckStop(job); }
                struct pollfd p = { fd, POLLOUT, 0 };
                if (poll(&p, 1, 250) > 0) {
                    int e = 0;
                    socklen_t n = sizeof e;
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n);
                    r = e;
                    break;
                }
                if (CFAbsoluteTimeGetCurrent() > limit) break;
            }
        }
        if (!r) { freeaddrinfo(list); return fd; }
        close(fd);
    }
    freeaddrinfo(list);
    LlmFail(@"network", @"无法连接 %@，请检查网络和地址", host);
}

- (id)initWithHost:(NSString *)host port:(int)port tls:(BOOL)tls proxy:(BOOL)useProxy job:(Job *)job {
    if (!(self = [super init])) return nil;
    _fd = -1;
    mbedtls_ssl_init(&_ssl);
    NSString *proxy = nil;
    int proxyPort = 0;
    if (useProxy && tls) {
        // Wi-Fi 设置里手动填写的 HTTP 代理
        NSDictionary *p = CFBridgingRelease(CFNetworkCopySystemProxySettings());
        if (jint(p, @"HTTPEnable")) { proxy = jtext(p, @"HTTPProxy"); proxyPort = jint(p, @"HTTPPort"); }
    }
    _fd = openSocket(proxy ?: host, proxy ? proxyPort : port, self, job);
    if (proxy) {
        [self write:[F(@"CONNECT %@:%d HTTP/1.1\r\nHost: %@:%d\r\n\r\n", host, port, host, port) dataUsingEncoding:NSUTF8StringEncoding] job:job];
        NSMutableData *head = [NSMutableData new];
        while (head.length < 8192 && [head rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, head.length)].location == NSNotFound) {
            NSData *d = [self read:15 job:job];
            if (!d.length) LlmFail(@"network", @"代理服务器没有响应");
            [head appendData:d];
        }
        if (head.length < 12 || memcmp((const char *)head.bytes + 9, "200", 3)) LlmFail(@"network", @"代理服务器拒绝了连接");
    }
    if (!tls) return self;
    setupTls();
    _tls = YES;
    int r = mbedtls_ssl_setup(&_ssl, &config) ?: mbedtls_ssl_set_hostname(&_ssl, host.UTF8String);
    mbedtls_ssl_set_bio(&_ssl, &_fd, sendRaw, recvRaw, NULL);
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 30;
    while (!r && (r = mbedtls_ssl_handshake(&_ssl))) {
        if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) break;
        if (![self wait:r == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT until:limit job:job]) break;
        r = 0;
    }
    if (r) {
        uint32_t why = mbedtls_ssl_get_verify_result(&_ssl);
        if (r == MBEDTLS_ERR_X509_CERT_VERIFY_FAILED) LlmFail(@"network", why & (MBEDTLS_X509_BADCERT_EXPIRED | MBEDTLS_X509_BADCERT_FUTURE) ? @"%@ 的安全证书不在有效期内，请检查手机的日期和时间" : @"%@ 的安全证书不可信，已中止连接", host);
        LlmFail(@"network", @"无法与 %@ 建立安全连接（-0x%x）", host, -r);
    }
    return self;
}

- (void)write:(NSData *)d job:(Job *)job {
    const unsigned char *b = d.bytes;
    NSUInteger left = d.length;
    while (left) {
        int r = _tls ? mbedtls_ssl_write(&_ssl, b, MIN(left, 16384u)) : sendRaw(&_fd, b, MIN(left, 16384u));
        if (r > 0) { b += r; left -= r; continue; }
        BOOL retry = r == MBEDTLS_ERR_SSL_WANT_WRITE || r == MBEDTLS_ERR_SSL_WANT_READ;
        if (!retry || ![self wait:r == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT until:CFAbsoluteTimeGetCurrent() + 60 job:job]) LlmFail(@"network", @"连接已中断");
    }
}

- (NSData *)read:(double)seconds job:(Job *)job {
    unsigned char b[8192];
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + seconds;
    for (;;) {
        CheckStop(job);
        int r = _tls ? mbedtls_ssl_read(&_ssl, b, sizeof b) : recvRaw(&_fd, b, sizeof b);
        if (r > 0) return [NSData dataWithBytes:b length:r];
        if (r == 0 || r == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || r == MBEDTLS_ERR_SSL_CONN_EOF) return nil;
        if (r == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) continue;
        if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) LlmFail(@"network", @"连接已中断");
        if (![self wait:r == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT until:limit job:job]) return [NSData data];
    }
}

- (void)close {
    if (_fd < 0) return;
    if (_tls) mbedtls_ssl_close_notify(&_ssl);
    close(_fd);
    _fd = -1;
}
- (void)dealloc {
    [self close];
    mbedtls_ssl_free(&_ssl);
}
@end

// ---------- HTTP ----------

/// 工具往返时同一接口会连续请求多次，留住上一条连接可以省去握手
static Conn *idle;
static NSString *idleKey;
static CFAbsoluteTime idleSince;

static Conn *takeIdle(NSString *key) {
    @synchronized ([Conn class]) {
        Conn *c = [idleKey isEqual:key] && CFAbsoluteTimeGetCurrent() - idleSince < 20 ? idle : nil;
        idle = nil;
        return c;
    }
}

@interface Response : NSObject
@property (nonatomic, strong) Conn *conn;
@property (nonatomic, strong) NSMutableData *buf;
@property (nonatomic, strong) Job *job;
@end
@implementation Response
/// 读入更多数据；对方关闭时返回 NO
- (BOOL)more:(double)seconds {
    NSData *d = [_conn read:seconds job:_job];
    if (d && !d.length) LlmFail(@"network", @"对方长时间没有响应");
    if (d) [_buf appendData:d];
    return d != nil;
}
- (NSString *)line:(double)seconds {
    NSData *end = [NSData dataWithBytes:"\r\n" length:2];
    for (;;) {
        NSRange r = [_buf rangeOfData:end options:0 range:NSMakeRange(0, _buf.length)];
        if (r.location != NSNotFound) {
            NSString *s = [[NSString alloc] initWithData:[_buf subdataWithRange:NSMakeRange(0, r.location)] encoding:NSISOLatin1StringEncoding];
            [_buf replaceBytesInRange:NSMakeRange(0, NSMaxRange(r)) withBytes:NULL length:0];
            return s;
        }
        if (_buf.length > 65536 || ![self more:seconds]) return nil;
    }
}
/// 取走已经收到的数据，最多 max 字节
- (NSData *)take:(NSUInteger)max {
    if (!_buf.length && ![self more:300]) return nil;
    NSData *d = [_buf subdataWithRange:NSMakeRange(0, MIN(max, _buf.length))];
    [_buf replaceBytesInRange:NSMakeRange(0, d.length) withBytes:NULL length:0];
    return d;
}
@end

void HttpSend(NSString *url, NSDictionary *headers, NSData *body, Job *job, void (^onData)(int, NSData *)) {
    NSURL *u = [NSURL URLWithString:url];
    BOOL tls = [u.scheme.lowercaseString isEqual:@"https"];
    if (!tls && ![u.scheme.lowercaseString isEqual:@"http"]) LlmFail(@"request", @"接口地址必须以 http:// 或 https:// 开头");
    if (!u.host.length) LlmFail(@"request", @"接口地址或 API 密钥含有无法识别的字符，请检查");
    int port = u.port ? u.port.intValue : tls ? 443 : 80;
    NSString *key = F(@"%d %@ %d", tls, u.host, port), *path = CFBridgingRelease(CFURLCopyPath((__bridge CFURLRef)u));
    NSMutableString *head = [NSMutableString new];
    [head appendFormat:@"%@ %@%@ HTTP/1.1\r\nHost: %@%@\r\nAccept: */*\r\nConnection: keep-alive\r\n", body ? @"POST" : @"GET", path.length ? path : @"/", u.query ? F(@"?%@", u.query) : @"", u.host,
        port == (tls ? 443 : 80) ? @"" : F(@":%d", port)];
    for (NSString *k in headers) {
        if ([headers[k] finds:@"[^\\x20-\\x7e]"]) LlmFail(@"request", @"接口地址或 API 密钥含有无法识别的字符，请检查");
        [head appendFormat:@"%@: %@\r\n", k, headers[k]];
    }
    if (body) [head appendFormat:@"Content-Type: application/json; charset=utf-8\r\nContent-Length: %d\r\n", (int)body.length];
    [head appendString:@"\r\n"];
    NSMutableData *out = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (body) [out appendData:body];

    Response *r = [Response new];
    r.job = job;
    NSString *status = nil;
    Conn *old = takeIdle(key);
    if (old) {
        // 旧连接可能已被对方关掉，此时换新连接重发一次
        @try {
            r.conn = old;
            r.buf = [NSMutableData new];
            [old write:out job:job];
            status = [r line:300];
        } @catch (LlmError *e) {
            if (job.stopped || r.buf.length) @throw;
        }
    }
    if (!status) {
        r.conn = [[Conn alloc] initWithHost:u.host port:port tls:tls proxy:YES job:job];
        r.buf = [NSMutableData new];
        [r.conn write:out job:job];
        status = [r line:300];
    }
    NSArray *m = [status ?: @"" groups:@"^HTTP/1\\.[01] ([0-9]{3})"];
    if (!m) LlmFail(@"network", @"对方返回的不是网页接口数据");
    int code = [m[1] intValue];
    long long length = -1;
    BOOL chunked = NO, keep = [status hasPrefix:@"HTTP/1.1"];
    for (NSString *line; (line = [r line:60]).length;) {
        NSString *name = [line before:@":"].lowercaseString, *value = [line after:@":"].trimmed;
        if ([name isEqual:@"content-length"]) length = value.longLongValue;
        else if ([name isEqual:@"transfer-encoding"]) chunked = [value.lowercaseString has:@"chunked"];
        else if ([name isEqual:@"connection"] && [value.lowercaseString has:@"close"]) keep = NO;
    }
    onData(code, [NSData data]);
    BOOL done = NO;
    if (chunked) {
        for (;;) {
            NSString *size = [r line:300];
            if (!size) LlmFail(@"network", @"连接中途断开");
            unsigned long long left = strtoull(size.UTF8String, NULL, 16);
            if (!left) {
                NSString *t;
                while ((t = [r line:10]).length) {}
                done = t != nil;
                break;
            }
            while (left) @autoreleasepool {
                NSData *d = [r take:(NSUInteger)MIN(left, 65536ull)];
                if (!d) LlmFail(@"network", @"连接中途断开");
                left -= d.length;
                onData(code, d);
            }
            [r line:60];
        }
    } else {
        for (long long left = length; left != 0;) @autoreleasepool {
            NSData *d = [r take:left < 0 ? 65536 : (NSUInteger)MIN(left, 65536LL)];
            if (!d) {
                if (left > 0) LlmFail(@"network", @"连接中途断开");
                break;
            }
            if (left > 0) left -= d.length;
            onData(code, d);
        }
        done = length >= 0;
    }
    if (done && keep && !r.buf.length) @synchronized ([Conn class]) {
        idle = r.conn;
        idleKey = key;
        idleSince = CFAbsoluteTimeGetCurrent();
    }
}

BOOL NetworkUp(void) {
    struct sockaddr_in a = { 0 };
    a.sin_len = sizeof a;
    a.sin_family = AF_INET;
    SCNetworkReachabilityRef r = SCNetworkReachabilityCreateWithAddress(NULL, (struct sockaddr *)&a);
    SCNetworkReachabilityFlags f = 0;
    BOOL ok = r && SCNetworkReachabilityGetFlags(r, &f) && (f & kSCNetworkReachabilityFlagsReachable) && !(f & kSCNetworkReachabilityFlagsConnectionRequired);
    if (r) CFRelease(r);
    return ok;
}
