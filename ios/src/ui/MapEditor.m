#import "MapCanvas.h"

// 草稿使用不可变快照。每次只替换变动的行或边，整笔操作共用一次撤销。
static OD *resizeMap(NSDictionary *m, int w, int h, BOOL clear) {
    NSArray *rows = clear ? @[] : jarr(m,@"rows");
    NSMutableArray *ground = [NSMutableArray array];
    for (int y = 0; y < h; y++) {
        NSString *row = y < rows.count ? rows[y] : @"";
        [ground addObject:[row stringByPaddingToLength:w withString:@"." startingAtIndex:0]];
    }
    NSArray *edges = clear ? @[] : Where(jarr(m,@"edges"), ^BOOL(NSDictionary *e) {
        return jint(e,@"x") < w + [e[@"side"] isEqual:@"w"] && jint(e,@"y") < h + [e[@"side"] isEqual:@"n"];
    });
    NSArray *labels = clear ? @[] : Where(jarr(m,@"labels"), ^BOOL(NSDictionary *l) {
        return jint(l,@"x") < w && jint(l,@"y") < h;
    });
    NSArray *areas = clear ? @[] : Where(jarr(m,@"areas"), ^BOOL(NSDictionary *a) {
        CGRect b = MapBox(MapXY(a[@"from"]), MapXY(a[@"to"]));
        return CGRectGetMaxX(b) <= w && CGRectGetMaxY(b) <= h;
    });
    return With(m,@"width",@(w),@"height",@(h),@"rows",ground,@"edges",edges,@"labels",labels,@"areas",areas,nil);
}
static OD *blankMap(PlayRoom *room) {
    NSString *title = jtext(room.t.view.state.scene,@"title") ?: @"新地图";
    NSDictionary *scales = @{@"dnd5e":@[@5,@"尺"],@"cpred":@[@2,@"米"],@"coc7":@[@2,@"码"]};
    NSArray *unit = scales[room.t.system] ?: @[@1,@"格"];
    return resizeMap(@{@"id":@"",@"title":Cut(title,60),@"fog":@"sight",@"cellSize":unit[0],@"unit":unit[1]},20,15,YES);
}
static NSString *edgeKey(NSDictionary *e) { return F(@"%@,%@,%@",e[@"x"],e[@"y"],e[@"side"]); }
static OD *mapEdge(int x, int y, BOOL n, NSString *kind) {
    return Obj(@"x",@(x),@"y",@(y),@"side",n ? @"n" : @"w",@"kind",kind,nil);
}
static NSMutableDictionary *edgeIndex(NSDictionary *m) {
    OD *index = [OD new];
    for (NSDictionary *e in jarr(m,@"edges")) index[edgeKey(e)] = e;
    return index;
}
static void addWall(NSMutableDictionary *edges, int x, int y, BOOL n) {
    NSDictionary *e = mapEdge(x,y,n,@"wall");
    NSString *key = edgeKey(e);
    if (!edges[key]) edges[key] = e;
}

@interface MapOptions : Page
@property (nonatomic, strong) OD *map;
@property (nonatomic, copy) void (^applyMap)(OD *next);
@end
@implementation MapOptions {
    int _columns, _rows;
    NSString *_distance;
}
- (void)viewDidLoad {
    _columns = jint(_map,@"width"); _rows = jint(_map,@"height");
    _distance = [_map[@"cellSize"] stringValue] ?: @"1";
    __weak MapOptions *me = self;
    self.navigationItem.rightBarButtonItem = BarButton(@"应用", YES, ^{ [me apply]; });
    [super viewDidLoad];
}
- (void)build {
    [self head:@"名称对玩家可见"];
    [self field:@"名称" value:_map[@"title"] hint:@"地图名称" max:60 change:^(NSString *s) { _map[@"title"] = s; }];
    [self head:@"网格"];
    [self number:@"列数" value:_columns min:3 max:60 change:^(int n) { _columns = n; }];
    [self number:@"行数" value:_rows min:3 max:60 change:^(int n) { _rows = n; }];
    [self field:@"每格距离" value:_distance hint:@"距离" max:12 change:^(NSString *s) { _distance = s; }];
    [self field:@"单位" value:_map[@"unit"] hint:@"格" max:6 change:^(NSString *s) { _map[@"unit"] = s; }];
    [self foot:@"按底图实际格数填写，每边 3 至 60 格。调整大小会保留左上角重叠部分，保存后重新计算探索范围。"];
    [self head:@"迷雾"];
    [self pick:@"探索方式" options:@[@[@"sight",@"按角色视线探索"],@[@"manual",@"主持人手动揭开"],@[@"off",@"全部可见"]] value:_map[@"fog"] ?: @"off" change:^(NSString *s) { _map[@"fog"] = s; }];
}
- (void)apply {
    [self.view endEditing:YES];
    NSString *title = jstr(_map,@"title").trimmed;
    if (!title.length) Fail(@"请填写地图名称");
    double n = _distance.doubleValue;
    if (![_distance.trimmed matches:@"(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)"] || n <= 0 || n > 1000) Fail(@"每格距离应大于 0，最多 1000");
    _map[@"title"] = title; _map[@"cellSize"] = @(n);
    OD *next = _map;
    if (_columns != jint(_map,@"width") || _rows != jint(_map,@"height")) next = resizeMap(_map,_columns,_rows,NO);
    _applyMap(next);
    [self leave];
}
@end

