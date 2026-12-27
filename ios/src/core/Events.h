// 一局游戏就是一份只追加的事件日志，当前状态由日志推出。
#import "Base.h"

extern NSString *const KP;

OD *SeatFrom(id json);
/// 角色名；没有角色时为座位名
NSString *SeatName(NSDictionary *seat);
BOOL CanSee(id vis, NSString *viewer);
/// 组成一条事件。键值交替，以 nil 键结束。
OD *Event(NSString *type, id key, ...);

@interface GameState : NSObject
/// 去掉已撤回后的事件
@property (nonatomic, strong) NSArray *events;
@property (nonatomic, strong) NSArray *seats;
/// 座位编号 → 局内状态
@property (nonatomic, strong) OD *status;
@property (nonatomic, strong) OD *scene, *combat, *summary;
@property (nonatomic, strong) NSArray *clues, *handouts;
/// 全队公共物品
@property (nonatomic, strong) NSArray *stash;
/// 地图编号 → 地图状态；activeMap 为空串时没有展开的地图
@property (nonatomic, strong) OD *maps;
@property (nonatomic, copy) NSString *activeMap;
@property (nonatomic, readonly) OD *board;
/// 进度钟、线索墙的卡和连线，各自的最新事件
@property (nonatomic, strong) NSArray *clocks, *pins, *links;
/// 正在进行的投票
@property (nonatomic, strong) OD *vote;
/// 有人按了“暂停”
@property (nonatomic) BOOL paused;
@property (nonatomic) int lastSeq;
- (OD *)seat:(NSString *)id;
/// 有角色的玩家座位
- (NSArray *)investigators;
/// 轮到行动的人
- (OD *)turn;
@end

NSArray *LiveEvents(NSArray *log);
GameState *Replay(NSArray *seats, NSArray *log);
/// 某座位可以收到的日志。AI 队友的上下文和共用屏幕的玩家视图都必须经过这里。
NSArray *VisibleLog(NSArray *log, NSString *viewer);
/// 某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到
NSArray *LogWithMaps(NSArray *log, NSString *viewer, int after);
OD *StampEvent(int lastSeq, NSDictionary *body, NSString *by, id vis);
/// 发往其他设备的日志，规则与 Windows 端一致
NSArray *LogForDevice(NSArray *log, NSString *viewer, int after);
