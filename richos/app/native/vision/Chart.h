#import "Control.h"
#import "Page.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>
SCShareableContent *rvSources(void) API_AVAILABLE(macos(14.0));
NSBitmapImageRep *rvCaptureAtScale(SCContentFilter *, CGRect, BOOL, CGFloat) API_AVAILABLE(macos(14.0));

// Geometry is in global Quartz points. One image pixel per point, even
// on Retina. Require a single display and reject any scale or frame change.
API_AVAILABLE(macos(14.0))
@interface RVChart : NSObject
+ (instancetype)select:(CGWindowID)window owner:(pid_t)pid region:(CGRect)region
               webArea:(AXUIElementRef)area inWindow:(AXUIElementRef)browserWindow
          whileCurrent:(BOOL (^)(void))current;
@property (readonly) NSData *png;
- (BOOL)matchesPreview;
- (NSData *)readAt:(CGPoint)pixel using:(RVControl *)control pointing:(CGWindowID (^)(CGPoint))pointing;
- (BOOL)confirm:(NSString *)amount inLine:(NSString *)row at:(CGPoint)point quote:(bool *)quote;
@end
