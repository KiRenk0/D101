#import "Kit.h"
@class PlayRoom;
#import "Desk.h"

UIViewController *DeskPage(PlayRoom *room), *WallPage(PlayRoom *room);
void DeskLibraryRows(Page *page);
void DeskImport(NSString *name, NSData *data, UINavigationController *nav);
UIViewController *DeskChoose(HostTable *host);

/// 小表单在后台提交；失败时保留输入，成功后才退出。
@interface DeskForm : Page
@property (nonatomic, strong) OD *values;
@property (nonatomic, copy) void (^fields)(DeskForm *p, OD *v);
@property (nonatomic, copy) void (^save)(OD *v);
- (void)submit;
@end
DeskForm *DeskEdit(NSString *title, NSString *ok, OD *values, void (^fields)(DeskForm *, OD *), void (^save)(OD *));
