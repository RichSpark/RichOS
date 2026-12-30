#import "Panel.h"

API_AVAILABLE(macos(14.0))
@interface RVComputer : NSObject
// Whether an entry of what the person asked to be sent still stands. RichOS is asked
// each time, because a message of theirs ends it at any moment.
@property(nonatomic,copy) BOOL (^stillAsked)(NSNumber *entry);
- (void)pause;
- (void)keepAwake;
- (NSDictionary *)record;
// Every window put aside for the job is as it was. Safe to call twice.
- (void)giveBack;
- (NSArray *)step:(NSDictionary *)step panel:(RVPanel *)panel task:(NSString *)task
          current:(BOOL (^)(void))current;
@end
