// 设置与模型接口
#import "Kit.h"
#import "AutoBackup.h"
#import "Coc.h"
#import "Llm.h"
#import "Update.h"

#define IS(s, x) [(s) isEqual:@x]

@interface Profile : Page
@end
@implementation Profile {
    OD *_start, *_p;
    NSString *_secret, *_temperature, *_result;
    NSArray *_models;
    BOOL _isNew, _saved, _advanced;
}
- (id)initWithProfile:(NSDictionary *)p {
    if (!(self = [super initWithTitle:p ? @"编辑接口" : @"添加接口"])) return nil;
    _isNew = !p;
    _start = p ? Copy(p) : ProfileFrom(Obj(@"id", NewId(), nil));
    _p = Copy(_start);
    _secret = _result = @"";
    _temperature = jnum(p, @"temperature") ? [p[@"temperature"] stringValue] : @"";
    __weak Profile *me = self;
    self.leaving = ^NSString *{ return [me dirty] ? @"放弃未保存的修改？" : nil; };
    self.navigationItem.rightBarButtonItem = BarButton(@"存储", YES, ^{ [me save]; });
    return self;
}
- (BOOL)dirty { return !_saved && (![With(_p, @"hasKey", _start[@"hasKey"], nil) isEqual:_start] || _secret.length); }
/// 新建后放弃时，不留下孤立的密钥
- (void)closed { if (_isNew && !_saved) SecretDelete(SecretId(_p)); }
/// 测试前要先把密钥存进钥匙串，请求时由底层取用
- (OD *)ready {
    [self.view endEditing:YES];
    NSString *url = AddressText(jstr(_p, @"baseUrl")), *k = _secret.trimmed;
    if (![url matches:@"(?i)https?://[^/\\s]+.*"]) Fail(@"接口地址须以 http:// 或 https:// 开头");
    _p[@"baseUrl"] = url;
    _p[@"model"] = jstr(_p, @"model").trimmed;
    if (k.length) {
        SecretSet(SecretId(_p), k);
        _p[@"hasKey"] = @YES;
        _secret = @"";
        // 已有的接口立即记下，避免取消后密钥与标记不一致
        if (!_isNew) [DB saveProfile:With(_start, @"hasKey", @YES, nil)];
    }
    return Copy(_p);
}
- (void)save {
    OD *r = [self ready];
    if (![r[@"model"] length]) Fail(@"请填写模型名");
    NSString *name = [r[@"name"] trimmed];
    [DB saveProfile:With(r, @"name", name.length ? name : r[@"model"], nil)];
    _saved = YES;
    Say(@"接口已保存");
    [self.navigationController popViewControllerAnimated:YES];
}
- (void)build {
    __weak Profile *me = self;
    OD *p = _p;
    OnText (^set)(NSString *) = ^OnText (NSString *k) { return ^(NSString *s) { p[k] = s; }; };
    NSArray *presets = Presets();
    OD *now = First(presets, ^BOOL(OD *x) { return [x[@"baseUrl"] isEqual:p[@"baseUrl"]]; });
    [self head:nil];
    [self pick:@"服务商" options:[@[@[@"", @"自定义"]] arrayByAddingObjectsFromArray:Each(presets, ^id(OD *x) { return @[x[@"label"], x[@"label"]]; })] value:jstr(now, @"label") change:^(NSString *v) {
        OD *x = First(presets, ^BOOL(OD *y) { return [y[@"label"] isEqual:v]; });
        if (!x) return;
        if (![p[@"name"] length] || First(presets, ^BOOL(OD *y) { return [y[@"label"] isEqual:p[@"name"]]; })) p[@"name"] = x[@"label"];
        p[@"baseUrl"] = x[@"baseUrl"];
        p[@"kind"] = jtext(x, @"kind") ?: @"openai";
    }];
    [self field:@"名称" value:p[@"name"] hint:@"自己认得就行" max:60 change:set(@"name")];
    [self pick:@"接口类型" options:@[@[@"openai", @"OpenAI 兼容"], @[@"anthropic", @"Anthropic"], @[@"gemini", @"Gemini"]] value:p[@"kind"] change:set(@"kind")];
    [self field:@"地址" value:p[@"baseUrl"] hint:@"https://…/v1" max:500 change:set(@"baseUrl")];
    [self secret:@"密钥" hint:_secret.length ? @"已填写，保存后生效" : jbool(p, @"hasKey") ? @"已保存，留空不修改" : @"粘贴 API 密钥" change:^(NSString *s) { _secret = s; }];
    [self foot:@"密钥存在系统钥匙串里，只留在这台手机上，不会随存档导出。局域网里的本机模型可以留空。"];

    [self head:@"模型"];
    [self field:@"模型" value:p[@"model"] hint:@"模型名" max:200 change:set(@"model")];
    if (_models.count) [self pick:@"从列表选择" options:Each(_models, ^id(NSString *m) { return @[m, m]; }) value:p[@"model"] change:set(@"model")];
    [self buttons:@[@[@"获取模型列表", @0, ^{
        OD *r = [me ready];
        __block NSArray *all;
        Work(@"获取中…", YES, ^(Job *j) { all = LlmModels(r, SecretGet(SecretId(r)), j); }, ^{ [me found:all]; });
    }], @[@"测试连接", @0, ^{
        OD *r = [me ready];
        if (![r[@"model"] length]) Fail(@"请先填写模型名");
        __block OD *t;
        Work(@"测试中…", YES, ^(Job *j) { t = LlmTest(r, SecretGet(SecretId(r)), j); }, ^{
            [me show:jbool(t, @"tools") ? @"连接成功，模型会使用工具，可以主持游戏。" : [@"连接成功，但模型没有按要求使用工具。" stringByAppendingString:IS(r[@"toolMode"], "native") ? @"建议在高级选项里改成“文字指令”后再测一次。" : @"它可能不适合当 KP，可以换一个更强的模型。"]];
        });
    }]]];
    [self foot:_result];

    [self head:@"思考"];
    [self segments:@[@[@"auto", @"跟随模型"], @[@"on", @"开启"], @[@"off", @"关闭"]] value:p[@"thinking"] change:set(@"thinking")];
    if (!IS(p[@"thinking"], "off")) [self pick:@"思考强度" options:Each(@[@"auto", @"low", @"medium", @"high", @"max"], ^id(NSString *e) { return @[e, EffortLabel(e)]; }) value:p[@"effort"] change:set(@"effort")];
    NSString *note = jtext(ThinkingPlan(p), @"note");
    [self foot:@"开启后推理更稳，但更慢，也更费 token。"];
    [self foot:note];

    [self head:nil];
    if (!_advanced) { [self button:@"显示高级选项" style:0 tap:^{ [me showAdvanced]; }]; return; }
    [self number:@"上下文长度（token）" value:jint(p, @"contextTokens") min:4000 max:2000000 change:^(int n) { p[@"contextTokens"] = @(n); }];
    [self number:@"最大输出（token）" value:jint(p, @"maxTokens") min:500 max:200000 change:^(int n) { p[@"maxTokens"] = @(n); }];
    [self field:@"温度" value:_temperature hint:@"留空用默认值" max:5 change:^(NSString *s) {
        _temperature = s;
        double t = s.doubleValue;
        if ([s.trimmed matches:@"[0-9]*\\.?[0-9]+"] && t <= 2) p[@"temperature"] = @(t); else [p removeObjectForKey:@"temperature"];
    }];
    [self foot:@"上下文长度按模型实际支持的填，越大记得越多，费用也越高。思考型模型的思考也计入最大输出，不宜太小。部分新模型不接受温度参数。"];
    [self head:@"工具调用方式"];
    [self segments:@[@[@"native", @"接口原生"], @[@"json", @"文字指令"]] value:p[@"toolMode"] change:set(@"toolMode")];
    [self foot:@"测试提示模型不会用工具时，改成文字指令。"];
}
- (void)found:(NSArray *)all { _models = all; [self show:F(@"找到 %d 个模型，请点“从列表选择”。", (int)all.count)]; }
- (void)show:(NSString *)s { _result = s; [self refresh]; }
- (void)showAdvanced { _advanced = YES; [self refresh]; }
@end

