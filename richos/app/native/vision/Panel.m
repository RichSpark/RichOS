#import "Panel.h"
#import <stdatomic.h>

// Round 170 artwork in its original 290 by 162 coordinates. Keep the original
// orientation on both sides. Only the glance and the corner anchor change.
@interface RVSpot : NSView
@property(nonatomic) NSRect ring;
@property(nonatomic) BOOL right;
@property(nonatomic) CGFloat width;
@property(nonatomic) double started;
@property(nonatomic) NSPoint origin;
@end

@implementation RVSpot
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    CGFloat elapsed = NSProcessInfo.processInfo.systemUptime - _started;
    BOOL still = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    CGFloat t = still ? 1 : MIN(1,elapsed/.5);
    CGFloat travel = t*t*(3-2*t);
    CGFloat blink = still ? 1 : 1-.9*MAX(0,1-fabs(elapsed-.69)/.095);
    NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:_ring xRadius:10 yRadius:10];
    [NSColor.whiteColor setStroke];
    border.lineWidth = 5;
    [border stroke];
    [[NSColor colorWithRed:.59 green:.44 blue:.08 alpha:1] setStroke];
    border.lineWidth = 2.5;
    [border stroke];
    if (!still && elapsed >= .38 && elapsed < .8) {
        CGFloat pulse = (elapsed-.38)/.42;
        CGFloat pad = 3 + pulse*24;
        NSBezierPath *attention = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(_ring,-pad,-pad)
            xRadius:10+pad yRadius:10+pad];
        [[NSColor.labelColor colorWithAlphaComponent:.72*(1-pulse)] setStroke];
        attention.lineWidth = 3;
        [attention stroke];
    }
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tr = [NSAffineTransform transform];
    CGFloat tip = _right ? NSMinX(_ring)-3 : NSMaxX(_ring)+3;
    [tr translateXBy:tip*travel+_origin.x*(1-travel)
                 yBy:NSMidY(_ring)*travel+_origin.y*(1-travel)];
    CGFloat scale = _width*(1.5-.5*travel)/290;
    [tr scaleXBy:scale yBy:scale*blink];
    [tr translateXBy:(_right ? -594 : -304) yBy:-127];
    [tr concat];
    NSBezierPath *eye = [NSBezierPath bezierPath];
    [eye moveToPoint:NSMakePoint(449,208)];
    [eye curveToPoint:NSMakePoint(314.9,138.5) controlPoint1:NSMakePoint(403.8,208) controlPoint2:NSMakePoint(358.7,184.6)];
    [eye lineToPoint:NSMakePoint(304,127)];
    [eye lineToPoint:NSMakePoint(314.9,115.5)];
    [eye curveToPoint:NSMakePoint(449,46) controlPoint1:NSMakePoint(358.7,69.4) controlPoint2:NSMakePoint(403.8,46)];
    [eye curveToPoint:NSMakePoint(583.1,115.5) controlPoint1:NSMakePoint(494.2,46) controlPoint2:NSMakePoint(539.3,69.4)];
    [eye lineToPoint:NSMakePoint(594,127)];
    [eye lineToPoint:NSMakePoint(583.1,138.5)];
    [eye curveToPoint:NSMakePoint(449,208) controlPoint1:NSMakePoint(539.3,184.6) controlPoint2:NSMakePoint(494.2,208)];
    [eye closePath];
    for (NSUInteger i=0;i<2;i++) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(280,i ? 127 : 0,340,127));
        [(i ? NSColor.blackColor : NSColor.whiteColor) setStroke];
        eye.lineWidth = 12;
        [eye stroke];
        [NSGraphicsContext restoreGraphicsState];
    }
    [eye moveToPoint:NSMakePoint(350.8,127)];
    [eye curveToPoint:NSMakePoint(449,174.5) controlPoint1:NSMakePoint(384.1,158.5) controlPoint2:NSMakePoint(417.1,174.5)];
    [eye curveToPoint:NSMakePoint(547.2,127) controlPoint1:NSMakePoint(481,174.5) controlPoint2:NSMakePoint(514,158.5)];
    [eye curveToPoint:NSMakePoint(449,79.5) controlPoint1:NSMakePoint(514,95.5) controlPoint2:NSMakePoint(481,79.5)];
    [eye curveToPoint:NSMakePoint(350.8,127) controlPoint1:NSMakePoint(417,79.5) controlPoint2:NSMakePoint(384,95.5)];
    [eye closePath];
    eye.windingRule = NSWindingRuleEvenOdd;
    [eye appendBezierPathWithOvalInRect:NSMakeRect(449-39.1+(_right ? 26 : -26)*travel,127-39.1,78.2,78.2)];
    NSGradient *gold = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithRed:.565 green:.412 blue:.059 alpha:1]
        endingColor:[NSColor colorWithRed:.627 green:.471 blue:.086 alpha:1]];
    [gold drawInBezierPath:eye angle:-36];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface RVDrag : NSView
