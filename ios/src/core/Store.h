// 本地数据库、密钥与备份。可在任意线程调用。
#import "Base.h"

/// 角色卡、资料、存档或接口有增删改时在主线程发出，不含游戏内的事件追加
extern NSString *const StoreChanged;

@interface Store : NSObject
- (id)initWithPath:(NSString *)path;
/// 全部成功或全部撤销。可以嵌套。
- (void)transaction:(void (^)(void))run;

- (NSArray *)characters;
- (OD *)character:(NSString *)id;
- (void)saveCharacter:(NSDictionary *)c;
- (void)deleteCharacter:(NSString *)id;

- (NSArray *)books;
- (OD *)book:(NSString *)id;
- (void)saveBook:(NSDictionary *)b;
/// 正在被存档使用的模组和故事书不能删，否则那局会缺资料
- (void)deleteBook:(NSString *)id;

- (NSArray *)games;
- (OD *)game:(NSString *)id;
- (void)saveGame:(NSDictionary *)g updated:(long long)updated;
- (void)deleteGame:(NSString *)id;

- (NSArray *)profiles;
- (OD *)profile:(NSString *)id;
- (void)saveProfile:(NSDictionary *)p;
- (void)deleteProfile:(NSString *)id;

- (NSArray *)log:(NSString *)gameId;
/// 追加事件。序号在事务内分配，同时追加也不会重号。
- (NSArray *)append:(NSString *)gameId events:(NSArray *)items by:(NSString *)by;

- (id)setting:(NSString *)key;
- (void)setSetting:(NSString *)key value:(id)v;
/// 载入示例。已有的不重复添加，也不覆盖用户改过的内容。
- (void)installSamples:(NSString *)system;

/// 导出全部，或只导出一局（含它用到的模组和故事书）。与另外两端通用，不含密钥。
- (NSData *)exportBackup:(NSString *)gameId;
/// 只增不改。返回 {added, copied, skipped}
- (OD *)importBackup:(NSData *)file;
@end

OD *GameFrom(id json);

// 密钥保存在系统钥匙串里
NSString *SecretGet(NSString *id);
void SecretSet(NSString *id, NSString *value);
void SecretDelete(NSString *id);