@interface Recover : Page
@end
@implementation Recover {
    NSString *_day;
    BOOL _changed;
}
- (void)build {
    __weak Recover *me = self;
    NSArray *all = AutoBackups(BackupDir());
    if (!all.count) { [self empty:@"还没有自动备份。有角色卡或存档后，每天第一次打开软件时会保存一份。"]; return; }
    if (!_day) _day = all[0][@"day"];
    [self head:nil];
    [self pick:@"用哪一天的备份" options:Each(all, ^id(OD *x) {
        long long n = [x[@"size"] longLongValue];
        return @[x[@"day"], F(@"%@　%@", DayLabel(x[@"day"]), n < 1048576 ? F(@"%lld KB", MAX(1, n / 1024)) : F(@"%.1f MB", n / 1048576.0))];
    }) value:_day change:^(NSString *v) { _day = v; }];
    [self toggle:@"另存旧版本" sub:@"现在还在、但内容变过的，也另存一份备份里的样子。" on:_changed change:^(BOOL on) { _changed = on; }];
    [self foot:@"把备份里有、现在没有的角色卡、资料、存档和接口加回来。现有内容不会被覆盖。"];
    [self button:@"恢复" style:1 tap:^{ [me go:First(all, ^BOOL(OD *x) { return [x[@"day"] isEqual:_day]; })[@"path"]]; }];
}
- (void)go:(NSString *)path {
    BOOL changed = _changed;
    __block OD *r;
    Work(@"正在恢复…", NO, ^(Job *j) { r = AutoRestore(DB, path, changed); }, ^{
        int added = jint(r, @"added"), copied = jint(r, @"copied");
        Say(added + copied ? F(@"恢复完成：找回 %d%@", added, copied ? F(@"，另存旧版本 %d", copied) : @"") : @"备份里的内容现在都有，不需要恢复");
        [self.navigationController popViewControllerAnimated:YES];
    });
}
@end

