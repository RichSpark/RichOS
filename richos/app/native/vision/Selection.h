#import "Chart.h"

// A drag is the only source of a rectangle. No coordinates from the model
// or chat can choose a window or expand the bounds.
@interface RVSelection : NSObject
@property(nonatomic, readonly) CGRect region;
@property(nonatomic, readonly) NSString *site;
@property(nonatomic, readonly) NSString *browser;
@property(nonatomic, readonly) id web;
@property(nonatomic, readonly) id window;
@property(nonatomic, readonly) pid_t pid;
+ (instancetype)bind:(CGRect)rect owner:(pid_t)pid live:(RVControl *)owner;
- (RVChart *)chart:(RVControl *)owner API_AVAILABLE(macos(14.0));
- (BOOL)current;
@end
