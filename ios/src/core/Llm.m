#import "Llm.h"

#define IS(s, x) [(s) isEqual:@x]

OD *ProfileFrom(id p) {
    if (!jtext(p, @"id")) Fail(@"模型接口的格式不正确");
    return Obj(@"id", p[@"id"], @"name", jstr(p, @"name"), @"kind", jtext(p, @"kind") ?: @"openai", @"baseUrl", jstr(p, @"baseUrl"), @"model", jstr(p, @"model"), @"temperature", jnum(p, @"temperature"),
        @"maxTokens", @(jintOr(p, @"maxTokens", 8000)), @"contextTokens", @(jintOr(p, @"contextTokens", 64000)), @"toolMode", jtext(p, @"toolMode") ?: @"native", @"thinking", jtext(p, @"thinking") ?: @"auto",
        @"effort", jtext(p, @"effort") ?: @"auto", @"hasKey", Bool(jbool(p, @"hasKey")), nil);
}
NSString *SecretId(NSDictionary *p) { return [@"llm-" stringByAppendingString:p[@"id"]]; }
NSArray *Presets(void) { return DataJson(@"presets.json"); }

OD *UserMsg(NSString *t) { return Obj(@"role", @"user", @"content", t, nil); }
OD *PictureMsg(NSString *t, NSArray *images) { return With(UserMsg(t), @"images", images, nil); }
/// 拆成类型和 base64，再按各家的写法组装
static NSArray *pictures(NSDictionary *m, OD *(^f)(NSString *mime, NSString *data)) {
    return Each(jstrs(m, @"images"), ^id(NSString *u) {
        NSRange at = [u rangeOfString:@";base64,"];
        return at.location != NSNotFound && at.location > 5 && [u hasPrefix:@"data:image/"] ? f([u substringWithRange:NSMakeRange(5, at.location - 5)], [u substringFromIndex:NSMaxRange(at)]) : nil;
    });
}
OD *AssistantMsg(NSString *t) { return Obj(@"role", @"assistant", @"content", t, nil); }
OD *ChatRequest(NSString *system, NSArray *messages, NSArray *tools) { return Obj(@"system", system, @"messages", messages, @"tools", tools ?: @[], nil); }

// ---------- 思考开关与强度 ----------

static NSArray *efforts(void) { return @[@"auto", @"low", @"medium", @"high", @"max"]; }
NSString *EffortLabel(NSString *e) { return @{ @"auto": @"默认", @"low": @"低", @"medium": @"中", @"high": @"高", @"max": @"最高" }[e] ?: @""; }

/// 主版本 × 100 + 次版本；认不出时返回 -1
static int version(NSString *rx, NSString *model) {
    NSArray *m = [model groups:[@"(?i)" stringByAppendingString:rx]];
    return m ? [m[1] intValue] * 100 + [m[2] intValue] : -1;
}
/// 思考计入最大输出，至少给正文留四分之一
static NSNumber *budget(NSDictionary *p, NSString *e) {
    int want = IS(e, "low") ? 1024 : IS(e, "high") ? 16384 : IS(e, "max") ? 24576 : 4096;
    return @(MAX(1024, MIN(want, jint(p, @"maxTokens") * 3 / 4)));
}
static OD *typed(BOOL on) { return Obj(@"type", on ? @"enabled" : @"disabled", nil); }
static OD *plan(NSDictionary *fields, NSString *note) { return Obj(@"fields", fields, @"note", note, nil); }

static OD *forClaude(NSDictionary *p, NSString *e) {
    NSString *model = p[@"model"], *mode = p[@"thinking"];
    int v = version(@"claude-(?:[a-z]+-)?(\\d{1,2})(?:[-.](\\d{1,2}))?(?!\\d)", model);
    if (v >= 0 && v < 307) return plan([OD new], @"这个模型没有思考功能，这里的设置不会生效。");
    if (IS(mode, "off")) return plan(Obj(@"thinking", typed(NO), nil), nil);
    // 4.6 起改为自适应思考，不再接受思考长度
    if (v >= 0 ? v >= 406 : [model.lowercaseString has:@"claude"])
        return plan(Obj(@"thinking", IS(mode, "on") ? Obj(@"type", @"adaptive", nil) : nil, @"output_config", IS(e, "auto") ? nil : Obj(@"effort", e, nil), nil), nil);
    // 思考长度必须小于最大输出
    return plan(Obj(@"thinking", With(typed(YES), @"budget_tokens", budget(p, e), nil), @"max_tokens", jint(p, @"maxTokens") < 2048 ? @2048 : nil, nil), nil);
}

static OD *forGemini(NSDictionary *p, NSString *e) {
    NSString *model = p[@"model"];
    int v = version(@"gemini-(\\d+)(?:\\.(\\d+))?", model);
    if (v >= 0 && v < 205) return plan([OD new], @"这个模型没有思考功能，这里的设置不会生效。");
    BOOL pro = [model.lowercaseString has:@"pro"], off = IS(p[@"thinking"], "off");
    // 2.5 用思考长度，3 起用档位，两者不能同时发送
    OD *config = v == 205 ? Obj(@"thinkingBudget", off ? (pro ? @128 : @0) : IS(e, "auto") ? @-1 : budget(p, e), nil)
        : Obj(@"thinkingLevel", off ? (pro ? @"low" : @"minimal") : IS(e, "low") || IS(e, "medium") ? e : @"high", nil);
    return plan(Obj(@"thinkingConfig", config, nil), off && pro ? @"这个模型不能完全关闭思考，会用最低强度。" : v != 205 && IS(e, "max") ? @"没有“最高”这一档，会按“高”发送。" : nil);
}

