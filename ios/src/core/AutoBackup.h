// 每天第一次打开软件时自动存一份备份，误删或数据库损坏时用来恢复。
#import "Store.h"

/// 最多保留的份数
#define AUTO_KEEP 7

/// 今天的日期：yyyy-MM-dd
NSString *Today(void);
/// “12月25日”
NSString *DayLabel(NSString *day);
/// 已有的自动备份 [{path, day, size}]，新的在前
NSArray *AutoBackups(NSString *dir);
/// 今天还没有备份时存一份，并删掉过旧的。返回是否存了新的。没有内容时不存，免得空备份挤掉有用的
BOOL AutoBackup(Store *store, NSString *dir, NSString *day);
/// 从自动备份恢复，只增不改。changed：内容有变化的也另存一份旧版本。返回 {added, copied, skipped}
OD *AutoRestore(Store *store, NSString *path, BOOL changed);
/// 数据库已损坏时用最新一份能读的备份重建，损坏的文件改名留下。返回要告诉用户的话；没有能用的备份时返回 nil，不改动原来的文件。
NSString *RebuildStore(NSString *path, NSString *dir);
