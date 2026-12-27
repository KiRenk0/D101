// AI KP 与真人 KP 共用的动作。所有骰子和数值变化都在这里发生。
// 这里的函数会等待玩家操作，必须在后台线程调用。
#import "Events.h"

/// 真人玩家参与掷骰的时机。AI 座位不会触发。
@protocol Gates <NSObject>
- (void)confirmRoll:(NSDictionary *)seat what:(NSString *)what;
/// 失败后是否花费幸运改为成功
- (BOOL)offerLuck:(NSDictionary *)seat result:(NSDictionary *)result cost:(int)cost;
@end

@interface ActionContext : NSObject
@property (nonatomic, copy) GameState *(^state)(void);
/// 可见范围取事件自带的 vis
@property (nonatomic, copy) void (^emit)(NSArray *events);
/// 把读状态和写事件连在一起做，期间别的写入要等待；可以嵌套
@property (nonatomic, copy) void (^locked)(void (^work)(void));
@property (nonatomic, copy) Rng rng;
@property (nonatomic, weak) id<Gates> gates;
@property (nonatomic, copy) NSString *(^lookupModule)(NSString *), *(^lookupLore)(NSString *), *(^lookupRules)(NSString *);
@property (nonatomic, copy) NSString *system;
/// 带着问题看一次底图；没有底图可看时为 nil
@property (nonatomic, copy) NSString *(^lookMap)(NSString *);
/// 本局放到桌上的随机表与牌堆
@property (nonatomic, strong) NSArray *tables;
/// 发起者座位，默认是 KP
@property (nonatomic, copy) NSString *by;
/// 由模型发起。COC7 攻击前要求敌人已登记生命
@property (nonatomic) BOOL fromModel;
/// 规则书给出的默认检定方式，只用于通用规则
@property (nonatomic, strong) NSDictionary *check;
@end

/// @param rules 本局选用了规则书，另给查阅工具
/// @param look 当前地图有底图可看  @param tables 桌上有随机表
NSArray *ToolsFor(NSString *system, BOOL rules, BOOL look, BOOL tables);
OD *FindSeat(GameState *s, NSString *name);
NSString *CheckDescribe(NSDictionary *r);
/// 孤注一掷：重掷一次已失败的检定
NSString *PushCheck(ActionContext *ctx, NSString *checkId);
/// 执行一个动作，返回给 AI 看的结果。参数或规则不允许时抛出 CocError。
NSString *RunAction(ActionContext *ctx, NSString *name, NSDictionary *args);
