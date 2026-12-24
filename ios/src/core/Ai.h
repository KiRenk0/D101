// AI 车卡、整理角色卡文本与规则要点、给长模组建索引。提示词须与另外两端保持一致。
// 全部会等待网络，必须在后台线程调用。
#import "Llm.h"

typedef OD *(^Ask)(NSDictionary *request);

/// options：concept、era、system、level（0 为默认）、rules（通用规则所依据的规则书）、
/// keep（酒馆卡补数值时保留原有的名字、头像和背景）。返回 {character, notes}
OD *AiCreateCard(Ask ask, NSDictionary *options, Rng rng, void (^onStep)(NSString *));
/// 返回草稿
OD *AiExtractCard(Ask ask, NSString *raw, NSString *source);
/// 返回 {character, warnings, needsAi}
OD *AiExtractRpgCard(Ask ask, NSString *system, NSString *raw, NSString *source);
OD *AiReadRules(Ask ask, NSDictionary *book);
/// 分批阅读模组，合并出场景 / NPC / 线索索引
OD *AiIndexModule(Ask ask, NSArray *chunks, void (^onProgress)(int done, int total));
