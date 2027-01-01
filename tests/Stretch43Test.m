#import <AppKit/AppKit.h>
#import <MetalKit/MetalKit.h>
#import "../src/Stretch43.h"
#import <crt_externs.h>
#import <mach-o/dyld.h>

@interface UCStretch43 : NSObject
- (void)start:(NSWindow *)window;
- (void)toggle:(id)sender;
- (void)install;
@end

#define CHECK(condition) do { if (!(condition)) { \
    NSLog(@"FAIL line %d: %s (%@)", __LINE__, #condition, item.title); exit(1); \
} } while (0)

@interface RawSurface : NSView
@property(nonatomic) BOOL fixed;
@property(nonatomic, readonly) CGSize drawableSize;
- (instancetype)initWithFrame:(NSRect)frame scale:(CGFloat)scale;
- (void)draw;
@end
@implementation RawSurface
- (instancetype)initWithFrame:(NSRect)frame scale:(CGFloat)scale {
    self = [super initWithFrame:frame];
    CAMetalLayer *metal = [CAMetalLayer layer];
    metal.device = MTLCreateSystemDefaultDevice();
    metal.contentsScale = scale;
    self.layer = metal;
    self.wantsLayer = YES;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    return self;
}
- (CGSize)drawableSize { return ((CAMetalLayer *)self.layer).drawableSize; }
- (void)draw {
    CAMetalLayer *metal = (CAMetalLayer *)self.layer;
    CGSize size = {floor(self.bounds.size.width * (float)metal.contentsScale),
                   floor(self.bounds.size.height * (float)metal.contentsScale)};
    if (!self.fixed && !CGSizeEqualToSize(metal.drawableSize, size)) metal.drawableSize = size;
}
@end

@interface GameDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, weak) NSView *view;
@property(nonatomic) CGFloat scale;
@end
@implementation GameDelegate
- (void)updateWindowSizeMM:(NSNotification *)note {
    NSWindow *win = note.object;
    NSView *view = win.contentView;
    if (![view isKindOfClass:RawSurface.class]) view = view.subviews.firstObject;
    self.scale = view.layer.contentsScale;
}
@end
static GameDelegate *gameDelegate;

