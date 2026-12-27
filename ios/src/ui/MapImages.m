#import "MapCanvas.h"

// 限制像素数，不用 Retina 屏幕的倍率。图片处理均在后台线程进行。
static UIImage *bitmap(CGSize size, void (^paint)(CGContextRef)) {
    UIGraphicsBeginImageContextWithOptions(size, YES, 1);
    @try {
        CGContextRef c = UIGraphicsGetCurrentContext();
        if (!c) Fail(@"内存不足，无法处理底图");
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextFillRect(c, (CGRect){CGPointZero, size});
        paint(c);
        UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
        if (!out) Fail(@"无法生成底图");
        return out;
    } @finally { UIGraphicsEndImageContext(); }
}

UIImage *MapSource(UIImage *photo) {
    CGSize z = photo.size;
    if (z.width < 1 || z.height < 1) Fail(@"无法读取这张图片");
    if (photo.CGImage && (double)CGImageGetWidth(photo.CGImage) * CGImageGetHeight(photo.CGImage) > 16000000) Fail(@"图片太大，请先在相册里缩小或裁剪");
    CGFloat k = MIN(1, 1440 / MAX(z.width, z.height));
    CGSize s = CGSizeMake(MAX(1, roundf(z.width * k)), MAX(1, roundf(z.height * k)));
    return bitmap(s, ^(CGContextRef c) { [photo drawInRect:(CGRect){CGPointZero, s}]; });
}

// 只保存各格 JPEG 的公共前缀一次。按三个字节对齐，跨端直接拼接 Base64。
static OD *cutAt(UIImage *image, int w, int h, int side, Job *job) {
    CGSize z = CGSizeMake(side * w, side * h);
    UIImage *scaled = bitmap(z, ^(CGContextRef c) { [image drawInRect:(CGRect){CGPointZero, z}]; });
    NSMutableArray *parts = [NSMutableArray arrayWithCapacity:w * h];
    NSUInteger same = 0;
    for (int i = 0; i < w * h; i++) @autoreleasepool {
        CheckStop(job);
        CGRect r = CGRectMake((i % w) * side, (i / w) * side, side, side);
        CGImageRef crop = CGImageCreateWithImageInRect(scaled.CGImage, r);
        if (!crop) Fail(@"无法裁切底图");
        UIImage *part = [UIImage imageWithCGImage:crop];
        CGImageRelease(crop);
        NSData *jpeg = UIImageJPEGRepresentation(part, 0.74);
        if (!jpeg.length) Fail(@"无法压缩底图");
        if (!i) same = jpeg.length - 1;
        else {
            NSData *first = parts[0];
            const unsigned char *a = first.bytes, *b = jpeg.bytes;
            NSUInteger n = MIN(same, jpeg.length - 1), j = 0;
            while (j < n && a[j] == b[j]) j++;
            same = j;
        }
        [parts addObject:jpeg];
    }
    same = same / 3 * 3;
    NSString *head = Base64Encode([parts[0] subdataWithRange:NSMakeRange(0, same)]);
    OD *tiles = [OD new];
    NSUInteger total = head.length;
    for (int i = 0; i < w * h; i++) @autoreleasepool {
        NSData *d = parts[i];
        NSString *tail = Base64Encode([d subdataWithRange:NSMakeRange(same, d.length - same)]);
        total += tail.length;
        if (total > 2000000) return nil;
        tiles[BattleCell(i % w, i / w)] = tail;
    }
    return Obj(@"tileHead", head, @"tiles", tiles, nil);
}

OD *MapCut(UIImage *image, int w, int h, Job *job) {
    if (!image || w < 3 || h < 3 || w > 60 || h > 60) Fail(@"底图或网格大小不正确");
    int side = MIN(1440 / MAX(w, h), Clamp((int)image.size.width / w, 16, 48));
    while (side >= 8) @autoreleasepool {
        OD *made = cutAt(image, w, h, side, job);
        if (made) return made;
        side = side * 3 / 4;
    }
    Fail(@"底图压缩后仍然太大，请减少格子数或换一张图片");
}

