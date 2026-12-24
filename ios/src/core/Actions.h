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
@property (nonatomic, copy) Rng rng;
@property (nonatomic, weak) id<Gates> gates;
@property (nonatomic, copy) NSString *(^lookupModule)(NSString *), *(^lookupLore)(NSString *), *(^lookupRules)(NSString *);
@property (nonatomic, copy) NSString *system;
/// 规则书给出的默认检定方式，只用于通用规则
@property (nonatomic, strong) NSDictionary *check;
@end

/// @param rules 本局选用了规则书，另给查阅工具
NSArray *ToolsFor(NSString *system, BOOL rules);
OD *FindSeat(GameState *s, NSString *name);
NSString *CheckDescribe(NSDictionary *r);
/// 孤注一掷：重掷一次已失败的检定
NSString *PushCheck(ActionContext *ctx, NSString *checkId);
/// 执行一个动作，返回给 AI 看的结果。参数或规则不允许时抛出 CocError。
NSString *RunAction(ActionContext *ctx, NSString *name, NSDictionary *args);
