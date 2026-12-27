// 资料库里的随机表与牌堆。本局只保存所选的编号。
#import "DeskUi.h"
#import "Files.h"

static NSString *detail(OD *t) {
    return jbool(t, @"deck") ? F(@"牌堆，%d 张", DeskCards(t)) : F(@"%@，%d 条", t[@"dice"], (int)jarr(t, @"rows").count);
}

static void installTables(void) {
    [DB transaction:^{
        for (OD *t in DataJson(@"tables.json")) if (![DB table:t[@"id"]]) [DB saveTable:DeskChecked(t)];
    }];
    Say(@"已载入示例，已有的表和牌堆保持不变");
}

static DeskForm *editor(OD *old, NSString *title, NSString *body) {
    BOOL deck = jbool(old, @"deck");
    OD *initial = Obj(@"title", jtext(old, @"title") ?: title ?: @"", @"type", deck ? @"deck" : @"table", @"text", old ? DeskToText(old) : body ?: @"", nil);
    DeskForm *form = DeskEdit(old ? @"编辑随机表" : @"新建随机表", @"保存", Copy(initial), ^(DeskForm *p, OD *v) {
        [p segments:@[@[@"table", @"随机表"], @[@"deck", @"牌堆"]] value:v[@"type"] change:^(NSString *type) { v[@"type"] = type; }];
        [p field:@"名称" value:v[@"title"] hint:@"玩家和主持人都能看到" max:60 change:^(NSString *s) { v[@"title"] = s; }];
        BOOL cards = [v[@"type"] isEqual:@"deck"];
        [p head:cards ? @"牌面" : @"表格内容"];
        NSString *hint = cards ? @"每行一张牌，同一种有多张时可写“小王×2”。" : @"每行一条，例如“雨×3”或“1-3：雨”。第一行可以写“骰子：2D6”。";
        [p area:@"内容" value:v[@"text"] hint:hint max:520000 change:^(NSString *s) { v[@"text"] = s; }];
        [p foot:cards ? @"抽出的牌不放回，抽完再洗。整副牌最多 1000 张。" : @"按行自动编号，也可以写连续的编号范围。可用逗号分隔编号和内容。"];
        [p head:nil];
        [p button:@"检查并预览" style:0 tap:^{
            OD *t = DeskParse(v[@"text"], cards, nil, v[@"title"]);
            [p push:[[ReadPage alloc] initWithTitle:detail(t) text:DeskToText(t)]];
        }];
        if (old) [p button:@"删除" style:2 tap:^{
            Confirm(F(@"删除“%@”？", old[@"title"]), nil, @"删除", YES, ^{ [DB deleteTable:old[@"id"]]; [p.navigationController popViewControllerAnimated:YES]; });
        }];
    }, ^(OD *v) {
        NSString *name = jstr(v, @"title").trimmed;
        if (!name.length || name.length > 60) Fail(@"请填写名称（1–60 字）");
        // 只改名时保留原表，避免把牌面末尾的“×2”等文字当作数量。
        BOOL unchanged = old && [initial[@"type"] isEqual:v[@"type"]] && [initial[@"text"] isEqual:v[@"text"]];
        OD *made = unchanged ? With(old, @"title", name, nil) : DeskParse(v[@"text"], [v[@"type"] isEqual:@"deck"], old[@"id"], name);
        made[@"createdAt"] = jnum(old, @"createdAt") ?: @(NowMs());
        [DB saveTable:made];
    });
    __weak DeskForm *weak = form;
    form.leaving = ^NSString *{ return ![initial isEqual:weak.values] || body.length ? @"放弃这次编辑？" : nil; };
    return form;
}

void DeskImport(NSString *name, NSData *data, UINavigationController *nav) {
    if (data.length > 2 * 1024 * 1024) Fail(@"文件太大，请拆成每份不超过 1000 行的文本文件");
    NSString *text = Tidy(DecodeText(data));
    if (text.blank || text.length > 520000) Fail(@"请使用有内容的文本文件，每行不超过 500 字，最多 1000 行");
    [nav pushViewController:editor(nil, Cut(name.stringByDeletingPathExtension, 60), text) animated:YES];
}

void DeskLibraryRows(Page *page) {
    __weak Page *me = page;
    [page buttons:@[@[@"新建", @1, ^{ [me push:editor(nil, nil, nil)]; }], @[@"导入", @0, ^{
        [me push:FilesPage(^(NSString *name, NSData *data) { DeskImport(name, data, me.navigationController); })];
    }], @[@"载入示例", @0, ^{ installTables(); }]]];
    [page foot:@"可导入 TXT、CSV 文件。保存后，去本局的桌面工具里选择要用的随机表和牌堆。"];
    NSArray *all = DB.tables;
    [page head:nil];
    if (!all.count) [page empty:@"还没有随机表。载入示例可以试用扑克牌、塔罗牌和雨夜小插曲。"];
    for (OD *t in all) {
        [page link:t[@"title"] sub:detail(t) tap:^{ [me push:editor(t, nil, nil)]; }].remove = ^{
            Confirm(F(@"删除“%@”？", t[@"title"]), nil, @"删除", YES, ^{ [DB deleteTable:t[@"id"]]; });
        };
    }
}

@interface TableShelf : Page
@end
@implementation TableShelf
- (void)build { DeskLibraryRows(self); }
@end

UIViewController *DeskChoose(HostTable *host) {
    OD *values = Obj(@"ids", [jstrs(host.game, @"tableIds") mutableCopy], nil);
    DeskForm *choose = DeskEdit(@"放到桌上", @"确定", values, ^(DeskForm *p, OD *v) {
        NSMutableArray *picked = v[@"ids"];
        [p link:@"管理随机表与牌堆" sub:@"新建、导入或修改资料库里的内容" tap:^{
            TableShelf *page = [[TableShelf alloc] initWithTitle:@"随机表与牌堆"];
            page.stored = YES;
            [p push:page];
        }];
        [p head:@"本局使用"];
        NSArray *all = DB.tables;
        if (!all.count) [p button:@"载入示例" style:0 tap:^{ installTables(); }];
        for (OD *t in all) {
            NSString *tid = t[@"id"];
            [p toggle:t[@"title"] sub:detail(t) on:[picked containsObject:tid] change:^(BOOL on) {
                if (on) [picked addObject:tid]; else [picked removeObject:tid];
            }];
        }
        [p foot:@"选好后点“确定”。AI 主持也能抽取，结果由程序决定。"];
    }, ^(OD *v) {
        NSArray *ids = Each(DB.tables, ^id(OD *t) { return [v[@"ids"] containsObject:t[@"id"]] ? t[@"id"] : nil; });
        [host updateGame:With(host.game, @"tableIds", ids, nil)];
    });
    choose.stored = YES;
    return choose;
}
