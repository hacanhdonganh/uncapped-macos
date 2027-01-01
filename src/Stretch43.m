#import "Stretch43.h"
#import <objc/runtime.h>
#import <crt_externs.h>
#import <mach-o/getsect.h>
#import <stdatomic.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const title43 = @"4:3 Stretched";
static const CGSize pixels43 = {1280, 960};
static const CGSize points43 = {1152, 864};

static BOOL sameSize(NSSize a, NSSize b) {
    return fabs(a.width - b.width) < 0.01 && fabs(a.height - b.height) < 0.01;
}

static CAMetalLayer *surface(CALayer *layer, NSSize size) {
    if (!layer || layer.hidden || !sameSize(layer.bounds.size, size)) return nil;
    if ([layer isKindOfClass:CAMetalLayer.class]) return (CAMetalLayer *)layer;
    for (CALayer *child in layer.sublayers) {
        CAMetalLayer *found = surface(child, size);
        if (found) return found;
    }
    return nil;
}

@protocol UCRobloxDelegate
- (void)updateWindowSizeMM:(NSNotification *)note;
@end

static BOOL sendScale(NSWindow *win) {
    id delegate = NSApp.delegate;
    if (![delegate respondsToSelector:@selector(updateWindowSizeMM:)]) return NO;
    [delegate updateWindowSizeMM:[NSNotification notificationWithName:NSWindowDidResizeNotification object:win]];
    return YES;
}

@interface UCStretch43 : NSObject <NSMenuItemValidation>
@property(nonatomic, strong) NSMenuItem *item;
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic, strong) NSView *parent, *game;
@property(nonatomic, weak) CAMetalLayer *metal;
@property(nonatomic) NSSize original;
@property(nonatomic) CGFloat originalScale;
@property(nonatomic) BOOL wrapped, scaled, switching;
@property(nonatomic, strong) NSTimer *check;
@property(nonatomic) double deadline, notBefore, onSince;
@property(nonatomic) BOOL wanted;
@property(nonatomic) int failures;
@property(nonatomic, strong) NSTimer *keeper;
@end

static NSString *keepFile(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@".uncapped-43"];
}

static __weak NSWindow *inputWindow;
static __weak NSView *inputView;
static atomic_bool mapping;
static uintptr_t textBegin, textEnd;
static IMP fromScreen, toScreen, eventLocation;

static inline BOOL gameRead(void *caller) {
    uintptr_t pc = (uintptr_t)__builtin_extract_return_addr(caller);
    return pc >= textBegin && pc < textEnd && NSThread.isMainThread;
}

static NSView *mappedView(NSWindow *win) {
    if (!win || !atomic_load(&mapping) || win != inputWindow) return nil;
    NSView *view = inputView;
    return view.window == win ? view : nil;
}

static const CGFloat kTopEdge = 3;

static NSPoint toGame(NSWindow *win, NSPoint p, NSSize *size) {
    NSView *view = mappedView(win);
    *size = view ? view.bounds.size : win.contentView.frame.size;
    if (!view) return p;
    p = [view convertPoint:p fromView:nil];
    if (view.isFlipped) p.y = size->height - p.y;
    return p;
}

static NSPoint belowTopEdge(NSWindow *win, NSPoint p, NSSize size) {
    if (win.styleMask & NSWindowStyleMaskFullScreen) p.y = fmin(p.y, size.height - kTopEdge);
    return p;
}

static NSRect fromScreenRect(NSWindow *win, SEL cmd, NSRect r) {
    NSRect q = ((NSRect (*)(id,SEL,NSRect))fromScreen)(win,cmd,r);
    if (!NSEqualSizes(r.size, NSZeroSize) || !gameRead(__builtin_return_address(0))) return q;
    NSSize size;
    NSPoint p = toGame(win, q.origin, &size);
    q.origin = belowTopEdge(win, p, size);
    return q;
}

static NSRect toScreenRect(NSWindow *win, SEL cmd, NSRect r) {
    BOOL point = NSEqualSizes(r.size, NSZeroSize) && gameRead(__builtin_return_address(0));
    NSView *view = point ? mappedView(win) : nil;
    if (view) {
        if (view.isFlipped) r.origin.y = NSHeight(view.bounds) - r.origin.y;
        r.origin = [view convertPoint:r.origin toView:nil];
    }
    return ((NSRect (*)(id,SEL,NSRect))toScreen)(win,cmd,r);
}

static NSPoint eventPoint(NSEvent *event, SEL cmd) {
    NSPoint p = ((NSPoint (*)(id,SEL))eventLocation)(event,cmd);
    if (!gameRead(__builtin_return_address(0))) return p;
    NSWindow *win = event.window;
    if (!win) return p;
    NSSize size;
    NSPoint local = toGame(win, p, &size);
    if (local.x < 0 || local.y < 0 || local.x > size.width || local.y > size.height) return p;
    return belowTopEdge(win, local, size);
}

