// 分层组装送给模型的内容，并按上下文长度裁剪。文字须与另外两端保持一致。
#import "Events.h"
#import "RuleBook.h"

typedef struct { int context, output; } Limits;

NSString *CharacterSheet(NSDictionary *c);
/// 武器的命中与伤害。技能名写得不认识时原样显示。
NSString *WeaponLine(NSDictionary *c, NSDictionary *w);
NSString *LifeName(NSString *life);
NSString *SanityName(NSString *sanity);
NSArray *StatusFlags(NSDictionary *s);
NSString *StatusLine(NSDictionary *seat, NSDictionary *s);
/// 把事件写成一行文字；没有叙事意义的返回空串
NSString *EventText(NSDictionary *e, NSArray *seats);
NSArray *Unsummarized(GameState *s);

int HistoryBudget(GameState *s, Library *lib, NSString *house, Limits limits, NSString *system);
OD *KpPrompt(GameState *s, Library *lib, NSString *house, Limits limits, NSString *hint, NSString *system);
/// AI 队友只能看到自己座位可见的内容。入参是完整日志，过滤在这里统一完成。
OD *PlayerPrompt(NSArray *seats, NSArray *log, NSString *seatId, Limits limits, NSString *system);
/// 真人 KP 的助理：可以看到模组，但只给建议
OD *AssistantPrompt(GameState *s, Library *lib, NSString *house, Limits limits, NSString *question, NSString *system);
OD *SummaryPrompt(GameState *s, NSArray *events, NSString *system);
