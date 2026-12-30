#import <AppKit/AppKit.h>

// What shows while Rich has the pointer: his popup, folded to a thin bar or
// closed as the person left it, and the eye on the pointer. Main thread only.
@interface RVHand : NSObject
@property(nonatomic,copy) void (^stop)(void);
+ (instancetype)company:(NSString *)company icon:(NSData *)icon light:(BOOL)light;
// WAITING while the person's hand is on the popup or bar.
- (void)show:(BOOL)waiting;
- (void)hide;
// The pointer is here, in the coordinates of events.
- (void)pointer:(CGPoint)point;
- (BOOL)over:(CGPoint)point;
// The person chose another form in Settings.
- (void)formChanged;
@end

NSPanel *rvPanel(void);
