#import "FrameLog.h"
#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <pthread.h>
#import <stdatomic.h>
#import <sys/resource.h>

BOOL UCFrameLogOn;

static _Atomic int frames, slow, misses, ramps, ticks, width, height;
static _Atomic long long lastFrame, worstGap, waited, worstWait;

static long long micros(CFTimeInterval t) { return (long long)(t * 1e6); }

static void raisePeak(_Atomic long long *peak, long long value) {
    long long old = atomic_load(peak);
    while (value > old && !atomic_compare_exchange_weak(peak, &old, value));
}

void UCLogTick(void) {
    if (UCFrameLogOn) atomic_fetch_add(&ticks, 1);
}

void UCLogFrame(CAMetalLayer *layer, CFTimeInterval asked, BOOL got, BOOL ramp) {
    long long now = micros(CACurrentMediaTime()), wait = now - micros(asked);
    atomic_fetch_add(&waited, wait);
    raisePeak(&worstWait, wait);
    if (!got) { atomic_fetch_add(&misses, 1); return; }
    long long before = atomic_exchange(&lastFrame, now);
    if (before) {
        raisePeak(&worstGap, now - before);
        if (now - before > 8000) atomic_fetch_add(&slow, 1);
    }
    atomic_fetch_add(&frames, 1);
    if (ramp) atomic_fetch_add(&ramps, 1);
    CGSize size = layer.drawableSize;
    atomic_store(&width, (int)size.width);
    atomic_store(&height, (int)size.height);
}

static double processCPU(void) {
    struct rusage u;
    getrusage(RUSAGE_SELF, &u);
    return u.ru_utime.tv_sec + u.ru_stime.tv_sec + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
}

static double threadCPU(thread_t thread) {
    thread_basic_info_data_t info;
    mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
    if (thread_info(thread, THREAD_BASIC_INFO, (thread_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.user_time.seconds + info.system_time.seconds +
        (info.user_time.microseconds + info.system_time.microseconds) / 1e6;
}

static double machineCPU(void) {
    static uint32_t oldBusy, oldIdle;
    static mach_port_t host;
    if (!host) host = mach_host_self();
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &count) != KERN_SUCCESS) return -1;
    uint32_t idle = load.cpu_ticks[CPU_STATE_IDLE];
    uint32_t busy = load.cpu_ticks[CPU_STATE_USER] + load.cpu_ticks[CPU_STATE_SYSTEM] + load.cpu_ticks[CPU_STATE_NICE];
    uint32_t b = busy - oldBusy, i = idle - oldIdle;
    oldBusy = busy;
    oldIdle = idle;
    return b + i ? 100.0 * b / ((double)b + i) : 0;
}

static int gpuLoad(void) {
    static io_service_t gpu;
    if (!gpu) gpu = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("IOAccelerator"));
    if (!gpu) return -1;
    NSDictionary *stats = CFBridgingRelease(IORegistryEntryCreateCFProperty(gpu, CFSTR("PerformanceStatistics"), NULL, 0));
    NSNumber *use = [stats isKindOfClass:NSDictionary.class] ? stats[@"Device Utilization %"] : nil;
    return use ? use.intValue : -1;
}

void UCStartFrameLog(int target) {
    if ([NSProcessInfo.processInfo.processName isEqual:@"RobloxCrashHandler"]) return;
    NSString *home = NSHomeDirectory();
    if (access([home stringByAppendingPathComponent:@".uncapped-log"].fileSystemRepresentation, F_OK) != 0) return;
    NSString *path = [home stringByAppendingPathComponent:@"Library/Logs/uncapped-fps.csv"];
    NSDictionary *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    FILE *out = fopen(path.fileSystemRepresentation, file.fileSize > 5 << 20 ? "w" : "a");
    if (!out) return;
    fprintf(out, "time,fps,target,ticks,worst_ms,over_8ms,wait_avg_ms,wait_max_ms,no_drawable,ramp,"
                 "gpu_pct,roblox_cpu_pct,main_cpu_pct,machine_cpu_pct,thermal,low_power,front,width,height\n");
    static dispatch_source_t timer;
    static double lastTime, lastProcess, lastMain;
    static thread_t mainThread;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, 10 * NSEC_PER_MSEC);
    mainThread = pthread_mach_thread_np(pthread_self());
    lastTime = CACurrentMediaTime();
    lastProcess = processCPU();
    lastMain = threadCPU(mainThread);
    machineCPU();
    dispatch_source_set_event_handler(timer, ^{
        double now = CACurrentMediaTime(), span = now - lastTime;
        double process = processCPU(), main = threadCPU(mainThread);
        int n = atomic_exchange(&frames, 0);
        int missed = atomic_exchange(&misses, 0);
        double wait = atomic_exchange(&waited, 0) / 1000.0;
        char stamp[32];
        time_t clock = time(NULL);
        struct tm local;
        strftime(stamp, sizeof stamp, "%F %T", localtime_r(&clock, &local));
        NSProcessInfo *info = NSProcessInfo.processInfo;
        fprintf(out, "%s,%.0f,%d,%.0f,%.1f,%d,%.2f,%.1f,%d,%d,%d,%.0f,%.0f,%.0f,%ld,%d,%d,%d,%d\n",
                stamp, n / span, target, atomic_exchange(&ticks, 0) / span,
                atomic_exchange(&worstGap, 0) / 1000.0, atomic_exchange(&slow, 0),
                n + missed ? wait / (n + missed) : 0, atomic_exchange(&worstWait, 0) / 1000.0,
                missed, atomic_exchange(&ramps, 0), gpuLoad(),
                100 * (process - lastProcess) / span, 100 * (main - lastMain) / span, machineCPU(),
                (long)info.thermalState, info.lowPowerModeEnabled, NSRunningApplication.currentApplication.active,
                atomic_load(&width), atomic_load(&height));
        fflush(out);
        lastTime = now;
        lastProcess = process;
        lastMain = main;
    });
    UCFrameLogOn = YES;
    dispatch_resume(timer);
}
