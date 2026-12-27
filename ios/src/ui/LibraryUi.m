// 资料库：模组、故事书、规则书、随机表和牌堆；以及从别处传来的文件的入口
#import "Cards.h"
#import "DeskUi.h"
#import "Coc.h"
#import "Import.h"
#import "Rpg.h"
#import "RuleBook.h"

#define IS(s, x) [(s) isEqual:@x]
/// 更长的正文在手机输入框里会卡，只提供查看
static const int EDITABLE = 40000;

static NSArray *roles(void) { return @[@[@"module", @"模组"], @[@"story", @"故事书"], @[@"rules", @"规则书"]]; }
static NSString *roleName(NSString *r) { return First(roles(), ^BOOL(NSArray *x) { return [x[0] isEqual:r]; })[1] ?: @""; }
static BOOL lorebook(OD *b) { return IS(b[@"kind"], "lorebook"); }
static NSString *sizeOf(OD *b) { return lorebook(b) ? F(@"%d 个词条", (int)[b[@"entries"] count]) : F(@"%@ 字", [NSNumberFormatter localizedStringFromNumber:@([b[@"text"] length]) numberStyle:NSNumberFormatterDecimalStyle]); }

// ---------- 规则要点 ----------

@interface SheetPage : Page
- (id)initWithBook:(NSString *)book;
@end
@implementation SheetPage {
    NSString *_book, *_target, *_stats, *_skills, *_resources;
    OD *_x;
    NSArray *_start;
}
- (id)initWithBook:(NSString *)book {
    if (!(self = [super initWithTitle:@"规则要点"])) return nil;
    _book = book;
    [self load:jget([DB book:book], @"sheet")];
    __weak SheetPage *me = self;
    self.leaving = ^NSString *{ return [me dirty] ? @"放弃未保存的修改？规则要点的改动还没有保存。" : nil; };
    self.navigationItem.rightBarButtonItem = BarButton(@"存储", YES, ^{ [me save]; });
    return self;
}
- (void)load:(OD *)s {
    _x = s ? Copy(s) : RuleSheetFrom([OD new]);
    _target = jnum(s, @"target").stringValue ?: @"";
    // 文字框保留原样，保存时才解析
    _stats = RuleMapText(_x[@"stats"]);
    _skills = RuleMapText(_x[@"skills"]);
    _resources = RuleResourceText(_x[@"resources"]);
    _start = [self now];
}
- (NSArray *)now { return @[Copy(_x), _target, _stats, _skills, _resources]; }
- (BOOL)dirty { return ![[self now] isEqual:_start]; }
- (void)store:(OD *)sheet {
    OD *b = [DB book:_book];
    if (!b) Fail(@"这份资料已被删除");
    [DB saveBook:With(b, @"sheet", sheet, nil)];
    [self load:sheet];
    [self refresh];
}
- (void)save {
    [self.view endEditing:YES];
    NSString *t = _target.trimmed;
    BOOL low = jbool(_x, @"low");
    if (!low && t.length && ![t matches:@"[+-]?[0-9]{1,4}"]) Fail(@"固定目标值应为整数");
    [self store:RuleSheetChecked(With(_x, @"target", t.length && [t matches:@"[+-]?[0-9]{1,4}"] ? @(t.intValue) : nil, @"stats", ParseRuleMap(_stats), @"skills", ParseRuleMap(_skills), @"resources", ParseRuleResources(_resources), nil))];
    Say(@"已保存");
}
- (void)tidy {
    __weak SheetPage *me = self;
    NSString *key = _book;
    void (^go)(void) = ^{
        __block OD *r;
        Work(@"整理中…", YES, ^(Job *j) { r = AiReadRules(Asking(@"summary", j), [DB book:key]); }, ^{ [me store:r]; Tell(@"要点已整理好", @"请对照原书核对。"); });
    };
    if (jget([DB book:_book], @"sheet") || self.dirty) Confirm(@"重新整理要点？", @"现有的要点会被替换。", @"重新整理", YES, go);
    else go();
}
- (void)build {
    __weak SheetPage *me = self;
    OD *x = _x;
    BOOL low = jbool(x, @"low");
    [self button:@"用 AI 整理" style:jget([DB book:_book], @"sheet") ? 0 : 1 tap:^{ [me tidy]; }];
    [self foot:@"要点用于车卡和默认检定。书很长时，AI 主持靠要点和目录把握规则，具体条文再到书里查。不填也能使用。"];
    [self head:@"检定"];
    [self field:@"检定骰" value:x[@"dice"] hint:@"例如 2D6、1D100" max:40 change:^(NSString *s) { x[@"dice"] = s; }];
    [self pick:@"成功条件" options:@[@[@"0", @"加数值，达到目标"], @[@"1", @"骰子不大于数值"]] value:low ? @"1" : @"0" change:^(NSString *v) { x[@"low"] = Bool(IS(v, "1")); }];
    if (!low) [self field:@"固定目标值" value:_target hint:@"不固定就留空" max:4 change:^(NSString *s) { _target = s; }];
    [self head:@"新角色"];
    [self number:@"生命（0 表示没有写）" value:jint(x, @"hp") min:0 max:999 change:^(int n) { x[@"hp"] = @(n); }];
    [self area:@"属性与默认值" value:_stats hint:@"例如：体魄 1，身手 1" max:8000 change:^(NSString *s) { _stats = s; }];
    [self area:@"技能与默认值" value:_skills hint:@"例如：搏斗 0，潜行 0" max:8000 change:^(NSString *s) { _skills = s; }];
    [self area:@"资源" value:_resources hint:@"例如：法力 5 长休，运气 3" max:4000 change:^(NSString *s) { _resources = s; }];
    [self head:nil];
    [self area:@"规则摘要" value:x[@"summary"] hint:@"检定、战斗、受伤与恢复的要点" max:6000 change:^(NSString *s) { x[@"summary"] = s; }];
}
@end

