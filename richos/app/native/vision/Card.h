#import "Ways.h"

// The card has to remain usable without bringing RichOS over the selection.
@interface RVCard : NSObject
@property(nonatomic) BOOL light;
@property(nonatomic,copy) NSData *icon;
@property(nonatomic,copy) NSString *company;
@property(nonatomic,copy) NSString *kicker;
@property(nonatomic,copy) NSArray<NSArray<NSString *> *> *rows;
@property(nonatomic,copy) NSArray<NSArray<NSString *> *> *fields;
@property(nonatomic,copy) NSString *foot;
// The ways to say yes, in place of one button.
@property(nonatomic,strong) RVWays *ways;
- (NSStackView *)body:(NSString *)title text:(NSString *)text preview:(NSData *)image
              buttons:(NSArray<NSString *> *)buttons target:(id)owner action:(SEL)action width:(CGFloat)width;
@end
