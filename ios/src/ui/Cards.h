// 角色卡各页共用
#import "Kit.h"

/// 编辑中的角色卡，各子页共用同一份
@interface Box : NSObject
@property (nonatomic, strong) OD *c;
@property (nonatomic, readonly) OD *rpg;
@property (nonatomic, readonly) NSString *system;
- (void)set:(NSString *)key to:(id)v;
- (void)setRpg:(NSString *)key to:(id)v;
@end

@interface CardPage : Page
- (id)initWithCard:(NSDictionary *)c;
/// 导入或 AI 生成后的核对页，确认后才保存
- (id)initReview:(NSDictionary *)c notes:(NSArray *)notes import:(NSDictionary *)file;
/// 通用规则没有固定的车卡步骤，直接编辑空白卡
- (id)initBlank;
@end
/// 核对导入的文件
UIViewController *ReviewPage(NSDictionary *file);
/// 手动车卡
UIViewController *CreatePage(NSString *system);
