#import "Stretch43.h"
#import "FrameLog.h"
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdatomic.h>
#import <pthread/qos.h>
#import <dlfcn.h>

static int gTargetFps = 300;

static void swizzle(Class cls, SEL sel, IMP repl, IMP *orig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (m) *orig = method_setImplementation(m, repl);
}

static IMP oSetSync, oNextDrawable;

static void h_setDisplaySyncEnabled(id self, SEL _cmd, BOOL on) {
    ((void (*)(id, SEL, BOOL))oSetSync)(self, _cmd, NO);
}

#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
static const CGFloat kHeadroom = 1.2;
#endif

static void installMetalHeadroom(void) {
    Class cls = CAMetalLayer.class;
#define FIX_METAL_VALUE(selectorName, Type, fixed) do { \
    SEL sel = @selector(selectorName); \
    Method m = class_getInstanceMethod(cls, sel); \
    if (!m) break; \
    IMP original = method_getImplementation(m); \
    IMP override = imp_implementationWithBlock(^(id layer, Type requested) { \
        ((void (*)(id, SEL, Type))original)(layer, sel, fixed); \
    }); \
    class_replaceMethod(cls, sel, override, method_getTypeEncoding(m)); \
} while (0)
    FIX_METAL_VALUE(setWantsExtendedDynamicRangeContent:, BOOL, NO);
    FIX_METAL_VALUE(setEDRMetadata:, id, nil);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        FIX_METAL_VALUE(setPreferredDynamicRange:, id, CADynamicRangeHigh);
        FIX_METAL_VALUE(setContentsHeadroom:, CGFloat, kHeadroom);
    }
#endif
#undef FIX_METAL_VALUE
}

static void prepareMetalHeadroom(CAMetalLayer *layer) {
    static char configured;
    if (objc_getAssociatedObject(layer, &configured)) return;
    if (layer.wantsExtendedDynamicRangeContent) layer.wantsExtendedDynamicRangeContent = NO;
    if (layer.EDRMetadata) layer.EDRMetadata = nil;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        layer.preferredDynamicRange = CADynamicRangeHigh;
        layer.contentsHeadroom = kHeadroom;
    }
#endif
    objc_setAssociatedObject(layer, &configured, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static _Atomic double gBrightnessHold;
static BOOL brightnessMoving(void) { return CACurrentMediaTime() < atomic_load(&gBrightnessHold); }
static void watchBrightness(void) {
    static dispatch_source_t timer;
    void *lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
    int (*get)(CGDirectDisplayID, float *) = lib ? dlsym(lib, "DisplayServicesGetBrightness") : NULL;
    if (!get) return;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC, 10 * NSEC_PER_MSEC);
    __block float last = -1;
    dispatch_source_set_event_handler(timer, ^{
        float now = -1;
        if (get(CGMainDisplayID(), &now) != 0) return;
        if (last >= 0 && fabsf(now - last) >= 0.015f)
            atomic_store(&gBrightnessHold, CACurrentMediaTime() + 0.6);
        last = now;
    });
    dispatch_resume(timer);
}
static const double kRampPresents = 118;
static BOOL presentInRamp(id<CAMetalDrawable> d) {
    static _Atomic double next;
    if (!d.layer.presentsWithTransaction) return NO;
    double now = CACurrentMediaTime(), due = atomic_load(&next);
    if (now < due) return YES;
    atomic_store(&next, fmax(due + 1.0 / kRampPresents, now));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [d present];
    [CATransaction commit];
    return YES;
}