static NSMenuItem *item;
static NSPoint gameMouse(NSWindow *win, NSView *view, NSPoint screen) {
    NSPoint p = [win convertRectFromScreen:(NSRect){screen, NSZeroSize}].origin;
    if (!view.isFlipped) p.y = view.bounds.size.height - p.y;
    return p;
}
static NSPoint gameWarp(NSWindow *win, NSView *view, NSPoint p) {
    CGFloat titleBar = win.frame.size.height - view.frame.size.height;
    p.y = win.frame.size.height - (p.y + titleBar);
    return [win convertRectToScreen:(NSRect){p, NSZeroSize}].origin;
}
static void runFor(RawSurface *view, double seconds) {
    double end = CACurrentMediaTime() + seconds;
    while (CACurrentMediaTime() < end) {
        @autoreleasepool {
            [view draw];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
        }
    }
}
static void testLayout(BOOL direct) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1512,949)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    CGFloat scale = win.backingScaleFactor;
    NSSize normal = NSMakeSize(3024 / scale, 1898 / scale);
    [win setContentSize:normal];
    RawSurface *v = [[RawSurface alloc] initWithFrame:win.contentView.bounds scale:scale];
    if (direct) win.contentView = v;
    else [win.contentView addSubview:v];
    NSView *original = win.contentView;
    UCStretch43 *controller = item.target;
    runFor(v, 0.08);
    CHECK(v.drawableSize.width == 3024 && v.drawableSize.height == 1898);
    [controller start:win];
    runFor(v, 0.65);
    CHECK(item.state == NSControlStateValueOn && fabs(gameDelegate.scale - 1280.0 / 1152) < 1e-6);
    @autoreleasepool {
        id<CAMetalDrawable> frame = [(CAMetalLayer *)v.layer nextDrawable];
        CHECK(frame.texture.width == 1280 && frame.texture.height == 960);
    }
    for (int i=0; i<=4; ++i) for (int j=0; j<=4; ++j) {
        NSPoint p = NSMakePoint(normal.width*i/4, normal.height*j/4);
        NSPoint hit = [v convertPoint:p fromView:nil];
        CHECK(fabs(hit.x - 288*i) < 0.001);
        CHECK(fabs(hit.y - 216*j) < 0.001);
        NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p
            modifierFlags:0 timestamp:0 windowNumber:win.windowNumber context:nil
            eventNumber:1 clickCount:1 pressure:1];
        NSPoint seen = e.locationInWindow;
        CHECK(hypot(seen.x-hit.x,seen.y-hit.y)<0.01);
        NSPoint global = NSMakePoint(win.frame.origin.x+p.x,win.frame.origin.y+p.y);
        NSPoint mouse = gameMouse(win,v,global);
        CHECK(fabs(mouse.x - 288*i) < 0.01);
        CHECK(fabs(mouse.y - 216*(4-j)) < 0.01);
        NSPoint warped = gameWarp(win,v,mouse);
        CHECK(hypot(warped.x-global.x,warped.y-global.y)<0.01);
        CHECK(hypot([win convertPointFromScreen:global].x-p.x,[win convertPointFromScreen:global].y-p.y)<0.01);
        CHECK(hypot([win convertPointToScreen:p].x-global.x,[win convertPointToScreen:p].y-global.y)<0.01);
        NSRect whole = [win convertRectToScreen:(NSRect){NSZeroPoint,normal}];
        CHECK(NSEqualSizes(whole.size,normal) && NSEqualPoints(whole.origin,win.frame.origin));
        NSPoint screen = [v convertPoint:hit toView:nil];
        CHECK(hypot(screen.x-p.x,screen.y-p.y)<0.001);
    }
    [controller toggle:item];
    runFor(v,0.1);
    CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && win.contentView == original);
    NSPoint corner = NSMakePoint(win.frame.origin.x+normal.width-1,win.frame.origin.y+1);
    NSPoint native = gameMouse(win,v,corner);
    CHECK(hypot(native.x-(normal.width-1),native.y-(normal.height-1))<0.01);
    CHECK(NSEqualSizes(v.frame.size,normal) && v.drawableSize.width == 3024 && v.drawableSize.height == 1898);
    [controller start:win];
    runFor(v,0.5);
    CHECK(item.state == NSControlStateValueOn && fabs(gameDelegate.scale - 1280.0 / 1152) < 1e-6);
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowWillExitFullScreenNotification object:win];
    runFor(v,0.1);
    CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && win.contentView == original && NSEqualSizes(v.frame.size,normal));
    v.fixed = YES;
    [controller start:win];
    runFor(v,1.2);
    CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && [item.title containsString:@"Unsupported renderer"]);
    CHECK(NSEqualSizes(v.frame.size,normal) && win.contentView == original);
    NSLog(@"PASS %@ 3024x1898 -> 1280x960 -> 3024x1898, 25 points, fullscreen exit, renderer fallback",
          direct ? @"root" : @"child");
    [win close];
}

