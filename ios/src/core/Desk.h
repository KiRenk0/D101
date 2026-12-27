// 进度钟、随机表、牌堆和线索墙。可见范围随事件保存。
#import "Actions.h"

NSString *DeskAction(ActionContext *ctx, NSString *name, NSDictionary *a);
NSArray *DeskTick(GameState *s);
/// forKp 为真时生成提示词，包含分类和暗抽标记。静默事件返回空串。
NSString *DeskEventText(NSDictionary *e, BOOL forKp);
/// 传入当前视角重放出的状态。不会输出表中尚未抽到的内容。
NSString *DeskStateText(GameState *s, NSArray *tables, BOOL kp);
NSString *DeskLimits(NSDictionary *game);
NSArray *DeskKept(NSArray *live, int from);
OD *DeskChecked(NSDictionary *table);
id DeskSpec(NSString *fn, id x, Rng rng);

OD *DeskParse(NSString *text, BOOL deck, NSString *tid, NSString *title);
NSString *DeskToText(NSDictionary *table);
int DeskCards(NSDictionary *table);
int DeskRemaining(NSDictionary *table, NSArray *live);
enum { DeskWallWidth = 4000, DeskWallHeight = 3000, DeskMaxPins = 200 };
