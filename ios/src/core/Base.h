// 公用小工具：保持顺序的 JSON、正则、错误。
// 角色、事件、状态等模型直接用 JSON 对象表示，字段与 Windows、Android 两端完全一致。
#import <Foundation/Foundation.h>

/// 返回 1..sides 的整数。测试时可注入固定序列。
typedef int (^Rng)(int sides);
extern Rng const CryptoRng;

/// 可以直接显示给用户的错误
@interface CocError : NSException
@end
void Fail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2) __attribute__((noreturn));
NSString *F(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// 执行 body，把可显示的错误文字返回；没有出错时返回 nil
NSString *Try(void (^body)(void));

/// 保持插入顺序的字典。规则表和技能的先后顺序会影响结果。
@interface OD : NSMutableDictionary
@end

/// 键值交替，以 nil 键结束。值为 nil 时跳过这个键。
OD *Obj(id key, ...);
/// 复制并修改。值为 nil 时去掉这个键。
OD *With(NSDictionary *d, id key, ...);
OD *Copy(NSDictionary *d);

// ---------- JSON ----------

/// 对象里的 null 会被去掉。格式错误时返回 nil。
id JsonParse(NSData *data);
id JsonParseKeepingNull(NSData *data);
id JsonFrom(NSString *s);
NSString *JsonString(id v);
NSString *JsonPretty(id v);
NSData *JsonData(id v);

// 类型不符时一律返回默认值，外来数据不会让程序崩溃
id jget(id d, NSString *key);
int jintOr(id d, NSString *key, int fallback);
int jint(id d, NSString *key);
double jdbl(id d, NSString *key);
BOOL jbool(id d, NSString *key);
NSString *jstr(id d, NSString *key);
/// 不是字符串或为空时返回 nil
NSString *jtext(id d, NSString *key);
NSArray *jarr(id d, NSString *key);
OD *jmap(id d, NSString *key);
NSNumber *jnum(id d, NSString *key);
/// 只留下字符串元素
NSArray *jstrs(id d, NSString *key);
BOOL IsBool(id v);
static inline NSNumber *Bool(BOOL b) { return b ? @YES : @NO; }
static inline NSNumber *Int(NSInteger n) { return [NSNumber numberWithInteger:n]; }

// ---------- 集合 ----------

/// 返回 nil 的元素会被去掉
NSArray *Each(id<NSFastEnumeration> items, id (^f)(id x));
NSArray *Where(id<NSFastEnumeration> items, BOOL (^f)(id x));
id First(id<NSFastEnumeration> items, BOOL (^f)(id x));
NSArray *Sorted(NSArray *items, NSComparator cmp);
NSArray *Take(NSArray *items, NSUInteger n);
static inline NSString *Join(NSArray *items, NSString *sep) { return [items componentsJoinedByString:sep]; }
static inline int Clamp(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }

// ---------- 文字 ----------

/// 正则里的空白，与另外两端一致
#define WS @"\\s\\u00a0\\u3000\\ufeff"
#define SP @"[" WS @"]"

NSRegularExpression *Rx(NSString *pattern);
NSString *NewId(void);
NSString *Cut(NSString *s, NSUInteger max);
long long NowMs(void);
NSData *Base64Decode(NSString *s);
NSString *Base64Encode(NSData *d);

@interface NSString (Coc)
- (NSString *)trimmed;
- (BOOL)blank;
/// 含有
- (BOOL)has:(NSString *)s;
/// 正则能匹配到
- (BOOL)finds:(NSString *)rx;
/// 正则匹配全文
- (BOOL)matches:(NSString *)rx;
/// 第一处匹配的各组，没有参与的组为空串；匹配不到时返回 nil
- (NSArray *)groups:(NSString *)rx;
- (NSArray *)fullGroups:(NSString *)rx;
- (NSArray *)allGroups:(NSString *)rx;
/// 按字面替换匹配到的内容
- (NSString *)replace:(NSString *)rx with:(NSString *)s;
- (NSString *)replace:(NSString *)rx by:(NSString *(^)(NSArray *g))f;
- (NSString *)swap:(NSString *)a to:(NSString *)b;
- (NSString *)before:(NSString *)sep;
- (NSString *)after:(NSString *)sep;
- (NSString *)trimEnd:(NSString *)chars;
- (NSArray *)split:(NSString *)sep;
@end

/// 随程序附带的数据文件（shared/data）
NSString *DataText(NSString *name);
id DataJson(NSString *name);