// ---------- 词条 ----------

@interface EntryPage : Page
@property (nonatomic, copy) NSString *book, *entry;
@end
@implementation EntryPage
- (void)patch:(NSString *)k to:(id)v {
    OD *b = [DB book:_book];
    [DB saveBook:With(b, @"entries", Each(b[@"entries"], ^id(OD *e) { return ![e[@"id"] isEqual:_entry] ? e : v ? With(e, k, v, nil) : nil; }), nil)];
}
- (void)build {
    OD *e = First([DB book:_book][@"entries"], ^BOOL(OD *x) { return [x[@"id"] isEqual:_entry]; });
    if (!e) return;
    __weak EntryPage *me = self;
    [self head:nil];
    [self area:@"标题" value:jstr(e, @"title") hint:@"" max:200 change:^(NSString *s) { [me patch:@"title" to:s]; }];
    [self area:@"关键词" value:Join(jstrs(e, @"keys"), @"，") hint:@"用逗号分隔" max:2000 change:^(NSString *s) { [me patch:@"keys" to:Parts(s)]; }];
    [self area:@"内容" value:jstr(e, @"content") hint:@"" max:100000 change:^(NSString *s) { [me patch:@"content" to:s]; }];
    [self head:nil];
    [self toggle:@"启用" sub:nil on:jbool(e, @"enabled") change:^(BOOL on) { [me patch:@"enabled" to:Bool(on)]; }];
    [self toggle:@"常驻" sub:@"不需要关键词" on:jbool(e, @"constant") change:^(BOOL on) { [me patch:@"constant" to:Bool(on)]; }];
    [self head:nil];
    [self button:@"删除词条" style:2 tap:^{ Confirm(F(@"删除“%@”？", e[@"title"]), nil, @"删除", YES, ^{ [me patch:@"" to:nil]; [me.navigationController popViewControllerAnimated:YES]; }); }];
}
@end

// ---------- 一本书 ----------