static char kVeil;
static BOOL composited(CAMetalLayer *layer) {
    CALayer *veil = objc_getAssociatedObject(layer, &kVeil);
    return veil && veil.superlayer == layer && !layer.opaque;
}
static void keepComposited(CAMetalLayer *layer) {
    if (composited(layer)) return;
    void (^add)(void) = ^{
        if (composited(layer)) return;
        CALayer *veil = objc_getAssociatedObject(layer, &kVeil);
        if (!veil) {
            veil = [CALayer layer];
            veil.frame = CGRectMake(0, 0, 1, 1);
            CGColorRef c = CGColorCreateSRGB(0, 0, 0, 0.004);
            veil.backgroundColor = c;
            CGColorRelease(c);
            objc_setAssociatedObject(layer, &kVeil, veil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.opaque = NO;
        if (veil.superlayer != layer) [layer addSublayer:veil];
        [CATransaction commit];
    };
    if (NSThread.isMainThread) add(); else dispatch_async(dispatch_get_main_queue(), add);
}

static void hookDrawableClass(Class c) {
    static Class done;
    if (done == c) return;
    done = c;
    SEL sel = @selector(presentAfterMinimumDuration:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m || ![c instancesRespondToSelector:@selector(present)]) return;
    method_setImplementation(m, imp_implementationWithBlock(^(id d, CFTimeInterval t) {
        if (presentInRamp(d)) return;
        ((void (*)(id, SEL))objc_msgSend)(d, @selector(present));
    }));
}
static void boostThisThread(void) {
    static __thread BOOL done;
    if (done) return;
    done = YES;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}
static id h_nextDrawable(id self, SEL _cmd) {
    boostThisThread();
    CAMetalLayer *layer = self;
    prepareMetalHeadroom(layer);
    if (layer.displaySyncEnabled)
        ((void (*)(id, SEL, BOOL))oSetSync)(self, @selector(setDisplaySyncEnabled:), NO);
    if (layer.maximumDrawableCount < 3) layer.maximumDrawableCount = 3;
    keepComposited(layer);
    BOOL ramp = brightnessMoving();
    if (layer.presentsWithTransaction != ramp) layer.presentsWithTransaction = ramp;
    CFTimeInterval asked = UCFrameLogOn ? CACurrentMediaTime() : 0;
    id d = ((id (*)(id, SEL))oNextDrawable)(self, _cmd);
    if (asked) UCLogFrame(layer, asked, d != nil, ramp);
    if (d) hookDrawableClass(object_getClass(d));
    return d;
}

static IMP oMaxFps, oMinInterval, oMaxRefresh;
static NSInteger h_maximumFramesPerSecond(id s, SEL c) { return gTargetFps; }
static NSTimeInterval h_minimumRefreshInterval(id s, SEL c) { return 1.0 / gTargetFps; }
static double h_maximumRefreshRate(id s, SEL c) { return gTargetFps; }

@interface UncappedLinkProxy : NSProxy
@property (nonatomic, strong) CADisplayLink *real;
@property (nonatomic) CFTimeInterval ts;
@end
@implementation UncappedLinkProxy
- (CFTimeInterval)timestamp { return _ts; }
- (CFTimeInterval)duration { return 1.0 / gTargetFps; }
- (CFTimeInterval)targetTimestamp { return _ts + 1.0 / gTargetFps; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [_real methodSignatureForSelector:s] ?: [CADisplayLink instanceMethodSignatureForSelector:s];
}
- (void)forwardInvocation:(NSInvocation *)inv { [inv invokeWithTarget:_real]; }
@end

static id gTarget;
static SEL gAction;
static CADisplayLink *gLink;
static UncappedLinkProxy *gProxy;
static dispatch_source_t gBoost;

static void forceRobloxPacer(id t);

static void boostTick(void) {
    if (!gTarget || !gLink || gLink.paused) return;
    __attribute__((objc_precise_lifetime)) id target = gTarget;
    UCLogTick();
    forceRobloxPacer(target);
    gProxy.ts = CACurrentMediaTime();
    ((void (*)(id, SEL, id))objc_msgSend)(target, gAction, gProxy);
}

static void startBooster(void) {
    if (gBoost) return;
    uint64_t interval = NSEC_PER_SEC / (uint64_t)gTargetFps;
    gBoost = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT,
                                    dispatch_get_main_queue());
    dispatch_source_set_timer(gBoost, dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval), interval, 0);
    dispatch_source_set_event_handler(gBoost, ^{ boostTick(); });
    dispatch_resume(gBoost);
}

static char kDead;

static void forgetLink(id link) {
    if (link != gLink) return;
    gTarget = nil;
    gLink = nil;
    gProxy.real = nil;
}