static OD *forOpenAi(NSDictionary *p, NSString *e) {
    NSURL *uri = [NSURL URLWithString:[p[@"baseUrl"] trimmed]];
    NSString *host = uri.host.lowercaseString ?: @"", *model = [p[@"model"] lowercaseString];
    BOOL on = IS(p[@"thinking"], "on"), off = IS(p[@"thinking"], "off"), some = !IS(e, "auto");
    OD *fields = [OD new];
    __block NSString *note = nil;
    NSString *const ALWAYS = @"这个模型始终会思考，无法关闭。", *const SWITCH = @"这个模型只能开关思考，强度不会生效。";
    // 服务商没有的档位取上一档，最高的一档之上则取最高档
    void (^level)(NSArray *) = ^(NSArray *has) {
        if (!some) return;
        NSUInteger want = [efforts() indexOfObject:e];
        NSString *use = First(has, ^BOOL(NSString *h) { return [efforts() indexOfObject:h] >= want; }) ?: has.lastObject;
        fields[@"reasoning_effort"] = use;
        if (![use isEqual:e]) note = F(@"没有“%@”这一档，会按“%@”发送。", EffortLabel(e), EffortLabel(use));
    };
    void (^length)(void) = ^{ if (some) fields[@"thinking_budget"] = budget(p, e); };
    void (^type)(void) = ^{ if (on || off) fields[@"thinking"] = typed(on); };
    void (^enabled)(void) = ^{ if (on || off) fields[@"enable_thinking"] = Bool(on); };
    NSArray *four = @[@"low", @"medium", @"high", @"max"];

    if ([host hasSuffix:@"deepseek.com"]) { type(); level(@[@"low", @"high", @"max"]); }
    else if ([host has:@"dashscope"] || [host hasSuffix:@"aliyuncs.com"]) {
        enabled();
        // 千问 3.8 起改用档位
        if ([model hasPrefix:@"qw"] && MAX(0, version(@"qwen(\\d+)(?:\\.(\\d+))?", model)) < 308) length(); else level(four);
    } else if ([host has:@"moonshot"] || [host has:@"kimi"]) {
        BOOL k3 = [model has:@"k3"], always = k3 || [model has:@"thinking"] || [model has:@"k2.7-code"];
        if (!always) type(); else if (off) note = ALWAYS;
        if (k3) level(@[@"low", @"high", @"max"]); else if (some) note = SWITCH;
    } else if ([host hasSuffix:@"bigmodel.cn"] || [host hasSuffix:@"z.ai"]) {
        int v = MAX(0, version(@"glm-(\\d+)(?:\\.(\\d+))?", model));
        if (off && v >= 503) note = ALWAYS; else type();
        if (v >= 502) level(four); else if (some) note = SWITCH;
    } else if ([host has:@"siliconflow"]) {
        enabled();
        if ([model has:@"deepseek-v4"] || [model has:@"glm-5"]) level(@[@"high", @"max"]); else length();
    } else if ([host hasSuffix:@"volces.com"]) { type(); level(@[@"low", @"medium", @"high"]); }
    else if ([host hasSuffix:@"openrouter.ai"]) fields[@"reasoning"] = off ? Obj(@"effort", @"none", nil) : some ? Obj(@"effort", e, nil) : Obj(@"enabled", @YES, nil);
    else {
        BOOL openai = [host hasSuffix:@"openai.com"];
        fields[@"reasoning_effort"] = off ? @"none" : !some ? @"medium" : IS(e, "max") && openai ? @"xhigh" : e;
        // Ollama 与 LM Studio 的默认端口，两者都支持这种写法
        if (!openai && uri.port.intValue != 11434 && uri.port.intValue != 1234) note = @"按 OpenAI 的通用写法发送，能否生效取决于服务商。";
    }
    return plan(fields, note);
}

OD *ThinkingPlan(NSDictionary *x) {
    OD *p = ProfileFrom(jtext(x, @"id") ? x : With(x, @"id", @"-", nil));
    NSString *effort = IS(p[@"thinking"], "off") ? @"auto" : p[@"effort"], *kind = p[@"kind"];
    if (IS(p[@"thinking"], "auto") && IS(effort, "auto")) return plan([OD new], nil);
    return IS(kind, "anthropic") ? forClaude(p, effort) : IS(kind, "gemini") ? forGemini(p, effort) : forOpenAi(p, effort);
}

// ---------- 组装请求 ----------

static NSString *const BLANK = @"（无内容）";

