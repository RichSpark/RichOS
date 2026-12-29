#import <AppKit/AppKit.h>

// What the person allowed and how they left what shows while Rich has the
// pointer. Only a press on the card gives it. RichOS keeps it in its settings.
@interface RVAllow : NSObject
+ (void)load:(NSString *)saved save:(bool (*)(const char *))save;
// No card is needed now.
+ (BOOL)given;
// A row of the card: 2 for the time it shows, 3 always.
+ (void)pressed:(NSInteger)row;
// NO when RichOS could not write it down. It is ended until the next start.
+ (BOOL)askEachJob;
// For Settings: what holds now, in words and as the time it ends.
+ (NSDictionary *)state;

// @"popup", @"bar" or @"nothing".
+ (NSString *)show;
+ (BOOL)setShow:(NSString *)what;
// The top right corner of the popup or bar, once the person dragged it.
+ (BOOL)place:(NSPoint *)corner;
// While it is dragged. Kept once it is let go.
+ (void)holdPlace:(NSPoint)corner;
+ (void)keepPlace;

// The time the card offers: the last one chosen.
+ (NSInteger)length;
+ (BOOL)hours;
+ (void)setLength:(NSInteger)length hours:(BOOL)hours;
+ (NSString *)lengthWords;
+ (NSString *)lengthEnds;
@end