@interface MapEditor : UIViewController <MapTouch>
- (id)initWithRoom:(PlayRoom *)room old:(NSDictionary *)old;
@end
@implementation MapEditor {
    __weak PlayRoom *_room;
    NSDictionary *_old, *_draft, *_before;
    NSMutableArray *_undo;
    MapDesk *_desk;
    MapCanvas *_canvas;
    NSString *_tool;
    NSMutableDictionary *_edges;
    CGPoint _from, _last;
    BOOL _dirty;
}
- (id)initWithRoom:(PlayRoom *)room old:(NSDictionary *)old {
    if (!(self = [super init])) return nil;
    _room = room; _old = old;
    self.title = old ? @"编辑地图" : @"新建地图";
    _draft = Obj(@"map",old[@"map"] ?: blankMap(room),@"tokens",old[@"tokens"],@"tiles",old[@"tiles"],@"tileHead",old[@"tileHead"],nil);
    _undo = [NSMutableArray array]; _tool = @"墙";
    return self;
}
- (void)loadView {
    _desk = [[MapDesk alloc] initWithFrame:[UIScreen mainScreen].applicationFrame];
    self.view = _desk;
    _desk.empty.hidden = YES;
    _canvas = _desk.canvas; _canvas.input = self;
    __weak MapEditor *me = self;
    self.navigationItem.leftBarButtonItem = BarButton(@"取消",NO,^{ [me cancelEdit]; });
    self.navigationItem.rightBarButtonItem = BarButton(@"保存",YES,^{ [me saveMap]; });
    [_desk commands:@[@[@"设置", ^{ [me options]; }], @[@"底图", ^{ [me photoMenu]; }], @[@"撤销", ^{ [me undoEdit]; }], @[@"全图", ^{ [me fit]; }]]];
    [self tools]; [self refreshCanvas];
}
- (void)fit { [_canvas fitMap]; }
- (NSDictionary *)map { return _draft[@"map"]; }
- (void)refreshCanvas {
    [_canvas showBoard:_draft game:nil all:YES source:_draft[@"image"]];
    NSDictionary *m = self.map;
    NSDictionary *help = @{@"墙":@"沿格边拖动画墙，双指缩放或平移。",@"门":@"点边放门，再点依次变为暗门、开门、关门。",@"窗":@"沿格边点按或拖动画窗。",@"擦除":@"拖过格边擦除墙、门或窗。",@"房间":@"拖出矩形砌墙并命名，保留已有门窗。",@"标注":@"点格子添加、修改或删除标注。"};
    _desk.hint.text = F(@"%d × %d　%@", jint(m,@"width"),jint(m,@"height"), help[_tool] ?: F(@"拖出矩形填充%@，再次点选可换地形。", _tool));
}
- (void)record:(NSDictionary *)next {
    if ([next isEqual:_draft]) return;
    [_undo addObject:_draft];
    if (_undo.count > 24) [_undo removeObjectAtIndex:0];
    _dirty = YES; _draft = next;
    [self refreshCanvas];
}
- (void)replaceMap:(NSDictionary *)m { [self record:With(_draft,@"map",m,nil)]; }
- (void)undoEdit {
    if (!_undo.count) { Say(@"没有可以撤销的操作"); return; }
    _draft = _undo.lastObject; [_undo removeLastObject];
    [self refreshCanvas];
}
- (void)cancelEdit {
    void (^pop)(void) = ^{ [self.navigationController popViewControllerAnimated:YES]; };
    if (_dirty) Confirm(@"放弃对地图的修改？",nil,@"放弃",YES,pop); else pop();
}
- (void)options {
    MapOptions *p = [[MapOptions alloc] initWithTitle:@"地图设置"];
    p.map = Copy(self.map);
    __weak MapEditor *me = self;
    p.applyMap = ^(OD *next) { [me applySettings:next]; };
    [self.navigationController pushViewController:p animated:YES];
}
- (void)applySettings:(OD *)next {
    BOOL resized = jint(next,@"width") != jint(self.map,@"width") || jint(next,@"height") != jint(self.map,@"height");
    if (!resized || ![_draft[@"tiles"] count]) { [self replaceMap:next]; return; }
    // 旧地图没有原图，先按旧网格拼回图片，保存时再按新网格裁切。
    NSDictionary *state = _draft;
    __block UIImage *image;
    Work(@"正在调整底图…", NO, ^(Job *job) {
        image = MapJoin(state, nil, nil);
        if (!image) Fail(@"无法还原原有底图");
    }, ^{ [self record:With(state,@"map",next,@"image",image,@"tiles",nil,@"tileHead",nil,nil)]; });
}
- (void)saveMap {
    NSDictionary *m = self.map, *draft = _draft;
    NSString *key = jstr(m,@"id");
    HostTable *host = _room.host;
    if (!host || host.busy) { Say(@"请等当前操作结束后再保存"); return; }
    NSDictionary *old = _old;
    Work(@"正在保存地图…", NO, ^(Job *job) {
        OD *args = Obj(@"map",m,nil);
        if (draft[@"image"]) {
            OD *parts = MapCut(draft[@"image"], jint(m,@"width"), jint(m,@"height"), job);
            args[@"tiles"] = parts[@"tiles"]; args[@"tile_head"] = parts[@"tileHead"];
        } else if (draft[@"removed"]) { args[@"tiles"] = @{}; args[@"tile_head"] = @""; }
        CheckStop(job);
        if (old) {
            NSDictionary *current = host.session.state.maps[key];
            if (![old[@"map"] isEqual:current[@"map"]] || ![jstr(old,@"tileHead") isEqual:jstr(current,@"tileHead")] || ![old[@"tiles"] isEqual:current[@"tiles"]])
                Fail(@"这张地图在编辑期间已变化，请重新打开，以免覆盖新内容");
        }
        [host.session act:@"edit_map" args:args];
    }, ^{ if (self.navigationController.topViewController == self) [self.navigationController popViewControllerAnimated:YES]; });
}

