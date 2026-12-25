// 界面基础库：主题与纹理、分组表单、弹窗、后台任务。只用 iOS 6 已有的接口。
#import <UIKit/UIKit.h>
#import "Ai.h"
#import "Table.h"

/// 全局共用的服务与数据库
extern Services *Shared;
#define DB (Shared.store)
/// 自动备份所在的文件夹
NSString *BackupDir(void);

// ---------- 主题 ----------

UIColor *Hex(unsigned rgb);
/// 正文、次要文字、可编辑的值、危险、成功、标记
UIColor *Ink(void), *Faded(void), *Accent(void), *Danger(void), *Good(void), *Mark(void);
/// 表格单元、分隔线、桌面底纹、对话页的纸张
UIColor *CellColor(void), *LineColor(void), *Backdrop(void), *Paper(void);
/// 桌面底纹上的文字与它的浮雕阴影
UIColor *OnBack(void), *Emboss(void);
BOOL DarkTheme(void);
/// 按偏好设置导航栏、标签栏等的外观，对之后创建的界面生效
void ApplyTheme(void);
/// 叙述文字的大小随“文字大小”变化
UIFont *StoryFont(void);
CGFloat TextScale(void);

/// style：0 普通，1 主要，2 危险
UIButton *GlossButton(NSString *title, int style, void (^tap)(void));
UIImage *GlossImage(UIColor *color, CGFloat radius);
void SkinSegments(UISegmentedControl *s);
UIImage *Drawn(CGSize size, void (^draw)(CGContextRef c));
/// 标签栏图标：die、cards、books、gear
UIImage *TabIcon(NSString *name);
/// 头像；没有时画出名字的首字
UIImage *Face(NSDictionary *character, CGFloat size);
/// 把图片裁成正方形头像，返回存进角色卡的写法
NSString *MakeAvatar(UIImage *image);

// ---------- 提示与弹窗 ----------

void OnMain(void (^f)(void));
/// 执行操作，出错时弹窗说明
void Attempt(void (^f)(void));
void Say(NSString *text);
void Tell(NSString *title, NSString *text);
/// 危险操作用操作表，其余用提醒框
void Confirm(NSString *title, NSString *text, NSString *ok, BOOL danger, void (^yes)(void));
void Prompt(NSString *title, NSString *text, NSString *value, NSString *ok, void (^done)(NSString *s));
/// items：[[名称, block]]；danger 为危险项的序号，没有时传 -1
void Menu(NSString *title, NSArray *items, int danger);

/// 在后台执行，期间显示进度框。出错时弹窗，成功后在主线程执行 done。
void Work(NSString *busy, BOOL canStop, void (^work)(Job *job), void (^done)(void));
void WorkText(NSString *text);
/// 让屏幕保持常亮。who 说明是谁要的，几处互不影响；放开后再亮一分钟，免得刚等到结果就锁屏
void Awake(NSString *who, BOOL on);
/// 供 AI 辅助功能使用的提问方式
Ask Asking(NSString *role, Job *job);
UIBarButtonItem *BarButton(NSString *title, BOOL primary, void (^tap)(void));
UIBarButtonItem *BarIcon(UIBarButtonSystemItem item, void (^tap)(void));

// ---------- 表单 ----------

@interface Row : NSObject
@property (nonatomic, copy) void (^tap)(void);
/// 左滑删除
@property (nonatomic, copy) void (^remove)(void);
/// 右侧的蓝色箭头按钮
@property (nonatomic, copy) void (^more)(void);
/// 右侧随其他输入变化的文字
@property (nonatomic, copy) NSString *(^live)(void);
@end

typedef void (^OnText)(NSString *s);
typedef void (^OnInt)(int n);
typedef void (^OnBool)(BOOL on);

/// 分组表单页。子类重写 build，用下面的方法逐行添加。
@interface Page : UITableViewController
- (id)initWithTitle:(NSString *)title;
- (void)build;
- (void)refresh;
/// 只更新随输入变化的文字，不打断正在进行的输入
- (void)update;
/// 重排各行，但不收起键盘，供查找时使用
- (void)refill;
/// 在顶部放一个查找框
- (void)searchBar:(NSString *)hint change:(OnText)change;
/// 离开这一页时调用一次
- (void)closed;
/// 返回要确认的话；没有未保存的内容时返回 nil。设置后返回按钮会先询问。
@property (nonatomic, copy) NSString *(^leaving)(void);
/// 数据有变化时自动刷新
@property (nonatomic) BOOL stored;
- (void)leave;
- (void)push:(UIViewController *)page;
/// 换掉当前页
- (void)replace:(UIViewController *)page;

