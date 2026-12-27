// 本局设置：读图模型、随机表、安全边界与额外要求。开局前后都能改
#import "Play.h"
#import "Desk.h"

/// 开局页和本局设置共用的几行。g 里的内容随输入直接更改
void SetupRows(Page *p, OD *g) {
    NSArray *tables = DB.tables, *profiles = DB.profiles;
    [p head:@"随机表与牌堆"];
    if (!tables.count) [p foot:@"可以在“资料库 → 随机表”里手写、导入，或载入扑克牌等示例。"];
    for (OD *t in tables) {
        NSString *id = t[@"id"];
        [p check:t[@"title"] on:[jstrs(g, @"tableIds") containsObject:id] change:^(BOOL on) {
            NSMutableArray *a = [jstrs(g, @"tableIds") mutableCopy];
            [a removeObject:id];
            if (on) [a addObject:id];
            g[@"tableIds"] = a;
        }];
    }
    if (tables.count) [p foot:@"勾选的会放到桌上，KP 和 AI 主持可以抽取。玩家只看到抽出的结果。"];
    [p head:@"安全边界"];
    [p area:@"不出现的内容" value:jstr(g, @"lines") hint:@"例如：虐待动物、性暴力" max:1000 change:^(NSString *s) { g[@"lines"] = s; }];
    [p area:@"淡化处理的内容" value:jstr(g, @"veils") hint:@"例如：拷问、伤口细节" max:1000 change:^(NSString *s) { g[@"veils"] = s; }];
    [p foot:@"写进 AI 主持和 AI 队友的要求里，优先于模组。玩的时候也可以随时按输入框旁的“安全”。"];
    if (profiles.count > 1) {
        [p head:nil];
        [p pick:@"读图模型" options:[@[@[@"", @"与 KP 相同"]] arrayByAddingObjectsFromArray:Each(profiles, ^id(OD *x) { return @[x[@"id"], x[@"name"]]; })] value:jstr(jmap(g, @"models"), @"vision")
            change:^(NSString *v) { g[@"models"] = With(jmap(g, @"models"), @"vision", v.length ? v : nil, nil); }];
        [p foot:@"用来看导入的地图图片，需要选支持图片的模型。"];
    }
}

@interface Setup : Panel
@end
@implementation Setup { OD *_g; }
- (void)tableChanged:(BOOL)logChanged {}
- (void)viewDidLoad {
    _g = Copy(self.room.host.game);
    __weak Setup *me = self;
    self.leaving = ^NSString *{ return [me changed] ? @"刚才的修改还没有保存。" : nil; };
    [super viewDidLoad];
}
- (BOOL)changed { return ![_g isEqual:self.room.host.game]; }
- (void)build {
    __weak Setup *me = self;
    OD *g = _g;
    [self head:nil];
    [self field:@"存档名称" value:g[@"title"] hint:@"必填" max:60 change:^(NSString *s) { g[@"title"] = s; }];
    [self area:@"给 AI 的额外要求" value:jstr(g, @"house") hint:@"例如：节奏慢一点；多描写气味" max:4000 change:^(NSString *s) { g[@"house"] = s; }];
    SetupRows(self, g);
    [self head:nil];
    [self button:@"保存" style:1 tap:^{ [me save]; }];
    [self foot:@"下一轮起生效，已经发生的内容不变。"];
}
- (void)save {
    [self.view endEditing:YES];
    [self.room.host updateGame:_g];
    _g = Copy(self.room.host.game);
    Say(@"已保存");
    [self.navigationController popViewControllerAnimated:YES];
}
@end
UIViewController *SetupPage(PlayRoom *room) { return [[Setup alloc] initWithTitle:@"本局设置" room:room]; }

// ---------- 手书图片 ----------

UIImage *HandoutImage(NSDictionary *e) {
    NSString *s = jstr(e, @"image");
    NSRange at = [s rangeOfString:@";base64,"];
    if (at.location == NSNotFound || ![s hasPrefix:@"data:image/"]) return nil;
    NSData *d = Base64Decode([s substringFromIndex:NSMaxRange(at)]);
    return d ? [UIImage imageWithData:d] : nil;
}

UIImage *HandoutThumb(NSDictionary *e, CGFloat width, CGFloat height) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 12; });
    NSString *key = F(@"%@|%@|%d|%d", jstr(e, @"handoutId"), jstr(e, @"id"), (int)width, (int)height);
    UIImage *small = [cache objectForKey:key];
    if (small) return small;
    @autoreleasepool {
        UIImage *full = HandoutImage(e);
        if (full.size.width > 0 && full.size.height > 0) {
            CGFloat k = MIN(width / full.size.width, height / full.size.height);
            CGSize z = CGSizeMake(MAX(1, floorf(full.size.width * k)), MAX(1, floorf(full.size.height * k)));
            small = Drawn(z, ^(CGContextRef c) { [full drawInRect:CGRectMake(0, 0, z.width, z.height)]; });
        }
    }
    if (small) [cache setObject:small forKey:key];
    return small;
}

@interface Picture : UIViewController <UIScrollViewDelegate>
@property (nonatomic, strong) OD *event;
@end
@implementation Picture { UIImageView *_image; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    UIScrollView *s = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    s.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    s.delegate = self;
    s.maximumZoomScale = 4;
    _image = [[UIImageView alloc] initWithFrame:s.bounds];
    _image.autoresizingMask = s.autoresizingMask;
    _image.contentMode = UIViewContentModeScaleAspectFit;
    _image.image = HandoutImage(_event);
    _image.isAccessibilityElement = YES;
    _image.accessibilityLabel = jstr(_event, @"title");
    [s addSubview:_image];
    [self.view addSubview:s];
    if (_image.image) return;
    UILabel *l = Label(F(@"这台手机显示不了这张图片。\n%@", jstr(_event, @"caption")), [UIFont systemFontOfSize:15], [UIColor whiteColor]);
    l.textAlignment = NSTextAlignmentCenter;
    l.frame = CGRectInset(self.view.bounds, 24, 0);
    l.autoresizingMask = s.autoresizingMask;
    [self.view addSubview:l];
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)s { return _image; }
@end
UIViewController *HandoutPage(NSDictionary *e) {
    Picture *p = [Picture new];
    p.title = jstr(e, @"title");
    p.event = Copy(e);
    p.hidesBottomBarWhenPushed = YES;
    return p;
}
