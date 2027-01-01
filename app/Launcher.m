#import <AppKit/AppKit.h>
#import <fcntl.h>

static BOOL isPlayURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return ([scheme isEqual:@"roblox"] || [scheme isEqual:@"roblox-player"]) &&
        url.absoluteString.length > scheme.length + 1;
}

static NSURL *playerURL(void) {
    return [NSURL fileURLWithPath:[@"~/Library/Application Support/uncapped/Roblox.app"
        stringByExpandingTildeInPath] isDirectory:YES];
}

static BOOL playerRunning(NSURL *player) {
    for (NSRunningApplication *app in [NSRunningApplication
            runningApplicationsWithBundleIdentifier:@"com.roblox.RobloxPlayer"]) {
        if (!app.terminated && [app.bundleURL.path isEqual:player.path]) return YES;
    }
    return NO;
}

static NSWorkspaceOpenConfiguration *configuration(void) {
    NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
    config.allowsRunningApplicationSubstitution = NO;
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *cap = env[@"UNCAPPED_FPS"] ?: [NSString stringWithContentsOfFile:
        [@"~/.uncapped-fps" stringByExpandingTildeInPath] encoding:NSUTF8StringEncoding error:nil];
    config.environment = @{
        @"DYLD_INSERT_LIBRARIES": [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"uncapped.dylib"],
        @"UNCAPPED_FPS": cap.integerValue > 0 ? @(cap.integerValue).stringValue : @"300"
    };
    return config;
}

static NSFileHandle *logHandle(void) {
    NSString *dir = [@"~/Library/Logs" stringByExpandingTildeInPath];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    int fd = open([dir stringByAppendingPathComponent:@"uncapped-launcher.log"].fileSystemRepresentation,
                  O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    return fd < 0 ? NSFileHandle.fileHandleWithNullDevice
                  : [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
}

@interface Launcher : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSURL *pending;
@property (nonatomic) BOOL receivedURLs, busy, ready;
@end

@implementation Launcher
- (void)finish:(BOOL)success {
    if (!success) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Uncapped could not open Roblox.";
        alert.informativeText = @"Check the Roblox installation in Applications and try again.";
        [alert runModal];
    }
    self.busy = NO;
    if (self.pending) [self launch];
    else [NSApp terminate:nil];
}

- (void)forward {
    NSURL *url = self.pending;
    self.pending = nil;
    [NSWorkspace.sharedWorkspace openURLs:@[url] withApplicationAtURL:playerURL()
        configuration:configuration() completionHandler:^(NSRunningApplication *app, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finish:app != nil && !error];
            });
        }];
}

- (void)launch {
    if (self.busy || !self.ready) return;
    self.busy = YES;
    BOOL web = self.pending != nil;
    if (web && playerRunning(playerURL())) {
        [self forward];
        return;
    }
    NSTask *task = [NSTask new];
    task.executableURL = [NSBundle.mainBundle URLForResource:@"uncapped" withExtension:@"sh"];
    task.arguments = web ? @[@"--prepare-web"] : @[];
    NSFileHandle *log = logHandle();
    task.standardOutput = log;
    task.standardError = log;
    task.terminationHandler = ^(NSTask *finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished.terminationStatus != 0) {
                self.pending = nil;
                [self finish:NO];
            } else if (web) [self forward];
            else [self finish:YES];
        });
    };
    if (![task launchAndReturnError:nil]) {
        self.pending = nil;
        [self finish:NO];
    }
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    self.receivedURLs = YES;
    for (NSURL *url in urls) if (isPlayURL(url)) self.pending = url;
    if (self.pending) [self launch];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.ready = YES;
    if (self.receivedURLs && !self.pending) [NSApp terminate:nil];
    else [self launch];
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) Launcher *delegate = [Launcher new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