- (void)head:(NSString *)title;
- (void)foot:(NSString *)text;
- (Row *)link:(NSString *)title sub:(NSString *)sub tap:(void (^)(void))tap;
- (Row *)link:(NSString *)title sub:(NSString *)sub image:(UIImage *)image tap:(void (^)(void))tap;
- (Row *)value:(NSString *)title value:(NSString *)value tap:(void (^)(void))tap;
- (Row *)text:(NSString *)text;
- (Row *)story:(NSString *)text;
- (Row *)liveText:(NSString *(^)(void))text;
- (Row *)field:(NSString *)label value:(NSString *)value hint:(NSString *)hint max:(int)max change:(OnText)change;
- (Row *)secret:(NSString *)label hint:(NSString *)hint change:(OnText)change;
- (Row *)number:(NSString *)label value:(int)value min:(int)min max:(int)max change:(OnInt)change;
/// 长文字，点开后在单独一页里编辑
- (Row *)duo:(NSString *)label first:(int)a second:(int)b max:(int)max change:(void (^)(int a, int b))change;
- (Row *)area:(NSString *)label value:(NSString *)value hint:(NSString *)hint max:(int)max change:(OnText)change;
/// options：[[值, 名称]]
- (Row *)pick:(NSString *)label options:(NSArray *)options value:(NSString *)value change:(OnText)change;
- (Row *)segments:(NSArray *)options value:(NSString *)value change:(OnText)change;
- (Row *)toggle:(NSString *)label sub:(NSString *)sub on:(BOOL)on change:(OnBool)change;
- (Row *)check:(NSString *)label on:(BOOL)on change:(OnBool)change;
- (Row *)button:(NSString *)title style:(int)style tap:(void (^)(void))tap;
/// 一行放两个或三个按钮：[[名称, 样式, block]]
- (Row *)buttons:(NSArray *)items;
/// 数值格子：[{label, value, foot, tap}]
- (Row *)grid:(NSArray *)cells columns:(int)n;
- (Row *)view:(UIView *)view height:(CGFloat)height plain:(BOOL)plain;
/// 空列表的说明
- (void)empty:(NSString *)text;
@end

/// 只读的长文，分页显示，几十万字也不会卡
@interface ReadPage : UIViewController
- (id)initWithTitle:(NSString *)title text:(NSString *)text;
@end

/// 从相册选一张图
void PickPhoto(UIViewController *from, void (^done)(UIImage *image));
/// “12 / 5”：半值与五分之一值
NSString *HalfFifth(int v);
/// 把“力量 50”这类短项连成一段：折行只发生在两项之间
NSString *Flow(NSArray *items);

/// 单独一页编辑长文字，离开时交回
@interface TextPage : UIViewController
- (id)initWithTitle:(NSString *)title text:(NSString *)text hint:(NSString *)hint max:(int)max done:(OnText)done;
@end

CGSize TextSize(NSString *s, UIFont *font, CGFloat width);
UILabel *Label(NSString *s, UIFont *font, UIColor *color);
NSArray *SystemOptions(NSArray *systems);
NSArray *AllSystems(void);
NSString *LastSystem(void);
void SetLastSystem(NSString *system);
NSString *Subtitle(NSDictionary *card);
NSArray *Lines(NSString *text);
/// “,”“，”“、”分隔的多项
NSArray *Parts(NSString *text);

// ---------- 各页面 ----------

UIViewController *HomePage(void), *CardsPage(void), *LibraryPage(void), *SettingsPage(void), *SamplesPage(void);
UIViewController *JoinPage(NSDictionary *link);
UIViewController *PlayPage(Table *t);
/// 用电脑上的文件或别的程序传来的文件；kind：card、book、backup 或空（询问用途）
void ImportFile(NSString *name, NSData *data, NSString *kind, UINavigationController *nav);
/// 从手机文件夹里选一个文件
UIViewController *FilesPage(void (^done)(NSString *name, NSData *data));
/// 导出：存到手机文件夹或用邮件发送
void ExportFile(NSString *name, NSData *data);
void SelectTab(int i);
UINavigationController *TabNav(int i);
/// 重建整个界面，换主题后使用
void RebuildRoot(int tab);
