// 从 GitHub 发布页检查新版本。只读取公开信息，不发送任何内容。规则与 Windows、Android 端一致。
#import "Http.h"

extern NSString *const UpdatePage;
/// a 是否比 b 新。读不懂的版本号一律不算新。
BOOL UpdateNewer(NSString *a, NSString *b);
/// 取“更新内容”一节，去掉标记符号和表格。没有这一节时用全文。
NSString *UpdateNotes(NSString *body);
/// {version, notes, files: [{name, size, sha256, url}]}
OD *UpdateParse(id release);
/// 查询最新版本，阻塞
OD *UpdateFetch(Job *job);
