// 界面共用的服务，以及“一桌游戏”：本机主持或加入别人的房间
#import "Room.h"
#import "Session.h"
#import "Store.h"

/// 存储、密钥、模型与偏好
@interface Services : NSObject
- (id)initWithStore:(Store *)store;
@property (nonatomic, readonly) Store *store;
/// 把地图画成带坐标的图片（data: URL），由界面提供
@property (nonatomic, copy) NSString *(^drawPicture)(NSDictionary *board);
/// {theme, mode, scale, manualRoll, autoMates, models, uiFont, textFont}
@property (copy) OD *prefs;
/// 没有配置接口时报错
- (OD *)profileFor:(NSString *)role game:(NSDictionary *)game;
- (OD *)chat:(NSString *)role request:(NSDictionary *)r game:(NSDictionary *)game job:(Job *)job onText:(void (^)(NSString *))onText;
@end

@interface TableView : NSObject
@property (nonatomic, strong) NSArray *log;
@property (nonatomic, strong) GameState *state;
@end

/// 跑团界面只认这个类型，不区分自己是房主还是加入者。
/// 属性可在任意线程读取；会等待的方法要在后台线程调用，出错时抛出 CocError。
@interface Table : NSObject
/// 有变化时在主线程调用，频繁变化会合并
@property (nonatomic, copy) void (^onChanged)(void);
/// 需要提示用户的消息，在主线程调用
@property (nonatomic, copy) void (^onNotice)(NSString *text);
/// 正在生成的文字 {seatId, text, private}
@property (strong) OD *draft;
@property (nonatomic, readonly) NSString *title, *system;
/// 规则书给出的检定骰 {dice, low}
@property (nonatomic, readonly) OD *defaultCheck;
/// 本机控制的座位
@property (nonatomic, readonly) NSArray *mine;
/// [{id, seatId, kind: roll|luck, text, cost}]
@property (nonatomic, readonly) NSArray *gates;
@property (nonatomic, readonly) BOOL busy, offline, isKp, isSpectator;
/// 现实时间的倒计时 {title, total, endsAt 毫秒}；没有时为 nil
@property (strong) OD *timer;
/// 有人在地图上指了某格 {name, at, ts 毫秒}
@property (strong) OD *pointed;
/// 正在进行的投票已有几人投过 {voteId, count, total}
@property (nonatomic, readonly) OD *ballots;
/// 本机可见的日志与由它推出的状态
@property (nonatomic, readonly) TableView *view;
/// 结算时用来认出这一局：第一条事件的编号。改名、导入到别的设备都不变，加入者也看得到；没有事件时为 nil
@property (nonatomic, readonly) NSString *settleKey;
/// 输入框里还没发出的内容，留在本机，下次打开时放回；没有时为 nil。不进备份，也不发给别人。
/// {text, seat 发言角色, mode 频道, to 给谁看：public、kp 或座位编号, npc, secret}
@property (nonatomic) OD *unsent;

- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret;
/// extra：{advantage, luck, dice, low}，COC 不用
- (void)check:(NSString *)seatId skill:(NSString *)skill extra:(NSDictionary *)extra;
- (void)roll:(NSString *)expr;
- (void)push:(NSString *)checkId how:(NSString *)how;
- (void)advance;
/// 整理物品，参数同 move_item 动作；add、discard 和改名改数量只有房主能用
- (void)item:(NSString *)seatId args:(NSDictionary *)args;
/// 移动自己的棋子
- (void)stepToken:(NSString *)seatId to:(NSString *)to;
/// 在地图上指一下某格，只显示几秒，不写进记录
- (void)point:(NSString *)at;
/// 改动线索墙，参数同 wall 动作
- (void)wall:(NSString *)seatId args:(NSDictionary *)args;
/// 安全牌：pause、resume、skip、soften。立刻停止生成，记录里不写是谁
- (void)safety:(NSString *)kind;
/// 投票，结束前可以改投
- (void)cast:(NSString *)seatId vote:(NSString *)voteId option:(int)i;
/// 本机座位投过什么；没投过时为 nil
- (NSNumber *)castBy:(NSString *)seatId vote:(NSString *)voteId;
/// 不等待，可在主线程调用
- (void)answer:(NSString *)gateId ok:(BOOL)ok;
- (void)close;
@end

/// 本机主持（AI 或真人 KP）的一局。手机不能开房，局域网座位按离线处理。
@interface HostTable : Table <Gates>
- (id)initWithServices:(Services *)s game:(NSString *)gameId;
@property (nonatomic, readonly) OD *game;
@property (nonatomic, readonly) Library *library;
@property (nonatomic, readonly) Session *session;
/// 目前能行动的 AI 调查员
@property (nonatomic, readonly) NSArray *mates;
- (void)mateTurn:(NSString *)seatId;
- (void)ask:(NSString *)question;
- (void)stop;
/// 让读图模型把地图图片整理成格子，返回地图草稿；看不准的地方写进 notes
- (OD *)readMap:(NSString *)picture width:(int)w height:(int)h notes:(NSMutableArray *)notes job:(Job *)job;
- (void)startVote:(NSString *)title options:(NSArray *)options;
/// cancel：作废，不公布票数
- (void)endVote:(BOOL)cancel;
- (void)startTimer:(NSString *)title seconds:(int)n;
- (void)stopTimer;
/// 开局后修改随机表、安全边界、读图模型等，下一轮起生效
- (void)updateGame:(NSDictionary *)g;
/// 丢弃 KP 最近一轮，重新生成
- (void)regenerate;
@end

/// 加入别人的房间
@interface GuestTable : Table
- (id)initWithServices:(Services *)s info:(NSDictionary *)info;
@property (nonatomic, readonly) RoomGuest *guest;
@end
