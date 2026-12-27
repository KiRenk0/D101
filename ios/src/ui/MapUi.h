#import "Play.h"

/// 跑团地图页。与其他资料页一样压入 PlayRoom 所在的导航栈。
UIViewController *MapPage(PlayRoom *room);
/// 将传入状态已有的底图切片加上坐标网格。请在后台调用，没有底图返回 nil。
NSString *MapPicture(NSDictionary *state);
