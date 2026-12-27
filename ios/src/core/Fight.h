// 敌人伤势、枪械、疯狂发作与限时状态。结果与另外两端逐条一致。
#import "Base.h"

/// 玩家看到的伤势：未受伤、轻伤、重伤、濒死、已倒下
NSString *EnemyInjury(int hp, int hpMax);
/// 取开头的整数，如“6”“8 发”；没有时返回 fallback
int WeaponInt(NSString *raw, int fallback);
BOOL IsImpaling(NSDictionary *weapon);
/// 把 DB、1/2DB 换成实际的伤害加值
NSString *ReplaceDb(NSString *expr, NSString *db);
/// {total, maxPart, roll, impaled, maxed}
OD *CocDamage(NSString *expr, NSString *db, BOOL extreme, BOOL impale, Rng rng);
/// mode：single、multi、auto。{volleys: [{check, bullets, normalHits, impaleHits, malfunctioned, impossible}], normalHits, impaleHits, ammoUsed, malfunctioned}
OD *CocFirearm(int skill, NSString *difficulty, int bonus, int malfunction, NSString *mode, int shots, Rng rng);
/// {symptomRoll, symptom, description, rounds}
OD *RollMadness(Rng rng);
/// 过一轮。{conditions, rounds 没有限时状态时缺省, expired}
OD *TickConditions(NSArray *conditions, NSDictionary *rounds);
/// “中毒:3”“中毒（3 轮）”拆成名称与轮数；没写轮数时 rounds 为 0
NSString *ParseCondition(NSString *raw, int *rounds);
/// “中毒（剩 3 轮）”
NSString *FormatCondition(NSString *name, NSDictionary *rounds);
/// 非 KP 视角：隐藏敌人的精确生命与护甲，只留伤势
OD *PublicCombat(NSDictionary *combat, NSString *viewer);