@interface BookPage : Page
@property (nonatomic, copy) NSString *book;
@end
@implementation BookPage { BOOL _open; }
- (void)save:(NSString *)k to:(id)v {
    OD *b = [DB book:_book];
    if (!b) Fail(@"这份资料已被删除");
    [DB saveBook:With(b, k, v, nil)];
    [self refresh];
}
- (void)build {
    __weak BookPage *me = self;
    OD *b = [DB book:_book];
    if (!b) return;
    self.title = b[@"title"];
    NSString *role = b[@"role"], *text = b[@"text"], *key = _book;
    [self head:nil];
    [self link:@"标题" sub:b[@"title"] tap:^{ Prompt(@"标题", nil, b[@"title"], @"保存", ^(NSString *s) { if (!s.blank) [me save:@"title" to:Cut(s.trimmed, 100)]; }); }];
    [self pick:@"用途" options:roles() value:role change:^(NSString *v) { [me save:@"role" to:v]; }];
    [self pick:@"适用规则" options:[@[@[@"", @"任意规则"]] arrayByAddingObjectsFromArray:SystemOptions(AllSystems())] value:jstr(b, @"system") change:^(NSString *v) { [me save:@"system" to:v.length ? v : nil]; }];
    [self foot:sizeOf(b)];
    if (IS(role, "rules")) {
        [self head:@"规则要点"];
        [self link:@"编辑要点" sub:jget(b, @"sheet") ? Cut([RuleSheetText(b[@"sheet"]) replace:@"\\n+" with:@"　"], 90) : @"还没有整理。可以让 AI 从正文里整理" tap:^{ [me push:[[SheetPage alloc] initWithBook:key]]; }];
        [self button:@"导出规则包" style:0 tap:^{ ExportFile([b[@"title"] stringByAppendingString:@".json"], [JsonPretty(RulePackData([DB book:key])) dataUsingEncoding:NSUTF8StringEncoding]); }];
        [self foot:@"规则包可以分享，也可以在电脑上导入。"];
    }
    if (lorebook(b)) {
        [self head:@"词条"];
        for (OD *e in b[@"entries"]) [self link:[e[@"title"] length] ? e[@"title"] : @"（没有标题）" sub:F(@"%@%@%@", jbool(e, @"enabled") ? @"" : @"停用　", jbool(e, @"constant") ? @"常驻　" : @"", Join(jstrs(e, @"keys"), @"，")) tap:^{ [me entry:e[@"id"]]; }];
        [self button:@"添加词条" style:0 tap:^{
            OD *e = Obj(@"id", NewId(), @"title", @"新词条", @"keys", @[], @"content", @"", @"enabled", @YES, @"constant", @NO, nil);
            [me save:@"entries" to:[[DB book:key][@"entries"] arrayByAddingObject:e]];
            [me entry:e[@"id"]];
        }];
    } else {
        BOOL module = IS(role, "module");
        if (module) {
            BOOL big = EstimateTokens(text) > 20000;
            OD *index = jget(b, @"index");
            [self head:@"场景索引"];
            [self button:index ? @"重新整理" : @"用 AI 整理索引" style:big && !index ? 1 : 0 tap:^{
                __block OD *r;
                Work(@"整理中…", YES, ^(Job *j) { r = AiIndexModule(Asking(@"summary", j), SplitChunks(text, 800), ^(int d, int t) { WorkText(F(@"已读 %d / %d 部分", d, t)); }); }, ^{ [me save:@"index" to:r]; Say(@"索引已建好"); });
            }];
            if (_open) for (NSArray *g in @[@[@"scenes", @"场景"], @[@"npcs", @"人物"], @[@"clues", @"线索"]]) {
                NSArray *items = jarr(index, g[0]);
                if (items.count) [self link:F(@"%@（%d）", g[1], (int)items.count) sub:nil tap:^{ [me push:[[ReadPage alloc] initWithTitle:g[1] text:Join(Each(items, ^id(OD *i) { return F(@"%@：%@", i[@"name"], i[@"note"]); }), @"\n\n")]]; }];
            }
            [self foot:big ? @"这个模组较长，AI 主持时不会每次读全文。建好索引后，它能更准确地找到场景、人物和线索。" : @"这个模组不长，AI 主持时会直接读全文，不建索引也可以。"];
        }
        [self head:@"正文"];
        if (module && !_open) {
            [self button:@"显示内容" style:0 tap:^{ [me reveal]; }];
            [self foot:@"会剧透。如果打算当玩家，建议不要看。"];
        } else {
            [self link:@"阅读正文" sub:Cut([text replace:@"\\s+" with:@" "], 80) tap:^{ [me push:[[ReadPage alloc] initWithTitle:b[@"title"] text:text]]; }];
            if ((int)text.length <= EDITABLE) [self link:@"编辑正文" sub:nil tap:^{
                [me push:[[TextPage alloc] initWithTitle:@"编辑正文" text:text hint:nil max:2000000 done:^(NSString *s) {
                    // 正文变了，旧索引不再可信
                    [DB saveBook:With([DB book:key], @"text", s, @"index", nil, nil)];
                    Say(@"已保存");
                }]];
            }];
            else [self foot:@"正文较长，手机上只能查看，修改请在电脑上进行。"];
        }
    }
    [self head:nil];
    [self button:@"删除" style:2 tap:^{ Confirm(F(@"删除《%@》？", b[@"title"]), nil, @"删除", YES, ^{ [DB deleteBook:key]; [me.navigationController popViewControllerAnimated:YES]; }); }];
}
- (void)reveal { _open = YES; [self refresh]; }
- (void)entry:(NSString *)e {
    EntryPage *p = [[EntryPage alloc] initWithTitle:@"词条"];
    p.book = _book;
    p.entry = e;
    [self push:p];
}
@end

// ---------- 列表 ----------