@property(nonatomic) NSPoint start;
@property(nonatomic) NSRect box;
@property(nonatomic,copy) void (^picked)(NSRect);
@end
@implementation RVDrag
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (void)mouseDown:(NSEvent *)event { self.start = event.locationInWindow; }
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = event.locationInWindow;
    self.box = NSIntegralRect(NSMakeRect(MIN(p.x,_start.x),MIN(p.y,_start.y),fabs(p.x-_start.x),fabs(p.y-_start.y)));
    self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
    [self mouseDragged:event];
    self.picked([self.window convertRectToScreen:self.box]);
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [[NSColor colorWithWhite:0 alpha:.28] set];
    NSRectFill(self.bounds);
    if (NSIsEmptyRect(_box)) return;
    NSRectFillUsingOperation(_box,NSCompositingOperationClear);
    [NSColor.whiteColor setFill];
    NSFrameRectWithWidth(_box,3);
    [[NSColor colorWithRed:.57 green:.41 blue:.06 alpha:1] setFill];
    NSFrameRectWithWidth(_box,2);
}
@end

static NSPanel *panel(void) {
    NSPanel *p = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,1,1)
        styleMask:NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered defer:NO];
    p.level = NSFloatingWindowLevel;
    p.becomesKeyOnlyIfNeeded = YES;
    p.hidesOnDeactivate = NO;
    p.releasedWhenClosed = NO;
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    return p;
}

static NSTextField *label(NSString *text, CGFloat width, BOOL title) {
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.font = [NSFont systemFontOfSize:title ? 18 : 16 weight:title ? NSFontWeightSemibold : NSFontWeightRegular];
    [field.widthAnchor constraintEqualToConstant:width].active = YES;
    field.preferredMaxLayoutWidth = width;
    return field;
}

@implementation RVPanel {
    NSPanel *_card, *_spot;
    NSTimer *_animation;
    NSMutableArray<NSPanel *> *_overlays;
    atomic_long _choice;
    NSRect _screenArea;
}
- (void)choose:(NSButton *)button {
    if ([button.title isEqual:@"Stop"] || [button.title isEqual:@"Cancel"]) [self.control stopAll];
    if ([button.title isEqual:@"Allow once"] && ![self.control allowOnce]) [self.control stopAll];
    button.enabled = NO;
    [_card orderOut:nil];
    atomic_store(&_choice,button.tag);
}

- (void)clear {
    [_card orderOut:nil];
    _card = nil;
    for (NSPanel *window in _overlays) [window orderOut:nil];
    _overlays = nil;
}

