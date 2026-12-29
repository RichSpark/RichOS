#import "Panel.h"

API_AVAILABLE(macos(14.0))
@interface RVComputer : NSObject
- (void)pause;
- (void)keepAwake;
- (NSDictionary *)record;
- (NSArray *)step:(NSDictionary *)step panel:(RVPanel *)panel task:(NSString *)task
          current:(BOOL (^)(void))current;
@end