static OD *parseArgs(NSString *raw, NSString **error) {
    if (raw.blank) return [OD new];
    id v = JsonFrom(raw);
    if ([v isKindOfClass:[OD class]]) return v;
    *error = @"工具参数不是合法的 JSON 对象";
    return [OD new];
}
/// 去掉末尾斜杠；只填了域名时补上版本路径
static NSString *joinBase(NSString *base, NSString *version, NSString *path) {
    NSString *b = [base.trimmed trimEnd:@"/"];
    return F(@"%@%@%@", b, [b matches:@"(?i)https?://[^/]+"] ? [@"/" stringByAppendingString:version] : @"", path);
}
/// 接口要求原样带回的内容，仅对同一接口同一模型有效
static id reuse(NSDictionary *m, NSDictionary *p) {
    id n = jget(m, @"native");
    return [jget(n, @"kind") isEqual:p[@"kind"]] && [jget(n, @"model") isEqual:p[@"model"]] ? n[@"data"] : nil;
}
/// 相邻同角色消息合并：并行工具的结果必须放在同一条 user 消息里
static NSArray *merged(NSArray *items, NSString *key) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSArray *x in items) {
        if ([out.lastObject[@"role"] isEqual:x[0]]) out[out.count - 1] = Obj(@"role", x[0], key, [out.lastObject[key] arrayByAddingObjectsFromArray:x[1]], nil);
        else [out addObject:Obj(@"role", x[0], key, x[1], nil)];
    }
    return out;
}
static void addAll(OD *o, NSDictionary *more) { for (id k in more) o[k] = more[k]; }

static void buildOpenAi(NSDictionary *p, NSString *key, NSDictionary *r, NSString **url, OD *headers, OD *body) {
    NSString *raw = [[p[@"baseUrl"] trimmed] trimEnd:@"/"];
    *url = [raw hasSuffix:@"/chat/completions"] ? raw : joinBase(raw, @"v1", @"/chat/completions");
    NSMutableArray *messages = [NSMutableArray new];
    if ([r[@"system"] length]) [messages addObject:Obj(@"role", @"system", @"content", r[@"system"], nil)];
    for (OD *m in r[@"messages"]) {
        if (IS(m[@"role"], "user")) {
            NSArray *pics = pictures(m, ^(NSString *mime, NSString *data) { return Obj(@"type", @"image_url", @"image_url", Obj(@"url", F(@"data:%@;base64,%@", mime, data), nil), nil); });
            [messages addObject:Obj(@"role", @"user", @"content", pics.count ? (id)[pics arrayByAddingObject:Obj(@"type", @"text", @"text", m[@"content"], nil)] : m[@"content"], nil)];
        }
        else if (IS(m[@"role"], "tool")) [messages addObject:Obj(@"role", @"tool", @"tool_call_id", m[@"callId"], @"content", m[@"content"], nil)];
        else {
            OD *o = Obj(@"role", @"assistant", @"content", m[@"content"], nil);
            NSArray *calls = jarr(m, @"toolCalls");
            if (calls.count) o[@"tool_calls"] = Each(calls, ^id(OD *c) { return Obj(@"id", c[@"id"], @"type", @"function", @"function", Obj(@"name", c[@"name"], @"arguments", JsonString(c[@"args"]), nil), nil); });
            // DeepSeek 等思考模型在工具往返中要求带回 reasoning_content
            id native = reuse(m, p);
            if ([native isKindOfClass:[NSDictionary class]]) addAll(o, native);
            [messages addObject:o];
        }
    }
    body[@"model"] = p[@"model"];
    body[@"messages"] = messages;
    body[@"stream"] = @YES;
    body[[(*url).lowercaseString hasPrefix:@"https://api.openai.com"] ? @"max_completion_tokens" : @"max_tokens"] = p[@"maxTokens"];
    if (jnum(p, @"temperature")) body[@"temperature"] = p[@"temperature"];
    addAll(body, ThinkingPlan(p)[@"fields"]);
    if ([r[@"tools"] count]) body[@"tools"] = Each(r[@"tools"], ^id(OD *t) { return Obj(@"type", @"function", @"function", Obj(@"name", t[@"name"], @"description", t[@"description"], @"parameters", t[@"parameters"], nil), nil); });
    if (key) headers[@"Authorization"] = [@"Bearer " stringByAppendingString:key];
}

static OD *textBlock(NSString *s) { return Obj(@"type", @"text", @"text", s, nil); }

static void buildAnthropic(NSDictionary *p, NSString *key, NSDictionary *r, NSString **url, OD *headers, OD *body) {
    NSMutableArray *items = [NSMutableArray new];
    for (OD *m in r[@"messages"]) {
        NSString *content = m[@"content"];
        if (IS(m[@"role"], "user")) [items addObject:@[@"user", [pictures(m, ^(NSString *mime, NSString *data) { return Obj(@"type", @"image", @"source", Obj(@"type", @"base64", @"media_type", mime, @"data", data, nil), nil); })
            arrayByAddingObject:textBlock(content.length ? content : BLANK)]]];
        else if (IS(m[@"role"], "tool")) [items addObject:@[@"user", @[Obj(@"type", @"tool_result", @"tool_use_id", m[@"callId"], @"content", content, @"is_error", jbool(m, @"isError") ? @YES : nil, nil)]]];
        else {
            NSMutableArray *parts = [NSMutableArray new];
            id native = reuse(m, p);
            if ([native isKindOfClass:[NSArray class]]) [parts addObjectsFromArray:native];
            else {
                if (!content.blank) [parts addObject:textBlock([content replace:@"\\s+\\z" with:@""])];
                for (OD *c in jarr(m, @"toolCalls")) [parts addObject:Obj(@"type", @"tool_use", @"id", c[@"id"], @"name", c[@"name"], @"input", c[@"args"], nil)];
                if (!parts.count) [parts addObject:textBlock(BLANK)];
            }
            [items addObject:@[@"assistant", parts]];
        }
    }
    if (!items.count || !IS(items[0][0], "user")) [items insertObject:@[@"user", @[textBlock(@"（继续）")]] atIndex:0];
    body[@"model"] = p[@"model"];
    body[@"max_tokens"] = p[@"maxTokens"];
    body[@"stream"] = @YES;
    body[@"messages"] = merged(items, @"content");
    if ([r[@"system"] length]) body[@"system"] = r[@"system"];
    OD *think = ThinkingPlan(p)[@"fields"];
    addAll(body, think);
    // Claude 思考时不接受温度
    NSString *type = jstr(jget(think, @"thinking"), @"type");
    if ((!type.length || IS(type, "disabled")) && jnum(p, @"temperature")) body[@"temperature"] = p[@"temperature"];
    if ([r[@"tools"] count]) body[@"tools"] = Each(r[@"tools"], ^id(OD *t) { return Obj(@"name", t[@"name"], @"description", t[@"description"], @"input_schema", t[@"parameters"], nil); });
    *url = joinBase(p[@"baseUrl"], @"v1", @"/messages");
    headers[@"anthropic-version"] = @"2023-06-01";
    if (key) headers[@"x-api-key"] = key;
}

