// 模组、故事书、规则书与规则包，以及它们的检索
#import "Base.h"

OD *BookFrom(id json);
OD *RuleSheetFrom(id json);
/// 整理写法并校验，不合格时说明原因
OD *RuleSheetChecked(NSDictionary *s);
NSString *RuleSheetText(NSDictionary *s);
OD *RuleSheetFill(NSDictionary *s, NSDictionary *c);
OD *RuleSheetNewCard(NSDictionary *s, NSString *name);
OD *ParseRuleMap(NSString *s);
NSString *RuleMapText(NSDictionary *m);
NSArray *ParseRuleResources(NSString *s);
NSString *RuleResourceText(NSArray *m);

OD *RulePackSample(void);
BOOL RulePackMatches(id v);
OD *RulePackRead(id v, NSString *fallbackTitle);
OD *RulePackData(NSDictionary *book);

/// 挑出与各主题最相关的段落，按原文顺序排列
NSString *RuleExcerpt(NSDictionary *book, NSArray *topics, int tokens);
NSString *RulesForCard(NSDictionary *book);
NSArray *RuleTopics(void);
NSArray *RuleChunks(NSDictionary *book);

/// {characters, module}
OD *SampleSet(NSString *system);

@interface Library : NSObject
- (id)initWithModule:(NSDictionary *)module books:(NSArray *)books;
/// 放到桌上的随机表和牌堆
@property (nonatomic, copy) NSArray *tables;
@property (nonatomic, readonly) OD *module;
/// [{book, outline}]
@property (nonatomic, readonly) NSArray *rules;
/// 通用规则的默认检定方式，取第一本写明检定骰的规则书
@property (nonatomic, readonly) OD *check;
- (BOOL)hasLore;
- (NSString *)searchModule:(NSString *)query limit:(int)n;
- (NSString *)searchRules:(NSString *)query limit:(int)n;
- (NSString *)searchLore:(NSString *)query limit:(int)n;
@end
