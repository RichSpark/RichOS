#import "Look.h"

NSColor *rvRGB(unsigned hex, CGFloat alpha) {
    return [NSColor colorWithSRGBRed:(hex>>16)/255. green:((hex>>8)&255)/255. blue:(hex&255)/255. alpha:alpha];
}
NSColor *rvPaper(BOOL light) { return rvRGB(light ? 0xfdfcf8 : 0x182440,1); }
NSColor *rvInk(BOOL light) { return rvRGB(light ? 0x0c1322 : 0xdfe4ee,1); }
NSColor *rvMuted(BOOL light) { return [rvInk(light) colorWithAlphaComponent:light ? .68 : .64]; }
NSColor *rvOutline(BOOL light) { return rvRGB(light ? 0x767c8d : 0x6b7ea8,1); }
NSColor *rvGold(BOOL light) { return rvRGB(light ? 0x9c7c34 : 0xc2a35c,1); }

NSAttributedString *rvText(NSString *text, NSColor *ink, BOOL bold) {
    return [[NSAttributedString alloc] initWithString:text attributes:@{NSForegroundColorAttributeName:ink,
        NSFontAttributeName:[NSFont systemFontOfSize:16 weight:bold ? NSFontWeightSemibold : NSFontWeightRegular]}];
}

@implementation RVTouch
+ (instancetype)named:(NSString *)name draw:(void (^)(NSRect,BOOL))draw {
    RVTouch *button=[[self alloc] initWithFrame:NSZeroRect];
    button.title=name;
    button.accessibilityLabel=name;
    button.bordered=NO;
    button.draw=draw;
    return button;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) if (area.owner==self) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.over=YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; self.over=NO; }
- (void)setOver:(BOOL)over { _over=over; self.needsDisplay=YES; }
- (void)drawRect:(NSRect)dirty { (void)dirty; if (_draw) _draw(self.bounds,_over); }
- (void)drawFocusRingMask { NSRectFill(self.bounds); }
- (NSRect)focusRingMaskBounds { return self.bounds; }
- (void)pressed { if (_press) _press(); }
- (void)setPress:(void (^)(void))press { _press=[press copy]; self.target=self; self.action=@selector(pressed); }
@end

RVTouch *rvButton(NSString *name, BOOL light) {
    NSAttributedString *word=rvText(name,rvInk(light),NO);
    NSSize size=word.size;
    RVTouch *button=[RVTouch named:name draw:^(NSRect box, BOOL over) {
        NSBezierPath *edge=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,.5,.5) xRadius:5.5 yRadius:5.5];
        if (over) { [[rvInk(light) colorWithAlphaComponent:.08] setFill]; [edge fill]; }
        [rvOutline(light) setStroke];
        [edge stroke];
        [word drawAtPoint:NSMakePoint((NSWidth(box)-size.width)/2,(NSHeight(box)-size.height)/2)];
    }];
    [button setFrameSize:NSMakeSize(ceil(size.width)+28,34)];
    [button.widthAnchor constraintEqualToConstant:ceil(size.width)+28].active=YES;
    [button.heightAnchor constraintEqualToConstant:34].active=YES;
    return button;
}