- (void)show:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons {
    [self clear];
    if (_control && !_control.live) return;
    atomic_store(&_choice,0);
    NSStackView *stack = [NSStackView stackViewWithViews:@[]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    BOOL working = buttons.count == 1 && [buttons.firstObject isEqual:@"Stop"];
    stack.edgeInsets = working ? NSEdgeInsetsMake(9,13,9,13) : NSEdgeInsetsMake(16,18,16,18);
    CGFloat width = working ? 300 : 400;
    NSStackView *copy = [NSStackView stackViewWithViews:@[]];
    copy.orientation = NSUserInterfaceLayoutOrientationVertical;
    copy.alignment = NSLayoutAttributeLeading;
    copy.spacing = working ? 3 : 8;
    [copy addArrangedSubview:label(title,width,YES)];
    if (!working) [copy addArrangedSubview:label(_company,width,NO)];
    if (image) {
        NSImageView *preview = [NSImageView imageViewWithImage:[[NSImage alloc] initWithData:image]];
        preview.imageScaling = NSImageScaleProportionallyUpOrDown;
        [preview.widthAnchor constraintEqualToConstant:width].active = YES;
        [preview.heightAnchor constraintEqualToConstant:148].active = YES;
        [copy addArrangedSubview:preview];
    }
    [copy addArrangedSubview:label(text,width,NO)];
    if (!working) [stack addArrangedSubview:copy];
    NSStackView *row = [NSStackView stackViewWithViews:@[]];
    if (working) [row addArrangedSubview:copy];
    NSInteger index = 0;
    for (NSString *name in buttons) {
        NSButton *b = [NSButton buttonWithTitle:name target:self action:@selector(choose:)];
        b.tag = ++index;
        b.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
        b.controlSize = NSControlSizeLarge;
        if (working || index == 1) {
            b.bezelColor = working ? [NSColor colorWithRed:.09 green:.11 blue:.16 alpha:1]
                                   : [NSColor colorWithRed:.64 green:.49 blue:.16 alpha:1];
            b.contentTintColor = working ? NSColor.whiteColor : NSColor.blackColor;
        }
        [row addArrangedSubview:b];
    }
    [stack addArrangedSubview:row];
    NSSize size = stack.fittingSize;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    for (NSScreen *candidate in NSScreen.screens) if (NSIntersectsRect(_screenArea,candidate.frame)) screen = candidate.visibleFrame;
    NSRect box = NSMakeRect(NSMaxX(screen)-size.width-14,NSMaxY(screen)-size.height-MIN(92,MAX(14,NSHeight(screen)-size.height-14)),size.width,size.height);
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMinX(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.y = NSMinY(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMaxX(screen)-size.width-14;
    if (!NSContainsRect(screen,box) || (NSIntersectsRect(box,_screenArea) && buttons.count == 1)) {
        [self.control stopAll]; atomic_store(&_choice,-1); return;
    }
    _card = panel();
    _card.hasShadow = YES;
    stack.wantsLayer = YES;
    stack.layer.cornerRadius = 16;
    stack.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    stack.layer.borderWidth = 2;
    stack.layer.borderColor = [NSColor colorWithRed:.65 green:.49 blue:.15 alpha:1].CGColor;
    _card.contentView = stack;
    [_card setFrame:box display:YES];
    [_card orderFrontRegardless];
}

- (NSInteger)wait:(BOOL (^)(void))current {
    double end = NSProcessInfo.processInfo.systemUptime + 180;
    while (!atomic_load(&_choice) && NSProcessInfo.processInfo.systemUptime < end && current()) usleep(30000);
    NSInteger result = atomic_load(&_choice);
    return current() ? result : -1;
}

- (NSInteger)ask:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons
          while:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{ [self show:title text:text preview:image buttons:buttons]; });
    return [self wait:current];
}

- (void)progress:(NSString *)title text:(NSString *)text {
    dispatch_sync(dispatch_get_main_queue(), ^{ [self show:title text:text preview:nil buttons:@[@"Stop"]]; });
}

- (BOOL)selectArea:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{
        [self clear];
        atomic_store(&self->_choice,0);
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        self->_pid = front.processIdentifier;
        if (![@[@"com.apple.Safari",@"com.google.Chrome"] containsObject:front.bundleIdentifier ?: @""]) {
            atomic_store(&self->_choice,-1);
            return;
        }
        [self.control watchSelectionDisplay];
        self->_overlays = [NSMutableArray array];
        for (NSScreen *screen in NSScreen.screens) {
            NSPanel *window = panel();
            [window setFrame:screen.frame display:NO];
            RVDrag *drag = [[RVDrag alloc] initWithFrame:window.contentView.bounds];
            window.contentView = drag;
            __weak RVPanel *weak = self;
            drag.picked = ^(NSRect area) {
                RVPanel *op = weak;
                if (!op) return;
                [op clear];
                op->_screenArea = area;
                area.origin.y = NSMaxY(NSScreen.screens.firstObject.frame)-NSMaxY(area);
                op->_region = area;
                atomic_store(&op->_choice,1);
            };
            [self->_overlays addObject:window];
            [window orderFrontRegardless];
        }
    });
    return [self wait:current] == 1 && _region.size.width > 8 && _region.size.height > 8;
}

- (void)hideSpot {
    [_animation invalidate];
    _animation = nil;
    [_spot orderOut:nil];
    _spot = nil;
}
- (void)pointAt:(CGRect)rect {
    dispatch_sync(dispatch_get_main_queue(), ^{
        [self hideSpot];
        if (!self.control.live) return;
        NSRect mark = rect;
        mark.origin.y = NSMaxY(NSScreen.screens.firstObject.frame)-NSMaxY(mark);
        NSRect screen = NSZeroRect;
        for (NSScreen *candidate in NSScreen.screens)
            if (NSContainsRect(candidate.frame,mark)) screen = candidate.visibleFrame;
        if (NSIsEmptyRect(screen)) return;
        NSRect ring = NSInsetRect(mark,-4,-4);
        CGFloat room = NSMaxX(screen)-NSMaxX(ring);
        CGFloat left = NSMinX(ring)-NSMinX(screen);
        BOOL right = room < 92 && left > room;
        CGFloat w = (right ? left : room) >= 92 ? 84 : 56;
        NSRect box = NSIntersectionRect(screen,NSInsetRect(ring,-150,-60));
        RVSpot *view = [[RVSpot alloc] initWithFrame:NSMakeRect(0,0,box.size.width,box.size.height)];
        view.width = w;
        view.right = right;
        view.ring = NSMakeRect(NSMinX(ring)-NSMinX(box),NSMaxY(box)-NSMaxY(ring),NSWidth(ring),NSHeight(ring));
        view.origin = NSMakePoint(NSMidX(view.ring),NSMidY(view.ring));
        view.started = NSProcessInfo.processInfo.systemUptime;
        self->_spot = panel();
        self->_spot.ignoresMouseEvents = YES;
        self->_spot.contentView = view;
        [self->_spot setFrame:box display:YES];
        [self->_spot orderFrontRegardless];
        if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            self->_animation = [NSTimer scheduledTimerWithTimeInterval:1.0/60 repeats:YES block:^(NSTimer *timer) {
                view.needsDisplay = YES;
                if (NSProcessInfo.processInfo.systemUptime-view.started >= .82) [timer invalidate];
            }];
        }
    });
}

- (void)close {
    if (NSThread.isMainThread) { [self hideSpot]; [self clear]; }
    else dispatch_sync(dispatch_get_main_queue(), ^{ [self close]; });
}
@end
