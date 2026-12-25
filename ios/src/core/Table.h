// 界面共用的服务，以及“一桌游戏”：本机主持或加入别人的房间
#import "Room.h"
#import "Session.h"
#import "Store.h"

/// 存储、密钥、模型与偏好
@interface Services : NSObject
- (id)initWithStore:(Store *)store;
@property (nonatomic, readonly) Store *store;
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
@property (nonatomic, readonly) BOOL busy, offline, isKp;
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
/// 丢弃 KP 最近一轮，重新生成
- (void)regenerate;
@end

/// 加入别人的房间
@interface GuestTable : Table
- (id)initWithServices:(Services *)s info:(NSDictionary *)info;
@property (nonatomic, readonly) RoomGuest *guest;
@end
