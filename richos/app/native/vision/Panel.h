#import "Selection.h"
#import "Card.h"

// Construct, paint and dismiss on the main thread. Only wait on the
// worker. The review needs to leave the selected browser in front.
@interface RVPanel : NSObject
@property(nonatomic,strong) RVControl *control;
@property(nonatomic,strong) RVCard *content;
@property(atomic) BOOL authorizing;
@property(nonatomic,readonly) CGRect region;
@property(nonatomic,readonly) pid_t pid;
- (NSInteger)ask:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons
          while:(BOOL (^)(void))current;
// The card of a job with its three ways to say yes: 1 once, 2 for its time, 3 always.
- (NSInteger)askWays:(NSString *)title while:(BOOL (^)(void))current;
- (BOOL)selectArea:(BOOL (^)(void))current;
- (void)progress:(NSString *)title text:(NSString *)text;
// A computer job has the pointer: his popup as the person left it and the eye.
- (void)working;
+ (void)formChanged;
- (CGWindowID)pointAt:(CGRect)rect;
- (void)showPause:(NSString *)question signIn:(BOOL)signIn;
- (BOOL)continueChosen;
// A question of this job is on the screen and unanswered.
+ (BOOL)asking;
- (void)close;
@end