/// Gemini 的参数格式不接受这两个字段
static id schema(id e) {
    if ([e isKindOfClass:[NSArray class]]) return Each(e, ^id(id x) { return schema(x); });
    if (![e isKindOfClass:[NSDictionary class]]) return e;
    OD *o = [OD new];
    for (NSString *k in e) if (!IS(k, "additionalProperties") && !IS(k, "$schema")) o[k] = schema(e[k]);
    return o;
}

static void buildGemini(NSDictionary *p, NSString *key, NSDictionary *r, NSString **url, OD *headers, OD *body) {
    OD *(^text)(NSString *) = ^OD *(NSString *s) { return Obj(@"text", s, nil); };
    NSMutableArray *items = [NSMutableArray new];
    for (OD *m in r[@"messages"]) {
        NSString *content = m[@"content"];
        if (IS(m[@"role"], "user")) [items addObject:@[@"user", [pictures(m, ^(NSString *mime, NSString *data) { return Obj(@"inlineData", Obj(@"mimeType", mime, @"data", data, nil), nil); })
            arrayByAddingObject:text(content.length ? content : BLANK)]]];
        else if (IS(m[@"role"], "tool")) [items addObject:@[@"user", @[Obj(@"functionResponse", Obj(@"name", m[@"name"], @"response", Obj(jbool(m, @"isError") ? @"error" : @"result", content, nil), nil), nil)]]];
        else {
            NSMutableArray *parts = [NSMutableArray new];
            id native = reuse(m, p);
            if ([native isKindOfClass:[NSArray class]]) [parts addObjectsFromArray:native];
            else {
                if (content.length) [parts addObject:text(content)];
                for (OD *c in jarr(m, @"toolCalls")) [parts addObject:Obj(@"functionCall", Obj(@"name", c[@"name"], @"args", c[@"args"], nil), nil)];
                if (!parts.count) [parts addObject:text(BLANK)];
            }
            [items addObject:@[@"model", parts]];
        }
    }
    body[@"contents"] = merged(items, @"parts");
    OD *config = Obj(@"maxOutputTokens", p[@"maxTokens"], @"temperature", jnum(p, @"temperature"), nil);
    addAll(config, ThinkingPlan(p)[@"fields"]);
    body[@"generationConfig"] = config;
    if ([r[@"system"] length]) body[@"systemInstruction"] = Obj(@"parts", @[text(r[@"system"])], nil);
    if ([r[@"tools"] count]) body[@"tools"] = @[Obj(@"functionDeclarations", Each(r[@"tools"], ^id(OD *t) { return Obj(@"name", t[@"name"], @"description", t[@"description"], @"parameters", schema(t[@"parameters"]), nil); }), nil)];
    NSString *model = [p[@"model"] hasPrefix:@"models/"] ? [p[@"model"] substringFromIndex:7] : p[@"model"];
    model = CFBridgingRelease(CFURLCreateStringByAddingPercentEscapes(NULL, (__bridge CFStringRef)model, NULL, CFSTR("!*'();:@&=+$,/?%#[]"), kCFStringEncodingUTF8));
    *url = joinBase(p[@"baseUrl"], @"v1beta", F(@"/models/%@:streamGenerateContent?alt=sse", model));
    if (key) headers[@"x-goog-api-key"] = key;
}

// ---------- 读取流 ----------

static NSArray *sortedKeys(NSDictionary *d) { return [d.allKeys sortedArrayUsingSelector:@selector(compare:)]; }
static id firstOf(id a) { return [a isKindOfClass:[NSArray class]] && [a count] ? a[0] : nil; }
static OD *call(NSString *id, NSString *name, NSDictionary *args, NSString *error) { return Obj(@"id", id, @"name", name, @"args", args, @"error", error, nil); }

