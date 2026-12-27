#import "Play.h"
@class Box;

/// 局内背包与公共物品。座位为空时选第一个可控制的角色。
UIViewController *BagPage(PlayRoom *room, NSString *seat);
/// 角色卡编辑中的背包，和其他子页共用同一份草稿。
UIViewController *CardBagPage(Box *box);
