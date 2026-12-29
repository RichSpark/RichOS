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

static atomic_bool standing;

@implementation RVPanel {
    NSPanel *_card, *_spot;
    NSTimer *_animation;
    NSMutableArray<NSPanel *> *_overlays;
    atomic_long _choice;
    NSRect _screenArea;
}
- (void)choose:(NSButton *)button {
    BOOL cancel=[button.title isEqual:@"Cancel"];
    if ([button.title isEqual:@"Stop"] || (cancel && !self.authorizing)) [self.control stopAll];
    else if (([button.title isEqual:@"Allow once"] || self.authorizing) &&
             ![self.control allowOnce] && !self.control.paused) [self.control stopAll];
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
    BOOL working = buttons.count == 1 && [buttons.firstObject isEqual:@"Stop"];
    CGFloat width = _content.rows.count ? 568 : 456;
    NSStackView *stack = [_content body:title text:text preview:image buttons:buttons
        target:self action:@selector(choose:) width:width];
    NSSize size = stack.fittingSize;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    for (NSScreen *candidate in NSScreen.screens) if (NSIntersectsRect(_screenArea,candidate.frame)) screen = candidate.visibleFrame;
    // Keep every change readable on a short display. The approval
    // buttons follow the last row so they cannot cover unreviewed text.
    NSView *content = stack;
    if (!working && size.height > screen.size.height-28) {
        NSScrollView *scroll = [NSScrollView new];
        scroll.hasVerticalScroller = YES;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.drawsBackground = NO;
        stack.frame = NSMakeRect(0,0,size.width,size.height);
        scroll.documentView = stack;
        size.height = screen.size.height-28;
        content = scroll;
    }
    NSRect box = NSMakeRect(NSMaxX(screen)-size.width-14,NSMaxY(screen)-size.height-MIN(92,MAX(14,NSHeight(screen)-size.height-14)),size.width,size.height);
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMinX(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.y = NSMinY(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMaxX(screen)-size.width-14;
    if (!NSContainsRect(screen,box) || (NSIntersectsRect(box,_screenArea) && working)) {
        [self.control stop]; atomic_store(&_choice,-1); return;
    }
    _card = panel();
    _card.hasShadow = YES;
    _card.appearance = [NSAppearance appearanceNamed:_content.light ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    _card.title = title;
    _card.contentView = content;
    [_card setFrame:box display:YES];
    if (content != stack) [stack scrollPoint:NSMakePoint(0,stack.isFlipped ? 0 : stack.frame.size.height-size.height)];
    [_card orderFrontRegardless];
}

- (NSInteger)wait:(BOOL (^)(void))current {
    while (!atomic_load(&_choice) && current()) usleep(30000);
    NSInteger result = atomic_load(&_choice);
    return current() ? result : -1;
}

- (NSInteger)ask:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons
          while:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{ [self show:title text:text preview:image buttons:buttons]; });
    atomic_store(&standing,true);
    NSInteger reply = [self wait:current];
    atomic_store(&standing,false);
    return reply;
}

- (void)showPause:(NSString *)question signIn:(BOOL)signIn {
    dispatch_sync(dispatch_get_main_queue(), ^{
        self.content.rows=nil;
        self.content.foot=nil;
        [self show:@"RichVision paused" text:signIn ? @"Sign in privately on this Mac, then choose Continue. Don’t send credentials in chat." : (question ?: @"You have control. Continue when you’re ready.")
             preview:nil buttons:question ? @[@"Stop"] : @[@"Continue",@"Stop"]];
    });
}

+ (BOOL)asking { return atomic_load(&standing); }
- (BOOL)continueChosen { return atomic_load(&_choice)==1 && self.control.paused; }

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
- (CGWindowID)pointAt:(CGRect)rect {
    __block CGWindowID window = 0;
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
        window = (CGWindowID)self->_spot.windowNumber;
        if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            self->_animation = [NSTimer scheduledTimerWithTimeInterval:1.0/60 repeats:YES block:^(NSTimer *timer) {
                view.needsDisplay = YES;
                if (NSProcessInfo.processInfo.systemUptime-view.started >= .82) [timer invalidate];
            }];
        }
    });
    return window;
}

- (void)close {
    if (NSThread.isMainThread) { [self hideSpot]; [self clear]; }
    else dispatch_sync(dispatch_get_main_queue(), ^{ [self close]; });
}
@end
