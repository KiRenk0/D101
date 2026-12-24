// 第七版以外的规则：D&D 5e、赛博朋克 RED、通用
#import "Base.h"

OD *RpgSystemOf(NSString *system);
NSString *SystemLabel(NSString *system);
NSString *SystemShort(NSString *system);
NSString *SystemPc(NSString *system);

OD *RpgResourceFrom(id json);
OD *RpgSheetFrom(id json);
BOOL RpgSheetValid(NSDictionary *r);
OD *RpgStateFrom(id json);
OD *TestResultOf(NSString *dice, NSArray *rolls, int kept, int modifier, NSString *parts, int total, NSNumber *target, NSString *compare, NSString *outcome, int mode);

// ---------- 规则 ----------
extern NSString *const HIT_DICE, *const HUMANITY;
NSString *Signed(int n);
int Mod(int score);
int Proficiency(int level);
NSString *RpgCanonical(NSString *system, NSString *raw);
int WoundPenalty(NSDictionary *c, NSDictionary *status);
/// {name, modifier, parts}
OD *RpgResolve(NSDictionary *c, NSString *raw, NSDictionary *status);
OD *RpgD20(int modifier, NSString *parts, NSNumber *target, int mode, BOOL attack, Rng rng);
OD *RpgD10(int modifier, NSString *parts, NSNumber *target, Rng rng);
OD *RpgFree(NSString *dice, int value, NSString *parts, int modifier, NSNumber *target, BOOL low, Rng rng);
BOOL TestSuccess(NSDictionary *t);
NSString *OutcomeName(NSString *o);
NSString *TestFormula(NSDictionary *t);
NSString *TestGoal(NSDictionary *t);
NSString *TestDescribe(NSDictionary *t);
NSString *DoubleDice(NSString *expr);
OD *WeaponHit(NSDictionary *c, NSDictionary *w, NSDictionary *status);
NSString *RpgWeaponDamage(NSDictionary *c, NSDictionary *w);
BOOL IsCriticalInjury(NSDictionary *roll);
int ArmorOf(NSDictionary *c, NSDictionary *status, BOOL head);
/// options：head、ignoreArmor、halfArmor、critical、reduce。返回 {set, note, taken}
OD *RpgHurt(NSDictionary *c, NSDictionary *status, int damage, NSDictionary *options);
OD *RpgHeal(NSDictionary *c, NSDictionary *status, int amount);
/// {result, change}
OD *RpgDeathSave(NSDictionary *c, NSDictionary *status, Rng rng);
OD *RpgRest(NSDictionary *c, NSDictionary *status, NSString *kind, int hitDice, Rng rng);
OD *RpgInitiative(NSDictionary *c, NSDictionary *status, Rng rng);
NSArray *RpgSummary(NSDictionary *c);

// ---------- 车卡 ----------
OD *RpgSpecFrom(id json);
/// 超出 8–15 时返回 nil
NSNumber *PointCost(NSArray *scores);
NSArray *RollScores(Rng rng);
int SkillPicks(NSDictionary *spec);
int SkillCost(NSString *system, NSDictionary *skills);
OD *RpgSuggest(NSString *system, NSString *job, NSString *origin, int level, NSArray *scores);
NSArray *RpgCheckSpec(NSDictionary *spec);
OD *RpgFit(NSDictionary *spec);
OD *RpgBuild(NSDictionary *spec);
/// {card, note}
OD *RpgLevelUp(NSDictionary *card);
OD *RpgBlank(NSString *system, NSString *name);
NSArray *ClassResources(NSDictionary *job, int level, NSDictionary *stats);
OD *RpgJob(NSString *system, NSString *name);
OD *RpgOrigin(NSString *system, NSString *name);

// ---------- 文字导入 ----------
NSString *RpgGuess(NSString *text);
/// {character, warnings, needsAi}
OD *RpgParseText(NSString *system, NSString *input, NSString *source);
OD *RpgFromImport(NSString *system, NSDictionary *file);