@interface StreamReader : NSObject {
@protected
    NSMutableString *_text;
    NSString *_finish;
}
@property (nonatomic, copy) void (^onText)(NSString *);
@property (nonatomic, strong) OD *profile;
- (void)event:(id)e;
- (OD *)finish;
@end
@implementation StreamReader
- (id)init {
    if ((self = [super init])) { _text = [NSMutableString new]; _finish = @""; }
    return self;
}
- (void)say:(NSString *)t {
    if (!t.length) return;
    [_text appendString:t];
    _onText(t);
}
- (void)event:(id)e {}
- (OD *)finish { return nil; }
- (OD *)result:(NSArray *)calls length:(NSArray *)length refusal:(NSArray *)refusal native:(id)data {
    NSString *stop = [length containsObject:_finish] ? @"length" : [refusal containsObject:_finish] ? @"refusal" : calls.count ? @"tool" : @"end";
    return Obj(@"text", [_text copy], @"toolCalls", calls, @"stop", stop, @"native", [data count] ? Obj(@"kind", _profile[@"kind"], @"model", _profile[@"model"], @"data", data, nil) : nil, nil);
}
@end

@interface OpenAiReader : StreamReader
@end
@implementation OpenAiReader {
    NSMutableString *_reasoning;
    NSMutableArray *_details;
    NSMutableDictionary *_calls;
}
- (id)init {
    if ((self = [super init])) { _reasoning = [NSMutableString new]; _details = [NSMutableArray new]; _calls = [NSMutableDictionary new]; }
    return self;
}
/// OpenRouter 的思考明细分段送达，同一段拼回一条，下一轮原样带回
- (void)detail:(OD *)d {
    OD *last = _details.lastObject;
    NSString *type = jstr(d, @"type");
    BOOL same = last && (IS(type, "reasoning.text") || IS(type, "reasoning.summary")) && [jstr(last, @"type") isEqual:type] && (last[@"index"] == d[@"index"] || [last[@"index"] isEqual:d[@"index"]]);
    if (!same) { [_details addObject:d]; return; }
    OD *m = Copy(last);
    for (NSString *k in d) m[k] = IS(k, "text") || IS(k, "summary") ? [jstr(last, k) stringByAppendingString:jstr(d, k)] : d[k];
    _details[_details.count - 1] = m;
}
- (void)event:(id)e {
    id c = firstOf(jget(e, @"choices"));
    if (jtext(c, @"finish_reason")) _finish = c[@"finish_reason"];
    id d = jget(c, @"delta") ?: jget(c, @"message");
    if (!d) return;
    [_reasoning appendString:jstr(d, @"reasoning_content")];
    for (id x in jarr(d, @"reasoning_details")) if ([x isKindOfClass:[OD class]]) [self detail:x];
    [self say:jstr(d, @"content")];
    int i = 0;
    for (id x in jarr(d, @"tool_calls")) {
        NSNumber *at = @(jintOr(x, @"index", i++));
        OD *t = _calls[at] ?: (_calls[at] = Obj(@"id", @"", @"name", @"", @"args", [NSMutableString new], nil));
        id fn = jget(x, @"function"), args = jget(fn, @"arguments");
        if (jtext(x, @"id")) t[@"id"] = x[@"id"];
        if (jtext(fn, @"name")) t[@"name"] = fn[@"name"];
        if (args) [t[@"args"] appendString:[args isKindOfClass:[NSString class]] ? args : JsonString(args)];
    }
}
- (OD *)finish {
    NSArray *calls = Each(sortedKeys(_calls), ^id(NSNumber *i) {
        OD *t = _calls[i];
        NSString *error = nil;
        OD *args = parseArgs(t[@"args"], &error);
        return call([t[@"id"] length] ? t[@"id"] : F(@"call_%@", i), t[@"name"], args, error);
    });
    return [self result:calls length:@[@"length"] refusal:@[@"content_filter"] native:Obj(@"reasoning_content", _reasoning.length ? _reasoning : nil, @"reasoning_details", _details.count ? _details : nil, nil)];
}
@end

@interface AnthropicReader : StreamReader
@end
@implementation AnthropicReader {
    NSMutableDictionary *_blocks;
}
- (id)init {
    if ((self = [super init])) _blocks = [NSMutableDictionary new];
    return self;
}
- (void)event:(id)e {
    NSNumber *index = @(jint(e, @"index"));
    NSString *type = jstr(e, @"type");
    if (IS(type, "content_block_start")) {
        OD *b = jmap(e, @"content_block");
        _blocks[index] = Obj(@"start", b, @"text", [jstr(b, @"text") mutableCopy], @"thinking", [jstr(b, @"thinking") mutableCopy], @"input", [NSMutableString new], nil);
        if (IS(jstr(b, @"type"), "text")) [self say:jstr(b, @"text")];
    } else if (IS(type, "content_block_delta")) {
        OD *b = _blocks[index];
        id d = jget(e, @"delta");
        NSString *kind = jstr(d, @"type");
        if (!b) return;
        if (IS(kind, "text_delta")) { [b[@"text"] appendString:jstr(d, @"text")]; [self say:jstr(d, @"text")]; }
        else if (IS(kind, "input_json_delta")) [b[@"input"] appendString:jstr(d, @"partial_json")];
        else if (IS(kind, "thinking_delta")) [b[@"thinking"] appendString:jstr(d, @"thinking")];
        else if (IS(kind, "signature_delta")) b[@"signature"] = jstr(d, @"signature");
    } else if (IS(type, "message_delta") && jtext(jget(e, @"delta"), @"stop_reason")) _finish = e[@"delta"][@"stop_reason"];
}
- (OD *)finish {
    NSMutableArray *calls = [NSMutableArray new], *data = [NSMutableArray new];
    for (NSNumber *i in sortedKeys(_blocks)) {
        OD *b = _blocks[i], *o = Copy(b[@"start"]);
        NSString *type = jstr(o, @"type");
        if (IS(type, "tool_use")) {
            NSString *error = nil;
            OD *args = [b[@"input"] length] ? parseArgs(b[@"input"], &error) : jmap(o, @"input");
            o[@"input"] = args;
            [calls addObject:call(jstr(o, @"id"), jstr(o, @"name"), args, error)];
        } else if (IS(type, "text")) {
            // 空文本块带回去会被接口拒绝
            if (![b[@"text"] length]) continue;
            o[@"text"] = b[@"text"];
        } else if (IS(type, "thinking")) {
            o[@"thinking"] = b[@"thinking"];
            if (b[@"signature"]) o[@"signature"] = b[@"signature"];
        }
        [data addObject:o];
    }
    return [self result:calls length:@[@"max_tokens", @"model_context_window_exceeded"] refusal:@[@"refusal"] native:data];
}
@end