- (void)photoMenu {
    NSMutableArray *items = [NSMutableArray arrayWithObject:@[@"从相册选择", ^{ [self choosePhoto]; }]];
    BOOL hasImage = _draft[@"image"] || [_draft[@"tiles"] count];
    if (hasImage) {
        [items addObject:@[@"让 AI 读图", ^{ [self askRead]; }]];
        [items addObject:@[@"去掉底图", ^{ [self record:With(_draft,@"image",nil,@"tiles",nil,@"tileHead",nil,@"removed",@YES,nil)]; }]];
    }
    Menu(@"先在设置里核对列数和行数，让网格对齐底图",items,hasImage ? (int)items.count-1 : -1);
}
- (void)choosePhoto {
    void (^pick)(void) = ^{
        PickPhoto(self, ^(UIImage *photo) {
            __block UIImage *source;
            Work(@"正在缩小底图…", NO, ^(Job *job) { source = MapSource(photo); }, ^{
                CGFloat ratio = source.size.height/source.size.width;
                int w = ratio <= 1 ? MAX(20,jint(self.map,@"width")) : Clamp(20/ratio,3,60);
                int h = Clamp(roundf(w*ratio),3,60);
                // 只保留最近一次换图的撤销记录，避免连续换图占满内存。
                [_undo removeAllObjects];
                [self record:With(_draft,@"map",resizeMap(self.map,w,h,YES),@"image",source,@"tiles",nil,@"tileHead",nil,@"removed",nil,nil)];
                [_canvas fitMap];
                _desk.hint.text = F(@"已按 %d 列、%d 行铺图。点设置校正网格，再点底图让 AI 读图。", w,h);
            });
        });
    };
    if (_dirty || _old) Confirm(@"重新铺设底图？", @"会清除当前墙、门、标注和地形。可撤销这次导入，更早的撤销记录会清空。", @"选图", NO, pick);
    else pick();
}
- (void)askRead {
    int w = jint(self.map,@"width"), h = jint(self.map,@"height");
    Confirm(@"让 AI 读图？", F(@"会把带网格的底图（%d 列、%d 行）发给读图模型。生成的草稿会替换当前绘制内容，可以撤销。", w,h), @"读图", NO, ^{
        HostTable *host = _room.host;
        NSDictionary *draft = _draft;
        NSMutableArray *notes = [NSMutableArray array];
        __block OD *made;
        Work(@"正在读图…", YES, ^(Job *job) {
            NSString *picture = draft[@"image"] ? MapGridPicture(draft[@"image"],w,h) : MapPicture(draft);
            if (!picture) Fail(@"无法生成带网格的底图");
            CheckStop(job);
            made = [host readMap:picture width:w height:h notes:notes job:job];
            if (jarr(made,@"rows").count != h) Fail(@"草稿尺寸与地图不符");
        }, ^{
            OD *m = Copy(self.map);
            for (NSString *key in @[@"rows",@"edges",@"labels",@"areas"]) m[key] = jarr(made,key);
            [self replaceMap:m];
            [_canvas fitMap];
            NSString *message = @"请对照底图核对墙、门、标注和地形。可以直接修改或撤销，保存后才会展开地图。";
            if (notes.count) message = F(@"%@\n已跳过 %u 项\n%@",message,notes.count,Join(Take(notes,5),@"\n"));
            Tell(@"已生成地图草稿",message);
        });
    });
}

