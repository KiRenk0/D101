// 一局游戏的回合流程。会等待网络和玩家的方法都要在后台线程调用。
#import "Actions.h"
#import "Http.h"
#import "Prompts.h"

/// 用途：kp、player、summary
@interface Session : NSObject
- (id)initWithSeats:(NSArray *)seats log:(NSArray *)log library:(Library *)library house:(NSString *)house system:(NSString *)system;
/// 写入存储，返回带序号的事件。第二个参数是发起者座位。
@property (nonatomic, copy) NSArray *(^append)(NSArray *events, NSString *by);
@property (nonatomic, copy) OD *(^chat)(NSString *role, NSDictionary *request, Job *job, void (^onText)(NSString *));
@property (nonatomic, copy) Limits (^limits)(NSString *role);
@property (nonatomic, weak) id<Gates> gates;
@property (nonatomic, copy) void (^onChanged)(void);
/// 正在生成的文字 {seatId, text, private}；nil 表示清空
@property (nonatomic, copy) void (^onDraft)(OD *draft);

@property (nonatomic, readonly) NSArray *log;
@property (nonatomic, readonly) GameState *state;
@property (nonatomic, readonly) BOOL busy;
/// 当前这一轮，用来判断是否已被停止
@property (readonly) Job *running;
- (void)stop;
/// 停止时连同写到一半的文字一起丢掉
- (void)stopDiscarding;
/// 最近一次 kpTurn 在最后一步仍在调用工具，且还在战斗中，主持人没有机会说明结果
@property (readonly) BOOL hitCombatStepLimit;
/// 把当前地图画成带坐标的图片（data: URL）；没有底图时返回 nil
@property (nonatomic, copy) NSString *(^picture)(NSDictionary *board);
/// 安全边界的说明
@property (copy) NSString *safetyText;
/// 开局后更换资料、额外要求或安全边界，下一轮起生效
- (void)useLibrary:(Library *)library house:(NSString *)house safety:(NSString *)safety;

/// secret：只让 KP 知道；自己仍能看到
- (void)say:(NSString *)seatId channel:(NSString *)channel text:(NSString *)text secret:(BOOL)secret;
- (void)narrate:(NSString *)text vis:(id)vis;
- (void)npc:(NSString *)name text:(NSString *)text vis:(id)vis;
/// 真人 KP 直接使用与 AI KP 相同的动作
- (NSString *)act:(NSString *)name args:(NSDictionary *)args;
/// by：发起者座位；玩家整理物品、移动棋子时为他的座位
- (NSString *)act:(NSString *)name args:(NSDictionary *)args by:(NSString *)by;
/// 安全牌：pause、resume、skip、soften。不记发起者
- (void)safety:(NSString *)kind;
/// 投票的开始和结束，票数在外面算好
- (void)vote:(NSDictionary *)event;
- (NSString *)push:(NSString *)checkId how:(NSString *)how;
/// 线索墙、投票和安全牌不随剧情撤回
- (void)retractFrom:(int)seq;

/// AI KP 推进一轮，直到把行动权交回玩家。返回叙述是否被长度上限截断。
- (BOOL)kpTurn:(NSString *)hint;
/// 让一名 AI 调查员行动
- (void)playerTurn:(NSString *)seatId;
/// 真人 KP 向助理提问，只有 KP 可见
- (void)ask:(NSString *)question;
@end