@interface GeminiReader : StreamReader
@end
@implementation GeminiReader {
    NSMutableArray *_parts, *_calls;
}
- (id)init {
    if ((self = [super init])) { _parts = [NSMutableArray new]; _calls = [NSMutableArray new]; }
    return self;
}
- (void)event:(id)e {
    if (jtext(jget(e, @"promptFeedback"), @"blockReason")) _finish = @"SAFETY";
    id c = firstOf(jget(e, @"candidates"));
    if (jtext(c, @"finishReason")) _finish = c[@"finishReason"];
    for (id x in jarr(jget(c, @"content"), @"parts")) {
        [_parts addObject:x];
        id f = jget(x, @"functionCall");
        if (f) [_calls addObject:call(jtext(f, @"id") ?: F(@"call_%d", (int)_calls.count), jstr(f, @"name"), jmap(f, @"args"), nil)];
        else if (!jbool(x, @"thought")) [self say:jstr(x, @"text")];
    }
}
- (OD *)finish {
    return [self result:_calls length:@[@"MAX_TOKENS"] refusal:@[@"SAFETY", @"RECITATION", @"BLOCKLIST", @"PROHIBITED_CONTENT", @"SPII"] native:_parts];
}
@end

/// 增量解析 SSE，只关心 data 字段。分块可能断在任何位置，按字节处理以免切断汉字。
@interface SseParser : NSObject
@property (nonatomic, copy) void (^onData)(NSString *);
@end
@implementation SseParser {
    NSMutableData *_line;
    NSMutableArray *_data;
    BOOL _afterCr;
}
- (id)init {
    if ((self = [super init])) { _line = [NSMutableData new]; _data = [NSMutableArray new]; }
    return self;
}
- (void)endLine {
    NSString *s = [[NSString alloc] initWithData:_line encoding:NSUTF8StringEncoding] ?: @":";
    _line.length = 0;
    if (!s.length) {
        if (_data.count) _onData(Join(_data, @"\n"));
        [_data removeAllObjects];
    } else if ([s hasPrefix:@"data:"]) [_data addObject:[s substringFromIndex:[s hasPrefix:@"data: "] ? 6 : 5]];
}
- (void)push:(NSData *)d {
    const char *b = d.bytes, *end = b + d.length;
    while (b < end) {
        // \r\n 算一次换行，即使两个字符分在两块里
        if (*b == '\n' && _afterCr) { _afterCr = NO; b++; continue; }
        const char *from = b;
        while (b < end && *b != '\r' && *b != '\n') b++;
        if (b > from) { [_line appendBytes:from length:b - from]; _afterCr = NO; }
        if (b == end) break;
        _afterCr = *b++ == '\r';
        [self endLine];
    }
}
- (void)end {
    if (_line.length) [self endLine];
    [self endLine];
}
@end

// ---------- 不支持原生工具的模型 ----------
// 把工具写进提示词，调用用 ```tool 代码块表达。

static NSString *const OPEN = @"```tool";

static NSDictionary *convert(NSDictionary *r) {
    NSString *list = Join(Each(r[@"tools"], ^id(OD *t) { return F(@"- %@：%@\n  参数：%@", t[@"name"], t[@"description"], JsonString(t[@"parameters"])); }), @"\n");
    NSString *system = F(@"%@\n\n# 工具\n需要使用工具时，在回复末尾为每次调用单独输出一个代码块，格式如下：\n%@\n{\"name\": \"工具名\", \"arguments\": {}}\n```\n输出后立即停止，等待系统返回结果。不要编造工具结果。\n可用工具：\n%@", r[@"system"], OPEN, list);
    return ChatRequest(system, Each(r[@"messages"], ^id(OD *m) {
        if (IS(m[@"role"], "tool")) return UserMsg(F(@"[工具结果 %@]%@\n%@", m[@"name"], jbool(m, @"isError") ? @"（出错）" : @"", m[@"content"]));
        NSArray *calls = jarr(m, @"toolCalls");
        if (!calls.count) return m;
        NSMutableArray *a = [NSMutableArray new];
        if ([m[@"content"] length]) [a addObject:m[@"content"]];
        for (OD *c in calls) [a addObject:F(@"%@\n%@\n```", OPEN, JsonString(Obj(@"name", c[@"name"], @"arguments", c[@"args"], nil)))];
        return AssistantMsg(Join(a, @"\n"));
    }), nil);
}

