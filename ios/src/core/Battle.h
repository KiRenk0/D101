// 战棋地图。字典字段沿用地图事件，格子坐标写作 C5，x、y 下标从零开始。
#import "Actions.h"

NSString *BattleAction(ActionContext *ctx, NSString *name, NSDictionary *a);
OD *BattleApply(NSDictionary *old, NSDictionary *event);
NSArray *BattleParty(NSArray *log, int after);
/// 同上，但记住算过的部分，日志变长时只算新的。同一个对象的 after 要保持不变，不能多线程同时用
@interface BattleFeed : NSObject
- (NSArray *)party:(NSArray *)log after:(int)after;
@end
OD *BattlePublic(NSDictionary *state);
NSString *BattleDescribe(NSDictionary *state, BOOL kp);
OD *BattlePlace(GameState *s, NSDictionary *combat);
NSString *BattlePlaceText(GameState *s, NSDictionary *event);
NSString *BattleRange(GameState *s, NSString *fromId, NSString *toId);
id BattleSpec(NSString *fn, id x, Rng rng);
OD *BattleDraft(NSDictionary *plan, int width, int height, NSMutableArray *notes);

NSString *BattleCell(int x, int y);
BOOL BattleHas(NSString *set, int width, int x, int y);
int BattleDistance(NSString *a, NSString *b, int sizeA, int sizeB);
BOOL BattleSees(NSDictionary *map, NSString *a, NSString *b);
NSString *BattleLength(NSDictionary *map, int cells);
NSArray *BattleArea(NSDictionary *map, NSString *shape, NSString *origin, int length, NSString *toward);
/// 不限时返回 nil。范围和路径的费用单位均为格。
NSNumber *BattleLeft(GameState *game, NSDictionary *token);
/// 返回 {cost,cells:[坐标字符串]}，走不到返回 nil。玩家预览须传 YES。
OD *BattlePath(GameState *game, NSDictionary *token, NSString *to, BOOL player);
NSArray *BattleReach(GameState *game, NSDictionary *token, int budget, BOOL player);
