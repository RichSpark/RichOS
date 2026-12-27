#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

// The Mac browser host retains the exact selected tab and web area.
// Only the web area belonging to this window can supply a chart.
@interface RVPage : NSObject
+ (instancetype)bind:(AXUIElementRef)area window:(AXUIElementRef)window
               owner:(pid_t)pid frame:(CGRect)frame region:(CGRect)region;
- (BOOL)current;
@end
