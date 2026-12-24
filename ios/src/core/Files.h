// ZIP、Word、PDF 与文本文件的读取
#import "Base.h"

/// 只解出需要的文件；不是 ZIP 时返回空表
NSDictionary *Unzip(NSData *data, BOOL (^wanted)(NSString *name));
/// 单个文件的 ZIP
NSData *ZipOne(NSString *name, NSData *body);

NSString *DecodeText(NSData *data);
NSString *ReadDocx(NSData *data);
/// 有密码或已损坏时报错。每页一段文字。
NSArray *ReadPdf(NSData *data);
NSString *Tidy(NSString *s);
NSString *JoinPdfLines(NSString *s);
/// text 由调用方自行清空；出错返回 NO
BOOL WalkXml(NSData *xml, void (^start)(NSString *name, NSDictionary *attrs, NSMutableString *text), void (^end)(NSString *name, NSMutableString *text));
