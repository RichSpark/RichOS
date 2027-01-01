#import "Panel.h"
#import "Eye.h"
#import "Allow.h"
#import "Hand.h"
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
    NSBezierPath *eye = rvEyeLids();
    for (NSUInteger i=0;i<2;i++) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(280,i ? 127 : 0,340,127));
        [(i ? NSColor.blackColor : NSColor.whiteColor) setStroke];
        eye.lineWidth = 12;
        [eye stroke];
        [NSGraphicsContext restoreGraphicsState];
    }
    rvEyeGold((_right ? 26 : -26)*travel);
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

// A number can be typed on a card while the app in front stays in front.
@interface RVKeyPanel : NSPanel
@end
@implementation RVKeyPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

NSPanel *rvPanel(void) {
    NSPanel *p = [[RVKeyPanel alloc] initWithContentRect:NSMakeRect(0,0,1,1)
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
void (*rvCardTold)(const char *);
static void tellCard(NSDictionary *what) {
    NSData *bytes = rvCardTold ? [NSJSONSerialization dataWithJSONObject:what options:0 error:nil] : nil;
    if (bytes) rvCardTold([[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding].UTF8String);
}

@implementation RVPanel {
    NSPanel *_card, *_spot;
    NSTimer *_animation;
    NSMutableArray<NSPanel *> *_overlays;
    atomic_long _choice;
    // The shared card that is open, and whether the phone answered it. Main thread.
    NSString *_cardId;
    BOOL _byPhone;
    NSRect _screenArea;
    RVHand *_hand;
}
static __weak RVPanel *shown;
static __weak RVPanel *asked;

- (void)choose:(NSButton *)button {
    button.enabled = NO;
    [self chose:button.tag title:button.title];
}

// A press on the card, here or on the paired phone. The same thing either way.
- (void)chose:(NSInteger)tag title:(NSString *)title {
    BOOL cancel=[title isEqual:@"Cancel"];
    // The press itself gives it, nothing else does.
    if (_content.ways && !cancel) [RVAllow pressed:tag];
    if ([title isEqual:@"Stop"] || (cancel && !self.authorizing)) [self.control stopAll];
    else if (([title isEqual:@"Allow once"] || _content.ways || self.authorizing) &&
             ![self.control allowOnce] && !self.control.paused) [self.control stopAll];
    [_card orderOut:nil];
    atomic_store(&_choice,_content.ways && cancel ? -1 : tag);
}

// The first answer counts. A card that is closed, answered or another one than the
// phone was shown takes none: what would be sent may have changed since.
+ (BOOL)answer:(NSString *)card with:(NSString *)answer length:(NSInteger)length hours:(BOOL)hours {
    __block BOOL taken=NO;
    void (^press)(void)=^{
        RVPanel *panel=asked;
        if (!panel || !panel->_card || !panel->_cardId || ![panel->_cardId isEqual:card] || atomic_load(&panel->_choice)) return;
        BOOL ways=panel->_content.ways!=nil;
        NSInteger tag=0;
        if ([answer isEqual:@"cancel"]) tag=ways ? 1 : 2;
        else if (ways) tag=[@[@"once",@"time",@"always"] indexOfObject:answer]+1;
        else if ([answer isEqual:@"yes"] || [answer isEqual:@"once"]) tag=1;
        if (tag<1 || tag>3) return;
        // The time chosen on the phone is the one given and the one offered next time.
        if (ways && tag==2 && length>0) [RVAllow setLength:length hours:hours];
        panel->_byPhone=YES;
        [panel chose:tag title:[answer isEqual:@"cancel"] ? @"Cancel" : @"Allow once"];
        taken=YES;
    };
    if (NSThread.isMainThread) press(); else dispatch_sync(dispatch_get_main_queue(),press);
    return taken;
}

// What a shared card says, for the phone: the Mac's own words, save a `sharedFoot`.
- (NSArray *)choices:(NSArray<NSString *> *)buttons ways:(BOOL)ways kind:(NSString *)kind {
    NSMutableArray *choices=[NSMutableArray array];
    if (ways) {
        [choices addObject:@{@"id":@"once",@"label":@"Allow once",@"covers":@"This job only"}];
        [choices addObject:@{@"id":@"time",@"label":[@"Allow all for the next " stringByAppendingString:RVAllow.lengthWords],
            @"covers":[@"Every job until " stringByAppendingString:RVAllow.lengthEnds],
            @"length":@(RVAllow.length),@"unit":RVAllow.hours ? @"hours" : @"minutes",
            @"minutes":@{@"min":@1,@"max":@99},@"hours":@{@"min":@1,@"max":@24}}];
        [choices addObject:@{@"id":@"always",@"label":@"Always allow",@"covers":@"Every job, until you end it in Settings"}];
        [choices addObject:@{@"id":@"cancel",@"label":@"Cancel"}];
    } else {
        [choices addObject:@{@"id":[kind isEqual:@"second"] ? @"yes" : @"once",@"label":buttons.firstObject ?: @""}];
        [choices addObject:@{@"id":@"cancel",@"label":@"Cancel"}];
    }
    return choices;
}

- (NSDictionary *)told:(NSString *)title preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons ways:(BOOL)ways {
    NSArray *choices=[self choices:buttons ways:ways kind:self.shared];
    NSMutableDictionary *card=[@{@"open":@YES,@"id":NSUUID.UUID.UUIDString.lowercaseString,@"kind":self.shared,
        @"title":title,@"rows":_content.rows ?: @[],@"foot":self.sharedFoot ?: _content.foot ?: @"",@"choices":choices} mutableCopy];
    if (image) card[@"preview"]=[image base64EncodedStringWithOptions:0];
    return card;
}

- (void)clear {
    [_card orderOut:nil];
    _card = nil;
    _content.ways = nil;
    for (NSPanel *window in _overlays) [window orderOut:nil];
    _overlays = nil;
}

- (void)show:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons {
    RVWays *ways = _content.ways;
    [self clear];
    [_hand hide];
    if (_control && !_control.live) return;
    _content.ways = ways;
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
    _card = rvPanel();
    _card.hasShadow = YES;
    _card.appearance = [NSAppearance appearanceNamed:_content.light ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    _card.title = title;
    _card.contentView = content;
    [_card setFrame:box display:YES];
    if (content != stack) [stack scrollPoint:NSMakePoint(0,stack.isFlipped ? 0 : stack.frame.size.height-size.height)];
    [_card orderFrontRegardless];
    // The card grows downward when the time is changed on it.
    __weak NSPanel *card = _card;
    ways.resized = ^{
        NSSize now = stack.fittingSize;
        NSRect old = card.frame, box = old;
        box.size.height = MIN(now.height,NSHeight(screen)-28);
        box.origin.y = MAX(NSMinY(screen)+14,NSMaxY(old)-box.size.height);
        if (content != stack) stack.frame = NSMakeRect(0,0,now.width,now.height);
        [card setFrame:box display:YES];
    };
}

- (NSInteger)wait:(BOOL (^)(void))current {
    while (!atomic_load(&_choice) && current()) usleep(30000);
    NSInteger result = atomic_load(&_choice);
    return current() ? result : -1;
}

- (NSInteger)ask:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons
          while:(BOOL (^)(void))current {
    __block NSDictionary *card = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        // Read before the card is drawn: drawing it clears its rows.
        if (self.shared) card = [self told:title preview:image buttons:buttons ways:self.content.ways!=nil];
        [self show:title text:text preview:image buttons:buttons];
        if (card && self->_card) { self->_cardId = card[@"id"]; self->_byPhone = NO; asked = self; } else card = nil;
        if (card) {
            // The time was changed on this card: the phone's card says the old one. It is closed
            // unanswered and told again as a new card, so a press on the old one gives nothing.
            __weak RVPanel *weak = self;
            NSString *kind = self.shared;
            self.content.ways.retimed = ^{
                RVPanel *panel = weak;
                if (!panel || !panel->_cardId || atomic_load(&panel->_choice)) return;
                NSMutableDictionary *again = [card mutableCopy];
                again[@"id"] = NSUUID.UUID.UUIDString.lowercaseString;
                again[@"choices"] = [panel choices:buttons ways:YES kind:kind];
                again[@"again"] = @YES;
                tellCard(@{@"open":@NO,@"id":panel->_cardId,@"choice":@0,@"by":@"mac"});
                panel->_cardId = again[@"id"];
                tellCard(again);
            };
        }
    });
    if (card) tellCard(card);
    atomic_store(&standing,true);
    NSInteger reply = [self wait:current];
    atomic_store(&standing,false);
    if (card) {
        __block BOOL phone = NO;
        __block long pressed = 0;
        __block NSString *told = card[@"id"];
        // Closed here whatever ended it, so the phone's card closes too and takes no answer.
        // What was pressed, never the reply: a job that stopped under the card pressed nothing.
        dispatch_sync(dispatch_get_main_queue(), ^{
            phone = self->_byPhone; pressed = atomic_load(&self->_choice);
            told = self->_cardId ?: told; self->_cardId = nil;
        });
        tellCard(@{@"open":@NO,@"id":told,@"choice":@(pressed),@"by":phone ? @"phone" : @"mac"});
    }
    return reply;
}

- (NSInteger)askWays:(NSString *)title while:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{
        self.content.ways = [RVWays width:568 light:self.content.light target:self action:@selector(choose:)];
    });
    return [self ask:title text:@"" preview:nil buttons:@[@"Cancel"] while:current];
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

- (void)working {
    void (^show)(void) = ^{
        [self clear];
        atomic_store(&self->_choice,0);
        if (!self.control.live) return;
        if (!self->_hand) {
            __weak RVPanel *weak = self;
            RVHand *hand = [RVHand company:self.content.company icon:self.content.icon light:self.content.light];
            hand.stop = ^{ [weak.control stopAll]; };
            self->_hand = hand;
            shown = self;
            __weak RVHand *seen = hand;
            self.control.overPopup = ^BOOL(CGPoint point) { return [seen over:point]; };
            self.control.onPointer = ^(CGPoint point) { [seen pointer:point]; };
            self.control.onHand = ^(BOOL rich, BOOL waiting) {
                if (rich) [seen show:waiting]; else [seen hide];
            };
        }
        [self.control told];
    };
    if (NSThread.isMainThread) show(); else dispatch_sync(dispatch_get_main_queue(),show);
}
+ (void)formChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        RVPanel *panel = shown;
        if (panel) [panel->_hand formChanged];
    });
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
            NSPanel *window = rvPanel();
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
        self->_spot = rvPanel();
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
    if (NSThread.isMainThread) { [self hideSpot]; [self clear]; [_hand hide]; }
    else dispatch_sync(dispatch_get_main_queue(), ^{ [self close]; });
}
@end