static void testRaw(void) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1512,949)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    CGFloat scale = win.backingScaleFactor;
    NSSize normal = NSMakeSize(3024 / scale, 1898 / scale);
    [win setContentSize:normal];
    UCStretch43 *controller = item.target;
    NSView *root = win.contentView;
    [controller start:win];
    CHECK([item.title containsString:@"Unsupported layout"] && root == win.contentView);
    MTKView *kit = [[MTKView alloc] initWithFrame:root.bounds device:MTLCreateSystemDefaultDevice()];
    [root addSubview:kit];
    CGFloat kitScale = kit.layer.contentsScale;
    [controller start:win];
    CHECK([item.title containsString:@"Unsupported layout"] && NSEqualSizes(kit.frame.size,normal)
          && kit.layer.contentsScale == kitScale);
    [kit removeFromSuperview];
    RawSurface *v = [[RawSurface alloc] initWithFrame:root.bounds scale:scale];
    CAMetalLayer *metal = (CAMetalLayer *)v.layer;
    [root addSubview:v];
    runFor(v,0.06);
    [controller start:win];
    runFor(v,0.65);
    CHECK(item.state == NSControlStateValueOn && fabs(gameDelegate.scale - 1280.0 / 1152) < 1e-6);
    @autoreleasepool {
        id<CAMetalDrawable> frame = [metal nextDrawable];
        CHECK(frame.texture.width==1280 && frame.texture.height==960);
    }
    NSRect visible = [metal convertRect:metal.bounds toLayer:nil];
    CHECK(fabs(visible.size.width-normal.width)<0.01 && fabs(visible.size.height-normal.height)<0.01);
    [controller toggle:item];
    CHECK(metal.contentsScale == scale);
    runFor(v,0.05);
    CHECK(NSEqualSizes(metal.drawableSize,CGSizeMake(3024,1898)));
    [controller start:win];
    [controller toggle:item];
    runFor(v,0.15);
    CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && NSEqualSizes(v.frame.size,normal));
    [controller start:win];
    runFor(v,0.60);
    CHECK(item.state == NSControlStateValueOn && fabs(gameDelegate.scale - 1280.0 / 1152) < 1e-6);
    metal.contentsScale = scale;
    runFor(v,2.55);
    CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && NSEqualSizes(v.frame.size,normal));
    CHECK(metal.contentsScale == scale);
    NSApp.delegate = nil;
    [controller start:win];
    CHECK([item.title containsString:@"Unsupported Roblox version"] && metal.contentsScale == scale
          && NSEqualSizes(v.frame.size,normal));
    NSApp.delegate = gameDelegate;
    v.fixed = YES;
    [controller start:win];
    runFor(v,1.2);
    CHECK([item.title containsString:@"Unsupported renderer"] && metal.contentsScale == scale);
    v.fixed = NO;
    for (int k=0; k<3; ++k) {
        NSSize sizes[] = {{1512,870},{1200,900},{1470,860}};
        [win setContentSize:sizes[k]];
        runFor(v,0.1);
        [controller start:win];
        runFor(v,0.6);
        BOOL fits = sizes[k].height >= 864;
        CHECK((item.state == NSControlStateValueOn) == fits);
        if (!fits) continue;
        CHECK(NSEqualSizes(metal.drawableSize,CGSizeMake(1280,960)));
        for (int n=0; n<=10; ++n) {
            NSPoint p = NSMakePoint(sizes[k].width*n/10, sizes[k].height*n/10);
            NSPoint m = gameMouse(win,v,NSMakePoint(win.frame.origin.x+p.x,win.frame.origin.y+p.y));
            CHECK(fabs(m.x-115.2*n)<0.01 && fabs(m.y-86.4*(10-n))<0.01);
        }
        [win setContentSize:NSMakeSize(sizes[k].width-5,sizes[k].height)];
        runFor(v,0.05);
        CHECK(item.state == NSControlStateValueOff && gameDelegate.scale == scale && metal.contentsScale == scale);
    }
    [win setContentSize:NSMakeSize(700,500)];
    runFor(v,0.15);
    CHECK(NSEqualSizes(root.bounds.size,NSMakeSize(700,500)));
    [controller start:win];
    CHECK([item.title containsString:@"Use full screen"]);
    NSLog(@"PASS CAMetalLayer texture, display extent, cancellation, drift, window sizes, small window, unsupported layout");
    [win close];
}

@interface FullScreenWindow : NSWindow
@property(nonatomic) BOOL full;
@end
@implementation FullScreenWindow
- (NSWindowStyleMask)styleMask { return super.styleMask | (self.full ? NSWindowStyleMaskFullScreen : 0); }
@end

static NSPoint eventMouse(NSWindow *win, NSView *view, NSPoint p) {
    NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:p modifierFlags:0 timestamp:0
        windowNumber:win.windowNumber context:nil eventNumber:1 clickCount:0 pressure:0];
    p = e.locationInWindow;
    p.y = view.bounds.size.height - p.y;
    return p;
}

