// 跑团页与它的各个资料页共用
#import "Kit.h"

@interface PlayRoom : UIViewController
- (id)initWithTable:(Table *)t;
@property (nonatomic, readonly) Table *t;
/// 不是本机主持时为 nil
@property (nonatomic, readonly) HostTable *host;
/// 主持工具里填过的内容，离开页面后仍保留
@property (nonatomic, readonly) NSMutableDictionary *forms;
/// 在后台执行会等待的操作，出错时说明
- (void)run:(void (^)(void))work done:(void (^)(BOOL ok))done;
/// 回到对话，并滚到最新
- (void)talk;
@end

/// 跟着这一桌变化自动刷新的资料页
@interface Panel : Page
- (id)initWithTitle:(NSString *)title room:(PlayRoom *)room;
@property (nonatomic, weak, readonly) PlayRoom *room;
/// logChanged 为 NO 时只有正在生成的文字或忙碌状态变了
- (void)tableChanged:(BOOL)logChanged;
@end

UIViewController *SheetPage(PlayRoom *room, NSString *seat), *CluesPage(PlayRoom *room), *ToolsPage(PlayRoom *room), *ModulePage(PlayRoom *room), *HelperPage(PlayRoom *room), *EndPage(PlayRoom *room), *SetupPage(PlayRoom *room), *HandoutPage(NSDictionary *event);
/// 手书里的图片；没有或损坏时为 nil
UIImage *HandoutImage(NSDictionary *event);
/// 缩到指定大小以内的手书图片。原图用完就放掉，缩小后的留着备用
UIImage *HandoutThumb(NSDictionary *event, CGFloat width, CGFloat height);
/// 开局页和本局设置共用：随机表、安全边界、读图模型
void SetupRows(Page *p, OD *game);