static void hookInvalidate(Class cls) {
    static NSMutableSet *hooked;
    SEL sel = @selector(invalidate);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    @synchronized ([UncappedLinkProxy class]) {
        if (!hooked) hooked = [NSMutableSet new];
        NSValue *key = [NSValue valueWithPointer:m];
        if ([hooked containsObject:key]) return;
        [hooked addObject:key];
        __block IMP orig = NULL;
        orig = method_setImplementation(m, imp_implementationWithBlock(^(id link) {
            objc_setAssociatedObject(link, &kDead, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (NSThread.isMainThread) forgetLink(link);
            else dispatch_async(dispatch_get_main_queue(), ^{ forgetLink(link); });
            ((void (*)(id, SEL))orig)(link, sel);
        }));
    }
}

typedef id (*DLMakeFn)(id, SEL, id, SEL);
static void hookLinkMaker(Class cls) {
    SEL sel = @selector(displayLinkWithTarget:selector:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    __block IMP orig = NULL;
    orig = method_setImplementation(m, imp_implementationWithBlock(^id(id me, id target, SEL action) {
        id link = ((DLMakeFn)orig)(me, sel, target, action);
        if (!link) return link;
        hookInvalidate(object_getClass(link));
        dispatch_async(dispatch_get_main_queue(), ^{
            if (objc_getAssociatedObject(link, &kDead)) return;
            const char *tn = class_getName(object_getClass(target));
            if (strncmp(tn, "SwiftUI.", 8) == 0 || strncmp(tn, "NS", 2) == 0 || tn[0] == '_') return;
            if (gTarget && [gTarget isKindOfClass:NSClassFromString(@"AdaptiveSync")] &&
                ![target isKindOfClass:NSClassFromString(@"AdaptiveSync")]) return;
            gTarget = target;
            gAction = action;
            gLink = link;
            if (!gProxy) gProxy = [UncappedLinkProxy alloc];
            gProxy.real = link;
            startBooster();
        });
        return link;
    }));
}

static IMP oSetSchedule, oFrameTarget, oScreenMax;
static void h_setRenderScheduleFps(id s, SEL c, int fps) {
    ((void (*)(id, SEL, int))oSetSchedule)(s, c, gTargetFps);
}
static double h_frameTargetMs(id s, SEL c) { return 1000.0 / gTargetFps; }
static double h_screenMaxFps(id s, SEL c) { return gTargetFps; }

static void hookRobloxPacer(void) {
    static BOOL done;
    Class c = NSClassFromString(@"AdaptiveSync");
    if (done || !c) return;
    done = YES;
    swizzle(c, @selector(setRenderScheduleFps:), (IMP)h_setRenderScheduleFps, &oSetSchedule);
    swizzle(c, @selector(frameTargetMs), (IMP)h_frameTargetMs, &oFrameTarget);
    swizzle(c, @selector(screenMaxFps), (IMP)h_screenMaxFps, &oScreenMax);
}

static void forceRobloxPacer(id t) {
    static Class cls;
    static ptrdiff_t oSched = -1, oTarget = -1, oScreen = -1;
    if (cls != [t class]) {
        cls = [t class];
        Ivar a = class_getInstanceVariable(cls, "renderScheduleFps");
        Ivar b = class_getInstanceVariable(cls, "frameTargetMs");
        Ivar d = class_getInstanceVariable(cls, "screenMaxFps");
        oSched = a ? ivar_getOffset(a) : -1;
        oTarget = b ? ivar_getOffset(b) : -1;
        oScreen = d ? ivar_getOffset(d) : -1;
    }
    char *base = (__bridge void *)t;
    if (oSched >= 0) *(int *)(base + oSched) = gTargetFps;
    if (oTarget >= 0) atomic_store((_Atomic double *)(base + oTarget), 1000.0 / gTargetFps);
    if (oScreen >= 0) atomic_store((_Atomic double *)(base + oScreen), (double)gTargetFps);
}

static void setMouseFocus(BOOL focused) {
    static BOOL active, saved;
    if (active == focused) return;
    if (focused) saved = NSEvent.isMouseCoalescingEnabled;
    active = focused;
    NSEvent.mouseCoalescingEnabled = focused ? NO : saved;
}

__attribute__((constructor))
static void uncapped_init(void) {
    @autoreleasepool {
        const char *e = getenv("UNCAPPED_FPS");
        if (e && atoi(e) > 0) gTargetFps = atoi(e);
        UCStartFrameLog(gTargetFps);
        installMetalHeadroom();
        swizzle([CAMetalLayer class], @selector(setDisplaySyncEnabled:), (IMP)h_setDisplaySyncEnabled, &oSetSync);
        swizzle([CAMetalLayer class], @selector(nextDrawable), (IMP)h_nextDrawable, &oNextDrawable);

        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
            [center addObserverForName:NSApplicationDidBecomeActiveNotification object:nil
                                 queue:nil usingBlock:^(NSNotification *note) { setMouseFocus(YES); }];
            [center addObserverForName:NSApplicationWillResignActiveNotification object:nil
                                 queue:nil usingBlock:^(NSNotification *note) { setMouseFocus(NO); }];
            setMouseFocus(NSApp.isActive);
            UCInstallStretchMenu();
        });

        swizzle([NSScreen class], @selector(maximumFramesPerSecond), (IMP)h_maximumFramesPerSecond, &oMaxFps);
        swizzle([NSScreen class], @selector(minimumRefreshInterval), (IMP)h_minimumRefreshInterval, &oMinInterval);
        swizzle([CADisplayLink class], @selector(maximumRefreshRate), (IMP)h_maximumRefreshRate, &oMaxRefresh);
        hookLinkMaker([NSView class]);
        hookLinkMaker([NSWindow class]);
        hookLinkMaker([NSScreen class]);
        hookRobloxPacer();
        watchBrightness();
        dispatch_async(dispatch_get_main_queue(), ^{
            boostThisThread();
            static __attribute__((unused)) id activity;
            activity = [NSProcessInfo.processInfo beginActivityWithOptions:
                NSActivityUserInitiated | NSActivityLatencyCritical reason:@"Uncapped frame pacing"];
        });
    }
}