static void installPositionMapping(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unsigned long length = 0;
        textBegin = (uintptr_t)getsegmentdata((const struct mach_header_64 *)_NSGetMachExecuteHeader(), "__TEXT", &length);
        textEnd = textBegin + length;
        fromScreen = method_setImplementation(class_getInstanceMethod(NSWindow.class,
            @selector(convertRectFromScreen:)), (IMP)fromScreenRect);
        toScreen = method_setImplementation(class_getInstanceMethod(NSWindow.class,
            @selector(convertRectToScreen:)), (IMP)toScreenRect);
        eventLocation = method_setImplementation(class_getInstanceMethod(NSEvent.class,
            @selector(locationInWindow)), (IMP)eventPoint);
    });
}

@implementation UCStretch43

- (void)attach {
    NSMenu *menu = NSApp.windowsMenu;
    if (!menu) {
        for (NSMenuItem *entry in NSApp.mainMenu.itemArray) {
            if (entry.submenu && [entry.submenu indexOfItemWithTarget:nil
                  andAction:@selector(performMiniaturize:)] >= 0) {
                menu = entry.submenu;
                break;
            }
        }
    }
    if (!menu || self.item.menu == menu) return;
    [self.item.menu removeItem:self.item];
    [menu addItem:self.item];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.game != nil || NSApp.mainWindow.contentView != nil;
}

- (void)stop:(NSString *)reason {
    if (self.switching) return;
    self.switching = YES;
    atomic_store(&mapping, false);
    inputWindow = nil;
    inputView = nil;
    [self.check invalidate];
    self.check = nil;
    NSView *parent = self.parent, *game = self.game;
    NSWindow *win = self.window;
    if (game) self.metal.contentsScale = win ? win.backingScaleFactor : self.originalScale;
    if (parent) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (self.scaled) parent.bounds = (NSRect){NSZeroPoint, parent.frame.size};
        if (game.superview == parent) game.frame = parent.bounds;
        if (self.wrapped && win.contentView == parent && game.superview == parent) {
            NSResponder *focus = win.firstResponder;
            win.contentView = game;
            if ([focus isKindOfClass:NSView.class] && [(NSView *)focus window] == win)
                [win makeFirstResponder:focus];
        }
        [CATransaction commit];
    }
    if (game && win) sendScale(win);
    self.window = nil;
    self.game = nil;
    self.parent = nil;
    self.metal = nil;
    self.wrapped = self.scaled = NO;
    self.onSince = 0;
    self.item.state = self.wanted ? NSControlStateValueMixed : NSControlStateValueOff;
    self.item.title = reason ? [title43 stringByAppendingFormat:@" — %@", reason] : title43;
    self.switching = NO;
}

- (void)windowChanged:(NSNotification *)note {
    if (self.game && note.object == self.window) [self stop:nil];
    BOOL moving = [note.name isEqual:NSWindowWillEnterFullScreenNotification]
        || [note.name isEqual:NSWindowWillExitFullScreenNotification];
    self.notBefore = CACurrentMediaTime() + (moving ? 3 : 0.7);
}

- (void)fail:(NSString *)reason {
    if (self.onSince && CACurrentMediaTime() - self.onSince > 10) self.failures = 0;
    if (++self.failures >= 3) self.wanted = NO;
    self.notBefore = CACurrentMediaTime() + 0.7;
    [self stop:reason];
}

- (void)setWanted:(BOOL)wanted {
    _wanted = wanted;
    [self.keeper invalidate];
    self.keeper = nil;
    if (!wanted) return;
    self.failures = 0;
    self.keeper = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(keep:)
                                                 userInfo:nil repeats:YES];
    self.keeper.tolerance = 0.1;
}

- (void)keep:(NSTimer *)timer {
    if (timer != self.keeper || self.game || self.switching || CACurrentMediaTime() < self.notBefore) return;
    NSWindow *win = NSApp.mainWindow;
    if (win) [self start:win];
}

