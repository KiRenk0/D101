// 自带 TLS 的网络连接。iOS 6 系统自带的加密套件和根证书已经连不上现在的网站。
#import "Base.h"

/// 可以随时停止的后台任务
@interface Job : NSObject
@property (readonly) BOOL stopped;
- (void)stop;
@end

/// kind：auth、rate、network、server、request、notFound、aborted、protocol
@interface LlmError : CocError
@property (nonatomic, copy) NSString *kind;
@end
void LlmFail(NSString *kind, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3) __attribute__((noreturn));
void CheckStop(Job *job);

/// 一条 TCP 或 TLS 连接。出错时抛出 LlmError。
@interface Conn : NSObject
- (id)initWithHost:(NSString *)host port:(int)port tls:(BOOL)tls proxy:(BOOL)useProxy job:(Job *)job;
- (void)write:(NSData *)d job:(Job *)job;
/// 最多等 seconds 秒。返回 nil 表示对方已关闭；空数据表示超时。
- (NSData *)read:(double)seconds job:(Job *)job;
- (void)close;
@end

/// 逐块读取响应，在当前线程上回调。不跟随跳转，避免把密钥带到别的网站。
void HttpSend(NSString *url, NSDictionary *headers, NSData *body, Job *job, void (^onData)(int status, NSData *chunk));
/// 是否接入了网络
BOOL NetworkUp(void);