static void testTopEdge(void) {
    FullScreenWindow *win = [[FullScreenWindow alloc] initWithContentRect:NSMakeRect(0,0,1512,949)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    CGFloat scale = win.backingScaleFactor;
    NSSize normal = NSMakeSize(3024 / scale, 1898 / scale);
    [win setContentSize:normal];
    RawSurface *v = [[RawSurface alloc] initWithFrame:win.contentView.bounds scale:scale];
    [win.contentView addSubview:v];
    runFor(v, 0.08);
    for (int stretched=0; stretched<2; ++stretched) {
        if (stretched) {
            [(UCStretch43 *)item.target start:win];
            runFor(v, 0.65);
            CHECK(item.state == NSControlStateValueOn && fabs(gameDelegate.scale - 1280.0 / 1152) < 1e-6);
        }
        CGFloat unit = normal.height / v.bounds.size.height;
        for (int full=0; full<2; ++full) for (int down=0; down<=20; ++down) {
            win.full = full;
            NSPoint p = NSMakePoint(normal.width/3, normal.height - down*0.5*unit);
            double expected = full ? fmax(down*0.5, 3) : down*0.5;
            NSPoint screen = NSMakePoint(win.frame.origin.x+p.x, win.frame.origin.y+p.y);
            NSPoint a = gameMouse(win,v,screen), b = eventMouse(win,v,p);
            CHECK(fabs(a.y-expected)<0.01 && fabs(b.y-expected)<0.01);
            CHECK(fabs(a.x-v.bounds.size.width/3)<0.01 && fabs(b.x-a.x)<0.01);
        }
        win.full = NO;
    }
    NSPoint above = eventMouse(win,v,NSMakePoint(10,normal.height+5));
    CHECK(fabs(v.bounds.size.height-above.y-(normal.height+5))<0.01);
    [(UCStretch43 *)item.target toggle:item];
    NSLog(@"PASS top edge hidden in full screen only, native and stretched");
    [win close];
}

static NSWindow *front;
@interface TestApp : NSApplication
@end
@implementation TestApp
- (NSWindow *)mainWindow { return front; }
@end

static BOOL remembered(void) {
    return [NSFileManager.defaultManager fileExistsAtPath:
        [NSHomeDirectory() stringByAppendingPathComponent:@".uncapped-43"]];
}

static void testKeep(void) {
    CHECK(!remembered());
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1512,949)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    CGFloat scale = win.backingScaleFactor;
    RawSurface *v = [[RawSurface alloc] initWithFrame:win.contentView.bounds scale:scale];
    [win.contentView addSubview:v];
    runFor(v,0.08);
    UCStretch43 *controller = item.target;
    front = win;
    [controller toggle:item];
    runFor(v,0.65);
    CHECK(item.state == NSControlStateValueOn && remembered());
    [win setContentSize:NSMakeSize(1400,900)];
    CHECK(item.state == NSControlStateValueMixed && v.layer.contentsScale == scale);
    runFor(v,2.2);
    CHECK(item.state == NSControlStateValueOn && v.drawableSize.width == 1280);
    [win setContentSize:NSMakeSize(700,500)];
    runFor(v,1.8);
    CHECK(item.state == NSControlStateValueMixed && [item.title containsString:@"Use full screen"]);
    CHECK(NSEqualSizes(v.frame.size,NSMakeSize(700,500)));
    [win setContentSize:NSMakeSize(1512,949)];
    runFor(v,2.2);
    CHECK(item.state == NSControlStateValueOn);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc postNotificationName:NSWindowWillEnterFullScreenNotification object:win];
    runFor(v,1.2);
    CHECK(item.state == NSControlStateValueMixed && v.layer.contentsScale == scale);
    [nc postNotificationName:NSWindowDidEnterFullScreenNotification object:win];
    runFor(v,2.2);
    CHECK(item.state == NSControlStateValueOn);
    v.layer.contentsScale = scale;
    runFor(v,5);
    CHECK(item.state == NSControlStateValueOn && v.drawableSize.width == 1280);
    [controller toggle:item];
    runFor(v,1.5);
    CHECK(item.state == NSControlStateValueOff && !remembered() && v.layer.contentsScale == scale);
    v.fixed = YES;
    [controller toggle:item];
    runFor(v,7);
    CHECK(item.state == NSControlStateValueOff && [item.title containsString:@"Unsupported renderer"] && remembered());
    v.fixed = NO;
    runFor(v,1.5);
    CHECK(item.state == NSControlStateValueOff && v.layer.contentsScale == scale);
    UCStretch43 *next = [[item.target class] new];
    [next install];
    item = [NSApp.windowsMenu itemAtIndex:NSApp.windowsMenu.numberOfItems - 1];
    CHECK(item.target == next);
    runFor(v,1.6);
    CHECK(item.state == NSControlStateValueOn && v.drawableSize.width == 1280);
    [next toggle:item];
    runFor(v,1.5);
    CHECK(item.state == NSControlStateValueOff && !remembered() && v.layer.contentsScale == scale);
    NSLog(@"PASS kept through resize, small window, full screen, drift and relaunch until turned off");
    front = nil;
    [win close];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (_dyld_get_image_header(0) == (const struct mach_header *)_NSGetMachExecuteHeader()) {
            NSLog(@"FAIL: run through make test-stretch");
            return 1;
        }
        const char *only = argc > 1 ? argv[1] : NULL;
#define PART(name) (!only || !strcmp(only, name))
        [TestApp sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        gameDelegate = [GameDelegate new];
        NSApp.delegate = gameDelegate;
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Window"];
        NSApp.windowsMenu = menu;
        UCInstallStretchMenu();
        UCInstallStretchMenu();
        item = [menu itemWithTitle:@"4:3 Stretched"];
        CHECK(item && item.target && item.state == NSControlStateValueOff);
        CHECK([item.keyEquivalent isEqual:@"4"] && item.keyEquivalentModifierMask ==
            (NSEventModifierFlagCommand | NSEventModifierFlagOption));
        if (PART("child")) testLayout(NO);
        if (PART("root")) testLayout(YES);
        if (PART("raw")) testRaw();
        if (PART("top")) testTopEdge();
        if (PART("keep")) testKeep();
    }
    return 0;
}