- (void)verify:(NSTimer *)timer {
    if (timer != self.check) return;
    NSWindow *win = self.window;
    NSView *parent = self.parent, *game = self.game;
    if (!win || win.contentView != parent || game.superview != parent ||
        !sameSize(parent.frame.size, self.original) || !sameSize(game.frame.size, points43)) {
        [self fail:@"Layout changed"];
        return;
    }
    CAMetalLayer *metal = self.metal;
    BOOL ready = metal && sameSize(metal.drawableSize, pixels43)
        && surface(game.layer, points43) == metal;
    if (!ready) {
        if (self.scaled || CACurrentMediaTime() >= self.deadline) [self fail:@"Unsupported renderer"];
        return;
    }
    if (!self.scaled) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        parent.bounds = (NSRect){NSZeroPoint, points43};
        [CATransaction commit];
        self.scaled = YES;
        inputWindow = win;
        inputView = game;
        atomic_store(&mapping, true);
        self.deadline = CACurrentMediaTime() + 0.3;
        return;
    }
    NSRect display = [game convertRect:game.bounds toView:nil];
    if (!sameSize(display.size, self.original) || !sameSize(game.bounds.size, points43)) {
        [self fail:@"Scaling unavailable"];
        return;
    }
    if (CACurrentMediaTime() < self.deadline || self.item.state == NSControlStateValueOn) return;
    self.onSince = CACurrentMediaTime();
    self.item.state = NSControlStateValueOn;
    self.item.title = @"4:3 Stretched (1280 × 960)";
    if (timer.timeInterval < 1) {
        [timer invalidate];
        self.check = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(verify:)
                                                   userInfo:nil repeats:YES];
        self.check.tolerance = 0.5;
    }
}

- (void)start:(NSWindow *)win {
    NSView *root = win.contentView;
    NSSize size = root.frame.size;
    if (!root || win.inLiveResize || !NSEqualRects(root.bounds, (NSRect){NSZeroPoint,size})
        || size.width < points43.width || size.height < points43.height) {
        [self stop:@"Use full screen"];
        return;
    }
    NSView *game = root.subviews.count == 1 ? root.subviews.firstObject : nil;
    CAMetalLayer *metal = surface(game.layer, size);
    BOOL wrap = NO;
    if (!metal && !win.contentViewController && (!root.subviews.count || [root.layer isKindOfClass:CAMetalLayer.class])) {
        metal = surface(root.layer, size);
        if (metal) { game = root; wrap = YES; }
    }
    if (!metal || [game isKindOfClass:NSClassFromString(@"MTKView")] || game.hidden || !sameSize(game.bounds.size, size) || !NSEqualPoints(game.bounds.origin, NSZeroPoint)
        || (!wrap && !NSEqualRects(game.frame,root.bounds)) || !game.translatesAutoresizingMaskIntoConstraints) {
        [self stop:@"Unsupported layout"];
        return;
    }
    self.switching = YES;
    self.window = win;
    self.game = game;
    self.metal = metal;
    self.original = size;
    self.originalScale = metal.contentsScale;
    self.wrapped = wrap;
    self.item.state = NSControlStateValueMixed;
    self.item.title = @"4:3 Stretched (checking…)";
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (wrap) {
        NSResponder *focus = win.firstResponder;
        root = [[NSView alloc] initWithFrame:game.frame];
        win.contentView = root;
        [root addSubview:game];
        if ([focus isKindOfClass:NSView.class] && [(NSView *)focus window] == win)
            [win makeFirstResponder:focus];
    }
    self.parent = root;
    metal.contentsScale = pixels43.width / points43.width;
    game.frame = (NSRect){NSZeroPoint, points43};
    [CATransaction commit];
    self.switching = NO;
    if (!sendScale(win)) {
        [self fail:@"Unsupported Roblox version"];
        return;
    }
    self.deadline = CACurrentMediaTime() + 1;
    self.check = [NSTimer scheduledTimerWithTimeInterval:0.05 target:self selector:@selector(verify:)
                                               userInfo:nil repeats:YES];
}

- (void)toggle:(id)sender {
    if (self.switching) return;
    if (self.game || self.wanted) {
        self.wanted = NO;
        unlink(keepFile().fileSystemRepresentation);
        [self stop:nil];
        return;
    }
    self.wanted = YES;
    [NSData.data writeToFile:keepFile() atomically:NO];
    [self start:NSApp.mainWindow];
}

- (void)install {
    self.item = [[NSMenuItem alloc] initWithTitle:title43 action:@selector(toggle:) keyEquivalent:@"4"];
    self.item.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    self.item.target = self;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[NSWindowWillEnterFullScreenNotification, NSWindowWillExitFullScreenNotification,
         NSWindowWillStartLiveResizeNotification, NSWindowDidResizeNotification,
         NSWindowDidChangeBackingPropertiesNotification, NSWindowWillCloseNotification,
         NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
        [nc addObserver:self selector:@selector(windowChanged:) name:name object:nil];
    for (NSString *name in @[NSApplicationDidFinishLaunchingNotification, NSWindowDidBecomeMainNotification,
                             NSApplicationDidBecomeActiveNotification])
        [nc addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            [self attach];
        }];
    [self attach];
    if (access(keepFile().fileSystemRepresentation, F_OK) == 0) self.wanted = YES;
}
@end

void UCInstallStretchMenu(void) {
    static UCStretch43 *controller;
    if (controller) return;
    controller = [UCStretch43 new];
    installPositionMapping();
    [controller install];
}