static OD *extract(OD *r) {
    NSMutableArray *calls = [NSMutableArray new];
    NSString *rest = [r[@"text"] replace:@"```tool[ \\t\\r]*\\n([\\s\\S]*?)(?:```|\\z)" by:^NSString *(NSArray *g) {
        NSString *error = nil;
        OD *v = parseArgs(g[1], &error);
        NSString *name = jstr(v, @"name");
        id args = jget(v, @"arguments");
        BOOL bad = error || !name.length || (args && ![args isKindOfClass:[OD class]]);
        [calls addObject:call(F(@"json_%d", (int)calls.count), name.length ? name : @"unknown", bad || !args ? [OD new] : args, bad ? error ?: @"工具调用格式应为 {\"name\": \"...\", \"arguments\": {...}}" : nil)];
        return @"";
    }].trimmed;
    return With(r, @"text", rest, @"toolCalls", calls, @"stop", calls.count && IS(r[@"stop"], "end") ? @"tool" : r[@"stop"], nil);
}

/// 流式显示时隐藏工具代码块；可能是块开头的半截文本先扣住
@interface ToolFilter : NSObject
@property (nonatomic, copy) void (^output)(NSString *);
@end
@implementation ToolFilter {
    NSString *_buf;
    BOOL _inside;
}
- (void)emit:(NSString *)s { if (s.length) _output(s); }
- (void)push:(NSString *)t {
    _buf = [_buf ?: @"" stringByAppendingString:t];
    for (;;) {
        if (_inside) {
            NSRange r = [_buf rangeOfString:@"```"];
            if (r.location == NSNotFound) {
                if (_buf.length > 2) _buf = [_buf substringFromIndex:_buf.length - 2];
                return;
            }
            _buf = [_buf substringFromIndex:NSMaxRange(r)];
            _inside = NO;
        }
        NSRange r = [_buf rangeOfString:OPEN];
        if (r.location != NSNotFound) {
            [self emit:[_buf substringToIndex:r.location]];
            _buf = [_buf substringFromIndex:NSMaxRange(r)];
            _inside = YES;
            continue;
        }
        NSUInteger keep = MIN(OPEN.length - 1, _buf.length);
        while (keep && ![OPEN hasPrefix:[_buf substringFromIndex:_buf.length - keep]]) keep--;
        [self emit:[_buf substringToIndex:_buf.length - keep]];
        _buf = [_buf substringFromIndex:_buf.length - keep];
        return;
    }
}
- (void)end {
    if (!_inside) [self emit:_buf];
    _buf = @"";
}
@end

// ---------- 错误 ----------

static NSString *mask(NSString *s) { return [s replace:@"\\b(sk|key|AIza)[-\\w]{12,}" by:^NSString *(NSArray *g) { return [g[1] stringByAppendingString:@"***"]; }]; }
static NSString *errorText(NSString *raw) {
    id d = JsonFrom(raw);
    if ([d isKindOfClass:[NSArray class]]) d = firstOf(d);
    id e = jget(d, @"error") ?: d;
    NSString *m = [e isKindOfClass:[NSString class]] ? e : jstr(e, @"message");
    if (m.length) return Cut(mask(m), 400);
    return [raw finds:@"(?i)<html|<!doctype"] ? @"返回了网页而不是接口数据，请检查接口地址" : Cut(mask(raw), 200);
}
static void httpError(int s, NSString *raw, BOOL tuned) {
    NSString *detail = errorText(raw), *tail = detail.length ? [@"：" stringByAppendingString:detail] : @"";
    if (s < 400) LlmFail(@"notFound", @"接口地址发生了跳转（%d），请填写最终地址", s);
    if (s == 401 || s == 403) LlmFail(@"auth", @"密钥无效或没有权限（%d）%@", s, tail);
    if (s == 402) LlmFail(@"auth", @"账户余额不足（402）%@", tail);
    if (s == 404) LlmFail(@"notFound", @"接口地址或模型名不存在（404）%@", tail);
    if (s == 429) LlmFail(@"rate", @"请求过于频繁或额度已用完（429）%@", tail);
    if (s >= 500) LlmFail(@"server", @"模型服务暂时不可用（%d）%@", s, tail);
    LlmFail(@"request", @"接口拒绝了请求（%d）%@%@", s, tail, tuned ? @"\n这个接口设置了思考开关或强度，模型可能不支持，可以改回“跟随模型”和“默认”再试。" : @"");
}

// ---------- 对话 ----------

static NSString *utf8(NSData *d) { return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding]; }