// 一次只解码一个小图。没有收到的格子留空，不从其他状态补图。
static void tilesIn(NSDictionary *state, NSDictionary *prior, int w, int h, int edge, int side) {
    NSString *head = jstr(state, @"tileHead");
    NSDictionary *tiles = jmap(state, @"tiles");
    for (NSString *key in tiles) @autoreleasepool {
        if (prior && [tiles[key] isEqual:prior[key]]) continue;
        CGPoint p = MapXY(key);
        if (p.x < 0 || p.y < 0 || p.x >= w || p.y >= h) continue;
        NSString *tail = jstr(tiles, key);
        if (prior) {
            [[UIColor whiteColor] setFill];
            UIRectFill(CGRectMake(edge + p.x * side, edge + p.y * side, side, side));
        }
        if (head.length + tail.length > 65536) continue;
        NSData *data = Base64Decode([head stringByAppendingString:tail]);
        UIImage *tile = data ? [UIImage imageWithData:data] : nil;
        if (tile.size.width <= 128 && tile.size.height <= 128)
            [tile drawInRect:CGRectMake(edge + p.x * side, edge + p.y * side, side, side)];
    }
}

UIImage *MapJoin(NSDictionary *state, NSDictionary *previous, UIImage *base) {
    NSDictionary *m = state[@"map"];
    int w = jint(m, @"width"), h = jint(m, @"height");
    if (w < 3 || w > 60 || h < 3 || h > 60 || ![jmap(state, @"tiles") count]) return nil;
    int side = MIN(48, 1080 / MAX(w, h));
    // 新探索到少量格子时仅解码变化的切片。切换地图、换头或删格时重画，杜绝残影。
    NSDictionary *prior = previous[@"tiles"];
    if (!base || ![jstr(m,@"id") isEqual:jstr(previous[@"map"],@"id")] ||
        ![jstr(state,@"tileHead") isEqual:jstr(previous,@"tileHead")] ||
        w != jint(previous[@"map"],@"width") || h != jint(previous[@"map"],@"height")) prior = nil;
    for (NSString *key in prior) if (!state[@"tiles"][key]) { prior = nil; break; }
    CGSize size = CGSizeMake(w * side, h * side);
    return bitmap(size, ^(CGContextRef c) {
        if (prior) [base drawInRect:(CGRect){CGPointZero, size}];
        tilesIn(state, prior, w, h, 0, side);
    });
}

static NSString *picture(UIImage *source, NSDictionary *state, int w, int h) {
    if (w < 3 || w > 60 || h < 3 || h > 60) return nil;
    int side = MIN(80, 1440 / MAX(w, h)), edge = 24;
    CGSize size = CGSizeMake(edge + side * w, edge + side * h);
    UIImage *out = bitmap(size, ^(CGContextRef c) {
        if (source) [source drawInRect:CGRectMake(edge, edge, side * w, side * h)];
        else tilesIn(state, nil, w, h, edge, side);
        CGContextSetRGBStrokeColor(c, 1, 0, 0.31, 0.62);
        CGContextSetLineWidth(c, 1);
        for (int x = 0; x <= w; x++) {
            CGFloat a = edge + side * x + 0.5;
            CGContextMoveToPoint(c, a, 0); CGContextAddLineToPoint(c, a, size.height);
        }
        for (int y = 0; y <= h; y++) {
            CGFloat a = edge + side * y + 0.5;
            CGContextMoveToPoint(c, 0, a); CGContextAddLineToPoint(c, size.width, a);
        }
        CGContextStrokePath(c);
        [[UIColor blackColor] set];
        UIFont *font = [UIFont boldSystemFontOfSize:13];
        for (int x = 0; x < w; x++) {
            NSString *col = [BattleCell(x, 0) before:@"1"];
            [col drawInRect:CGRectMake(edge + side * x, 4, side, 19) withFont:font lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
        }
        for (int y = 0; y < h; y++)
            [F(@"%d", y + 1) drawInRect:CGRectMake(0, edge + side * (y + 0.5) - 8, edge, 19) withFont:font lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
    });
    NSData *jpeg = UIImageJPEGRepresentation(out, 0.85);
    return jpeg.length ? [@"data:image/jpeg;base64," stringByAppendingString:Base64Encode(jpeg)] : nil;
}

NSString *MapGridPicture(UIImage *image, int w, int h) { return image ? picture(image, nil, w, h) : nil; }
NSString *MapPicture(NSDictionary *state) {
    if (![jmap(state, @"tiles") count]) return nil;
    return picture(nil, state, jint(state[@"map"], @"width"), jint(state[@"map"], @"height"));
}