// 顶栏按类别收拢，地形子菜单选择不同填充方式。
- (void)tools {
    NSArray *tools = @[@"墙",@"门",@"窗",@"擦除",@"地形",@"房间",@"标注"];
    __weak MapEditor *me = self;
    int i = [tools containsObject:_tool] ? [tools indexOfObject:_tool] : -1;
    [_desk modes:tools selected:i change:^(int i) { [me chooseTool:tools[i]]; }];
}
- (void)chooseTool:(NSString *)tool {
    if ([tool isEqual:@"地形"]) {
        // 选完重置为无选中项，允许连续更换地形。
        [self tools];
        Menu(@"填充地形",Each(@[@"地面",@"障碍",@"难走",@"实心"],^id(NSString *t) {
            return @[t, ^{ _tool = t; [self tools]; [self refreshCanvas]; }];
        }),-1);
    } else { _tool = tool; [self refreshCanvas]; }
}
- (void)paintAt:(CGPoint)p {
    int u = floorf(p.x), v = floorf(p.y);
    CGFloat x = p.x-u, y = p.y-v;
    BOOL n = MIN(y,1-y) <= MIN(x,1-x);
    if (n && y > 0.5) v++; else if (!n && x > 0.5) u++;
    NSString *kind = [_tool isEqual:@"门"] ? @"door" : [_tool isEqual:@"窗"] ? @"window" : @"wall";
    OD *e = mapEdge(u,v,n,kind);
    NSString *key = edgeKey(e);
    NSDictionary *had = _edges[key];
    if ([_tool isEqual:@"擦除"]) [_edges removeObjectForKey:key];
    else {
        if ([kind isEqual:@"door"] && [had[@"kind"] isEqual:@"door"]) {
            if (jbool(had,@"secret")) e[@"open"] = @YES;
            else if (!jbool(had,@"open")) e[@"secret"] = @YES;
        }
        _edges[key] = e;
    }
}
- (void)previewEdges {
    OD *m = With(self.map,@"edges",_edges.allValues,nil);
    [_canvas showBoard:With(_draft,@"map",m,nil) game:nil all:YES source:_draft[@"image"]];
}
- (BOOL)mapBegin:(CGPoint)p {
    _from = _last = p; _before = _draft;
    if ([@[@"墙",@"门",@"窗",@"擦除"] containsObject:_tool]) {
        _edges = edgeIndex(self.map);
        [self paintAt:p]; [self previewEdges];
    } else if (![_tool isEqual:@"标注"]) [self mapDrag:p];
    return YES;
}
- (void)mapDrag:(CGPoint)p {
    if (!_before || ![_canvas inside:p]) return;
    if (_edges) {
        if ([_tool isEqual:@"门"]) return;
        CGFloat dx = p.x - _last.x, dy = p.y - _last.y;
        int steps = MAX(1, ceilf(MAX(fabsf(dx),fabsf(dy))*3));
        for (int i=1; i<=steps; i++) [self paintAt:CGPointMake(_last.x+dx*i/steps,_last.y+dy*i/steps)];
        [self previewEdges];
    } else {
        _canvas.box = MapBox(_from,p);
        [_canvas setNeedsDisplay];
    }
    _last = p;
}
- (void)mapCancel {
    _before = nil; _edges = nil;
    [_canvas clearMarks]; [self refreshCanvas];
}
- (void)mapEnd:(CGPoint)p {
    if (!_before) return;
    [self mapDrag:p];
    NSDictionary *edges = _edges;
    CGRect box = MapBox(_from,_last);
    [self mapCancel];
    if (edges) [self replaceMap:With(self.map,@"edges",edges.allValues,nil)];
    else if ([_tool isEqual:@"标注"]) [self labelAt:_from];
    else if ([_tool isEqual:@"房间"]) {
        Prompt(@"房间名称",@"玩家全部探索后可见，可以留空。",@"",@"砌墙",^(NSString *s) { [self fill:box room:s.trimmed]; });
    } else [self fill:box room:nil];
}
- (void)fill:(CGRect)b room:(NSString *)name {
    NSString *mark = @{@"实心":@"#",@"障碍":@"o",@"难走":@"~"}[_tool] ?: @".";
    int x = b.origin.x, y = b.origin.y, right = CGRectGetMaxX(b), bottom = CGRectGetMaxY(b);
    NSMutableArray *rows = [jarr(self.map,@"rows") mutableCopy];
    NSString *strip = [@"" stringByPaddingToLength:right-x withString:mark startingAtIndex:0];
    for (int j=y; j<bottom; j++) rows[j] = [rows[j] stringByReplacingCharactersInRange:NSMakeRange(x,right-x) withString:strip];
    OD *m = With(self.map,@"rows",rows,nil);
    if (name) {
        NSMutableDictionary *edges = edgeIndex(m);
        for (int i=x; i<right; i++) { addWall(edges,i,y,YES); addWall(edges,i,bottom,YES); }
        for (int j=y; j<bottom; j++) { addWall(edges,x,j,NO); addWall(edges,right,j,NO); }
        m[@"edges"] = edges.allValues;
        NSString *a = BattleCell(x,y), *z = BattleCell(right-1,bottom-1);
        NSArray *areas = Where(jarr(m,@"areas"), ^BOOL(NSDictionary *r) { return ![r[@"from"] isEqual:a] || ![r[@"to"] isEqual:z]; });
        if (name.length) areas = [areas arrayByAddingObject:@{@"from":a,@"to":z,@"name":Cut(name,60)}];
        m[@"areas"] = areas;
    }
    [self replaceMap:m];
}
- (void)labelAt:(CGPoint)p {
    int x = floorf(p.x), y = floorf(p.y);
    __block NSDictionary *had;
    NSArray *labels = Where(jarr(self.map,@"labels"), ^BOOL(NSDictionary *l) {
        if (jint(l,@"x") != x || jint(l,@"y") != y) return YES;
        had = l; return NO;
    });
    Prompt(F(@"%@ 的标注", MapCoord(p)), @"留空可删除。", had[@"text"] ?: @"", @"继续", ^(NSString *s) {
        if (!s.trimmed.length) { [self replaceMap:With(self.map,@"labels",labels,nil)]; return; }
        OD *label = Obj(@"x",@(x),@"y",@(y),@"text",Cut(s.trimmed,80),nil);
        void (^put)(BOOL) = ^(BOOL secret) {
            if (secret) label[@"secret"] = @YES;
            [self replaceMap:With(self.map,@"labels",[labels arrayByAddingObject:label],nil)];
        };
        Menu(@"谁能看到标注？",@[@[@"探索后公开", ^{ put(NO); }],@[@"只有主持人", ^{ put(YES); }]],-1);
    });
}
@end

UIViewController *MapEditPage(PlayRoom *room, NSDictionary *old) { return [[MapEditor alloc] initWithRoom:room old:old]; }
