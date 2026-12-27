// 大模型接口：OpenAI 兼容、Anthropic、Gemini
#import "Http.h"

OD *ProfileFrom(id json);
NSString *SecretId(NSDictionary *profile);
NSArray *Presets(void);
/// {fields, note}
OD *ThinkingPlan(NSDictionary *profile);
NSString *EffortLabel(NSString *effort);

// 消息：{role: user|assistant|tool, content, toolCalls, native, callId, name, isError}
OD *UserMsg(NSString *text);
/// images：data: URL，写法不对的忽略
OD *PictureMsg(NSString *text, NSArray *images);
OD *AssistantMsg(NSString *text);
/// {system, messages, tools}
OD *ChatRequest(NSString *system, NSArray *messages, NSArray *tools);

/// 返回 {text, toolCalls: [{id, name, args, error}], stop: end|tool|length|refusal, native}
/// key 为空表示不发送鉴权头
OD *LlmChat(NSDictionary *profile, NSString *key, NSDictionary *request, Job *job, void (^onText)(NSString *t));
NSArray *LlmModels(NSDictionary *profile, NSString *key, Job *job);
/// {tools, text}
OD *LlmTest(NSDictionary *profile, NSString *key, Job *job);
