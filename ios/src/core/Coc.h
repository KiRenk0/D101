// 骰子、第七版规则、技能名、角色卡、车卡与检索
#import "Base.h"

// ---------- 骰子 ----------
NSString *HalfWidth(NSString *s);
/// 中文键盘输入网址时，冒号、斜杠和点常是全角或句号
NSString *AddressText(NSString *s);
NSString *DiceNormalize(NSString *expr);
OD *DiceRoll(NSString *expr, Rng rng);
OD *DiceRange(NSString *expr);
OD *DicePercentile(int bonus, Rng rng);

// ---------- 规则 ----------
OD *RuleTables(void);
/// STR、CON、SIZ、DEX、APP、INT、POW、EDU
NSArray *Attrs(void);
NSArray *Levels(void);
NSString *AttrName(NSString *a);
NSString *LevelName(NSString *l);
NSString *DifficultyName(NSString *d);
int TargetFor(int skill, NSString *difficulty);
/// @return 成功等级；success 写出是否达到目标
NSString *Judge(int roll, int skill, NSString *difficulty, BOOL *success);
OD *Check(int skill, NSString *difficulty, int bonus, Rng rng);
/// 花费幸运所需点数；不可用时返回 -1
int LuckCost(NSDictionary *check);
BOOL CanPush(NSDictionary *check);
NSString *Opposed(int skillA, NSString *a, int skillB, NSString *b);
NSString *ResolveMelee(NSString *attack, NSString *defend, BOOL dodge);
OD *DamageBonus(int str, int siz);
OD *Derive(NSDictionary *attrs, int age);
OD *AgeRule(int age);
OD *ApplyAge(NSDictionary *attrs, int age, NSDictionary *split, Rng rng);
OD *ParseSanLoss(NSString *expr);
OD *SanCheck(int san, int dayStartSan, int lostToday, NSString *loss, int bonus, Rng rng);
OD *ApplyDamage(int hp, int hpMax, BOOL majorWound, int damage, int armor);
OD *ImproveSkill(int value, Rng rng);

// ---------- 技能 ----------
extern NSString *const CREDIT, *const MYTHOS, *const BRAWL;
NSString *SkillNormalize(NSString *raw);
int SkillBase(NSString *name, NSDictionary *attrs);
BOOL SkillKnown(NSString *name);
/// 技能表里的全部技能，按表中顺序
NSArray *AllSkills(void);
NSString *SkillAttr(NSString *name);
NSString *CleanLabel(NSString *raw);
/// 技能名的大类，如“语言:日语”返回“语言”
NSString *SkillGroup(NSString *name);

// ---------- 角色卡 ----------
/// 补上缺省字段。缺少必要字段时报错。
OD *CharacterFrom(id json);
/// 检查长度与取值。来自文件或网络的卡必须先过这里。
OD *Validated(NSDictionary *c);
OD *CharacterCreate(NSString *name, NSDictionary *attrs, int age, NSDictionary *skills);
OD *DefaultAttrs(void);
NSString *SystemOf(NSDictionary *c);
int SanMax(NSDictionary *c);
OD *DerivedOf(NSDictionary *c);
OD *WeaponFrom(id json);
OD *StatusFrom(id json);
OD *InitialStatus(NSDictionary *c);
/// {name, value, kind}
OD *ResolveValue(NSDictionary *c, NSString *raw, NSDictionary *status);
NSString *WeaponDamage(NSDictionary *c, NSString *damage);
/// 每张卡最多保留的结算记录。记录含理智、物品等私密内容，不能发给别的设备
#define SETTLED_KEEP 20
/// 把一局的变化合并进角色卡。start 为开局时的卡，latest 为角色卡里现在的样子（已删除时为 nil），
/// game 为这一局的编号，记在卡上，再次结算时只算新增的变化；nil 表示不记
OD *Settle(NSDictionary *start, NSDictionary *status, Rng rng, NSDictionary *latest, NSString *game);
/// 这一局结算到哪一步了，供结团页显示，参数含义同上。
/// {settled, lines 已做过的成长检定, pending 还没做成长检定的技能, changed 现在结算会不会改动角色卡}
OD *SettleState(NSDictionary *start, NSDictionary *status, NSDictionary *latest, NSString *game);

// ---------- 车卡 ----------
OD *OccupationNamed(NSString *name);
int OccupationPoints(NSDictionary *o, NSDictionary *attrs);
int InterestPoints(NSDictionary *attrs);
OD *RollAttrs(Rng rng);
int RollLuck(int age, Rng rng);
NSArray *CheckPointBuy(NSDictionary *attrs);
OD *AutoAgeSplit(NSDictionary *attrs, int age);
NSArray *UnmatchedSkills(NSDictionary *o, NSArray *skills);
NSString *DescribeOccupation(NSDictionary *o);
OD *CheckAllocation(NSDictionary *attrs, NSDictionary *o, NSDictionary *x);
OD *SkillValues(NSDictionary *attrs, NSDictionary *x);
OD *FitAllocation(NSDictionary *attrs, NSDictionary *o, NSDictionary *x);

// ---------- 检索 ----------
NSArray *SplitChunks(NSString *text, int size);
NSArray *Tokenize(NSString *s);
int EstimateTokens(NSString *s);
@interface Bm25 : NSObject
- (id)initWithChunks:(NSArray *)chunks;
/// [{chunk, score}]
- (NSArray *)search:(NSString *)query limit:(int)limit;
@end