@interface Settings : Page
@end
@implementation Settings
- (void)set:(NSString *)key to:(id)v { Shared.prefs = With(Shared.prefs, key, v, nil); }
- (void)build {
    __weak Settings *me = self;
    OD *p = Shared.prefs;
    NSArray *all = DB.profiles;
    [self head:@"LLM 接口"];
    for (OD *x in all) {
        Row *r = [self link:x[@"name"] sub:x[@"model"] tap:^{ [me push:[[Profile alloc] initWithProfile:x]]; }];
        r.remove = ^{ Confirm(F(@"删除接口“%@”？", x[@"name"]), @"保存的密钥会一并删除。", @"删除", YES, ^{ SecretDelete(SecretId(x)); [DB deleteProfile:x[@"id"]]; }); };
    }
    [self button:@"添加接口" style:0 tap:^{ [me push:[[Profile alloc] initWithProfile:nil]]; }];
    [self foot:all.count ? @"向左滑动可以删除接口。" : @"还没有接口。添加后才能使用 AI 主持、AI 队友和 AI 车卡。"];
    if (all.count > 1) {
        [self head:@"模型用途"];
        for (NSArray *u in @[@[@"kp", @"KP 与助理", @"第一个接口"], @[@"player", @"AI 调查员", @"与 KP 相同"], @[@"summary", @"前情摘要", @"与 KP 相同"], @[@"vision", @"读地图图片", @"与 KP 相同"]])
            [self pick:u[1] options:[@[@[@"", u[2]]] arrayByAddingObjectsFromArray:Each(all, ^id(OD *x) { return @[x[@"id"], x[@"name"]]; })] value:jstr(jmap(p, @"models"), u[0])
                change:^(NSString *v) { [me set:@"models" to:With(jmap(Shared.prefs, @"models"), u[0], v.length ? v : nil, nil)]; }];
    }
    [self head:@"跑团习惯"];
    [self toggle:@"亲自掷骰" sub:@"关闭后自动掷出，失败时也不再询问是否花费幸运。" on:jbool(p, @"manualRoll") change:^(BOOL on) { [me set:@"manualRoll" to:Bool(on)]; }];
    [self toggle:@"AI 队友自动行动" sub:@"AI 主持时，你发言后队友会先行动，再由 KP 推进。每名队友多一次模型请求。" on:jbool(p, @"autoMates") change:^(BOOL on) { [me set:@"autoMates" to:Bool(on)]; }];

    [self head:@"外观"];
    NSString *theme = p[@"theme"];
    [self segments:@[@[@"archive", @"1920s 档案"], @[@"mythos", @"暗黑克苏鲁"], @[@"plain", @"简洁"]] value:theme change:^(NSString *v) {
        [me set:@"theme" to:v];
        dispatch_async(dispatch_get_main_queue(), ^{ RebuildRoot(3); });
    }];
    [self foot:IS(theme, "mythos") ? @"深海墨绿，始终为深色。" : IS(theme, "plain") ? @"系统标准外观。" : @"旧纸、皮革与印章。"];
    [self head:@"文字大小"];
    NSArray *sizes = @[@[@"0.9", @"小"], @[@"1", @"标准"], @[@"1.15", @"大"], @[@"1.3", @"特大"]];
    [self segments:sizes value:[NSDecimalNumber numberWithDouble:round(TextScale() * 100) / 100].stringValue change:^(NSString *v) { [me set:@"scale" to:@(v.doubleValue)]; }];
    [self story:@"雾漫过栈桥，远处的灯塔亮了一下。“谁在那里？”没有人回答。"];
    [self foot:@"用于叙述、对白、线索、背景故事，以及模组和规则书正文。"];

    [self head:@"备份"];
    [self button:@"导出全部" style:0 tap:^{
        __block NSData *d;
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"yyyy-MM-dd";
        NSString *name = F(@"D101备份-%@.zip", [f stringFromDate:[NSDate date]]);
        Work(@"正在打包…", NO, ^(Job *j) { d = [DB exportBackup:nil]; }, ^{ ExportFile(name, d); });
    }];
    [self button:@"导入备份" style:0 tap:^{ [me push:FilesPage(^(NSString *name, NSData *d) { ImportFile(name, d, @"backup", me.navigationController); })]; }];
    [self foot:@"把角色卡、资料和全部存档打包成一个文件，可以在电脑或另一台手机上导入。API 密钥不会导出。导入不会覆盖现有内容。"];
    [self head:@"自动备份"];
    [self button:@"从自动备份恢复" style:0 tap:^{ [me push:[[Recover alloc] initWithTitle:@"从自动备份恢复"]]; }];
    OD *newest = AutoBackups(BackupDir()).count ? AutoBackups(BackupDir())[0] : nil;
    [self foot:F(@"每天第一次打开软件时保存一份，留最近 %d 份。%@自动备份也在手机里，卸载时会一起删除。", AUTO_KEEP, newest ? F(@"最近一份：%@。", DayLabel(newest[@"day"])) : @"还没有自动备份。")];
    [self head:@"软件更新"];
    NSString *now = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    [self button:@"检查更新" style:0 tap:^{
        __block OD *r;
        Work(@"正在检查…", YES, ^(Job *j) { r = UpdateFetch(j); }, ^{
            if (!UpdateNewer(r[@"version"], now)) { Tell(@"已是最新版本", F(@"当前版本 %@。", now)); return; }
            NSString *how = First(r[@"files"], ^BOOL(OD *f) { return [f[@"name"] hasSuffix:@"-ios6.deb"]; })
                ? @"请在电脑上从发布页下载结尾为 -ios6.deb 的文件，放进手机后安装，会覆盖旧版并保留角色卡和存档。" : @"这个版本还没有 iPhone 安装包。";
            [me push:[[ReadPage alloc] initWithTitle:F(@"D101 %@", r[@"version"]) text:F(@"%@\n%@\n\n%@", how, UpdatePage, [r[@"notes"] length] ? r[@"notes"] : @"这个版本没有写更新说明。")]];
        });
    }];
    [self foot:F(@"当前版本 %@。检查时会访问 GitHub，只读取版本信息，不会上传你的内容。", now)];
    [self head:@"规则与版权"];
    [self text:DataText(@"about.txt").trimmed];
    [self foot:F(@"D101 %@ · iOS 版", [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"])];
}
@end
UIViewController *SettingsPage(void) { Settings *s = [[Settings alloc] initWithTitle:@"设置"]; s.stored = YES; return s; }
