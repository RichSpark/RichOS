#import <AppKit/AppKit.h>

// The colors and the button of what RichVision draws on the Mac, the same as
// the conversation has in both themes.
NSColor *rvRGB(unsigned hex, CGFloat alpha);
NSColor *rvPaper(BOOL light);
NSColor *rvInk(BOOL light);
NSColor *rvMuted(BOOL light);
NSColor *rvOutline(BOOL light);
NSColor *rvGold(BOOL light);
NSAttributedString *rvText(NSString *text, NSColor *ink, BOOL bold);

// A button that says itself how it is drawn. It takes a press while another app
// is in front and knows whether the pointer is on it.
@interface RVTouch : NSButton
@property(nonatomic) BOOL over;
@property(nonatomic,copy) void (^draw)(NSRect bounds, BOOL over);
@property(nonatomic,copy) void (^press)(void);
+ (instancetype)named:(NSString *)name draw:(void (^)(NSRect bounds, BOOL over))draw;
@end

// Outlined, 34 points high and as wide as its word.
RVTouch *rvButton(NSString *name, BOOL light);
