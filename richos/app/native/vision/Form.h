#import "Panel.h"

// The Rust receipt distinguishes no text sent from uncertain delivery.
typedef enum { RVUnconfirmed = -1, RVNotEntered = 0, RVEntered = 1, RVConflict = 2 } RVEntry;

// No shortcuts, clipboard or DOM access. A review holds the browser's
// actual accessibility objects. No substituted fields or fallback input.
@interface RVForm : NSObject
@property(nonatomic,readonly,copy) NSArray<NSArray<NSString *> *> *rows;
@property(nonatomic,readonly,copy) NSString *recordRow;
// One bit per requested row. Unchanged controls stay bound for verification.
@property(nonatomic,readonly) unsigned editMask;
+ (instancetype)bind:(RVSelection *)target proposal:(NSDictionary *)proposal
               panel:(RVPanel *)panel safeLabel:(bool (*)(const char *))safeLabel live:(BOOL (^)(void))live;
- (BOOL)currentAfter:(NSUInteger)completed;
- (RVEntry)enter:(NSUInteger)index using:(RVControl *)control point:(void (^)(CGRect))point live:(BOOL (^)(void))live;
@end
