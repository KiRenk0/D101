// 截取整个屏幕，不管前台是哪个程序：shot 输出.png；shot 输出.png 程序标识 则取出主屏幕上实际显示的图标
#import "Base.h"
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>

#define FN(name, ret, ...) ret (*name)(__VA_ARGS__) = (ret (*)(__VA_ARGS__))dlsym(RTLD_DEFAULT, #name); if (!name) { printf("没有 " #name "\n"); return 1; }

int main(int argc, char **argv) {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/IOSurface.framework/IOSurface", RTLD_NOW | RTLD_GLOBAL);
        dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW | RTLD_GLOBAL);
        dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW | RTLD_GLOBAL);
        dlopen("/System/Library/Frameworks/ImageIO.framework/ImageIO", RTLD_NOW | RTLD_GLOBAL);
        if (argc > 2) {
            FN(SBSCopyIconImagePNGDataForDisplayIdentifier, CFDataRef, CFStringRef);
            NSData *d = CFBridgingRelease(SBSCopyIconImagePNGDataForDisplayIdentifier((__bridge CFStringRef)@(argv[2])));
            printf("图标 %d 字节\n", (int)d.length);
            return [d writeToFile:@(argv[1]) atomically:YES] ? 0 : 1;
        }
        FN(IOSurfaceCreate, void *, CFDictionaryRef);
        FN(IOSurfaceLock, int, void *, uint32_t, uint32_t *);
        FN(IOSurfaceGetBaseAddress, void *, void *);
        FN(CARenderServerRenderDisplay, int, unsigned, CFStringRef, void *, int, int);
        FN(CGImageDestinationCreateWithData, void *, CFMutableDataRef, CFStringRef, size_t, CFDictionaryRef);
        FN(CGImageDestinationAddImage, void, void *, CGImageRef, CFDictionaryRef);
        FN(CGImageDestinationFinalize, bool, void *);
        int w = 640, h = 960;
        void *s = IOSurfaceCreate((__bridge CFDictionaryRef)@{ @"IOSurfaceIsGlobal": @YES, @"IOSurfaceWidth": @(w), @"IOSurfaceHeight": @(h), @"IOSurfaceBytesPerElement": @4, @"IOSurfaceBytesPerRow": @(w * 4),
            @"IOSurfaceAllocSize": @(w * h * 4), @"IOSurfacePixelFormat": @((int)'BGRA') });
        if (!s) { printf("建不了画面缓冲\n"); return 1; }
        CARenderServerRenderDisplay(0, CFSTR("LCD"), s, 0, 0);
        IOSurfaceLock(s, 1, NULL);
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGContextRef c = CGBitmapContextCreate(IOSurfaceGetBaseAddress(s), w, h, 8, w * 4, rgb, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
        CGImageRef i = CGBitmapContextCreateImage(c);
        NSMutableData *d = [NSMutableData new];
        void *to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)d, CFSTR("public.png"), 1, NULL);
        CGImageDestinationAddImage(to, i, NULL);
        CGImageDestinationFinalize(to);
        return [d writeToFile:@(argv[1]) atomically:YES] ? 0 : 1;
    }
}
