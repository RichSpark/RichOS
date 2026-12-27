#import "Selection.h"

// No shortcuts, clipboard or DOM access. A review holds the browser's
// actual accessibility objects. No substituted fields or fallback input.
@interface RVForm : NSObject
+ (instancetype)bind:(RVSelection *)target proposal:(NSDictionary *)proposal;
- (BOOL)currentAfter:(NSUInteger)completed;
- (BOOL)enter:(NSUInteger)index using:(RVControl *)control point:(void (^)(CGRect))point live:(BOOL (^)(void))live;
@end
