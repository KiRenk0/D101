// 物品计算、转交与结团，所有规则共用。角色和状态都用 items + 可选的 bag。
#import "Actions.h"

NSString *BagAction(ActionContext *ctx, NSDictionary *a);
/// 仅应用 items、bag 两项。bag 缺省时沿用同名物品的细节，空列表表示清除。
OD *BagPatch(NSDictionary *status, NSDictionary *patch);
OD *BagChange(NSDictionary *status, NSArray *add, NSArray *remove);
OD *BagChangeNotes(NSDictionary *status, NSArray *add, NSArray *remove, NSMutableArray *notes);
NSString *BagDescribe(NSDictionary *status);
id BagSpec(NSString *fn, id x, Rng rng);

NSArray *BagHeld(NSDictionary *status);
BOOL BagValid(id bag);
OD *BagSettle(NSDictionary *latest, NSDictionary *before, NSDictionary *now);
OD *BagOnCard(NSDictionary *card, NSDictionary *args);
NSString *BagFormat(NSDictionary *item);
NSString *BagKind(NSString *system, NSDictionary *item);
double BagWeight(NSString *system, NSDictionary *item);
NSString *BagNumber(double n);
OD *BagLoad(NSDictionary *card, NSArray *list);
