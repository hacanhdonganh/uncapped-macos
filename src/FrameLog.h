#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

extern BOOL UCFrameLogOn;
void UCStartFrameLog(int target);
void UCLogFrame(CAMetalLayer *layer, CFTimeInterval asked, BOOL got, BOOL ramp);
void UCLogTick(void);
