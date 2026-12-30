#import <AppKit/AppKit.h>

// The three ways to say yes, each a button that says what it covers: tag 1 this
// job, 2 the time it shows, 3 always. The time is changed in the row itself.
@interface RVWays : NSStackView <NSTextFieldDelegate>
// The card has another height now.
@property(nonatomic,copy) void (^resized)(void);
// The time the middle row gives was changed on the card.
@property(nonatomic,copy) void (^retimed)(void);
+ (instancetype)width:(CGFloat)width light:(BOOL)light target:(id)target action:(SEL)action;
@end