@interface LibraryList : Page
@property (nonatomic, copy) NSString *role;
@end
@implementation LibraryList
- (void)build {
    __weak LibraryList *me = self;
    NSString *role = _role, *name = roleName(role);
    [self segments:[roles() arrayByAddingObject:@[@"table", @"随机表"]] value:role change:^(NSString *v) { me.role = v; }];
    if (IS(role, "table")) { DeskLibraryRows(self); return; }
    [self buttons:@[@[F(@"导入%@", name), @1, ^{ [me push:FilesPage(^(NSString *n, NSData *d) { ImportFile(n, d, me.role, me.navigationController); })]; }], @[@"载入示例", @0, ^{ [me push:SamplesPage()]; }]]];
    [self foot:IS(role, "module") ? @"模组是一局的剧本，只给 KP 看。支持 txt、md、docx、文字版 pdf。" : IS(role, "story") ? @"故事书是补充设定：世界书在提到关键词时启用，长文按相关段落检索。支持酒馆世界书 json、txt、md、docx、pdf。"
        : @"规则书告诉 AI 这一局按什么规则裁定，新开一局时选用。支持 txt、md、docx、文字版 pdf，以及规则包 json。"];
    NSArray *books = Where(DB.books, ^BOOL(OD *b) { return [b[@"role"] isEqual:role]; });
    [self head:nil];
    if (!books.count) [self empty:IS(role, "module") ? @"还没有模组。没有模组也能开团，AI 会即兴创作。" : IS(role, "story") ? @"还没有故事书。" : @"还没有规则书。可以导入自己的，或点“载入示例”看看《灯火轻规则》。"];
    for (OD *b in books) {
        NSString *s = jtext(b, @"system"), *key = b[@"id"];
        [self link:b[@"title"] sub:F(@"%@%@ · %@%@%@", s ? F(@"%@ · ", SystemShort(s)) : @"", lorebook(b) ? @"世界书" : @"长文", sizeOf(b), jget(b, @"index") ? @" · 已建索引" : @"", !IS(role, "rules") ? @"" : jget(b, @"sheet") ? @" · 已有要点" : @" · 未整理要点") tap:^{ [me open:key title:b[@"title"]]; }]
            .remove = ^{ Confirm(F(@"删除《%@》？", b[@"title"]), nil, @"删除", YES, ^{ [DB deleteBook:key]; }); };
    }
}
- (void)open:(NSString *)key title:(NSString *)title {
    BookPage *p = [[BookPage alloc] initWithTitle:title];
    p.book = key;
    [self push:p];
}
@end
UIViewController *LibraryPage(void) { LibraryList *l = [[LibraryList alloc] initWithTitle:@"资料库"]; l.role = @"module"; l.stored = YES; return l; }

// ---------- 导入 ----------

void ImportFile(NSString *name, NSData *data, NSString *kind, UINavigationController *nav) {
    if (!kind) {
        if ([name.pathExtension.lowercaseString isEqual:@"zip"]) kind = @"backup";
        else {
            void (^as)(NSString *) = ^(NSString *k) { ImportFile(name, data, k, nav); };
            Menu(F(@"把“%@”导入为", name), @[@[@"角色卡", ^{ as(@"card"); }], @[@"模组", ^{ as(@"module"); }], @[@"故事书", ^{ as(@"story"); }], @[@"规则书", ^{ as(@"rules"); }], @[@"随机表或牌堆", ^{ as(@"table"); }]], -1);
            return;
        }
    }
    if (IS(kind, "table")) { DeskImport(name, data, nav); return; }
    if (IS(kind, "backup")) {
        Confirm(@"导入备份？", @"不会覆盖现有内容，内容不同的会另存一份。", @"导入", NO, ^{
            __block OD *r;
            Work(@"正在导入…", NO, ^(Job *j) { r = [DB importBackup:data]; }, ^{ Tell(@"导入完成", F(@"新增 %d，相同跳过 %d%@", jint(r, @"added"), jint(r, @"skipped"), jint(r, @"copied") ? F(@"，内容不同另存副本 %d", jint(r, @"copied")) : @"")); });
        });
        return;
    }
    __block OD *r;
    BOOL card = IS(kind, "card");
    Work(@"正在读取…", NO, ^(Job *j) {
        r = card ? ImportCard(name, data) : ImportBook(name, data, kind);
        if (!card) [DB saveBook:r];
        else if (IsPng(data)) Try(^{ r[@"draft"][@"avatar"] = MakeAvatar([UIImage imageWithData:data]); });
    }, ^{
        if (card) { [nav pushViewController:ReviewPage(r) animated:YES]; return; }
        LibraryList *l = TabNav(2).viewControllers[0];
        // 规则包可能从别的分类导入，跟着切过去
        l.role = r[@"role"];
        SelectTab(2);
        [l refresh];
        [l open:r[@"id"] title:r[@"title"]];
        Say(@"已导入");
    });
}