static OD *once(NSDictionary *p, NSString *key, NSDictionary *request, Job *job, void (^onText)(NSString *)) {
    BOOL jsonMode = IS(p[@"toolMode"], "json") && [request[@"tools"] count];
    NSString *kind = p[@"kind"], *url = nil;
    ToolFilter *filter = jsonMode ? [ToolFilter new] : nil;
    filter.output = onText;
    StreamReader *reader = IS(kind, "anthropic") ? [AnthropicReader new] : IS(kind, "gemini") ? [GeminiReader new] : [OpenAiReader new];
    reader.profile = Copy(p);
    reader.onText = ^(NSString *t) { if (filter) [filter push:t]; else onText(t); };
    NSMutableData *raw = [NSMutableData new];
    __block int events = 0, status = 0;
    __block NSArray *failure = nil;
    SseParser *sse = [SseParser new];
    sse.onData = ^(NSString *data) {
        if (failure || IS(data, "[DONE]")) return;
        id d = JsonFrom(data);
        if (!d) { failure = @[@"protocol", @"模型接口返回了无法解析的数据"]; return; }
        events++;
        id error = jget(d, @"error");
        if (error || IS(jstr(d, @"type"), "error")) {
            NSString *type = jtext(error, @"type") ?: jtext(error, @"status") ?: [jget(error, @"code") description] ?: @"";
            NSString *why = [type finds:@"(?i)overload|unavailable|server|internal|api_error|\\A5[0-9][0-9]"] ? @"server" : [type finds:@"(?i)rate|exhausted|429"] ? @"rate" : @"request";
            failure = @[why, F(@"模型接口中途报错：%@", errorText(data))];
        } else [reader event:d];
    };
    OD *headers = [OD new], *body = [OD new];
    NSDictionary *r = jsonMode ? convert(request) : request;
    if (IS(kind, "anthropic")) buildAnthropic(p, key, r, &url, headers, body);
    else if (IS(kind, "gemini")) buildGemini(p, key, r, &url, headers, body);
    else buildOpenAi(p, key, r, &url, headers, body);
    HttpSend(url, headers, JsonData(body), job, ^(int code, NSData *d) {
        status = code;
        if (raw.length < 20000) [raw appendData:d];
        if (code < 300) [sse push:d];
    });
    if (status >= 300) httpError(status, utf8(raw), !IS(p[@"thinking"], "auto") || !IS(p[@"effort"], "auto"));
    [sse end];
    if (failure) LlmFail(failure[0], @"%@", failure[1]);
    if (!events) LlmFail(@"protocol", @"接口没有返回流式数据%@", raw.length ? [@"：" stringByAppendingString:errorText(utf8(raw))] : @"");
    [filter end];
    OD *result = [reader finish];
    return jsonMode ? extract(result) : result;
}

OD *LlmChat(NSDictionary *profile, NSString *key, NSDictionary *request, Job *job, void (^onText)(NSString *)) {
    for (int attempt = 0;; attempt++) {
        __block BOOL emitted = NO;
        @try {
            return once(profile, key, request, job, ^(NSString *t) {
                emitted = YES;
                if (onText) onText(t);
            });
        } @catch (LlmError *e) {
            // 已经显示过文字就不能重来，否则会重复
            if (emitted || attempt >= 2 || ![@[@"rate", @"server", @"network"] containsObject:e.kind]) @throw;
        }
        for (int i = 0; i < 6 << attempt; i++) { CheckStop(job); usleep(250000); }
    }
}

NSArray *LlmModels(NSDictionary *p, NSString *key, Job *job) {
    NSString *kind = p[@"kind"], *base = [[p[@"baseUrl"] trimmed] trimEnd:@"/"];
    BOOL gemini = IS(kind, "gemini"), claude = IS(kind, "anthropic");
    OD *headers = [OD new];
    if (claude) headers[@"anthropic-version"] = @"2023-06-01";
    if (key) headers[claude ? @"x-api-key" : gemini ? @"x-goog-api-key" : @"Authorization"] = claude || gemini ? key : [@"Bearer " stringByAppendingString:key];
    if ([base hasSuffix:@"/chat/completions"]) base = [base substringToIndex:base.length - 17];
    NSMutableData *raw = [NSMutableData new];
    __block int status = 0;
    HttpSend(joinBase(base, gemini ? @"v1beta" : @"v1", gemini ? @"/models?pageSize=200" : claude ? @"/models?limit=100" : @"/models"), headers, nil, job, ^(int code, NSData *d) {
        status = code;
        [raw appendData:d];
    });
    if (status >= 300) httpError(status, utf8(raw), NO);
    id list = jget(JsonParse(raw), gemini ? @"models" : @"data");
    if (![list isKindOfClass:[NSArray class]]) LlmFail(@"protocol", @"这个接口没有提供模型列表，请手动填写模型名");
    return [Each(list, ^id(id m) {
        if (!gemini) return jtext(m, @"id");
        if (jget(m, @"supportedGenerationMethods") && ![jarr(m, @"supportedGenerationMethods") containsObject:@"generateContent"]) return nil;
        NSString *n = jtext(m, @"name");
        return [n hasPrefix:@"models/"] ? [n substringFromIndex:7] : n;
    }) sortedArrayUsingSelector:@selector(compare:)];
}

OD *LlmTest(NSDictionary *p, NSString *key, Job *job) {
    id schema = JsonFrom(@"{\"type\":\"object\",\"properties\":{\"expr\":{\"type\":\"string\",\"description\":\"如 1D6\"}},\"required\":[\"expr\"]}");
    OD *r = once(p, key, ChatRequest(@"你在接受连接测试。", @[UserMsg(@"请调用 roll_dice 工具掷一次 1D6。")], @[Obj(@"name", @"roll_dice", @"description", @"掷骰子", @"parameters", schema, nil)]), job, ^(NSString *t) {});
    return Obj(@"tools", Bool(First(r[@"toolCalls"], ^BOOL(OD *c) { return IS(c[@"name"], "roll_dice") && !c[@"error"]; }) != nil), @"text", r[@"text"], nil);
}
